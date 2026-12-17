import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The open thread's place among its relatives and its shell state, in the thread view: the details card's Lineage
/// section with its merge back, session detach and subagent Stop (ThreadRelationshipsControl.tsx), the subagent bar
/// that replaces the composer on a provider-native subagent thread (ProviderSubagentBar.tsx, ChatView.tsx:4262-4285),
/// the "Subagent of" link over the timeline (MessagesTimeline.tsx:1409-1437), Fork from a response
/// (ChatView.tsx:8605-8650), and the snoozed or settled status line under the last message (ThreadStatusLine.tsx).
/// The app supplies the shells, providers and the dispatch; ids it passes are scoped.
@MainActor
public final class ThreadLineageController {
    private let panel: ThreadPanelView
    private let bar = ProviderSubagentBarView()
    private let parentLink = TimelineParentLinkView()
    private let statusLine = ThreadStatusLineView()
    /// The pending handoff row over the status line (ChatView.tsx:11588-11603).
    private let pendingHandoff = HandoffDividerView()
    private let footer = FooterStack()
    /// The guest share's header indicator and waiting messages.
    public let guest: GuestShareThreadController
    /// Wake or Un-settle in flight, for the thread it was asked for.
    private var statusBusy: ThreadId?

    /// Every environment's live then archived shells, scoped.
    public var shells: (() -> [ThreadShell])?
    /// The environment's providers.
    public var providers: ((String) -> [ServerProvider])?
    /// `orchestration.dispatchCommand` for a scoped thread id.
    public var dispatch: ((ThreadId, JSONValue) async throws -> JSONValue)?
    /// One RPC on an environment (environment id, method, payload).
    public var request: ((String, String, JSONValue) async throws -> JSONValue)?
    /// Opens a scoped thread id in the panel.
    public var openThread: ((ThreadId) -> Void)?
    /// Opens the Workflows page on a run, for a workflow step's thread.
    public var openWorkflowRun: ((WorkflowOrigin) -> Void)?
    /// Opens a scoped child thread where "Open subagents and side chats in" says, as a right panel tab or in place of
    /// the thread (`openSideThread`, 6316 lib/sideChatPane.ts:82-100). Nil opens it like `openThread`.
    public var openSideThread: ((ThreadId) -> Void)?
    /// Opens a scoped thread id in a new tab where Redesign has tabs, else like `openThread`.
    public var openThreadInTab: ((ThreadId) -> Void)?
    /// Opens a task's thread on a linked environment, with its title and the open thread (`useLinkedThreadOpener`).
    public var openRemote: ((RemoteTaskChild, String, ThreadId) -> Void)?
    /// True when that thread opens read only through the open thread's environment, not in place.
    public var remoteReadsLinked: ((RemoteTaskChild) -> Bool)?
    public var localVisit: ((ThreadId) -> T3Timestamp?)?
    public var acknowledgeWake: ((ThreadId, T3Timestamp) -> Void)?
    /// The composer's model for the next send.
    public var selectedModel: (() -> ModelSelection?)?
    /// `/clear` armed the composer's next message for a fresh session.
    public var freshSessionArmed: (() -> Bool)?
    /// Streams another thread's projection by scoped id (`useThreadProjection`); calling the returned closure stops it.
    public var watchThread: ((ThreadId, @escaping @MainActor @Sendable (ThreadProjection) -> Void) -> (@MainActor () -> Void))?
    /// The parent thread streamed while it is needed: a workflow coordinator's thread shows the plan from its parent's
    /// coordinator row (ChatView.tsx:1044-1060), and Lineage shows a provider-native parent's own status
    /// (ThreadRelationshipsControl.tsx:228-239, 254-256, 440-443). Ordinary threads never load their parent.
    private var parentWatch: (id: ThreadId, stop: @MainActor () -> Void)?
    /// One `subscribeThread` per subagent asking for approval, by scoped id, and what each asks
    /// (`createChildThreadApprovalsAtom`, threadRequests.ts:379-416 at 4928, #28516). Only those children are watched.
    private var childWatches: [ThreadId: @MainActor () -> Void] = [:]
    private var childApprovalsById: [ThreadId: [PendingApproval]] = [:]
    private var approvingChildren: [ThreadShell] = []
    private var parentProjection: ThreadProjection?
    /// The open thread's shell as of the last `sync`.
    private var shell: ThreadShell?
    /// What the open thread's hidden subagents wait on the user for, which ends a snooze (T3 f4df794777).
    private var subagentRequest: PendingSubagentRequest?
    private var presented: SidebarThread? { shell.map { SidebarThread($0, pendingSubagentRequest: subagentRequest) } }

    private var threadId: ThreadId?
    private var projection: ThreadProjection?
    /// Subagent ids with a Stop in flight.
    private var stoppingAgents: Set<String> = []
    /// Fires once when the open thread's snooze ends, so the footer leaves Snoozed without a push.
    private var wakeTimer: DispatchWorkItem?
    private var wakeKey: String?
    /// The open thread woke on its timer, after `sync`.
    public var onWake: (() -> Void)?

    public init(panel: ThreadPanelView) {
        self.panel = panel
        guest = GuestShareThreadController(panel: panel)
        guest.onChange = { [weak self] in self?.syncFooter() }
        guest.dispatch = { [weak self] id, payload in
            guard let dispatch = self?.dispatch else { throw CancellationError() }
            return try await dispatch(id, payload)
        }
        // The card is built the first time it opens; `sync` keeps its lineage in `lazyDetailsCard` until then.
        panel.lazyDetailsCard.configure { [weak self] card in
            let section = card.lineage
            section.provider = { [weak self] instance in
                guard let self, let env = threadId?.environmentId,
                      let p = providers?(env).first(where: { $0.instanceId.rawValue == instance }) else { return nil }
                return (p.driver, p.displayName ?? p.driver)
            }
            section.subagentEffort = { [weak self] model, selection, instance in
                guard let self, let env = threadId?.environmentId else { return nil }
                return ThreadRelationships.subagentEffort(model: model, selection: selection, providerInstanceId: instance,
                                                          providers: providers?(env) ?? [])
            }
            section.providerBadge = { [weak self] instance in
                guard let self, let env = threadId?.environmentId else { return nil }
                let catalog = ProviderCatalog(providers?(env) ?? [])
                guard let entry = catalog.entries.first(where: { $0.id.rawValue == instance }) else { return nil }
                return ProviderBadge.make(entry, in: catalog, size: .small, overhang: 3, ring: Themed.color(\.card))
            }
            section.onOpen = { [weak self] id in self?.open(id) }
            section.onOpenRemote = { [weak self] remote, title in
                guard let self, let threadId = self.threadId else { return }
                self.openRemote?(remote, title, threadId)
            }
            section.remoteReadsLinked = { [weak self] remote in self?.remoteReadsLinked?(remote) ?? true }
            section.onMerge = { [weak self] in self?.merge() }
            section.onStop = { [weak self] id in self?.stop(id) }
            section.onStopWorkflow = { [weak self] id, coordinator in self?.stopWorkflow(id, coordinator: coordinator) }
            section.onDetach = { [weak self] in self?.detach() }
        }
        panel.onDetailsVisibilityChange = { [weak self] in self?.sync() }
        panel.rightPanel.lazySubagents.configure { [weak self] view in
            view.onOpen = { [weak self] row in self?.openSubagent(row) }
            view.onOpenInMain = { [weak self] child in self?.open(child) }
            view.onStop = { [weak self] row in
                if let id = row.recordId { self?.stopAgent(id, child: row.childThreadId) }
            }
            view.driverForInstance = { [weak self] instance in
                guard let self, let env = threadId?.environmentId else { return nil }
                return providers?(env).first { $0.instanceId.rawValue == instance }?.driver
            }
        }
        panel.rightPanel.onSubagentsShown = { [weak self] _ in self?.sync() }
        panel.model.onForkFromRun = { [weak self] source, run in self?.fork(source: source, run: run) }
    }

    /// The open thread changed or one of its inputs did. `threadId` is scoped; nil on a draft.
    public func update(threadId: ThreadId?, projection: ThreadProjection?) {
        if threadId != self.threadId { panel.lazyDetailsCard.loaded?.lineage.reset() }
        self.threadId = threadId
        self.projection = projection
        guest.update(threadId: threadId, projection: projection)
        sync()
    }

    /// A connected environment's current name, by its id.
    public var environmentLabel: ((String) -> String?)?

    /// The header's From badge (6360 ChatView.tsx:4139-4143, #49993): a thread a linked agent delegated names the source
    /// environment by its current name, else by the label it had at delegation.
    static func linkOriginLabel(_ shell: ThreadShell?, environmentLabel: ((String) -> String?)?) -> String? {
        guard let origin = shell?.linkOrigin else { return nil }
        return shell?.delegatedFrom.flatMap { environmentLabel?($0.environmentId) } ?? origin.label
    }

    /// Shells or providers changed.
    public func sync() {
        let card = panel.lazyDetailsCard
        guard let threadId, let env = threadId.environmentId, let projection else {
            watchParent(nil)
            card.set(\.lineage.lineage, ThreadRelationships.Lineage())
            panel.composer.replacement = nil
            panel.timeline.setHeader(nil, height: 0)
            panel.timeline.setFooter(nil, height: 0)
            panel.header.parentThreadTitle = nil
            panel.header.linkOrigin = nil
            panel.childInputKey = nil
            watchChildApprovals([])
            panel.showsSubagentStrip = false
            panel.rightPanel.lazySubagents.loaded?.content = .loading
            panel.parentPillTitle = nil
            armWake()
            return
        }
        let all = shells?() ?? []
        panel.header.linkOrigin = Self.linkOriginLabel(all.first { $0.id == threadId }, environmentLabel: environmentLabel)
        let local = ThreadRelationships.unscoped(ThreadRelationships.related(all, to: threadId, projection: projection), environmentId: env)
        let parentId = neededParent(projection, shells: local)
        watchParent(parentId.map { $0.scoped(to: env) })
        let parent = parentProjection.flatMap { $0.thread.id == parentId ? $0 : nil }
        let workflowParent = WorkflowOpening.parentThreadId(projection)
        panel.model.parentSubagents = workflowParent != nil && parent?.thread.id == workflowParent ? parent?.subagents : nil
        let parentStatus = parent.flatMap { p in ThreadRelationships.providerSubagentStatus(p).map { (p.thread.id, $0.status) } }
        var lineage = ThreadRelationships.lineage(threadId: threadId.localId, threads: local, projection: projection, parentStatus: parentStatus)
        #if DEBUG
        if let count = ProcessInfo.processInfo.environment["CANDY_FAKE_LINEAGE"].flatMap(Int.init) {
            lineage.previous += ThreadRelationships.Lineage.syntheticPrevious(count, current: threadId.localId)
        }
        #endif
        let byId = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        filterUnlisted(&lineage, listed: Set(byId.keys), env: env, threadId: threadId)
        card.set(\.lineage.mergeTargetTitle, lineage.mergeTarget.flatMap { byId[$0]?.title })
        let catalog = ProviderCatalog(providers?(env) ?? [])
        card.set(\.lineage.anyInstanceBadge, catalog.entries.contains { ProviderBadge.shows($0, in: catalog) })
        card.set(\.lineage.lineage, lineage)
        // "Subagent of" over the timeline and the parent crumb in the header: any thread whose lineage names a
        // subagent parent.
        let thread = projection.thread
        parentLink.relation = nil
        if let link = ThreadRelationships.parentLink(thread.lineage, threads: local) {
            parentLink.sideChat = false
            parentLink.parentTitle = link.title
            parentLink.delegated = !thread.isProviderNativeSubagent
            parentLink.onOpen = { [weak self] in self?.open(link.threadId) }
            panel.timeline.setHeader(parentLink, height: parentLink.preferredHeight)
            panel.header.parentThreadTitle = link.title
            panel.header.onOpenParent = { [weak self] in self?.open(link.threadId) }
            panel.parentPillTitle = thread.isProviderNativeSubagent ? nil : link.title
            panel.onOpenParentPill = { [weak self] in self?.open(link.threadId) }
        } else if thread.lineage?.sideChat == true, let parent = thread.lineage?.parentThreadId {
            // A side chat open on its own (ChatView.tsx:918-933, MessagesTimeline.tsx:1206-1230): "Context from" and
            // the parent's title, which opens the parent. Embedded in the parent's panel, SideChatController shows it.
            parentLink.sideChat = true
            parentLink.parentTitle = local.first { $0.id == parent }?.title ?? "Parent thread"
            parentLink.onOpen = { [weak self] in self?.open(parent) }
            panel.timeline.setHeader(parentLink, height: parentLink.preferredHeight)
            panel.parentPillTitle = nil
            panel.header.parentThreadTitle = nil
        } else if let run = thread.workflowRun, let openWorkflowRun {
            // An agent step of a workflow run leads back to the run, where its work is read (6316 ChatView.tsx:1179-1192).
            parentLink.sideChat = false
            parentLink.delegated = false
            parentLink.relation = ("Step of the workflow run", "Open run")
            parentLink.parentTitle = "\(run.workflow) · \(run.step)"
            parentLink.onOpen = { openWorkflowRun(run) }
            panel.timeline.setHeader(parentLink, height: parentLink.preferredHeight)
            panel.parentPillTitle = nil
            panel.header.parentThreadTitle = nil
        } else {
            panel.parentPillTitle = nil
            panel.timeline.setHeader(nil, height: 0)
            panel.header.parentThreadTitle = nil
        }
        updateBar(projection, shell: byId[thread.id], parent: thread.lineage?.parentThreadId, env: env)
        shell = all.first { $0.id == threadId }
        subagentRequest = PendingSubagentRequests.byThread(all)[threadId]
        syncFooter()
        updateChildInputs(all, threadId: threadId)
        syncStrip(projection, local: local, env: env)
        syncSubagentsPanel(projection, local: local)
        armWake()
    }

    /// `getThreadTitles` for the open thread's lineage rows that have no shell here, by thread and the ids asked.
    private var titleLookup: (thread: ThreadId, ids: [ThreadId], titles: Set<ThreadId>?, failed: Bool)?

    /// A row with no shell here shows once the server says its thread still exists (6360 ThreadRelationshipsControl.tsx
    /// :680-707). While the lookup runs, rows show, except a transfer to a thread the graph lacks: transfers outlive
    /// their endpoints, so a deleted side chat doesn't flash in (#53023).
    private func filterUnlisted(_ lineage: inout ThreadRelationships.Lineage, listed: Set<ThreadId>, env: String, threadId: ThreadId) {
        let rows = lineage.related + lineage.sideChats
        let unlisted = Array(Set(rows.filter { $0.edge.kind != .subagent && !listed.contains($0.threadId) }.map(\.threadId)))
            .sorted { $0.rawValue < $1.rawValue }
        guard !unlisted.isEmpty, let request else { return }
        if titleLookup?.thread != threadId || titleLookup?.ids != unlisted {
            titleLookup = (threadId, unlisted, nil, false)
            let payload: JSONValue = .object(["threadIds": .array(unlisted.prefix(500).map { .string($0.rawValue) })])
            Task { @MainActor [weak self] in
                let found: Set<ThreadId>?
                do {
                    let json = try await request(env, "orchestration.getThreadTitles", payload)
                    found = Set((json.objectValue ?? [:]).keys.map { ThreadId($0) })
                } catch {
                    found = nil
                }
                guard let self, self.titleLookup?.thread == threadId, self.titleLookup?.ids == unlisted else { return }
                self.titleLookup = (threadId, unlisted, found, found == nil)
                self.sync()
            }
        }
        guard let lookup = titleLookup else { return }
        let unlistedSet = Set(unlisted)
        func keep(_ row: ThreadRelationships.Lineage.Row) -> Bool {
            guard row.edge.kind != .subagent, unlistedSet.contains(row.threadId) else { return true }
            if let titles = lookup.titles { return titles.contains(row.threadId) }
            return row.edge.kind != .transfer || !row.missing || lookup.failed
        }
        lineage.related = lineage.related.filter(keep)
        lineage.sideChats = lineage.sideChats.filter(keep)
    }

    /// The Subagents panel's tree (ThreadSubagentsPanel.tsx at 6316) while its tab shows, and the panel opening by
    /// itself when a subagent starts.
    private func syncSubagentsPanel(_ projection: ThreadProjection, local: [ThreadShell]) {
        guard let threadId else { return }
        let view = panel.rightPanel.lazySubagents.loaded.flatMap { $0.isHidden ? nil : $0 }
        guard view != nil || !projection.subagents.isEmpty else {
            overview = nil
            panel.rightPanel.subagentsTabState = nil
            panel.offerSubagentsPanel([])
            onSubagentsChange?()
            return
        }
        let overview = ThreadSubagentsOverview.make(currentThreadId: threadId.localId, subagents: projection.subagents, shells: local)
        self.overview = overview
        view?.content = .loaded(overview)
        panel.rightPanel.subagentsTabState = overview.tabState
        panel.offerSubagentsPanel(overview.activeKeys)
        onSubagentsChange?()
    }

    /// The open thread's subagents, as the panel lists them; nil when it has none.
    public private(set) var overview: ThreadSubagentsOverview?
    /// `overview` changed, for a subagent tab's header.
    public var onSubagentsChange: (() -> Void)?

    /// A subagent tab's Stop (`resolvePanelSubagentStopTarget` through the panel row's `canStop`).
    public func stopSubagent(_ row: ThreadSubagentsOverview.Row) {
        if let id = row.recordId { stopAgent(id, child: row.childThreadId) }
    }
    public func isStopping(_ row: ThreadSubagentsOverview.Row) -> Bool { row.recordId.map(stoppingAgents.contains) ?? false }

    /// A panel row's click: a remote child opens on its environment, a local one where the setting says
    /// (`SubagentRowItem`'s `openSideThread`, ThreadSubagentsPanel.tsx:523 at 6316).
    private func openSubagent(_ row: ThreadSubagentsOverview.Row) {
        guard let threadId, let env = threadId.environmentId else { return }
        if let remote = row.remote {
            openRemote?(remote, row.title, threadId)
        } else if let child = row.childThreadId {
            (openSideThread ?? openThread)?(child.scoped(to: env))
        }
    }

    /// Redesign's subagent pill, from the projection's subagent records and their child shells. It shows and hides
    /// the Subagents tab; the list itself lives in the right panel.
    private func syncStrip(_ projection: ThreadProjection, local: [ThreadShell], env: String) {
        guard let threadId else { return }
        let me = local.first { $0.id == threadId.localId }
        let strip = SubagentStrip.make(subagents: projection.subagents, shells: local, latestTurn: SubagentStrip.latestTurn(projection.runs), parent: me)
        panel.showsSubagentStrip = strip.isVisible
        stoppingAgents.formIntersection(strip.rows.filter(\.canStop).map(\.id))
        guard strip.isVisible else { return }
        panel.subagentStripCoversBackgroundWork = me?.backgroundTasks.allSatisfy { $0.kind == .subagent } ?? true
        let rail = ProviderCatalog(providers?(env) ?? []).entries.filter(\.isVisibleInPicker)
            .map { SubagentStrip.Provider(instanceId: $0.id.rawValue, driver: $0.driver, name: $0.displayName) }
        panel.lazySubagentPill.view.configure(strip, providers: rail)
    }

    /// Milliseconds until a snoozed shell wakes, plus 50 and capped like `setTimeout`, or nil when it is not
    /// snoozed (ChatView.tsx:4769-4779).
    public static func wakeDelay(_ thread: SidebarThread?, nowMs: Int64) -> Int64? {
        guard let thread, SidebarModel.effectiveSnoozed(thread, nowMs: nowMs),
              let wake = thread.shell.snoozedUntil?.epochMs else { return nil }
        return min(max(0, wake - nowMs) + 50, 2_147_483_647)
    }

    /// One timer for the open thread's wake time, re-armed when the thread or its snooze changes and dropped
    /// when it is not snoozed or no thread is open. A timer that fires early re-arms through `sync`.
    private func armWake() {
        let delay = threadId == nil ? nil : Self.wakeDelay(presented, nowMs: TimestampFormat.nowMs())
        let key = delay == nil ? nil : "\(threadId?.rawValue ?? "") \(shell?.snoozedUntil?.raw ?? "")"
        guard key != wakeKey || (key != nil && wakeTimer == nil) else { return }
        wakeTimer?.cancel()
        wakeTimer = nil
        wakeKey = key
        guard let delay else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wakeTimer = nil
                self.wakeKey = nil
                self.sync()
                self.onWake?()
            }
        }
        wakeTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delay)), execute: work)
    }

    /// `childInputBannerItem` (ThreadActivityBanners.tsx:19-50): subagents waiting on an approval or a question, unless
    /// this thread waits on the user itself. Hidden subagent rows still ask through their parent.
    // ponytail: the children's titles are plain text where T3 makes each an inline button; Open question opens the first
    private func updateChildInputs(_ all: [ThreadShell], threadId: ThreadId) {
        let pending = ChildThreadInputs.pending(for: threadId, in: all)
        // `childThreadApprovalsAtom` (threadRequests.ts:379-416 at 4928): every child asking for approval, whatever this
        // thread waits on.
        watchChildApprovals(pending.filter(ChildThreadInputs.isApproval))
        let children = shell?.pendingRuntimeRequest == nil ? pending : []
        guard let first = children.first else { panel.childInputKey = nil; return }
        let approval = ChildThreadInputs.isApproval(first)
        panel.childInputBanner.apply(.init(variant: .neutral, icon: approval ? .shieldQuestion : .messageCircle,
                                           title: ChildThreadInputs.title(children),
                                           description: children.map(\.title).joined(separator: ", "),
                                           actions: [approval ? "Open approval" : "Open question"],
                                           priority: .activity))
        panel.childInputBanner.onAction = { [weak self] index in if index == 0 { self?.openThread?(first.id) } }
        panel.childInputKey = first.id.rawValue
    }

    /// The footer under the last row: a pending context handoff when the composer's model needs one
    /// (`resolvePendingHandoff`, ChatView.tsx:7744-7757), the guest's waiting messages (ChatView.tsx:3350-3372 at
    /// 3669), then the snoozed or settled status line.
    public func syncFooter() {
        // While a switch holds the old thread's rows, the composer already has the new thread's model: comparing the
        // two drew "Context handoff pending" until the new thread loaded. The held footer stays as it was.
        guard !panel.switchingThread else { return }
        guard let threadId, let env = threadId.environmentId, let projection else { return }
        let providers = providers?(env) ?? []
        let handoff = projection.visibleTurnItems.isEmpty ? nil : HandoffEndpoints.pending(projection.runs, selection: selectedModel?(), providers: providers,
                                                threadModel: shell?.modelSelection, freshSession: freshSessionArmed?() ?? false)
        if let handoff { pendingHandoff.configure(handoff, providers: providers, pending: true) }
        let status = updateStatusLine(shell)
        footer.set(handoff == nil ? nil : pendingHandoff, guest.footerView, status ? statusLine : nil)
        let height = footer.height(forWidth: panel.timeline.laneFrame.width)
        // Kept while it has rows even at height 0: before the first layout the lane has no width to measure at.
        panel.timeline.setFooter(footer.isEmpty ? nil : footer, height: height)
    }

    /// The timeline footer for a snoozed or settled thread (ChatView.tsx:7613-7646).
    // ponytail: relative times refresh on pushed state, navigation and the wake timer, add a shared visible clock only if idle wakeup measurements allow it
    private func updateStatusLine(_ shell: ThreadShell?) -> Bool {
        guard let shell, let threadId else { return false }
        let now = TimestampFormat.nowMs()
        let busy = statusBusy == threadId
        let thread = SidebarThread(shell, pendingSubagentRequest: subagentRequest)
        if SidebarModel.effectiveSnoozed(thread, nowMs: now) {
            statusLine.icon = .alarmClock
            statusLine.label = shell.snoozedUntil.map { "Snoozed, " + TimestampFormat.formatRelativeTimeUntilLabel($0.raw, nowMs: now) } ?? "Snoozed"
            statusLine.actionLabel = busy ? "Waking..." : "Wake now"
            statusLine.onAction = { [weak self] in self?.statusAction(ThreadCommands.unsnooze(threadId.localId), "Could not wake thread") }
        } else if shell.settledOverride == .settled {
            statusLine.icon = .circleCheck
            statusLine.label = shell.settledAt.map { "Settled " + TimestampFormat.formatRelativeTimeLabel($0.raw, nowMs: now) } ?? "Settled"
            statusLine.actionLabel = busy ? "Un-settling..." : "Un-settle"
            statusLine.onAction = { [weak self] in self?.statusAction(ThreadCommands.unsettle(threadId.localId), "Could not un-settle thread") }
        } else if let wake = SidebarModel.threadWokeAt(thread, nowMs: now),
                  (wake.epochMs ?? 0) > max(
                    SidebarModel.resolveThreadLastVisitedAt(server: shell.lastVisitedAt, local: localVisit?(threadId))?.epochMs ?? Int64.min,
                    thread.latestRun?.completedAt?.epochMs ?? Int64.min) {
            statusLine.icon = .alarmClock
            statusLine.label = "Woke from snooze"
            statusLine.actionLabel = "Dismiss"
            statusLine.onAction = { [weak self] in self?.acknowledgeWake?(threadId, wake); self?.sync() }
        } else {
            return false
        }
        statusLine.actionEnabled = !busy
        return true
    }

    private func statusAction(_ command: JSONValue, _ failure: String) {
        guard let threadId, statusBusy == nil, let dispatch else { return }
        statusBusy = threadId
        sync()
        Task { [weak self] in
            do { _ = try await dispatch(threadId, command) } catch { self?.toast(failure, error) }
            self?.statusBusy = nil
            self?.sync()
        }
    }

    /// The parent to stream, by local id: a workflow opening's parent while the thread shows, else a provider-native
    /// parent while the details card (and its Lineage) shows.
    private func neededParent(_ projection: ThreadProjection, shells: [ThreadShell]) -> ThreadId? {
        if let workflow = WorkflowOpening.parentThreadId(projection) { return workflow }
        guard panel.detailsOpen else { return nil }
        let current = shells.first { $0.id == projection.thread.id }
        let parentId = current?.forkedFrom?.type == "run" ? current?.forkedFrom?.threadId : projection.thread.lineage?.parentThreadId
        guard let parentId, shells.first(where: { $0.id == parentId })?.isProviderNativeSubagent == true else { return nil }
        return parentId
    }

    private func watchParent(_ id: ThreadId?) {
        guard id != parentWatch?.id else { return }
        parentWatch?.stop()
        parentWatch = nil
        parentProjection = nil
        guard let id, let watchThread else { return }
        let stop = watchThread(id) { [weak self] projection in
            guard let self, self.parentWatch?.id == id else { return }
            // Only the parts shown here: the subagent rows and the root turn's status.
            let old = self.parentProjection
            self.parentProjection = projection
            if old?.subagents != projection.subagents || old.flatMap(ThreadRelationships.providerSubagentStatus)
                != ThreadRelationships.providerSubagentStatus(projection) { self.sync() }
        }
        parentWatch = (id, stop)
    }

    private func watchChildApprovals(_ children: [ThreadShell]) {
        approvingChildren = children
        let ids = Set(children.map(\.id))
        for (id, stop) in childWatches where !ids.contains(id) {
            stop()
            childWatches[id] = nil
            childApprovalsById[id] = nil
        }
        if let watchThread {
            for child in children where childWatches[child.id] == nil {
                let id = child.id
                childWatches[id] = watchThread(id) { [weak self] projection in
                    guard let self, self.childWatches[id] != nil else { return }
                    let approvals = PendingRequests.derive(projection).approvals
                    guard approvals != self.childApprovalsById[id] else { return }
                    self.childApprovalsById[id] = approvals
                    self.publishChildApprovals()
                }
            }
        }
        publishChildApprovals()
    }

    private func publishChildApprovals() {
        let view = panel.childApprovals
        if view.onRespond == nil {
            view.onRespond = { [weak self] child, requestId, decision in
                guard let dispatch = self?.dispatch else { return "Failed to submit approval decision." }
                do {
                    _ = try await dispatch(child, RuntimeRequestCommands.respond(threadId: child.localId, requestId: requestId, decision: decision))
                    return nil
                } catch {
                    return (error as? LocalizedError)?.errorDescription ?? "Failed to submit approval decision."
                }
            }
        }
        view.canRespond = threadId?.environmentId.map { guest.canOperate?($0) ?? true } ?? true
        view.set(approvingChildren.flatMap { child in
            (childApprovalsById[child.id] ?? []).map { ChildApproval(threadId: child.id, title: child.title, approval: $0) }
        })
    }

    /// The bar stands in for the composer only on a provider-native subagent thread.
    private func updateBar(_ projection: ThreadProjection, shell: ThreadShell?, parent: ThreadId?, env: String) {
        guard projection.thread.isProviderNativeSubagent else {
            if panel.composer.replacement === bar { panel.composer.replacement = nil }
            return
        }
        Self.configure(bar, projection: projection, shell: shell, providers: providers?(env) ?? [])
        bar.onOpenParent = parent.map { p in { [weak self] in self?.open(p) } }
        if panel.composer.replacement !== bar { panel.composer.replacement = bar }
    }

    /// The bar's provider, model, effort and status, for the main chat and for a subagent's tab in the right panel
    /// (`sideThreadComposer`'s "read-only", 6316 client-runtime/src/sideThread.ts:37-47, ChatView.tsx:1071, 4341-4362).
    public static func configure(_ bar: ProviderSubagentBarView, projection: ThreadProjection, shell: ThreadShell?, providers: [ServerProvider]) {
        let selection = shell?.modelSelection
        let provider = providers.first { $0.instanceId == (selection?.instanceId ?? projection.thread.providerInstanceId) }
        let model = provider.flatMap { p in selection.flatMap { ThreadRelationships.resolveModel(p.models, $0.model) } }
        bar.driver = provider?.driver
        bar.providerName = provider?.displayName ?? provider?.driver ?? ""
        bar.modelLabel = model.map { ModelNames.trigger($0) } ?? ThreadRelationships.modelSlugName(selection?.model ?? "")
        bar.effortLabel = selection.flatMap {
            ThreadRelationships.effortLabel($0, model: model, reported: ThreadRelationships.reportedSelection(projection, instanceId: $0.instanceId))
        }
        bar.status = ThreadRelationships.providerSubagentStatus(projection)
    }

    private func open(_ local: ThreadId) {
        guard let env = threadId?.environmentId else { return }
        openThread?(local.scoped(to: env))
    }

    private func toast(_ title: String, _ error: Error? = nil) {
        let message = error.map { ($0 as? LocalizedError)?.errorDescription ?? "\($0)" }
        _ = panel.toasts.show(ToastView(title: title, message: message, kind: .error))
    }

    // MARK: Actions

    /// `merge` (:294-307): `thread.merge_back` from the latest finished run, then the target opens.
    private func merge() {
        let section = panel.detailsCard.lineage
        guard let threadId, section.busy == nil, let target = section.lineage.mergeTarget, let run = section.lineage.mergeRunId,
              let dispatch else { return }
        section.busy = .merge
        Task { [weak self] in
            do {
                _ = try await dispatch(threadId, ThreadRelationshipCommands.mergeBack(source: threadId.localId, target: target, runId: run))
                self?.panel.detailsCard.lineage.busy = nil
                self?.open(target)
            } catch {
                self?.panel.detailsCard.lineage.busy = nil
                self?.toast("Could not merge back", error)
            }
        }
    }

    /// `detach` (:309-317): `provider-session.detach` for each of the thread's sessions.
    private func detach() {
        let section = panel.detailsCard.lineage
        guard let threadId, let projection, section.busy == nil, section.lineage.canDetach, let dispatch else { return }
        section.busy = .detach
        let commands = ThreadRelationshipCommands.detachSessions(threadId.localId, projection)
        Task { [weak self] in
            do { for c in commands { _ = try await dispatch(threadId, c) } } catch { self?.toast("Could not disconnect agent session", error) }
            self?.panel.detailsCard.lineage.busy = nil
        }
    }

    /// `stopSubagent` (:319-330): Stop on the child thread's live run; a failure says "Could not stop subagent".
    private func stop(_ child: ThreadId) {
        let section = panel.detailsCard.lineage
        guard let env = threadId?.environmentId, section.busy == nil, let dispatch else { return }
        let scoped = child.scoped(to: env)
        guard let run = shells?().first(where: { $0.id == scoped })?.activeRunId else { toast("Could not stop subagent"); return }
        section.busy = .stop(child)
        Task { [weak self] in
            do { _ = try await dispatch(scoped, ThreadRelationshipCommands.interrupt(child, runId: run)) } catch { self?.toast("Could not stop subagent") }
            self?.panel.detailsCard.lineage.busy = nil
        }
    }

    /// Stop on a strip or panel row, by subagent record id (`stopSubagent`, ThreadRelationshipsControl.tsx:367-381,
    /// through `interruptThreadTurn`'s subagent branch, client-runtime operations/commands.ts:769-799): `subagent.stop`
    /// on this thread's run, then an app-owned child's own live run stops too, since older servers reject the first.
    /// "Could not stop subagent" on failure.
    private func stopAgent(_ id: String, child: ThreadId?) {
        guard let threadId, let env = threadId.environmentId, let dispatch, !stoppingAgents.contains(id),
              let record = projection?.subagents.compactMap(ProjectedSubagent.init).first(where: { $0.id == id }) else { return }
        stoppingAgents.insert(id)
        sync()
        let childRun = child.flatMap { c in shells?().first { $0.id == c.scoped(to: env) }?.activeRunId }
        Task { [weak self] in
            var failed = false
            if record.origin == "app_owned", let child {
                if let run = record.runId {
                    _ = try? await dispatch(threadId, ThreadRelationshipCommands.stopSubagent(threadId.localId, runId: run, subagentId: id))
                }
                if let childRun {
                    do { _ = try await dispatch(child.scoped(to: env), ThreadRelationshipCommands.interrupt(child, runId: childRun)) } catch { failed = true }
                }
            } else if let run = record.runId {
                do { _ = try await dispatch(threadId, ThreadRelationshipCommands.stopSubagent(threadId.localId, runId: run, subagentId: id)) }
                catch { failed = true }
            }
            if failed { self?.toast("Could not stop subagent") }
            self?.stoppingAgents.remove(id)
            self?.sync()
        }
    }

    /// `stopWorkflow` (ThreadRelationshipsControl.tsx:391-402 in 2994): `orchestration.stopWorkflow` with this
    /// thread and the coordinator subagent; a failure says "Could not stop workflow".
    private func stopWorkflow(_ row: ThreadId, coordinator: String) {
        let section = panel.detailsCard.lineage
        guard let threadId, let env = threadId.environmentId, section.busy == nil, let request else { return }
        section.busy = .stop(row)
        let payload: JSONValue = .object(["threadId": .string(threadId.localId.rawValue), "subagentId": .string(coordinator)])
        Task { [weak self] in
            do { _ = try await request(env, "orchestration.stopWorkflow", payload) } catch { self?.toast("Could not stop workflow") }
            self?.panel.detailsCard.lineage.busy = nil
        }
    }

    /// `onForkFromRun` (ChatView.tsx:8605-8650): `thread.fork` into a new thread titled "{title} fork", then
    /// it opens once its shell arrives.
    private func fork(source: ThreadId, run: RunId) {
        guard let threadId, let env = threadId.environmentId, let dispatch else { return }
        let target = ThreadId(UUID().uuidString.lowercased())
        let title = (projection?.thread.title ?? "Thread") + " fork"
        Task { [weak self] in
            do {
                _ = try await dispatch(threadId, ThreadRelationshipCommands.fork(source: source, target: target, runId: run, title: title))
            } catch {
                self?.toast("Failed to fork this response.", error)
                return
            }
            // `waitForThreadShell`: the fork opens when its shell reaches this client, unless the user left the source
            // chat meanwhile (6347 useTimelineRewind.ts, #46932).
            let scoped = target.scoped(to: env)
            for _ in 0..<50 {
                guard self?.threadId == threadId else { return }
                if self?.shells?().contains(where: { $0.id == scoped }) == true { self?.openThread?(scoped); return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.toast("The fork was created, but its thread data did not reach this client. Reconnect and try opening it from the sidebar.")
        }
    }
}

/// The dispatch payloads behind Lineage and Fork (packages/client-runtime/src/operations/commands.ts).
public enum ThreadRelationshipCommands {
    /// `mergeThreadBack` (:952-965).
    public static func mergeBack(source: ThreadId, target: ThreadId, runId: RunId, commandId: String = ThreadCommands.newCommandId()) -> JSONValue {
        .object(["type": .string("thread.merge_back"), "commandId": .string(commandId), "createdBy": .string("user"), "creationSource": .string("web"),
                 "sourceThreadId": .string(source.rawValue), "targetThreadId": .string(target.rawValue),
                 "sourcePoint": .object(["type": .string("run"), "runId": .string(runId.rawValue)])])
    }

    /// `forkThreadFromRun` (:937-950).
    public static func fork(source: ThreadId, target: ThreadId, runId: RunId, title: String?, commandId: String = ThreadCommands.newCommandId()) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("thread.fork"), "commandId": .string(commandId), "createdBy": .string("user"), "creationSource": .string("web"),
                                      "sourceThreadId": .string(source.rawValue), "targetThreadId": .string(target.rawValue),
                                      "sourcePoint": .object(["type": .string("run"), "runId": .string(runId.rawValue)])]
        if let title { o["title"] = .string(title) }
        return .object(o)
    }

    /// `stopThreadSession` (:919-935): one detach per provider session, ids derived from one command id.
    public static func detachSessions(_ threadId: ThreadId, _ projection: ThreadProjection, commandId: String = ThreadCommands.newCommandId()) -> [JSONValue] {
        projection.providerSessions.compactMap { $0["id"]?.stringValue }.map { session in
            .object(["type": .string("provider-session.detach"), "commandId": .string("\(commandId):detach:\(session)"),
                     "threadId": .string(threadId.rawValue), "providerSessionId": .string(session), "reason": .string("client-requested")])
        }
    }

    /// `subagent.stop` (orchestrationV2.ts:2855-2861): the parent ends one of its subagents.
    public static func stopSubagent(_ threadId: ThreadId, runId: RunId, subagentId: String, commandId: String = ThreadCommands.newCommandId()) -> JSONValue {
        .object(["type": .string("subagent.stop"), "commandId": .string(commandId), "threadId": .string(threadId.rawValue),
                 "runId": .string(runId.rawValue), "subagentId": .string(subagentId)])
    }

    /// `interruptThreadTurn` (:780-829) with a known run: `run.interrupt` holding the queue.
    public static func interrupt(_ threadId: ThreadId, runId: RunId, commandId: String = ThreadCommands.newCommandId()) -> JSONValue {
        .object(["type": .string("run.interrupt"), "commandId": .string(commandId), "threadId": .string(threadId.rawValue),
                 "runId": .string(runId.rawValue), "holdQueue": .bool(true)])
    }
}

/// The timeline footer's rows, stacked.
@MainActor
private final class FooterStack: DSView, TimelineSizedFooter {
    /// Each row with its height at a lane width; the guest's messages wrap, the others are fixed.
    private var rows: [(NSView, (CGFloat) -> CGFloat)] = []
    func height(forWidth width: CGFloat) -> CGFloat { rows.reduce(0) { $0 + $1.1(width) } }
    var isEmpty: Bool { rows.isEmpty }

    func set(_ handoff: HandoffDividerView?, _ guest: GuestPendingMessagesView?, _ status: ThreadStatusLineView?) {
        let next: [(NSView, (CGFloat) -> CGFloat)] = [
            handoff.map { h in (h as NSView, { [weak h] _ in h?.preferredHeight ?? 0 }) },
            guest.map { g in (g as NSView, { [weak g] w in g?.height(forWidth: w) ?? 0 }) },
            status.map { ($0 as NSView, { _ in ThreadStatusLineView.height }) },
        ].compactMap { $0 }
        for (v, _) in rows where !next.contains(where: { $0.0 === v }) { v.removeFromSuperview() }
        rows = next
        for (v, _) in rows where v.superview !== self { addSubview(v) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for (v, h) in rows { let rh = h(bounds.width); v.frame = NSRect(x: 0, y: y, width: bounds.width, height: rh); y += rh }
    }
}
