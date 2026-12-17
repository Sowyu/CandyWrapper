import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// What `/side` sends as the side chat's first message (`SideChatMessage`, useSideChat.ts:23-26): the text,
/// the draft's uploaded attachments and its chips' records.
struct SideChatMessage {
    var text: String
    var attachments: [JSONValue] = []
    var context: JSONValue?
}

/// Side chats (4928 #26901, useSideChat.ts and SideChatPane.tsx): forks of the open thread that run in a tab
/// of its right panel. Starts them from the + menu and `/side`, keeps their tabs' titles and dots, and builds
/// the shown tab's pane with its own thread subscription, torn down when the tab hides.
@MainActor
final class SideChatController {
    private let panel: ThreadPanelView
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private weak var composer: ComposerController?
    /// The open thread, scoped; nil on a draft.
    var parentId: () -> ThreadId? = { nil }
    /// A start is in flight (`pendingRef`, useSideChat.ts:41): a second one waits for it.
    private var starting = false
    private var shown: Shown? { didSet { if shown?.id != oldValue?.id { onShownChange() } } }
    /// The side chat in the panel, for the browser to float its agent's tabs over the parent's chat.
    var shownThread: ThreadId? { shown?.id }
    var onShownChange: () -> Void = {}
    /// The side chat the right panel shows. At launch the panel restores its tab before the parent thread is known,
    /// and asks only once, so `sync` builds the pane when it can.
    private var requested: ThreadId?
    private weak var windowShortcuts: Shortcuts?
    /// The open thread's subagents, for a subagent tab's header.
    var subagents: () -> ThreadSubagentsOverview? = { nil }
    var stopSubagent: (ThreadSubagentsOverview.Row) -> Void = { _ in }
    var isStoppingSubagent: (ThreadSubagentsOverview.Row) -> Bool = { _ in false }
    /// Opens a thread in the main view.
    var openThread: (ThreadId) -> Void = { _ in }
    /// Stopping a subagent with no record of the parent's, through its own run.
    private var interrupting: Set<ThreadId> = []

    /// The shown tab's pane, its embedded chat, subscription and composer. The composer is a second
    /// `ComposerController` on the panel's shared drafts, so attachments, chips, `/` and drafts work as in the
    /// main chat (SideChatPane.tsx:178-190 renders the full `ChatView`).
    @MainActor private final class Shown {
        let id: ThreadId
        let pane: SideChatPaneView
        let chat = ThreadPanelView()
        /// "Context from · parent", the chat's list header.
        let contextDivider = TimelineParentLinkView()
        var embedded: EmbeddedThreadChat?
        var session: ThreadSession? { embedded?.session }
        var composer: ComposerController? { embedded?.composer }
        /// The side chat's composer chords and F6, run while focus is in its pane.
        let shortcuts = Shortcuts()
        var projection: ThreadProjection?
        var status: ThreadSyncStatus?
        /// A provider's own subagent takes no messages: this stands in for the composer, built when one shows.
        var bar: ProviderSubagentBarView?
        var deleting = false
        init(id: ThreadId) {
            self.id = id
            pane = SideChatPaneView(threadId: id.localId)
            contextDivider.sideChat = true
            chat.isSideChat = true
            chat.timeline.setHeader(contextDivider, height: contextDivider.preferredHeight)
        }
    }

    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments, composer: ComposerController) {
        self.panel = panel
        self.sidebar = sidebar
        self.environments = environments
        self.composer = composer
        panel.onAddSideChat = { [weak self] in Task { await self?.start(message: nil) } }
        panel.onSideChatShown = { [weak self] id in self?.show(id) }
        panel.onSideChatsClosed = { [weak self] ids in self?.closed(ids) }
        composer.sideChatSlash = { [weak self] in
            guard let facts = self?.parentFacts(), facts.offered, facts.isServerThread else { return nil }
            return .init(disabledReason: SideChats.disabledReason(facts))
        }
        composer.sideChatDisabledReason = { [weak self] in self.flatMap { SideChats.disabledReason($0.parentFacts()) } }
        composer.onSideChat = { [weak self] prompt in await self?.start(message: prompt) ?? false }
    }

    private var threads: [ThreadShell] { (sidebar?.snapshot?.threads ?? []) + (sidebar?.snapshot?.archivedThreads ?? []) }
    private func shell(_ id: ThreadId) -> ThreadShell? { threads.first { $0.id == id } }

    /// What the open thread is, for `SideChats.disabledReason`.
    private func parentFacts() -> SideChats.Parent {
        guard let parent = parentId(), let env = parent.environmentId else {
            return .init(isServerThread: false)
        }
        let shell = shell(parent)
        let config = composer?.config(env)
        let pending = shell.map { $0.worktreePath == nil && $0.activeRunId != nil && $0.status == .preparing } ?? false
        return .init(isSideChat: shell?.lineage.sideChat == true,
                     isSubagent: shell?.lineage.relationshipToParent == .subagent || shell?.lineage.delegatedUnderParent == true,
                     configLoaded: config != nil, capable: config?.capabilities.contains(SideChats.capability) == true,
                     isServerThread: shell != nil, worktreePending: pending, canOperate: environments.canOperate(env))
    }

    /// The tabs' titles and dots, the + menu row and the shown pane's header, after a shell or route change.
    func sync() {
        let facts = parentFacts()
        var titles: [String: String] = [:], states: [String: SideChats.TabState] = [:], subagentTabs: Set<String> = []
        if let env = parentId()?.environmentId {
            let overview = subagents()
            for surface in panel.panelState.surfaces {
                guard let local = surface.sideChatThreadId else { continue }
                // A restored tab whose thread the shell list left out titles itself from the shown pane's projection,
                // and "Thread" until that loads.
                let shell = shell(local.scoped(to: env))
                let projection = shown?.id.localId == local ? shown?.projection : nil
                let row = overview?.row(child: local)
                titles[surface.id] = SideChats.tabTitle(shell: shell, projection: projection, listed: row?.title)
                states[surface.id] = SideChats.tabState(shell)
                if shell != nil || projection != nil || row != nil, SideChats.pane(shell: shell, projection: projection, deleted: false).isSubagent {
                    subagentTabs.insert(surface.id)
                }
            }
        }
        let disabledReason = SideChats.disabledReason(facts)
        // `subagentsSurfaceAvailable` (ChatView.tsx:2415-2421 at 6316), the rule "Show subagents" uses in the palette.
        var subagentsSurface: Bool?
        if facts.isServerThread, let parent = parentId() {
            let shell = shell(parent)
            subagentsSurface = subagents()?.rows.isEmpty == false || (shell?.runningSubagentCount ?? 0) > 0
                || shell?.backgroundTasks.contains { $0.kind == .subagent } == true
        }
        panel.setSideChatTabs(titles: titles, states: states, subagents: subagentTabs, offered: facts.offered, disabledReason: disabledReason,
                              subagentsSurface: subagentsSurface)
        panel.model.sideChatAvailable = disabledReason == nil
        if let requested, shown?.id.localId != requested { show(requested) }
        syncPane()
    }

    // MARK: Starting

    /// `useSideChat.open` (useSideChat.ts:20-130): forks the open thread's latest stable point, gives it the parent
    /// composer's permission mode, sends `message` when there is one and shows its tab. False when it did not start.
    @discardableResult
    /// `draft` leaves that text unsent in the new side chat's composer (`openDraft`, useSideChat.ts:186-190 at 6316).
    func start(message: SideChatMessage?, draft: String? = nil) async -> Bool {
        guard !starting, let parent = parentId(), let env = parent.environmentId else { return false }
        if let reason = SideChats.disabledReason(parentFacts()) {
            toast("Side chat not started", reason, kind: .warning)
            return false
        }
        starting = true
        defer { starting = false }
        return await start(parent: parent, env: env, message: message, draft: draft, reuseUnconfirmed: true)
    }

    /// Per parent thread, the fork a start sent without learning whether it landed. The next start resends the same
    /// command, so a fork the server made is reused instead of doubled (unconfirmedSideChatFork.ts at 6347). T3 keeps
    /// it in sessionStorage to outlive a reload; this app has no reload, so memory is enough.
    private var unconfirmedForks: [ThreadId: (target: ThreadId, commandId: String)] = [:]

    private func start(parent: ThreadId, env: String, message: SideChatMessage?, draft: String?, reuseUnconfirmed: Bool) async -> Bool {
        let runtimeMode = composer?.pickers.current.runtimeMode
        let selection = composer?.pickers.current.modelSelection
        var reused = reuseUnconfirmed ? unconfirmedForks[parent] : nil
        if let r = reused, let known = shell(r.target.scoped(to: env)), SideChats.hasStarted(known) {
            unconfirmedForks[parent] = nil
            reused = nil
        }
        let (target, commandId) = reused ?? (ThreadId(UUID().uuidString.lowercased()), ThreadCommands.newCommandId())
        let scoped = target.scoped(to: env)
        unconfirmedForks[parent] = (target, commandId)
        do {
            _ = try await environments.dispatchResending(parent, SideChats.fork(source: parent.localId, target: target, commandId: commandId))
            unconfirmedForks[parent] = nil
        } catch {
            // A lost reply may hide a fork the server made; the next start resends it.
            let outcomeUnknown = (error as? RPCClientError)?.isTransport == true || error is CancellationError
            if !outcomeUnknown { unconfirmedForks[parent] = nil }
            if !(error is CancellationError) { toast("Could not start a side chat.", error) }
            return false
        }
        let discard = { [environments] in Task { _ = try? await environments.dispatch(scoped, SideChats.discard(target)) } }
        // `waitForThreadShell`: the fork's shell reaches this client over the shell stream.
        var sideChat: ThreadShell?
        for _ in 0..<50 {
            if let found = shell(scoped) { sideChat = found; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let sideChat else {
            discard()
            // The resent fork's side chat was deleted since; start a new one instead.
            if reused != nil { return await start(parent: parent, env: env, message: message, draft: draft, reuseUnconfirmed: false) }
            toast("The side chat was created, but it did not reach this client.")
            return false
        }
        // A reused side chat not yet loaded at the retry may turn out to have its own run.
        if reused != nil, SideChats.hasStarted(sideChat) {
            return await start(parent: parent, env: env, message: message, draft: draft, reuseUnconfirmed: false)
        }
        if let runtimeMode, runtimeMode.rawValue != sideChat.runtimeMode {
            do { _ = try await environments.dispatch(scoped, SideChats.setRuntimeMode(target, runtimeMode.rawValue)) } catch {
                toast("Could not set the side chat's permission mode.", error)
                discard()
                return false
            }
        }
        // Send before showing the tab: closing a tab whose side chat has no run deletes it.
        if let message {
            let payload = OrchestrationCommands.message(threadId: target.rawValue, messageId: UUID().uuidString.lowercased(), text: message.text,
                                                        selection: selection ?? sideChat.modelSelection, queue: false,
                                                        attachments: message.attachments, context: message.context)
            // The server confirms a resent command id from its receipt, so a lost reply can't bring back a question it
            // already accepted (`resendUntilAnswered`, useSideChat.ts at 6347).
            do { _ = try await environments.dispatchResending(scoped, payload, maxResends: .max) } catch {
                toast("Could not send the side chat message.", error)
                discard()
                return false
            }
        } else if let selection, let composer {
            // An empty start seeds the side chat's draft with the parent's model (useSideChat.ts:119-121).
            composer.pickers.store.pickModel(scoped.rawValue, instance: selection.instanceId, model: selection.model,
                                             composer.pickers.context)
        }
        if message == nil, let draft { composer?.seedPrompt(scoped.rawValue, draft) }
        // The parent may have changed while the fork ran; its own panel keeps the tab.
        guard parentId() == parent else { return true }
        panel.mutatePanel { $0.openSideChat(target); return [] }
        // A new side chat focuses its composer (#32929).
        shown?.composer?.focusComposer()
        return true
    }

    // MARK: Keys

    /// Keys pressed in the side chat's pane run its own table first (useChatShortcuts.ts:26-30, 75-95 at 4928).
    func registerShortcuts(_ shortcuts: Shortcuts) {
        windowShortcuts = shortcuts
        shortcuts.nested = { [weak self] in self?.focusedShortcuts() }
    }

    /// The window's F6 cycle, which the side chat's own table holds back otherwise.
    var moveWorkspaceFocus: ((Int) -> Bool)?

    /// The shown side chat's pane, which keeps stray keys from the main composer.
    var shownPane: NSView? { shown?.pane }

    private func focusedShortcuts() -> Shortcuts? {
        guard let s = shown, let responder = s.pane.window?.firstResponder as? NSView, responder.isDescendant(of: s.pane) else { return nil }
        return s.shortcuts
    }

    // MARK: The pane

    /// Builds the shown side chat's pane or tears the last one down, so a hidden tab holds nothing.
    private func show(_ local: ThreadId?) {
        requested = local
        if let old = shown {
            old.embedded?.end()
            old.pane.removeFromSuperview()
            shown = nil
        }
        panel.sideChatHost.show(nil)
        guard let local, let env = parentId()?.environmentId, let composer, let sidebar else { return }
        let id = local.scoped(to: env)
        let s = Shown(id: id)
        shown = s
        // The chat sits in its pane before its composer is made, as before the two chats shared `EmbeddedThreadChat`.
        s.chat.isEmbedded = true
        s.chat.model.environmentId = env
        s.pane.content = s.chat
        let embedded = EmbeddedThreadChat(id: id, chat: s.chat, sidebar: sidebar, environments: environments, mainComposer: composer)
        s.embedded = embedded
        s.pane.onClose = { [weak self] in self?.panel.mutatePanel { $0.close("side-chat:" + local.rawValue) } }
        s.pane.onDelete = { [weak self] in self?.confirmDelete(id) }
        s.pane.onAddToChat = { [weak self] in self?.addToChat(id) }
        // `onBackToSubagents` opens the Subagents tab beside this one; Open in main view closes the tab and opens the
        // thread (6316 ChatView.tsx:3938-3939, hooks/useOpenSurfaceInMainView.ts).
        s.pane.onBackToSubagents = { [weak self] in self?.panel.mutatePanel { $0.open(.subagents); return [] } }
        s.pane.onOpenInMainView = { [weak self] in
            self?.panel.mutatePanel { $0.close("side-chat:" + local.rawValue) }
            self?.openThread(id)
        }
        s.pane.onStopSubagent = { [weak self] in self?.stopShownSubagent() }
        let chatComposer = embedded.composer
        s.shortcuts.context = { [weak self] in self?.windowShortcuts?.context() ?? KeybindingContext() }
        chatComposer.registerShortcuts(s.shortcuts)
        s.shortcuts.on(["workspace.focusNext", "workspace.focusPrevious"]) { [weak self] call in
            self?.moveWorkspaceFocus?(call.command == "workspace.focusNext" ? 1 : -1) ?? false
        }
        embedded.onProjection = { [weak self, weak s] projection in
            guard let self, let s, let projection else { return }
            // The tab's title follows the first projection and a renamed one.
            let retitled = s.projection?.thread.title != projection.thread.title
            s.projection = projection
            if retitled { self.sync() } else { self.syncPane() }
        }
        embedded.onStatus = { [weak self, weak s] status in
            s?.status = status
            self?.syncPane()
        }
        embedded.attach()
        panel.sideChatHost.show(s.pane)
        syncPane()
    }

    /// The pane's header and model controls from the side chat's and its parent's shells (SideThreadPane.tsx:99 at 5258).
    private func syncPane() {
        guard let s = shown, let env = s.id.environmentId else { return }
        let sideChat = shell(s.id)
        let parent = parentId().flatMap(shell)
        // The list header of an embedded side chat (ChatView.tsx:918-928, MessagesTimeline.tsx:1206-1230): "Context from"
        // and the parent's title, which opens nothing since the parent is the view around it.
        s.contextDivider.parentTitle = parent?.title ?? "Parent thread"
        // `sideThreadComposer` "read-only" (6316 client-runtime/src/sideThread.ts:37-47): the bar in place of the composer.
        if let projection = s.projection, projection.thread.isProviderNativeSubagent {
            let bar = s.bar ?? ProviderSubagentBarView()
            s.bar = bar
            ThreadLineageController.configure(bar, projection: projection, shell: sideChat, providers: composer?.providers(env) ?? [])
            if s.chat.composer.replacement !== bar { s.chat.composer.replacement = bar }
        } else if let bar = s.bar, s.chat.composer.replacement === bar {
            s.chat.composer.replacement = nil
        }
        // A pane restored before the environment's session came up subscribes once it is there; `attach` is a no-op
        // while the stream runs.
        if let shellSession = environments.session(env) { s.session?.attach(shellSession) }
        let canOperate = environments.canOperate(env)
        // The shell list can leave an idle subagent out, so the thread's own projection fills in (SideThreadPane.tsx:160-195).
        let facts = SideChats.pane(shell: sideChat, projection: s.projection, deleted: s.status == .deleted)
        var header: SubagentPaneHeaderView.State?
        if facts.isSubagent {
            let overview = subagents()
            let row = overview?.row(child: s.id.localId)
            header = .make(shell: sideChat, projection: s.projection, row: row, providers: composer?.providers(env) ?? [],
                           canOperate: canOperate, stopping: row.map(isStoppingSubagent) ?? false || interrupting.contains(s.id),
                           canGoBack: overview != nil)
        }
        s.pane.apply(.init(title: facts.title, canAddToChat: sideChat?.latestUserMessageAt != nil,
                           canDelete: canOperate && sideChat != nil, deleting: s.deleting,
                           deleted: facts.missing, isSubagent: facts.isSubagent, subagent: header))
    }

    /// The header's Stop: the parent's `subagent.stop` through its record, else an interrupt of the child's own run
    /// (`resolveOverviewSubagentStopTarget`). "Could not stop subagent" on failure.
    private func stopShownSubagent() {
        guard let s = shown else { return }
        if let row = subagents()?.row(child: s.id.localId), row.recordId != nil {
            stopSubagent(row)
            syncPane()
            return
        }
        guard let run = shell(s.id)?.activeRunId, !interrupting.contains(s.id) else { return }
        let id = s.id
        interrupting.insert(id)
        syncPane()
        Task { [weak self] in
            do { _ = try await self?.environments.dispatch(id, ThreadRelationshipCommands.interrupt(id.localId, runId: run)) } catch {
                self?.toast("Could not stop subagent")
            }
            self?.interrupting.remove(id)
            self?.syncPane()
        }
    }

    /// The parent's subagents changed: their tabs' titles and the shown subagent's header follow.
    func subagentsChanged() {
        if panel.panelState.surfaces.contains(where: { $0.sideChatThreadId != nil }) { sync() }
    }

    /// `addToChat` (SideThreadPane.tsx:99-108 at 5258, #38323): the side chat as a thread reference in the main thread's
    /// draft. It replaced Bring back's `thread.merge_back`.
    private func addToChat(_ id: ThreadId) {
        guard let s = shown, s.id == id, let sideChat = shell(id), sideChat.latestUserMessageAt != nil else { return }
        composer?.addSideChatContext(id, title: sideChat.title)
    }

    /// `deleteSideChat` (SideChatPane.tsx:94-129): confirms when `confirmThreadDelete` is on, deletes, closes the tab.
    private func confirmDelete(_ id: ThreadId) {
        guard let s = shown, s.id == id, !s.deleting, let sideChat = shell(id) else { return }
        let run: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            s.deleting = true
            self.syncPane()
            Task { [weak self] in
                do {
                    _ = try await self?.environments.dispatch(id, ThreadCommands.delete(id.localId))
                    // Reopen Closed Tab skips it like a tab-close delete (SideThreadPane.tsx at 6347, #48356).
                    self?.discarded.insert(id.localId)
                    self?.panel.mutatePanel { $0.close("side-chat:" + id.localId.rawValue) }
                } catch {
                    self?.toast("Could not delete the side chat", error)
                }
                s.deleting = false
                self?.syncPane()
            }
        }
        guard ClientSettingsStore.shared.current.bool("confirmThreadDelete"), let window = panel.window else { return run() }
        ConfirmCopy.present("Delete side chat \"\(sideChat.title)\"?\nThis permanently clears its conversation history.",
                            destructive: true, in: window) { yes in if yes { run() } }
    }

    /// Closing a tab deletes a side chat that never ran (useRightPanelSurfaceClose.ts:74-88); the server keeps one
    /// with a run or message. A side chat whose shell is already gone was deleted. A subagent's tab never deletes.
    private func closed(_ ids: [ThreadId]) {
        guard let env = parentId()?.environmentId, environments.canOperate(env) else { return }
        for local in ids where shell(local.scoped(to: env))?.lineage.sideChat == true {
            Task { [weak self, environments] in
                if (try? await environments.dispatch(local.scoped(to: env), SideChats.discard(local))) != nil { self?.discarded.insert(local) }
            }
        }
    }

    /// Side chats a tab close asked the server to delete. The server keeps one with a run or message, so only one
    /// whose shell is gone counts as deleted, and reopen skips its tab (useRightPanelSurfaceClose.ts, 7d13649477).
    private var discarded: Set<ThreadId> = []
    func wasDeleted(_ local: ThreadId) -> Bool {
        guard discarded.contains(local), let env = parentId()?.environmentId else { return false }
        return shell(local.scoped(to: env)) == nil
    }

    private func toast(_ title: String, _ error: Error? = nil) {
        toast(title, message: error.map { ($0 as? LocalizedError)?.errorDescription ?? "\($0)" }, kind: .error)
    }

    private func toast(_ title: String, _ message: String? = nil, kind: ToastQueue.Kind) {
        toast(title, message: message, kind: kind)
    }

    private func toast(_ title: String, message: String?, kind: ToastQueue.Kind) {
        _ = panel.toasts.show(ToastView(title: title, message: message, kind: kind))
    }
}
