import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// What the sidebar's row actions, thread menu, Add project and utility buttons do. Every command
/// goes to the thread's or project's own environment (`Environments.dispatch` with the scoped id).
/// Sources: apps/web/src/components/Sidebar.tsx (attemptSettle and friends, handleThreadContextMenu),
/// apps/web/src/hooks/useThreadActions.ts, client-runtime state/threadCommands.ts.
@MainActor
final class SidebarCommands {
    private weak var sidebar: SidebarContentView?
    private weak var window: NSWindow?
    private weak var layout: SidebarLayoutView?
    private let environments: Environments
    private let threads: ThreadController
    let ledger = ThreadUndoLedger()
    private var undoExpiry: DispatchWorkItem?
    /// One settle and one snooze per thread at a time (Sidebar.tsx:3314-3317, 4173).
    private var settling: Set<ThreadId> = []
    private var snoozing: Set<ThreadId> = []
    private var utilityPage: NSView? { didSet { navigationGeneration += 1 } }
    private(set) var navigationGeneration = 0
    /// The Pull Requests page, made on first open and kept for the session (its panel is session state).
    private lazy var pullRequestsPage: PullRequestsPageController = {
        let c = PullRequestsPageController(sidebar: sidebar!, environments: environments, capabilities: threads.pullRequests.capabilities)
        c.onAddProject = { [weak self] in self?.addProject() }
        c.checkouts = threads.checkouts
        c.container.onEscape = { [weak self] in self?.goBack() }
        c.onSearchThreads = { [weak self] url in self?.onSearchThreads?(url) }
        c.container.onClosed = { [weak self] removed in self?.threads.files.rememberPageTabs(removed, page: FilesController.pullRequestsPageKey) }
        return c
    }()
    /// The Issues page, made on first open and kept for the session (`ISSUES_PANEL_REF`).
    private lazy var issuesPage: IssuesPageController = {
        let c = IssuesPageController(sidebar: sidebar!, environments: environments, capabilities: threads.pullRequests.capabilities)
        c.checkouts = threads.checkouts
        c.container.onEscape = { [weak self] in self?.goBack() }
        c.onSearchThreads = { [weak self] url in self?.onSearchThreads?(url) }
        c.updateRoute = { [weak self] env in self?.updateRoute(env) ?? ServerUpdateRoute(environment: env, canUpdate: false) }
        c.updateServer = { [weak self] env in self?.updateServer(env) }
        c.container.onClosed = { [weak self] removed in self?.threads.files.rememberPageTabs(removed, page: FilesController.issuesPageKey) }
        return c
    }()
    /// A workflow file on the Workflows page has edits nobody saved; false before the page was ever opened.
    var hasWorkflowDraft: Bool { workflowsPageMade && workflowsPage.page.definitionsView.hasDraft }
    private var workflowsPageMade = false
    /// The Workflows page, made on first open; its subscription lives only while it shows.
    private lazy var workflowsPage: WorkflowsPageController = {
        workflowsPageMade = true
        let c = WorkflowsPageController(environments: environments, config: { [weak self] in self?.threads.composer.config($0) })
        c.page.onEscape = { [weak self] in self?.goBack() }
        c.openSettingsLabs = { [weak self] in self?.openSettingsItem?(SettingsSearch.items.first { $0.id == "workflows-beta" }!) }
        c.updateRoute = { [weak self] env in self?.updateRoute(env) ?? ServerUpdateRoute(environment: env, canUpdate: false) }
        c.updateServer = { [weak self] env in self?.updateServer(env) }
        c.openThread = { [weak self] env, threadId in
            self?.closeUtilityPage()
            self?.threads.open(ThreadId(threadId).scoped(to: env))
        }
        c.threadShell = { [weak self] id in self?.shell(id) }
        c.providers = { [weak self] env in self?.threads.composer.providers(env) ?? [] }
        c.capabilities = threads.pullRequests.capabilities
        c.checkouts = threads.checkouts
        c.snapshot = { [weak self] in self?.sidebar?.snapshot }
        c.onSearchThreads = { [weak self] url in self?.onSearchThreads?(url) }
        c.makeThreadChat = { [weak self] id, chat in
            guard let self, let sidebar = self.sidebar else { return nil }
            return EmbeddedThreadChat(id: id, chat: chat, sidebar: sidebar, environments: self.environments, mainComposer: self.threads.composer, focuses: false)
        }
        c.popouts = threads.popouts
        c.linkedThreads = threads.linkedThreads
        c.openIssuePage = { [weak self] target in
            guard let self else { return }
            self.openUtilityPage(.issues)
            self.issuesPage.container.mutate { $0.openIssue(target) }
        }
        c.openPullRequestPage = { [weak self] target in
            guard let self else { return }
            self.openUtilityPage(.pullRequests)
            self.pullRequestsPage.container.mutate { $0.openPullRequest(target) }
        }
        return c
    }()
    /// `navigate({ to: "/workflows", search: { env, run } })`: the Workflows page on one run.
    func openWorkflowRun(environmentId: String, runId: String) {
        openUtilityPage(.workflows)
        workflowsPage.open(runId: runId, environmentId: environmentId)
    }
    /// Redesign's route out of a page a server is too old for: update it here when this app may, else Environments.
    func updateRoute(_ env: String) -> ServerUpdateRoute {
        let updates = threads.serverUpdates
        let label = environments.label(env) ?? "this server"
        return ServerUpdateRoute(environment: label, canUpdate: updates.canUpdate(env) && updates.offer(env, serverLabel: label) != nil)
    }

    func updateServer(_ env: String) {
        let route = updateRoute(env)
        if route.canUpdate { threads.serverUpdates.request(env, serverLabel: route.environment) } else { threads.openEnvironments?() }
    }

    /// `useWorkflowEnvironmentIds().length > 0` (CommandPalette.tsx:527): a connected server has workflows on.
    var workflowsReachable: Bool {
        environments.environmentIds.contains { environments.session($0) != nil && threads.composer.config($0)?.settings.raw["workflowsEnabled"]?.boolValue == true }
    }
    /// A server's config changed; the page follows its Labs switch.
    func workflowsConfigChanged() { if utilityKind == .workflows { workflowsPage.configChanged() } }
    /// `useIssuesSupported`: some connected server has the `issues` capability.
    var issuesSupported: Bool {
        let caps = threads.pullRequests.capabilities
        let ids = Set((sidebar?.snapshot?.projects ?? []).compactMap { $0.id.environmentId }).union([environments.primaryId].compactMap { $0 })
        return ids.contains { environments.session($0) != nil && caps.has($0, "issues") }
    }
    /// The issue panel's linked-threads count: the palette opens on the issue's URL.
    var onSearchThreads: ((String) -> Void)?
    private var usageModal: AppRouteModalView?
    private var recordUsageModalClose = true
    private var utilityKind: UtilityPage?
    private var usageStorage: UsageController?
    private var usage: UsageController {
        if let usageStorage { return usageStorage }
        let c = UsageController(environments: environments, composer: threads.composer, window: window)
        c.page.onEscape = { [weak self] in self?.goBack() }
        c.toasts = { [weak self] in self?.threads.panel.toasts }
        usageStorage = c
        return c
    }
    /// A utility page opened or closed (route history).
    var onRouteChange: (() -> Void)?
    /// Leaves Settings before a utility page shows (both replace the main area; T3 routes between them).
    var closeSettings: () -> Void = {}
    /// Opens Settings at a search item's row, as the palette does.
    var openSettingsItem: (@MainActor (SettingsSearchItem) -> Void)?
    /// Share with guest, for the thread menu.
    var guestShare: GuestShareController?
    /// Continue on another machine, for the thread menu.
    var handoffs: ThreadHandoffController?
    /// `useEscapeToGoBack` on Usage and Pull Requests: the previous route, false when there is none.
    var historyBack: () -> Bool = { false }
    var closePalette: () -> Void = {}
    /// The open utility page, nil on the thread view.
    var openUtilityKind: UtilityPage? { usageModal != nil ? .usage : utilityPage == nil ? nil : utilityKind }

    /// `/projects/$projectKey` for a group key, set by the app.
    var openProjectSettings: (String) -> Void = { _ in }


    /// Thread menu items this client does not have yet.
    static let unbuiltMenuItems: Set<String> = []

    init(sidebar: SidebarContentView, window: NSWindow, layout: SidebarLayoutView, environments: Environments, threads: ThreadController) {
        self.sidebar = sidebar
        self.window = window
        self.layout = layout
        self.environments = environments
        self.threads = threads
        threads.files.pagePanelState = { [weak self] key in
            guard let self else { return nil }
            return key == FilesController.pullRequestsPageKey ? self.pullRequestsPage.container.panelState : self.issuesPage.container.panelState
        }
        // A closed Pull Requests or Issues page tab reopens on its page with the page's saved list
        // filters (5258 reopenClosedView.ts, #42875, #42745).
        threads.files.onReopenPageTab = { [weak self] key, surface in
            guard let self else { return }
            if key == FilesController.pullRequestsPageKey {
                self.openUtilityPage(.pullRequests)
                self.pullRequestsPage.container.mutate { ClosedPanelTabs.restore(surface, into: &$0) }
            } else {
                self.openUtilityPage(.issues)
                self.issuesPage.container.mutate { ClosedPanelTabs.restore(surface, into: &$0) }
            }
        }
        sidebar.actions.settle = { [weak self] in self?.settle($0) }
        environments.observeShell { [weak self] in self?.deleteLeftoverHelpers() }
        sidebar.actions.unsettle = { [weak self] in self?.unsettle($0) }
        sidebar.actions.snooze = { [weak self] id, anchor in self?.showSnoozeMenu(id, anchor: anchor) }
        sidebar.actions.unsnooze = { [weak self] in self?.unsnooze($0) }
        sidebar.actions.unpin = { [weak self] in self?.unpin($0) }
        sidebar.actions.acknowledgeWake = { [weak self] id in
            guard let self, let thread = self.shell(id), let wake = SidebarModel.threadWokeAt(self.presented(thread), nowMs: self.nowMs) else { return }
            self.threads.acknowledgeWake(id, at: wake)
        }
        sidebar.actions.contextMenu = { [weak self] id, event, view in self?.showThreadMenu(id, event: event, view: view) }
        sidebar.actions.groupMenu = { [weak self] h, event, view in self?.showGroupMenu(h, event: event, view: view) }
        // Recent thread searches (6316 #45130) are kept in this app's defaults, so test apps keep their own.
        if SidebarContentView.searchHistoryDefaults == nil {
            SidebarContentView.searchHistoryDefaults = .standard
            sidebar.reloadSearchHistory()
        }
        sidebar.actions.searchResultMenu = { [weak self] id, event, view in self?.showThreadMenu(id, event: event, view: view, fromSearch: true) }
        sidebar.actions.pin = { [weak self] in self?.pin($0) }
        sidebar.actions.archive = { [weak self] in self?.archive($0) }
        sidebar.actions.moreMenu = { [weak self] id, button in
            guard let event = NSApp.currentEvent else { return }
            self?.showThreadMenu(id, event: event, view: button, from: button)
        }
        sidebar.actions.undo = { [weak self] in self?.ledger.undoLatest() }
        sidebar.actions.addProject = { [weak self] in self?.addProject() }
        sidebar.actions.openPullRequests = { [weak self] in self?.openUtilityPage(.pullRequests) }
        sidebar.actions.openIssues = { [weak self] in self?.openUtilityPage(.issues) }
        sidebar.actions.openUsage = { [weak self] in self?.openUtilityPage(.usage) }
        sidebar.actions.back = { [weak self] in self?.closeUtilityPage() }
        sidebar.actions.rename = { [weak self] id, title, original in self?.commitRename(id, title: title, original: original) }
        // A row, draft row, search result or file drop is a route change in T3 (`navigateToThread`,
        // Sidebar.tsx:3144-3160): it leaves Usage or Pull Requests in the same click.
        let openThread = sidebar.actions.openThread
        sidebar.actions.openThread = { [weak self] id in self?.leavingUtilityPage { openThread(id) } }
        let openDraft = sidebar.actions.openDraft
        sidebar.actions.openDraft = { [weak self] id in self?.leavingUtilityPage { openDraft(id) } }
        let dropFiles = sidebar.actions.dropFiles
        sidebar.actions.dropFiles = { [weak self] id, urls in self?.leavingUtilityPage { dropFiles(id, urls) } }
        sidebar.list.canSortThread = { [weak self] id in
            guard let self, self.sidebar?.state.usesProjectFolders != true, let caps = self.capabilities(id) else { return false }
            return caps.contains("threadPinning") && caps.contains("threadPinReorder")
        }
        sidebar.list.canSortDrop = { [weak self] id, from, target in self?.planSortDrop(id, from: from, target) != nil }
        sidebar.list.onSortDrop = { [weak self] id, from, target in self?.sortDrop(id, from: from, target) }
        sidebar.list.canSortGroup = { [weak self] h in self?.canSortGroup(h) == true }
        sidebar.list.onGroupSortDrop = { [weak self] h, drop in self?.groupSortDrop(h, drop) }
        // A thread dropped on another project's folder opens Move to project with it picked (6316 #53170).
        sidebar.list.canDropOnFolder = { [weak self] id, key in self?.folderDropTarget(id, key) != nil }
        sidebar.list.onFolderThreadDrop = { [weak self] id, key in
            guard let self, let thread = self.shell(id), let target = self.folderDropTarget(id, key) else { return }
            self.moveWorkspace(thread, preselected: target)
        }
        ledger.onChange = { [weak self] in self?.undoNoticeChanged() }
    }

    private func capabilities(_ id: ThreadId) -> Set<String>? {
        id.environmentId.flatMap { threads.composer.config($0)?.capabilities }
    }

    /// `SidebarThreadDropPlan` (6316 Sidebar.logic.ts:463-488).
    private enum SortDropPlan {
        case none
        case reorderPinned([(id: ThreadId, key: String)])
        case pin(orderKey: String?, extra: [(id: ThreadId, key: String)])
        /// `assignments` is empty when the inbox is time-ordered (Working beta).
        case moveActive([(id: ThreadId, key: String)])
        case settle
    }

    /// What a drop does: the plan, and the group the thread joins when it changes group (`.some(nil)` leaves it).
    private struct SortDrop {
        var plan: SortDropPlan
        var regroup: ThreadGroup??
    }

    /// The section's threads in list order, a collapsed group's hidden members included (`pinnedKeys`, `activeKeys`).
    private func listedOrder(_ section: SidebarSection) -> [ThreadId] {
        var order: [ThreadId] = [], seen = Set<ThreadId>()
        for item in sidebar?.shownItems ?? [] {
            switch item {
            case .groupHeader(let h) where h.section == section: for m in h.memberIds where seen.insert(m).inserted { order.append(m) }
            case .row(let r) where r.section == section: if seen.insert(r.id).inserted { order.append(r.id) }
            default: break
            }
        }
        return order
    }

    /// `planDrop` (6316 Sidebar.tsx:2565-2650): the plan, and the group change a drop into or out of a group makes.
    /// Nil when the drop changes nothing.
    private func planSortDrop(_ id: ThreadId, from listed: SidebarSection, _ target: SidebarDropTarget) -> SortDrop? {
        guard let thread = shell(id), let sidebar, let caps = capabilities(id) else { return nil }
        // An unpinned member of a pinned group lists under Pinned. A drop there pins it.
        let source: SidebarSection = listed == .pinned && thread.pinnedAt == nil ? .active : listed
        let plan = planThreadDrop(thread, source: source, target, caps: caps)
        // A pin with no key goes to the top of Pinned, and the thread's group would go with it.
        if listed == .pinned || target.group != nil, case .pin(let key, let extra) = plan, key == nil, !extra.contains(where: { $0.id == id }) {
            return nil
        }
        // A thread that comes back from Snoozed or Settled keeps its group wherever it lands.
        var regroup: ThreadGroup??
        if target.group != thread.group?.id, listed == .pinned || listed == .active, environments.canOperate(id.environmentId),
           groupsEnabled(thread) {
            if let g = target.group {
                let heading = sidebar.shownItems.lazy.compactMap { item -> SidebarGroupHeaderModel? in
                    if case .groupHeader(let h) = item, h.groupId == g { h } else { nil }
                }.first
                if let heading { regroup = .some(heading.group) }
            } else {
                regroup = .some(nil)
            }
        }
        if case .none = plan {
            // No plan also means the order could not be written. Only a drop that keeps the order and leaves the
            // group's first place alone can change the group with no key write. A time-ordered inbox has no order
            // to keep.
            guard regroup != nil, target.section == source else { return nil }
            if !(target.section == .active && sidebar.state.workingShelfEnabled) {
                let order = target.section == .pinned ? target.pinnedOrder : target.activeOrder
                guard target.heir == nil, order == listedOrder(target.section) else { return nil }
            }
        }
        return SortDrop(plan: plan, regroup: regroup)
    }

    /// `planSidebarThreadDrop` (6316 Sidebar.logic.ts:577-760).
    private func planThreadDrop(_ thread: ThreadShell, source: SidebarSection, _ target: SidebarDropTarget, caps: Set<String>) -> SortDropPlan {
        let id = thread.id
        let activeSettled = thread.settledOverride == .settled
        if source == .working || target.stays { return .none }
        if !caps.contains("threadSettlement") && (target.section == .settled || activeSettled) { return .none }
        // Rows whose server cannot store an order are never written; keyless ones leave the plan, keyed
        // ones stay as bounds.
        func arrange(_ order: [ThreadId], pinned: Bool) -> [(id: ThreadId, key: String)]? {
            let capability = pinned ? "threadPinReorder" : "threadActiveReorder"
            func writable(_ t: ThreadId) -> Bool { capabilities(t)?.contains(capability) == true }
            guard writable(id) else { return nil }
            var keys = Dictionary((snapshot?.threads ?? []).compactMap { t in (pinned ? t.pinOrderKey : t.activeOrderKey).map { (t.id, $0) } },
                                  uniquingKeysWith: { a, _ in a })
            // `activeKeysById` (Sidebar.tsx:624-632 at 5258, #41885): every Active row has its sort key, implied when
            // nobody arranged it, so a row from an offline machine is a bound and never a write.
            if !pinned {
                let active = Set(listedOrder(.active))
                for t in snapshot?.threads ?? [] where active.contains(t.id) && keys[t.id] == nil { keys[t.id] = SidebarModel.activeThreadSortKey(t) }
            }
            if let bounds = target.bounds { return arrangeWithin(bounds, order: order, keys: keys, pinned: pinned, writable: writable) }
            let assignments = PinOrderKey.assignments(order: order.filter { writable($0) || keys[$0] != nil }, keys: keys, moved: id)
            return assignments.allSatisfy { writable($0.id) } ? assignments : nil
        }
        // A group sits at its first member, so the keys come from the drop's bounds (Sidebar.logic.ts:618-680).
        func arrangeWithin(_ bounds: SidebarDropTarget.Bounds, order: [ThreadId], keys: [ThreadId: String], pinned: Bool,
                           writable: (ThreadId) -> Bool) -> [(id: ThreadId, key: String)]? {
            // The next member takes the thread's key, so the group stays put. In Pinned the next member can be
            // unpinned: the key pins it, and the group stays pinned.
            let own = keys[id]
            var heir: (id: ThreadId, key: String)?
            if let h = target.heir, source == target.section, let own, pinned || keys[h] != nil { heir = (h, own) }
            // An heir on an offline machine cannot take the key, so the group would move with the thread.
            if let h = heir, !writable(h.id) { return nil }
            if let h = heir, pinned {
                // Machines choose pin keys alone, so a row next to the group can hold the same key. Equal keys order by
                // thread identity, and the heir's differs. It takes a key on its own side.
                let at = order.firstIndex(of: h.id) ?? order.count
                func tied(_ t: ThreadId) -> Bool { t != id && t != h.id && keys[t] == h.key }
                let above = order[..<at].contains(where: tied), below = order.dropFirst(at + 1).contains(where: tied)
                if above || below {
                    var lower: String?, upper: String?
                    for k in keys.values {
                        if k < h.key, lower.map({ k > $0 }) ?? true { lower = k }
                        if k > h.key, upper.map({ k < $0 }) ?? true { upper = k }
                    }
                    guard !(above && below), let key = above ? PinOrderKey.between(h.key, upper) : PinOrderKey.between(lower, h.key) else { return nil }
                    heir?.key = key
                }
            }
            var placed = keys
            if let heir { placed[heir.id] = heir.key }
            // A pinned group lists its members with no key last, oldest first. Each one above the drop takes a key, so
            // the thread can list below it.
            let above = pinned ? target.above : nil
            let from = above?.firstIndex { placed[$0] == nil } ?? -1
            let run = above.map { from == -1 ? [id] : Array($0[from...]) + [id] } ?? [id]
            let open = from > 0 || (above != nil && bounds.after.map { placed[$0] == nil } == true)
            if from != 0, run.allSatisfy(writable),
               let newKeys = PinOrderKey.keysWithin(before: from > 0 ? above?[from - 1] : bounds.before, after: open ? nil : bounds.after,
                                                    keys: placed, count: run.count,
                                                    topKey: pinned ? nil : SidebarModel.activeOrderKey(atMs: nowMs)) {
                let moved = zip(run, newKeys).map { (id: $0, key: $1) }
                return [moved[moved.count - 1]] + (heir.map { [$0] } ?? []) + moved.dropLast()
            }
            // With no key to write, a thread that changes section takes that section's default place.
            return source == target.section ? nil : []
        }
        switch target.section {
        case .active:
            // Threads can enter a time-ordered inbox, but not be arranged inside it.
            if sidebar?.state.workingShelfEnabled == true { return source == .active ? .none : .moveActive([]) }
            if source == .active && target.heir == nil && target.activeOrder == listedOrder(.active) { return .none }
            return arrange(target.activeOrder, pinned: false).map { .moveActive($0) } ?? .none
        case .settled:
            return source == .settled ? .none : .settle
        case .pinned:
            // Dropped back where it started: nothing to write.
            if source == .pinned && target.heir == nil && target.pinnedOrder == listedOrder(.pinned) { return .none }
            guard let assignments = arrange(target.pinnedOrder, pinned: true) else { return .none }
            if source == .pinned { return assignments.isEmpty ? .none : .reorderPinned(assignments) }
            // A thread already pinned under a snooze or settle keeps its key on `thread.pin` (the server's
            // re-pin ignores orderKey, Orchestrator.ts:2849-2858), so its key goes out once, as a reorder.
            if thread.pinnedAt != nil { return .pin(orderKey: nil, extra: assignments) }
            return .pin(orderKey: assignments.first { $0.id == id }?.key, extra: assignments.filter { $0.id != id })
        case .working, .snoozed:
            return .none
        }
    }

    /// `handleThreadDragEnd` (Sidebar.tsx:3999-4160). A drag expresses unpin intent without the menu's confirmation.
    private func sortDrop(_ id: ThreadId, from source: SidebarSection, _ target: SidebarDropTarget) {
        guard let thread = shell(id), let drop = planSortDrop(id, from: source, target) else { return }
        let plan = drop.plan
        if case .settle = plan { return settle(id) }
        let keyed: [ThreadId] = switch plan {
        case .moveActive(let a), .reorderPinned(let a), .pin(_, let a): a.map(\.id)
        case .none, .settle: []
        }
        if drop.regroup != nil, !checkThreadOperations([thread] + keyed.compactMap(shell)) { return }
        // The thread shows in its new group at once, though the command goes out after the keys (Sidebar.tsx:2803-2816).
        let regroupToken = drop.regroup.flatMap { environments.beginOptimistic(.setGroup($0), threadId: id) }
        // Hold the order the drop showed until the writes finish (T3 holds it until the keys land).
        // ponytail: released when the last write returns; read the landed keys like T3 if a slow echo reorders rows
        var hold: (section: SidebarSection, order: [ThreadId])?
        switch plan {
        case .moveActive(let a) where !a.isEmpty: hold = (.active, target.activeOrder)
        case .pin, .reorderPinned: hold = (.pinned, target.pinnedOrder)
        default: break
        }
        sidebar?.state.heldOrder = hold
        Task { [weak self] in
            guard let self else { return }
            defer { if self.sidebar?.state.heldOrder?.order == hold?.order { self.sidebar?.state.heldOrder = nil } }
            var writes: [(id: ThreadId, key: String)] = []
            var pinned = true
            do {
                switch plan {
                case .settle: return
                case .none: break
                case .moveActive(let assignments):
                    pinned = false
                    writes = assignments
                    if thread.pinnedAt != nil { try await environments.dispatch(id, ThreadCommands.unpin(id.localId), optimistic: .unpin) }
                    if thread.settledOverride == .settled { try await environments.dispatch(id, ThreadCommands.unsettle(id.localId), optimistic: .unsettle) }
                    if source == .snoozed { try await environments.dispatch(id, ThreadCommands.unsnooze(id.localId), optimistic: .unsnooze) }
                case .pin(let orderKey, let extra):
                    writes = extra
                    let key = thread.pinnedAt != nil ? nil : orderKey ?? PinOrderKey.topOfPinnedRun(snapshot?.threads ?? [])
                    try await environments.dispatch(id, ThreadCommands.pin(id.localId, orderKey: key), optimistic: .pin(orderKey: key))
                    // ponytail: a failed key write stops the loop with earlier keys landed, as T3 does
                    // (Sidebar.tsx:4130-4150); each landed key is a valid placement. Roll back if mixed orders show up
                case .reorderPinned(let assignments):
                    writes = assignments
                }
                // Stop on failure; each key written is a valid placement.
                for assignment in writes {
                    // An unpinned member of a pinned group has no key to reorder. The key pins it.
                    if pinned, shell(assignment.id)?.pinnedAt == nil {
                        try await environments.dispatch(assignment.id, ThreadCommands.pin(assignment.id.localId, orderKey: assignment.key),
                                                        optimistic: .pin(orderKey: assignment.key))
                        continue
                    }
                    try await environments.dispatch(assignment.id, ThreadCommands.reorder(assignment.id.localId, pinned: pinned, orderKey: assignment.key),
                                                    optimistic: .reorder(pinned: pinned, orderKey: assignment.key))
                }
            } catch {
                if let regroupToken { environments.cancelOptimistic(regroupToken, threadId: id) }
                fail(pinned ? "Failed to reorder pinned threads" : "Failed to reorder active threads", error)
                return
            }
            // `thread.group.set` with the group this client read (Sidebar.tsx:2803-2816).
            guard let regroup = drop.regroup else { return }
            do {
                try await environments.dispatch(id, ThreadCommands.setGroup(id.localId, regroup, expected: thread.group), begun: regroupToken)
            } catch {
                fail("Failed to update the thread group", error)
            }
        }
    }

    /// The members a heading drag moves: in Pinned, only the pinned ones, since unpinned members follow them and hold
    /// no place of their own (Sidebar.tsx:2580-2583 at 6316).
    private func groupMovers(_ h: SidebarGroupHeaderModel) -> [ThreadId] {
        h.section == .pinned ? h.memberIds.filter { shell($0)?.pinnedAt != nil } : h.memberIds
    }

    /// `planSidebarGroupMove` (Sidebar.logic.ts:562-575): every member can store an order where it is listed.
    private func canSortGroup(_ h: SidebarGroupHeaderModel) -> Bool {
        let movers = groupMovers(h)
        let capability = h.section == .pinned ? "threadPinReorder" : "threadActiveReorder"
        return !movers.isEmpty && movers.allSatisfy { capabilities($0)?.contains(capability) == true }
            && movers.allSatisfy { environments.canOperate($0.environmentId) }
    }

    /// A heading dropped in its section (Sidebar.tsx:2575-2610): the members take new keys in a row between the drop's
    /// bounds, so the group stays one block, and the order the drop showed holds until the writes finish.
    private func groupSortDrop(_ h: SidebarGroupHeaderModel, _ drop: SidebarGroupSort.Drop) {
        let pinned = drop.section == .pinned
        let movers = groupMovers(h)
        guard canSortGroup(h) else { return }
        var keys: [ThreadId: String] = [:]
        for t in snapshot?.threads ?? [] {
            if pinned { if let k = t.pinOrderKey { keys[t.id] = k } } else if t.pinnedAt == nil { keys[t.id] = SidebarModel.activeThreadSortKey(t) }
        }
        let topKey = pinned ? nil : SidebarModel.activeOrderKey(atMs: Int64(Date().timeIntervalSince1970 * 1000))
        // A bound with no key leaves no place to write; the rows glide back (`planSidebarGroupMove` returns null).
        guard let newKeys = PinOrderKey.keysWithin(before: drop.before, after: drop.after, keys: keys, count: movers.count, topKey: topKey)
        else { return }
        let hold = (section: drop.section, order: drop.order)
        sidebar?.state.heldOrder = hold
        Task { [weak self] in
            guard let self else { return }
            defer { if self.sidebar?.state.heldOrder?.order == hold.order { self.sidebar?.state.heldOrder = nil } }
            do {
                for (id, key) in zip(movers, newKeys) {
                    try await environments.dispatch(id, ThreadCommands.reorder(id.localId, pinned: pinned, orderKey: key),
                                                    optimistic: .reorder(pinned: pinned, orderKey: key))
                }
            } catch {
                fail(pinned ? "Failed to reorder pinned threads" : "Failed to reorder active threads", error)
            }
        }
    }

    /// Thread lifecycle keybindings for the open thread (_chat.tsx:84-93, ChatView.tsx:8000-8063).
    func registerShortcuts(_ shortcuts: Shortcuts, modelPickerOpen: @escaping () -> Bool) {
        // `thread.undo` (Mod+Z outside editable fields by default, and inside them right after an action, see
        // `Shortcuts.run`) only consumes the key when there is something to undo, and never on repeat or with the
        // model picker open (`ThreadUndoShortcut`, AppSidebarLayout.tsx:264-317 in 3473).
        shortcuts.on("thread.undo") { [weak self] call in
            guard let self, !call.isRepeat, !modelPickerOpen(), self.sidebar?.window != nil, !self.isUsagePageOpen else { return false }
            return self.ledger.undoLatest()
        }
        // `thread.settle` settles the open thread and moves to the next one like the sidebar's Settle button, or
        // unsettles a settled one (ChatView.tsx:8104-8116, settleAndAdvance.ts, T3 3105 6edd44f40).
        // A held key acts on the first press only, or it would toggle back on every repeat (6347 #46602).
        shortcuts.on("thread.settle") { [weak self] call in
            guard let self, self.threads.panel.window != nil else { return false }
            if !call.isRepeat, let id = self.threads.openThreadId, let thread = self.shell(id) {
                if thread.settledOverride == .settled { self.unsettle(id) } else { self.settle(id) }
            }
            return true
        }
        // `thread.popout`, unbound by default (6316 keybindings.ts:49): the open thread into its own window.
        shortcuts.on("thread.popout") { [weak self] call in
            guard let self, self.threads.panel.window != nil, let id = self.threads.openThreadId else { return false }
            if !call.isRepeat, self.threads.popouts.canPopout(id) { self.threads.togglePopout(id) }
            return true
        }
        // `thread.pin` pins the open thread, or unpins a pinned one.
        shortcuts.on("thread.pin") { [weak self] call in
            guard let self, self.threads.panel.window != nil else { return false }
            if !call.isRepeat, let id = self.threads.openThreadId, let thread = self.shell(id) {
                if thread.pinnedAt != nil { self.unpin(id) } else { self.pin(id) }
            }
            return true
        }
        // `thread.regenerateTitle`, unbound by default (4928 useThreadLifecycle.tsx, #33987), runs Rewrite title, which
        // replaced T3's Regenerate title here: skipped while one runs.
        shortcuts.on("thread.regenerateTitle") { [weak self] call in
            guard let self, self.threads.panel.window != nil else { return false }
            if !call.isRepeat, let id = self.threads.openThreadId, let thread = self.shell(id), thread.titleRegeneration == nil {
                self.rewriteTitle(id)
            }
            return true
        }
        // `thread.copyReference`: the PR the panel shows, else the thread's current PR link, else the
        // thread ID (`resolveThreadReferenceCopyTarget`, shared/threadReference.ts:13-40).
        shortcuts.on("thread.copyReference") { [weak self] call in
            guard let self, self.threads.panel.window != nil else { return false }
            if !call.isRepeat { self.copyThreadReference() }
            return true
        }
        // `usage.open` closes the palette on the way (CommandPalette.tsx:567-572).
        // A held key opens once (commandPaletteCommands.ts at 5258, #42757); pressed again over Usage, it closes it
        // (UsagePage.tsx:276-292, #30459), unless a field, a popup or the model picker holds the key.
        shortcuts.on("usage.open") { [weak self] call in
            guard let self else { return false }
            if call.isRepeat { return true }
            if self.isUsagePageOpen {
                guard !modelPickerOpen(), !Shortcuts.editableFocused(in: self.window), self.window?.attachedSheet == nil else { return true }
                self.closeUtilityPage(byKeyboard: true)
                return true
            }
            self.closePalette()
            // A picker open when the shortcut fired would stay drawn over Usage (AppRouteModal.tsx at 6347, #45435).
            if let window = self.window { PopupHost.host(for: window).closeAll() }
            self.openUtilityPage(.usage)
            return true
        }
        // The page's own keys, only while it is open (`usagePageOpen`); not while typing or in the model picker.
        for command in UsagePageOptions.metrics.map(\.command) + UsagePageOptions.windows.map(\.command) {
            shortcuts.on(command) { [weak self] call in
                guard let self, self.isUsagePageOpen, !call.isRepeat, !modelPickerOpen(),
                      !Shortcuts.editableFocused(in: self.window), self.window?.attachedSheet == nil,
                      (self.window?.firstResponder as? NSView).map({ $0 === self.window?.contentView || $0.isDescendant(of: self.usage.page) }) ?? true else { return false }
                return self.usage.handle(command)
            }
        }
    }

    /// "Copy PR link" or "Copy thread" for the open thread; nothing on a draft. Returns the copied value.
    @discardableResult
    func copyThreadReference() -> String? {
        guard let target = threadReferenceTarget else { return nil }
        return copyReference(target)
    }

    @discardableResult
    func copyReference(_ target: ThreadReferenceClipboard) -> String? {
        if target.write(to: .general) { toast(target.title, target.description, .success) }
        return target.value
    }

    /// The thread menu's Copy link for the open thread, whatever the panel shows. The palette lists it as a second
    /// row when `threadReferenceTarget` copies something else (CommandPalette.tsx:622-638 at 6316).
    var threadLinkTarget: ThreadReferenceClipboard? {
        guard let id = threads.openThreadId, let env = id.environmentId else { return nil }
        let title = sidebar?.snapshot?.threads.first { $0.id == id }?.title ?? id.localId.rawValue
        return ThreadReferenceClipboard(threadId: id.localId.rawValue, title: title, environmentId: env)
    }

    /// What `thread.copyReference` copies, nil when there is none.
    var threadReferenceTarget: ThreadReferenceClipboard? {
        guard let id = threads.openThreadId, let env = id.environmentId else { return nil }
        if let surface = panelReferenceTarget(env: env) { return surface }
        let target = threads.pullRequests.copyReferenceTarget(threadId: id.localId.rawValue)
        let title = sidebar?.snapshot?.threads.first { $0.id == id }?.title ?? id.localId.rawValue
        return ThreadReferenceClipboard(threadId: id.localId.rawValue, title: title, environmentId: env,
                                        pullRequestURL: target.value == id.localId.rawValue ? nil : target.value,
                                        pullRequestTitle: target.title)
    }

    /// The open right panel tab's own reference (`resolveActiveReferenceCopyTarget`, copyThreadReference.ts:191-311 at
    /// 6316, #52141): a browser tab's page, an issue's link, a file's or the workspace's path, a side chat or linked
    /// thread. Other tabs, and a browser tab with no page yet, fall back to the thread. The pull request tab keeps its
    /// own path in `copyReferenceTarget`.
    private func panelReferenceTarget(env: String) -> ThreadReferenceClipboard? {
        let state = threads.panel.panelState
        guard state.isOpen, let active = state.active else { return nil }
        switch active {
        case .browser:
            return threads.browser.panelURL.map { ThreadReferenceClipboard(value: $0, title: "Browser URL copied") }
        case .issue(let target):
            return target.url.map { ThreadReferenceClipboard(value: $0, title: "Issue link copied") }
        case .file(let path, _, _) where !path.trimmingCharacters(in: .whitespaces).isEmpty:
            return ThreadReferenceClipboard(value: path, title: "File path copied")
        case .diff:
            // The revealed file's path or the shown commit's SHA (copyThreadReference.ts:272-296 at 6316).
            return threads.panel.lazyDiffPanel.loaded?.copyReference.map {
                ThreadReferenceClipboard(value: $0.value, title: $0.isCommit ? "Commit SHA copied" : "File path copied")
            }
        case .files:
            return threads.panel.model.workspaceRoot.map { ThreadReferenceClipboard(value: $0, title: "Folder path copied") }
        case .sideChat(let thread):
            let title = sidebar?.snapshot?.threads.first { $0.id.localId == thread }?.title ?? ""
            return ThreadReferenceClipboard(threadId: thread.rawValue, title: title, environmentId: env)
        case .linkedThread(let target):
            return ThreadReferenceClipboard(threadId: target.threadId, title: target.title ?? target.label, environmentId: target.environmentId)
        default:
            return nil
        }
    }

    /// The value `thread.copyReference` copies, nil when there is none.
    var threadReference: String? { threadReferenceTarget?.value }

    var isUsagePageOpen: Bool { usageModal != nil }
    var isUtilityPageOpen: Bool { usageModal != nil || utilityPage != nil }

    /// The route's thread (`routeThreadKey`): none while Usage or Pull Requests shows, so parking or
    /// deleting the thread behind the page moves nothing (Sidebar.tsx:2494, 3318-3346).
    private var routeThreadId: ThreadId? { utilityPage == nil && usageModal == nil ? threads.openThreadId : nil }

    // MARK: Lookup

    private var snapshot: ShellSnapshot? { sidebar?.snapshot }
    func shell(_ id: ThreadId) -> ThreadShell? { snapshot?.threads.first { $0.id == id } }
    /// The thread as the sidebar presents it, with what its hidden subagents wait on (T3 f4df794777).
    func presented(_ thread: ThreadShell) -> SidebarThread {
        SidebarThread(thread, pendingSubagentRequest: PendingSubagentRequests.byThread(snapshot?.threads ?? [])[thread.id])
    }
    private var nowMs: Int64 { TimestampFormat.nowMs() }

    /// `checkThreadOperations` (Sidebar.tsx:315-326): every thread must be on a connection that may change it.
    private func checkThreadOperations(_ threads: [ThreadShell]) -> Bool {
        if threads.allSatisfy({ environments.canOperate($0.id.environmentId) }) { return true }
        toast("Thread action unavailable", "This connection cannot change one or more selected threads.", .error)
        return false
    }

    private func toast(_ title: String, _ message: String?, _ kind: ToastQueue.Kind) {
        threads.panel.toasts.show(ToastView(title: title, message: message, kind: kind))
    }

    /// `stackedThreadToast` with the server's message, else T3's fallback.
    private func fail(_ title: String, _ error: Error) {
        let message = (error as? RPCClientError)?.typedError?.message ?? (error as? LocalizedError)?.errorDescription
        toast(title, message ?? "An error occurred.", .error)
    }

    /// Runs one command for an undo; reports a failure under `title`.
    private func attempt(_ title: String, _ work: () async throws -> Void) async -> Bool {
        do { try await work(); return true } catch { fail(title, error); return false }
    }

    // MARK: Lifecycle commands (useThreadActions.ts:658-976)

    func settle(_ id: ThreadId, navigates: Bool = true) {
        guard !settling.contains(id), let thread = shell(id) else { return }
        settling.insert(id)
        let navigate = navigates ? planForwardNavigation(id) : nil
        let wokeAt = SidebarModel.threadWokeAt(presented(thread), nowMs: nowMs)
        // Settling drops the pin and the snooze on the server, so Undo puts them back too.
        let pinKey = thread.pinnedAt != nil ? thread.pinOrderKey : nil
        let wasPinned = thread.pinnedAt != nil
        // A key the thread holds means its server serves `thread.active.reorder`.
        let activeKey = thread.activeOrderKey
        let snoozedUntil = thread.snoozedUntil
        ledger.invalidate("pin", id.rawValue)
        ledger.invalidate("snooze", id.rawValue)
        let claim = ledger.begin("settle", id.rawValue)
        Task {
            defer { settling.remove(id) }
            do {
                try await environments.dispatchTriage(id, .settle)
            } catch {
                ledger.finish(claim)
                fail("Failed to settle thread", error)
                return
            }
            if let wokeAt { sidebar?.state.localVisits[id] = wokeAt }
            showUndo(.settled, claim) { [weak self] in
                guard let self else { return }
                let title = "Failed to undo settle"
                // A settle still waiting to sync is undone on this device alone, pin and snooze included.
                if self.environments.cancelWaitingTriage(id, type: "settle") {
                    // The cancelled settle replaced a snooze queued on this device, so that one is queued again
                    // (`restoresAfterDeviceCancel`, threadUndo.ts at 6347, #44035).
                    if let snoozedUntil, self.shell(id)?.snoozedUntil != snoozedUntil {
                        _ = await self.attempt(title, { try await self.environments.dispatchTriage(id, .snooze(until: snoozedUntil.raw)) })
                    }
                    return
                }
                guard await self.attempt(title, { try await self.environments.dispatch(id, ThreadCommands.unsettle(id.localId), optimistic: .unsettle) }) else { return }
                // Settling clears the manual Active position too, pinned or not. The server rejects an Active
                // reorder while pinned, so it goes before the pin (threadUndo.ts at 6347, #50606).
                if let activeKey {
                    guard await self.attempt(title, { try await self.environments.dispatch(id, ThreadCommands.reorder(id.localId, pinned: false, orderKey: activeKey),
                                                                                           optimistic: .reorder(pinned: false, orderKey: activeKey)) }) else { return }
                }
                if wasPinned {
                    guard await self.attempt(title, { try await self.environments.dispatch(id, ThreadCommands.pin(id.localId, orderKey: pinKey), optimistic: .pin(orderKey: pinKey)) }) else { return }
                }
                if let snoozedUntil {
                    _ = await self.attempt(title, { try await self.environments.dispatch(id, ThreadCommands.snooze(id.localId, until: snoozedUntil.raw), optimistic: .snooze(until: snoozedUntil)) })
                }
            }
            // Only move on if the user is still on the settled thread.
            if routeThreadId == id, shell(id)?.settledOverride == .settled { navigate?() }
        }
    }

    func unsettle(_ id: ThreadId) {
        ledger.invalidate("settle", id.rawValue)
        if environments.cancelWaitingTriage(id, type: "settle") { return }
        Task {
            do { try await environments.dispatch(id, ThreadCommands.unsettle(id.localId), optimistic: .unsettle) } catch {
                fail("Failed to un-settle thread", error)
            }
        }
    }

    private func unsnooze(_ id: ThreadId) {
        ledger.invalidate("snooze", id.rawValue)
        if environments.cancelWaitingTriage(id, type: "snooze") { return }
        Task {
            do { try await environments.dispatch(id, ThreadCommands.unsnooze(id.localId), optimistic: .unsnooze) } catch {
                fail("Failed to wake thread", error)
            }
        }
    }

    private func snooze(_ id: ThreadId, _ preset: SnoozePreset) {
        guard let picked = SnoozePresets.pick(shown: [preset], id: preset.id, now: Date(), presets: snoozeSettings(id)) else {
            toast("Could not snooze thread", "That snooze time has passed. Choose another time.", .warning)
            return
        }
        snooze(id, until: picked.snoozedUntil)
    }

    private func snoozeSettings(_ id: ThreadId) -> [SnoozePresetSetting] {
        SnoozePresetSetting.decode(id.environmentId.flatMap { threads.composer.config($0)?.settings.raw["snoozePresets"] })
    }

    /// A command failure this client words itself, with T3's text.
    struct CommandMessage: LocalizedError { let errorDescription: String? }

    /// `performSnooze`; `leaving` are the other threads snoozing in the same batch, which forward
    /// navigation skips. Returns the failure, nil on success or when the thread is already snoozing.
    @discardableResult
    private func performSnooze(_ id: ThreadId, until wake: Date, leaving: Set<ThreadId> = [], reportFailure: Bool = true) async -> Error? {
        guard !snoozing.contains(id), let thread = shell(id) else { return nil }
        let presented = self.presented(thread)
        guard SidebarModel.canSnooze(presented, nowMs: nowMs) else {
            let error = CommandMessage(errorDescription: "This thread is waiting on you. Respond to the pending request before snoozing it.")
            if reportFailure { fail("Failed to snooze thread", error) }
            return error
        }
        snoozing.insert(id)
        defer { snoozing.remove(id) }
        let navigate = planForwardNavigation(id, leaving: leaving)
        let claim = ledger.begin("snooze", id.rawValue)
        let until = T3Timestamp(wake)
        do {
            try await environments.dispatchTriage(id, .snooze(until: until.raw))
        } catch {
            ledger.finish(claim)
            if reportFailure { fail("Failed to snooze thread", error) }
            return error
        }
        showUndo(.snoozed, claim) { [weak self] in
            guard let self else { return }
            if self.environments.cancelWaitingTriage(id, type: "snooze") { return }
            _ = await self.attempt("Failed to wake thread", { try await self.environments.dispatch(id, ThreadCommands.unsnooze(id.localId), optimistic: .unsnooze) })
        }
        if routeThreadId == id, let now = shell(id), SidebarModel.effectiveSnoozed(self.presented(now), nowMs: nowMs) { navigate?() }
        return nil
    }

    private func snooze(_ id: ThreadId, until wake: Date) {
        Task { await performSnooze(id, until: wake) }
    }

    /// Fresh pins go to the top of the pinned run, ahead of every keyed pin in any environment.
    func pin(_ id: ThreadId, orderKey: String? = nil) {
        ledger.invalidate("pin", id.rawValue)
        let key = orderKey ?? PinOrderKey.topOfPinnedRun(snapshot?.threads ?? [])
        Task {
            do { try await environments.dispatch(id, ThreadCommands.pin(id.localId, orderKey: key), optimistic: .pin(orderKey: key)) } catch {
                fail("Failed to pin thread", error)
            }
        }
    }

    /// `confirmAndUnpinThread` (useThreadActions.ts:844-864): asks first when `confirmThreadUnpin` is on
    /// (`requestThreadUnpinConfirmation`, :173-191).
    func unpin(_ id: ThreadId) {
        guard ClientSettingsStore.shared.current.bool("confirmThreadUnpin") else { return performUnpin(id) }
        let title = shell(id)?.title ?? "this thread"
        confirm("Unpin thread \"\(title)\"?\nThis will move the thread out of your pinned section.") { [weak self] in self?.performUnpin(id) }
    }

    /// `api.dialogs.confirm` as `ConfirmDialogHost` draws it: the question line is the title, the rest the
    /// description, Cancel and Confirm (destructive for the `destructive` variant).
    private func confirm(_ message: String, destructive: Bool = false, then action: @escaping () -> Void) {
        guard let window else { return }
        let copy = ConfirmCopy.resolve(message)
        let dialog = DialogView(kind: .alertDialog, title: copy.title, message: copy.description ?? "")
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Confirm", variant: destructive ? .destructive : .default)
        dialog.footerButtons = [cancel, ok]
        let host = ModalHost.present(dialog, in: window)
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak host] in
            host?.close()
            action()
        }
    }

    private func performUnpin(_ id: ThreadId) {
        let orderKey = shell(id)?.pinOrderKey
        let claim = ledger.begin("pin", id.rawValue)
        Task {
            do {
                try await environments.dispatch(id, ThreadCommands.unpin(id.localId), optimistic: .unpin)
            } catch {
                ledger.finish(claim)
                fail("Failed to unpin thread", error)
                return
            }
            showUndo(.unpinned, claim) { [weak self] in
                guard let self else { return }
                _ = await self.attempt("Failed to undo unpin", {
                    try await self.environments.dispatch(id, ThreadCommands.pin(id.localId, orderKey: orderKey), optimistic: .pin(orderKey: orderKey))
                })
            }
        }
    }

    /// Archive refuses a running provider; Undo unarchives and reopens the thread if it was open. With
    /// `confirmThreadArchive` on, the context menu asks first (Sidebar.tsx:4772-4778).
    private func archive(_ id: ThreadId) {
        guard let thread = shell(id) else { return }
        if ClientSettingsStore.shared.current.bool("confirmThreadArchive") {
            confirm("Archive thread \"\(thread.title)\"?") { [weak self] in self?.performArchive(id) }
        } else {
            performArchive(id)
        }
    }

    private func performArchive(_ id: ThreadId) {
        Task { await performArchive(id, reportFailure: true) }
    }

    /// The row leaves at once: `.archive` hides it until the server answers, and a refusal brings it back with a
    /// toast (and reopens it if it was open). T3 waits for the reply (Sidebar.tsx:2717); the user asked for this.
    /// Returns the failure, nil on success or when nothing was sent.
    @discardableResult
    private func performArchive(_ id: ThreadId, reportFailure: Bool) async -> Error? {
        guard let thread = shell(id) else { return nil }
        guard SidebarModel.runtimeCanArchive(SidebarModel.shellRuntime(thread)) else {
            let error = CommandMessage(errorDescription: "Cannot archive while the provider is active.")
            if reportFailure { fail("Failed to archive thread", error) }
            return error
        }
        let wasOpen = routeThreadId == id
        let project = snapshot?.projects.first { $0.id == thread.projectId }
        let wokeAt = SidebarModel.threadWokeAt(presented(thread), nowMs: nowMs)
        let claim = ledger.begin("archive", id.rawValue)
        // Both run before the first suspension, so the row and the route change in the same turn.
        if wasOpen { threads.newThread(in: project) }
        do { try await environments.dispatch(id, ThreadCommands.archive(id.localId), optimistic: .archive) } catch {
            ledger.finish(claim)
            if reportFailure { fail("Failed to archive thread", error) }
            if wasOpen, routeThreadId != id { threads.open(id) }
            return error
        }
        if let wokeAt { sidebar?.state.localVisits[id] = wokeAt }
        ledger.expireListPlacement(id.rawValue)
        showUndo(.archived, claim) { [weak self] in
            guard let self else { return }
            guard await self.attempt("Failed to undo archive", { try await self.environments.dispatch(id, ThreadCommands.unarchive(id.localId)) }) else { return }
            if wasOpen { self.threads.open(id) }
        }
        return nil
    }

    /// Bulk archive: every row leaves at once, and only the threads the server refuses come back, under one toast.
    private func archiveAll(_ ids: [ThreadId]) async {
        // Every task hides its row before its first suspension, so all rows leave together.
        let sent = ids.map { id in Task { await self.performArchive(id, reportFailure: false) } }
        var failures: [Error] = []
        for task in sent { if let error = await task.value { failures.append(error) } }
        guard let first = failures.first else { return }
        let n = failures.count
        fail(n < ids.count ? "Failed to archive \(n) thread\(n == 1 ? "" : "s")" : "Failed to archive threads", first)
    }

    // MARK: Deeper rename

    /// Threads renaming through a helper side chat now, and the helpers, so the launch cleanup leaves them alone.
    private var deeperRenames: [ThreadId: ThreadId] = [:]

    /// The model Deeper rename would use for this thread, or nil where it can't run: no side chats on the server, a
    /// read-only connection, or a thread that is itself a side chat or a subagent.
    private func deeperRenameModel(_ id: ThreadId) -> ModelSelection? {
        guard let thread = shell(id), let env = id.environmentId, environments.canOperate(env),
              threads.composer.config(env)?.capabilities.contains(SideChats.capability) == true,
              thread.lineage.sideChat != true, thread.lineage.relationshipToParent != .subagent else { return nil }
        let settings = ClientSettingsStore.shared.current, providers = threads.composer.providers(env)
        let chosen = DeeperRename.chosen(settings[DeeperRename.settingKey])
        let selection = DeeperRename.model(chosen: chosen, parent: thread.modelSelection, providers: providers).selection
        return DeeperRename.withOptions(selection, saved: settings[DeeperRename.optionsKey], providers: providers)
    }

    /// Rewrite title can run on this thread now: the server has side chats and no rewrite runs on it.
    func canRewriteTitle(_ id: ThreadId) -> Bool {
        deeperRenameModel(id) != nil && deeperRenames[id] == nil && shell(id)?.titleRegeneration == nil
    }

    private func setLocalTitleRegeneration(_ id: ThreadId, _ on: Bool) {
        guard let sidebar else { return }
        if on { sidebar.state.localTitleRegenerations.insert(id) } else { sidebar.state.localTitleRegenerations.remove(id) }
    }

    /// Forks the thread as a side chat titled "Title helper" (as /btw does, without opening its tab), asks it for a
    /// short title with no tools, renames the thread with the normal rename command and deletes the helper. Gives up
    /// after 30 s. Explicit only: the "Title kept" toast and the thread menu.
    func rewriteTitle(_ id: ThreadId) {
        guard deeperRenames[id] == nil, let env = id.environmentId, let parent = shell(id), let model = deeperRenameModel(id) else { return }
        let helper = ThreadId(UUID().uuidString.lowercased())
        let scoped = helper.scoped(to: env)
        deeperRenames[id] = scoped
        setLocalTitleRegeneration(id, true)
        let old = parent.title
        setTitleTyping(id, .thinking(old: old))
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.runDeeperRename(parent: parent, helper: helper, scoped: scoped, model: model)
            self.deeperRenames[id] = nil
            self.setLocalTitleRegeneration(id, false)
            // The new title types out; after a failure the old one types back.
            if case .success(let title) = outcome { self.land(id, old: old, target: title) } else { self.land(id, old: old, target: old) }
            // Deleted whatever happened; a quit before this line leaves it to the next launch's cleanup.
            await self.deleteOwnedHelper(scoped)
            switch outcome {
            case .success(let title) where title == old:
                self.toast("Title unchanged", "The current title already fits this thread.", .info)
            case .success: break // the typing shows the new title
            case .failure(let message): self.toast("Could not rewrite the title", message, .error)
            }
        }
    }

    private enum DeeperOutcome { case success(String), failure(String) }

    /// The typing effect's phase on the row and, when it is open, the header.
    private func setTitleTyping(_ id: ThreadId, _ phase: TitleTyping.Phase?) {
        sidebar?.state.titleTypings[id] = phase
        threads.titleTypings[id] = phase
    }
    private var typingLandings = 0

    /// Types `target` out, then drops the phase once the effect has had its time (one delayed call, not a timer).
    private func land(_ id: ThreadId, old: String, target: String) {
        typingLandings += 1
        let landing = TitleTyping.Phase.landing(old: old, target: target, id: typingLandings)
        setTitleTyping(id, landing)
        DispatchQueue.main.asyncAfter(deadline: .now() + TitleTyping.landingDuration(target) + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sidebar?.state.titleTypings[id] == landing else { return }
                self.setTitleTyping(id, nil)
            }
        }
    }

    private func runDeeperRename(parent: ThreadShell, helper: ThreadId, scoped: ThreadId, model: ModelSelection) async -> DeeperOutcome {
        let id = parent.id
        let start = Date()
        func applyTitle(_ suggestion: String) async -> DeeperOutcome {
            let current = shell(id)?.title
            guard let command = DeeperRename.renameCommand(id.localId, original: parent.title, current: current, suggestion: suggestion) else {
                return current == suggestion ? .success(suggestion) : .failure("The thread changed while the title helper was running.")
            }
            do { _ = try await environments.dispatch(id, command) }
            catch { return .failure((error as? RPCClientError)?.typedError?.message ?? "Could not rename the thread.") }
            return .success(suggestion)
        }
        #if DEBUG
        // `CANDY_TITLE_REWRITE_FAIL=1` fails every rewrite after two seconds, to see the way back without a broken server.
        if ProcessInfo.processInfo.environment["CANDY_TITLE_REWRITE_FAIL"] != nil {
            try? await Task.sleep(for: .seconds(2))
            return .failure("CANDY_TITLE_REWRITE_FAIL is set.")
        }
        // `CANDY_TITLE_REWRITE_STUB=<title>` answers with that title after three seconds, with no helper turn.
        if let stub = ProcessInfo.processInfo.environment["CANDY_TITLE_REWRITE_STUB"] {
            try? await Task.sleep(for: .seconds(3))
            return await applyTitle(stub)
        }
        #endif
        func timedOut() -> Bool { Date().timeIntervalSince(start) > DeeperRename.timeout }
        do {
            _ = try await environments.dispatch(id, SideChats.fork(source: id.localId, target: helper, title: DeeperRename.helperTitle))
            ownedHelpers.insert(scoped)
        } catch {
            return .failure((error as? RPCClientError)?.typedError?.message ?? "Could not start the title helper.")
        }
        while shell(scoped) == nil {
            if timedOut() { return .failure("The title helper did not reach this client within 30 seconds.") }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let instructions = id.environmentId.flatMap { threads.composer.config($0) }?.settings.raw["threadTitleInstructions"]?.stringValue
        let message = DeeperRename.helperMessage(helper: helper, messageId: UUID().uuidString.lowercased(), model: model, instructions: instructions)
        do { _ = try await environments.dispatch(scoped, message) } catch {
            return .failure((error as? RPCClientError)?.typedError?.message ?? "Could not ask the title helper.")
        }
        // Its run starts, then ends; the shell stream carries both.
        var sawRun = false
        while true {
            if timedOut() { return .failure("The title helper took longer than 30 seconds. The title is unchanged.") }
            if let helperShell = shell(scoped) {
                if helperShell.activeRunId != nil { sawRun = true }
                if sawRun, helperShell.activeRunId == nil {
                    if helperShell.status == .failed || helperShell.lastError != nil {
                        return .failure(helperShell.lastError ?? "The title helper's turn failed.")
                    }
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard let session = environments.session(id.environmentId),
              let snapshot = try? await session.http.get(ThreadHistoryRequest.boundedSnapshotPath(helper), token: session.token,
                                                         as: ThreadDetailSnapshot.self),
              let reply = DeeperRename.reply(in: snapshot.projection), let title = DeeperRename.title(fromReply: reply) else {
            return .failure("The title helper gave no title. The title is unchanged.")
        }
        return await applyTitle(title)
    }

    private static let ownedHelperKey = "titleRewrite.ownedHelpers"
    private lazy var ownedHelpers: Set<ThreadId> = Set((UserDefaults.standard.stringArray(forKey: Self.ownedHelperKey) ?? []).map { ThreadId($0) }) {
        didSet { UserDefaults.standard.set(ownedHelpers.map(\.rawValue), forKey: Self.ownedHelperKey) }
    }
    private var cleaningHelpers: Set<ThreadId> = []

    private func deleteLeftoverHelpers() {
        guard !ownedHelpers.isEmpty, let threads = snapshot?.threads else { return }
        let running = Set(deeperRenames.values)
        for thread in threads where DeeperRename.isLeftover(thread, owned: ownedHelpers)
            && !running.contains(thread.id) && !cleaningHelpers.contains(thread.id) {
            Task { await self.deleteOwnedHelper(thread.id) }
        }
    }

    private func deleteOwnedHelper(_ id: ThreadId) async {
        guard ownedHelpers.contains(id), cleaningHelpers.insert(id).inserted else { return }
        // A failed delete stays recorded for the next launch. Shell updates can arrive many times per second.
        do { _ = try await environments.dispatch(id, ThreadCommands.delete(id.localId)) }
        catch { return }
        ownedHelpers.remove(id)
        cleaningHelpers.remove(id)
    }

    private func simple(_ id: ThreadId, _ payload: JSONValue, update: OptimisticThreadUpdate? = nil, failure: String?) {
        Task {
            do { try await environments.dispatch(id, payload, optimistic: update) } catch {
                if let failure { fail(failure, error) }
            }
        }
    }

    // MARK: Undo notice

    private func showUndo(_ action: ThreadUndoLedger.Action, _ claim: ThreadUndoLedger.Claim, undo: @escaping @MainActor () async -> Void) {
        ledger.show(action, claim: claim, undo: undo)
        undoExpiry?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.ledger.expireAll() } }
        undoExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func undoNoticeChanged() {
        sidebar?.undoNoticeText = ledger.notice.map { ThreadUndoLedger.text($0.action, count: $0.count) }
    }

    // MARK: Navigation

    /// `planForwardNavigation` (Sidebar.tsx:3318-3346): parking the open thread moves to the next card
    /// in list order (wrapping), else a draft in its project. Nil when the thread is not the open one.
    private func planForwardNavigation(_ id: ThreadId, leaving: Set<ThreadId> = [], wrap: Bool = true) -> (() -> Void)? {
        guard routeThreadId == id, let sidebar else { return nil }
        let rows: [SidebarRowModel] = sidebar.shownItems.compactMap { if case .row(let r) = $0 { r } else { nil } }
        let project = shell(id).flatMap { t in snapshot?.projects.first { $0.id == t.projectId } }
        if let index = rows.firstIndex(where: { $0.id == id }),
           let next = (rows[(index + 1)...] + (wrap ? rows[..<index] : [])).first(where: { $0.action == .settle && !leaving.contains($0.id) }) {
            return { [weak self] in self?.threads.open(next.id) }
        }
        return { [weak self] in self?.threads.newThread(in: project) }
    }

    /// Send-and-next (`planNextThreadStable`, Sidebar.tsx:1899-1905 at 6316): the next card in list order, stopping at
    /// the end with a new thread instead of wrapping. Planned before the send, since starting a turn can move the row.
    func planNextThread(_ id: ThreadId) -> (() -> Void)? { planForwardNavigation(id, wrap: false) }

    // MARK: Snooze menu (Sidebar.tsx:573-640)

    private func showSnoozeMenu(_ id: ThreadId, anchor: NSView) {
        // Presets resolve when the menu opens, so "In 1 hour" counts from the click.
        var items = SnoozePresets.resolve(now: Date(), presets: snoozeSettings(id)).map { preset in
            // The wake time is a `MenuItemDetail`, not a shortcut (T3 4928 SidebarThreadRow.tsx, #30596).
            var item = MenuItem(preset.label) { [weak self] in self?.snooze(id, preset) }
            item.detail = preset.whenLabel
            return item
        }
        items.append(.separator)
        items.append(MenuItem("Custom…") { [weak self] in
            self?.requestCustomSnooze { wake in self?.snooze(id, until: wake) }
        })
        // A Woke row's menu leads with Dismiss (6316 SidebarThreadRow.tsx:533-546, #55660).
        let row = sidebar?.shownItems.lazy.compactMap { if case .row(let r) = $0, r.id == id { r } else { nil } }.first
        if row?.topStatus == .woke, let sidebar {
            items.insert(contentsOf: [MenuItem("Dismiss Woke notification") { [weak sidebar] in sidebar?.actions.acknowledgeWake(id) }, .separator], at: 0)
        }
        MenuPopupView.show(items, from: anchor, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none))
    }

    // MARK: Thread menu (Sidebar.tsx:4566-4840)

    /// `anchor` (in `view`) places the menu's top left there instead of at the pointer.
    /// Under Dither, `button` (the row's ⋯) places the menu under itself.
    /// `fromSearch`: a search result is no selectable row and has no title editor, so the menu acts on its own
    /// thread and Rename is off (Sidebar.tsx:2610-2633, 2687 at 5258, #31545).
    func showThreadMenu(_ id: ThreadId, event: NSEvent, view: NSView, anchor: NSPoint? = nil, rename: (() -> Void)? = nil, from button: NSView? = nil,
                        fromSearch: Bool = false) {
        guard let thread = shell(id), let sidebar else { return }
        if !fromSearch, rename == nil, button == nil, sidebar.selectedThreadIds.contains(id) {
            showSelectionMenu(event: event, view: view)
            return
        }
        let group = projectGroup(thread)
        let presets = SnoozePresets.resolve(now: Date(), presets: snoozeSettings(id))
        var state = menuState(thread, group: group, presets: presets)
        if rename == nil {
            let row = sidebar.shownItems.lazy.compactMap { if case .row(let r) = $0, r.id == id { r } else { nil } }.first
            state.isSettled = row?.section == .settled
        }
        state.canShareWithGuest = guestShare?.canShare(thread.id.environmentId) ?? false
        state.canContinueElsewhere = ThreadHandoff.canStart(thread.handoff) && handoffs?.canMove(thread.id.environmentId) == true
        state.canRename = !fromSearch
        // The open thread's header menu adds Find in thread and the keys that act on it (6316 ChatHeader.tsx:228-230).
        if rename != nil, threads.composer.openThreadId == id {
            state.canFind = true
            for command in Set(ThreadActionMenu.shortcutCommands.values) {
                if let label = ActiveKeymap.label(for: command) { state.shortcutLabels[command] = label }
            }
        }
        // 6316 (#53110): a sidebar row gets the trimmed row menu; Redesign reorders the full list its own way, and the
        // thread header keeps the full one.
        let dither = ThemeRuntime.isDither(dark: view.effectiveAppearance.isDark)
        let built = rename == nil && !dither ? ThreadActionMenu.sidebarItems(state) : ThreadActionMenu.items(state)
        let items = ThreadActionMenu.removing(Self.unbuiltMenuItems, from: built)
        let choose: @MainActor (String) -> Void = { [weak self, weak sidebar] choice in
            if choice == "rename", let rename { rename(); return }
            if choice == "open-new-tab" { sidebar?.onOpenInNewTab?(id); return }
            self?.perform(choice, id: id, thread: thread, group: group, presets: presets)
        }
        if dither {
            // Dither (after Capy): the themed menu with icons and key hints. The thread header's menu has no new tab to offer.
            let built = DitherThreadMenu.items(items, presets: presets, openInNewTab: rename == nil && sidebar.onOpenInNewTab != nil, choose: choose)
            let point = anchor ?? view.convert(event.locationInWindow, from: nil)
            DitherThreadMenu.show(built, from: button, in: view, at: point)
            return
        }
        ThemedItemContextMenu.show(items, in: view, at: anchor ?? view.convert(event.locationInWindow, from: nil), choose: choose)
    }

    private func projectGroup(_ thread: ThreadShell) -> SidebarModel.ProjectGroup? {
        snapshot.flatMap { s in
            SidebarModel.buildProjectGroups(s.projects, preferredEnvironmentId: sidebar?.state.environments.primaryId)
                .first { $0.memberProjectIds.contains(thread.projectId) }
        }
    }

    /// `useThreadActionMenu`'s `readMenu` state (T3 5258 useThreadActionMenu.ts:120-153): no project filter, no guest
    /// share and the shell's own settled flag. The sidebar's row menu adds those after.
    private func menuState(_ thread: ThreadShell, group: SidebarModel.ProjectGroup?, presets: [SnoozePreset]) -> ThreadActionMenu.State {
        let presented = self.presented(thread)
        var state = ThreadActionMenu.State()
        state.canOperate = environments.canOperate(thread.id.environmentId)
        // ponytail: every capability reads as supported; gate per environment from its descriptor when an old server shows up
        state.branch = thread.branch
        state.isPinned = thread.pinnedAt != nil
        state.isSettled = thread.settledOverride == .settled
        state.isSnoozed = SidebarModel.effectiveSnoozed(presented, nowMs: nowMs)
        state.autoSettleEnabled = thread.autoSettleDisabledAt == nil
        state.canSnoozeNow = SidebarModel.canSnooze(presented, nowMs: nowMs)
        state.isRegeneratingTitle = thread.titleRegeneration != nil || deeperRenames[thread.id] != nil
        state.canRewriteTitle = deeperRenameModel(thread.id) != nil
        state.isRunning = !SidebarModel.runtimeCanArchive(presented.runtime)
        state.hasCompletedRun = ThreadActionMenu.canMarkLatestRunUnread(thread)
        state.snoozePresets = presets
        state.confirmsDelete = ClientSettingsStore.shared.current.bool("confirmThreadDelete")
        state.canPopout = threads.popouts.canPopout(thread.id)
        state.isPoppedOut = threads.popouts.isPoppedOut(thread.id)
        // Group items only where the thread's machine has Labs' Thread groups on (6316 threadActionMenu.logic.ts:413-423).
        if groupsEnabled(thread) {
            state.grouped = thread.group != nil
            state.groups = ThreadGroups.joinable(groupedThreads, targets: [thread])
        }
        if let env = thread.id.environmentId, let config = threads.composer.config(env) {
            state.canMoveWorkspace = ThreadWorkspaceMove.canMove(thread, capabilities: config.capabilities, canOperate: state.canOperate)
            state.canTurnIntoProject = ProjectCommands.canTurnIntoProject(
                worktreePath: thread.worktreePath, projectRoot: snapshot?.projects.first { $0.id == thread.projectId }?.workspaceRoot,
                scratchRoot: config.scratchWorkspaceRoot, capabilities: config.capabilities)
        }
        return state
    }

    /// The open thread's menu for the command palette, and a runner for its ids (T3 5258 CommandPaletteThreadActions.tsx:62-107,
    /// #40742). Nil until the thread's shell has loaded.
    func paletteThreadMenu(_ id: ThreadId) -> (items: [ThreadMenuItem], run: @MainActor (String) -> Void)? {
        guard let thread = shell(id) else { return nil }
        let group = projectGroup(thread)
        let presets = SnoozePresets.resolve(now: Date(), presets: snoozeSettings(id))
        let items = ThreadActionMenu.removing(Self.unbuiltMenuItems, from: ThreadActionMenu.items(menuState(thread, group: group, presets: presets)))
        return (items, { [weak self] choice in self?.perform(choice, id: id, thread: thread, group: group, presets: presets) })
    }

    private func perform(_ choice: String, id: ThreadId, thread: ThreadShell, group: SidebarModel.ProjectGroup?, presets: [SnoozePreset]) {
        if ThreadActionMenu.requiresOperate(choice), !checkThreadOperations([thread]) { return }
        if choice == "snooze:custom" {
            requestCustomSnooze { [weak self] wake in self?.snooze(id, until: wake) }
            return
        }
        if choice.hasPrefix("snooze:") {
            if let preset = presets.first(where: { "snooze:\($0.id)" == choice }) { snooze(id, preset) }
            return
        }
        switch choice {
        case "rename": sidebar?.startRename(id)
        case "project-settings": if let group { openProjectSettings(group.key) }
        case "new-thread-on-branch": newThreadOnBranch(thread)
        case "delete": confirmDelete(id)
        case "filter-by-project":
            // The way back to all projects is picking the scoped project again.
            if let group, let sidebar { sidebar.toggleProjectScope(group.key) }
        case "settle": settle(id)
        case "unsettle": unsettle(id)
        case "unsnooze": unsnooze(id)
        case "pin": pin(id)
        case "unpin": unpin(id)
        case "auto-settle:enabled", "auto-settle:disabled":
            let on = choice == "auto-settle:enabled"
            simple(id, ThreadCommands.setAutoSettle(id.localId, enabled: on), update: .setAutoSettle(on), failure: "Failed to update auto-settle")
        case "rewrite-title":
            guard thread.titleRegeneration == nil else { return }
            rewriteTitle(id)
        case "turn-into-project":
            // Sidebar.tsx and useThreadActionMenu.ts at 4928 (#26767): a toast either way; the shell stream moves the row.
            guard let env = id.environmentId else { return }
            let title = thread.title
            Task {
                do {
                    _ = try await environments.request(env, ProjectCommands.createFromThreadMethod, ProjectCommands.createFromThread(id.localId))
                    toast("Project created", title, .success)
                } catch {
                    fail("Could not turn thread into a project", error)
                }
            }
        case "mark-unread":
            // ponytail: server-side only; servers without visited tracking need T3's local marker
            simple(id, ThreadCommands.markUnread(id.localId), failure: nil)
        case "copy-path":
            let project = snapshot?.projects.first { $0.id == thread.projectId }
            guard let path = thread.worktreePath ?? project?.workspaceRoot else {
                toast("Path unavailable", "This thread does not have a workspace path to copy.", .error)
                return
            }
            copy(path, title: "Path copied")
        case "copy-branch":
            if let branch = thread.branch { copy(branch, title: "Branch copied") }
        case "copy-thread":
            guard let env = id.environmentId else { return }
            let target = ThreadReferenceClipboard(threadId: id.localId.rawValue, title: thread.title, environmentId: env)
            if target.write(to: .general) { toast(target.title, target.description, .success) }
        case "copy-thread-id":
            copy(id.localId.rawValue, title: "Thread ID copied")
        case "archive": archive(id)
        case "share-guest": if let window { guestShare?.present(id, in: window) }
        case "continue-elsewhere": if let window { handoffs?.present(id, in: window) }
        case "move-workspace": moveWorkspace(thread)
        case "popout": threads.togglePopout(id)
        case "find": threads.composer.openThreadFind()
        case "group": addToGroup([thread])
        case "ungroup": setGroup([thread], nil)
        default:
            if choice.hasPrefix("group:"), let target = ThreadGroups.listed(groupedThreads).first(where: { "group:\($0.id)" == choice }) {
                setGroup([thread], target)
            }
        }
    }

    // MARK: Move to project (6316 ThreadWorkspaceDialog.tsx:85-296, state/threadWorkspace.ts)

    private var workspaceHost: ModalHost?
    /// Folder drop answers for the drag in flight, keyed by thread and header, until the shell moves on; a drag asks on
    /// every pointer move.
    // ponytail: a machine's capabilities or scope changing between two shell updates leaves an old answer; the server still refuses the move
    private var folderDropCache: (sequence: Int, answers: [String: ProjectId?])?

    /// The project a thread dropped on the folder `key` moves to (Sidebar.tsx:2037-2135): one that can move and is
    /// idle, onto another project of that folder on the thread's machine.
    private func folderDropTarget(_ id: ThreadId, _ key: String) -> ProjectId? {
        let sequence = snapshot?.snapshotSequence ?? 0
        if folderDropCache?.sequence != sequence { folderDropCache = (sequence, [:]) }
        let cacheKey = id.rawValue + "\n" + key
        if let answer = folderDropCache?.answers[cacheKey] { return answer }
        var answer: ProjectId?
        if let thread = shell(id), canMoveWorkspace(thread), SidebarModel.runtimeCanArchive(presented(thread).runtime),
           let s = snapshot,
           let group = SidebarModel.buildProjectGroups(s.projects, preferredEnvironmentId: sidebar?.state.environments.primaryId).first(where: { $0.key == key }),
           !group.memberProjectIds.contains(thread.projectId) {
            answer = group.members.first { $0.id.environmentId == thread.id.environmentId && $0.archivedAt == nil }?.id
        }
        folderDropCache?.answers[cacheKey] = answer
        return answer
    }

    /// Whether the thread may move to another project here (`canMoveThreadWorkspace`). A 5258 server says no.
    func canMoveWorkspace(_ thread: ThreadShell) -> Bool {
        guard let env = thread.id.environmentId, let config = threads.composer.config(env) else { return false }
        return ThreadWorkspaceMove.canMove(thread, capabilities: config.capabilities, canOperate: environments.canOperate(env))
    }

    /// `openThreadWorkspaceDialog(thread, "project", projectId?)`: a drop on a project folder preselects it. A request
    /// replaces an open one. The dialog closes on success with "Thread workspace updated"; a failure stays in it.
    func moveWorkspace(_ thread: ThreadShell, preselected: ProjectId? = nil, mode: ThreadWorkspaceDialog.Mode = .project) {
        guard let window, let env = thread.id.environmentId else { return }
        workspaceHost?.close()
        let projects = (snapshot?.projects ?? []).filter { $0.id.environmentId == env }
        let dialog = ThreadWorkspaceDialog(mode: mode, thread: thread, projects: projects,
                                           scratchRoot: threads.composer.config(env)?.scratchWorkspaceRoot, preselected: preselected)
        let host = ModalHost.present(dialog, in: window)
        host.thread = thread.id
        workspaceHost = host
        host.onDismiss = { [weak self, weak host] in if self?.workspaceHost === host { self?.workspaceHost = nil } }
        dialog.onCancel = { [weak host] in host?.close() }
        dialog.onMove = { [weak self, weak dialog, weak host] target in
            let wire: ThreadWorkspaceMove.Destination = switch target {
            case .project(let id): .project(id.localId)
            case .scratch: .scratch
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.environments.request(env, ThreadWorkspaceMove.method,
                                                            ThreadWorkspaceMove.input(threadId: thread.id.localId, target: wire))
                    dialog?.finish(error: nil)
                    host?.close()
                    self.toast("Thread workspace updated", nil, .success)
                } catch {
                    let message = (error as? RPCClientError)?.typedError?.message
                    dialog?.finish(error: message ?? "Could not change the workspace.")
                }
            }
        }
        DispatchQueue.main.async { [weak dialog] in dialog?.focusSearch() }
    }

    // MARK: Thread groups (6316 ThreadGroupDialog.tsx:117-283, SidebarThreadGroup.tsx:462-568)

    /// Labs' Thread groups is on for the thread's machine.
    private func groupsEnabled(_ thread: ThreadShell) -> Bool {
        sidebar?.state.threadGroupEnvironments.contains(thread.id.environmentId ?? "") ?? false
    }

    /// Threads on machines with groups on, which is where groups can be listed and joined.
    private var groupedThreads: [ThreadShell] { (snapshot?.threads ?? []).filter(groupsEnabled) }

    private func addToGroup(_ targets: [ThreadShell]) {
        guard let window else { return }
        ThreadGroupDialog.presentAdd(in: window, groups: ThreadGroups.joinable(groupedThreads, targets: targets)) { [weak self] group in
            if let group { self?.setGroup(targets, group) }
        }
    }

    /// One `thread.group.set` per thread on its own machine, with the group the client read, and one toast if any fail.
    private func setGroup(_ targets: [ThreadShell], _ group: ThreadGroup?) {
        guard checkThreadOperations(targets) else { return }
        Task {
            var failure: Error?
            for t in targets where t.group != group {
                do { _ = try await environments.dispatch(t.id, ThreadCommands.setGroup(t.id.localId, group, expected: t.group)) } catch {
                    failure = failure ?? error
                }
            }
            if let failure {
                let message = (failure as? RPCClientError)?.typedError?.message
                toast("Some threads could not be updated", message ?? "Check the connection and try again.", .error)
            }
        }
    }

    /// The heading's menu (6316 SidebarThreadGroup.tsx:471-567).
    func showGroupMenu(_ h: SidebarGroupHeaderModel, event: NSEvent?, view: NSView) {
        let all = (snapshot?.threads ?? []).filter { $0.archivedAt == nil && $0.group?.id == h.groupId && groupsEnabled($0) }
        guard !all.isEmpty else { return }
        let shown = all.filter { h.memberIds.contains($0.id) }
        let presets = SnoozePresets.resolve(now: Date(), presets: snoozeSettings(all[0].id))
        var items: [ThreadMenuItem] = []
        // One project starts the thread at once; several open a submenu, with the machine when they span machines.
        let projects = snapshot?.projects ?? []
        let destinations = ThreadGroupNewThread.destinations(members: all, projectLabel: { [environments] id in
            guard let p = projects.first(where: { $0.id == id }), p.archivedAt == nil,
                  let env = id.environmentId, environments.canOperate(env),
                  self.sidebar?.state.threadGroupEnvironments.contains(env) == true else { return nil }
            return p.title
        }, environmentLabel: { [environments] in environments.label($0) })
        if destinations.count > 1 {
            items.append(ThreadMenuItem("new-thread-in-group", "New thread in group", children: destinations.map {
                ThreadMenuItem("new-thread-in-group:\($0.projectId.rawValue)", $0.projectLabel, detail: $0.environmentLabel)
            }))
        } else {
            items.append(ThreadMenuItem("new-thread-in-group", "New thread in group", disabled: destinations.isEmpty))
        }
        if h.section == .pinned || h.section == .active {
            items.append(h.section == .pinned ? ThreadMenuItem("unpin", "Unpin group") : ThreadMenuItem("pin", "Pin group"))
        }
        items.append(h.section == .settled ? ThreadMenuItem("unsettle", "Reopen group") : ThreadMenuItem("settle", "Settle group"))
        items[1].separatorBefore = true
        if h.section == .snoozed {
            items.append(ThreadMenuItem("unsnooze", "Wake group"))
        } else {
            let ms = nowMs
            let can = shown.allSatisfy { SidebarModel.canSnooze(presented($0), nowMs: ms) }
            var children = presets.map { ThreadMenuItem("snooze:\($0.id)", $0.label, detail: $0.whenLabel) }
            children.append(ThreadMenuItem("snooze:custom", "Custom…", separatorBefore: true))
            items.append(ThreadMenuItem("snooze", "Snooze group", disabled: !can, children: children))
        }
        items.append(ThreadMenuItem("edit-group", "Edit group", separatorBefore: true))
        items.append(ThreadMenuItem("ungroup", "Ungroup threads"))
        let point = event.map { view.convert($0.locationInWindow, from: nil) } ?? NSPoint(x: 0, y: view.bounds.maxY)
        ThemedItemContextMenu.show(items, in: view, at: point) { [weak self] choice in
            let only = destinations.first.map { "new-thread-in-group:\($0.projectId.rawValue)" } ?? choice
            self?.performGroup(choice == "new-thread-in-group" ? only : choice, h, all: all, shown: shown, presets: presets)
        }
    }

    private func performGroup(_ choice: String, _ h: SidebarGroupHeaderModel, all: [ThreadShell], shown: [ThreadShell], presets: [SnoozePreset]) {
        // `handleNewThread(projectRef, { group })` (Sidebar.tsx:4116-4119): a draft that joins the group when sent.
        if choice.hasPrefix("new-thread-in-group:") {
            let id = ProjectId(String(choice.dropFirst("new-thread-in-group:".count)))
            guard let project = snapshot?.projects.first(where: { $0.id == id }),
                  let group = ThreadGroupNewThread.sendGroup(all.first?.group, groupsEnabled: true, threads: all) else { return }
            threads.newThread(in: project, group: group)
            return
        }
        guard checkThreadOperations(all) else { return }
        let snoozeAll: @MainActor (Date) -> Void = { [weak self] wake in for t in shown { self?.snooze(t.id, until: wake) } }
        switch choice {
        // Last to first, so the members land in their order (useThreadActions.ts:1040-1052).
        case "pin": for t in shown.reversed() where t.pinnedAt == nil { pin(t.id) }
        case "unpin":
            let pinned = all.filter { $0.pinnedAt != nil }
            confirm("Unpin group \"\(h.name)\"?\nThis will move the group's threads out of your pinned section.") { [weak self] in
                for t in pinned { self?.unpin(t.id) }
            }
        case "settle": for t in shown where t.settledOverride != .settled { settle(t.id, navigates: false) }
        case "unsettle": for t in shown { unsettle(t.id) }
        case "unsnooze": for t in shown { unsnooze(t.id) }
        case "snooze:custom": requestCustomSnooze(then: snoozeAll)
        case "edit-group":
            guard let window else { return }
            ThreadGroupDialog.presentEdit(in: window, group: h.group, memberCount: all.count) { [weak self] group in
                if let group { self?.setGroup(all, group) }
            }
        case "ungroup":
            guard let window else { return }
            ThreadGroupDialog.presentDissolve(in: window) { [weak self] ok in if ok { self?.setGroup(all, nil) } }
        default:
            if let preset = presets.first(where: { "snooze:\($0.id)" == choice }) { snoozeAll(preset.snoozedUntil) }
        }
    }

    // MARK: Rename, delete, custom snooze, branch threads (Sidebar.tsx:3261-3290, 4650-4830)

    /// `commitThreadRename`: an empty title warns, an unchanged one does nothing.
    private func commitRename(_ id: ThreadId, title: String, original: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            toast("Thread title cannot be empty", nil, .warning)
            return
        }
        guard trimmed != original else { return }
        simple(id, ThreadCommands.rename(id.localId, title: trimmed), failure: "Failed to rename thread")
    }

    /// `requestCustomSnooze`: the custom snooze dialog; `then` runs with the chosen wake time.
    private func requestCustomSnooze(then: @escaping @MainActor (Date) -> Void) {
        guard let window else { return }
        var edit: (@MainActor () -> Void)?
        if let item = SettingsSearch.item("snooze-options"), let open = openSettingsItem { edit = { open(item) } }
        SidebarCustomSnoozeDialog.present(in: window, editOptions: edit) { wake in if let wake { then(wake) } }
    }

    /// "New thread on <branch>": the thread's worktree when it has one, else its branch on the local
    /// checkout, never from origin.
    private func newThreadOnBranch(_ thread: ThreadShell) {
        guard let project = snapshot?.projects.first(where: { $0.id == thread.projectId }) else { return }
        threads.newThread(in: project)
        threads.composer.updateDraft { d in
            d.branch = thread.branch
            d.worktreePath = thread.worktreePath
            d.envMode = thread.worktreePath == nil ? .local : .worktree
            d.startFromOrigin = false
        }
    }

    /// The thread menu's Delete: confirms when `confirmThreadDelete` is on (the default).
    private func confirmDelete(_ id: ThreadId) {
        guard let thread = shell(id) else { return }
        let run: @MainActor () -> Void = { [weak self] in
            Task { [weak self] in
                guard let self else { return }
                if case .failure(let error) = await self.deleteThread(id) { self.fail("Failed to delete thread", error) }
            }
        }
        guard ClientSettingsStore.shared.current.bool("confirmThreadDelete"), let window else { return run() }
        ConfirmCopy.present("Delete thread \"\(thread.title)\"?\nThis permanently clears conversation history for this thread.",
                            destructive: true, in: window) { yes in if yes { run() } }
    }

    private enum DeleteOutcome { case deleted, skipped, failure(Error) }

    /// `deleteThread` (useThreadActions.ts:440-640): offers to remove a worktree only this thread used,
    /// deletes, moves the open thread to the project's newest other thread, then removes the worktree.
    // ponytail: stops the provider only for the open thread (its projection holds the sessions); fetch the projection if a stale session lingers after deleting a running background thread
    private func deleteThread(_ id: ThreadId, deleting: Set<ThreadId> = []) async -> DeleteOutcome {
        guard let thread = shell(id), let env = id.environmentId else { return .skipped }
        let all = (snapshot?.threads ?? []).filter { $0.id.environmentId == env }
        // Side chats and subagents go with the thread, so a worktree only they share still counts as orphaned. A
        // partial shell may leave them out: the family read fills them in (useThreadActions.ts at 6347, #50209).
        let familyRead = thread.worktreePath != nil ? await environments.threadFamily(env, threadId: id) : nil
        let removed = SidebarModel.deletionCascade(all + (familyRead ?? []), roots: deleting.union([id]))
        let surviving = all.filter { $0.id == id || !removed.contains($0.id.localId) }
        let project = snapshot?.projects.first { $0.id == thread.projectId }
        let config = threads.composer.config(env)
        func orphaned(_ candidates: [ThreadShell]) async -> String? {
            guard let path = SidebarModel.orphanedWorktreePath(candidates, threadId: id,
                                                               projects: (snapshot?.projects ?? []).filter { $0.id.environmentId == env })
            else { return nil }
            guard environments.hasPartialShell(env) else { return path }
            // T3 67c3afbd58, orchestrationV2.ts:3494-3498: omitted children still own worktrees. A failed read keeps it.
            let owners = try? await environments.worktreeThreadIds(env, path: path)
            return owners?.contains(where: { !removed.contains($0.localId) }) == false ? path : nil
        }
        let orphan = await orphaned(surviving)
        let scratchRoot = config?.scratchWorkspaceRoot.map(SidebarModel.normalizeProjectPath)
        let isScratch = project.map { scratchRoot == SidebarModel.normalizeProjectPath($0.workspaceRoot) } ?? false
        var removeWorktree = false
        if let orphan, project != nil, !isScratch {
            let settings = ServerSettingsValues(config?.settings.raw ?? .null)
            let automatic = ProjectSettings.worktreeCleanup(settings, projectId: thread.projectId.localId.rawValue)["worktreeOnDelete"]?.boolValue ?? false
            if !automatic, let window {
                removeWorktree = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                    ConfirmCopy.present("This thread is the only one linked to this worktree:\n\(SidebarModel.worktreeDisplayName(orphan))\n\nDelete the worktree too?",
                                        destructive: true, in: window) { done.resume(returning: $0) }
                }
            }
        }
        if threads.openThreadId == id, SidebarModel.shellRuntime(thread) != nil {
            try? await threads.composer.stopSessions(thread)
        }
        let order = SidebarModel.SortOrder(rawValue: ClientSettingsStore.shared.current.string("sidebarThreadSortOrder")) ?? .updatedAt
        let fallback = SidebarModel.fallbackThreadAfterDelete(all, deleted: id, deleting: deleting, order: order)
        let wasOpen = routeThreadId == id
        // A partial shell may leave side chats out (useThreadActions.ts:470-486): read the family first.
        let family = thread.worktreePath != nil ? familyRead ?? all : await environments.threadFamily(env, threadId: id) ?? all
        do { try await environments.dispatch(id, ThreadCommands.delete(id.localId)) } catch { return .failure(error) }
        // The server deletes the side chats with the thread; their drafts and uploads go too (#29832, useThreadActions.ts:640-649).
        let sideChats = family.filter { $0.lineage.sideChat == true && $0.lineage.parentThreadId?.localId == id.localId }
        threads.composer.clearDrafts(threads: [id] + sideChats.map { $0.id.localId.scoped(to: env) })
        ledger.expireListPlacement(id.rawValue, archive: true)
        sidebar?.deselect([id])
        if wasOpen, routeThreadId == id {
            if let fallback { threads.open(fallback) } else { threads.newThread(in: project) }
        }
        guard removeWorktree, let orphan, let project else { return .deleted }
        // Another thread may have joined the worktree while the confirmation was open (#49599).
        var deleted = thread
        deleted.worktreePath = orphan
        let live = (snapshot?.threads ?? []).filter { $0.id.environmentId == env && $0.id != id && !removed.contains($0.id.localId) }
        guard await orphaned([deleted] + live) != nil else { return .deleted }
        do {
            _ = try await environments.request(env, "vcs.removeWorktree",
                                               .object(["cwd": .string(project.workspaceRoot), "path": .string(orphan), "force": .bool(true)]))
        } catch {
            let message = (error as? RPCClientError)?.typedError?.message ?? (error as? LocalizedError)?.errorDescription ?? "An error occurred."
            toast("Failed to delete worktree", "Could not remove \(SidebarModel.worktreeDisplayName(orphan)). \(message)", .error)
            return .deleted
        }
        do {
            _ = try await environments.request(env, VcsRPC.refreshStatus, VcsRPC.refreshStatusWithoutResult(cwd: project.workspaceRoot))
        } catch {
            fail("Worktree deleted, but Git status refresh failed", error)
        }
        return .deleted
    }

    // MARK: Multi-select (Sidebar.tsx:4242-4510)

    private func showSelectionMenu(event: NSEvent, view: NSView) {
        guard let sidebar else { return }
        // Only threads with a row now: selections can outlive their rows (settled paging, deletes elsewhere).
        let rowIds = Set(sidebar.shownItems.compactMap { if case .row(let r) = $0 { r.id } else { nil } })
        let selected = (snapshot?.threads ?? []).filter { sidebar.selectedThreadIds.contains($0.id) && rowIds.contains($0.id) }
        guard !selected.isEmpty else { return }
        let ms = nowMs
        let pinned = selected.filter { $0.pinnedAt != nil }
        let settling = selected.filter { $0.settledOverride != .settled }
        let regeneratable = selected.filter { $0.titleRegeneration == nil }
        let archivable = selected.filter { SidebarModel.runtimeCanArchive(SidebarModel.shellRuntime($0)) }
        // ponytail: a selection across machines snoozes with the first one's options; split per environment if users mix them
        let presets = SnoozePresets.resolve(now: Date(), presets: snoozeSettings(selected[0].id))
        let requests = PendingSubagentRequests.byThread(snapshot?.threads ?? [])
        // ponytail: every environment reads as supporting pins, snooze and title regeneration; gate per descriptor for old servers
        let items = ThreadActionMenu.bulkItems(count: selected.count, pinnedCount: pinned.count, settlingCount: settling.count,
                                               canSnooze: selected.allSatisfy { SidebarModel.canSnooze(SidebarThread($0, pendingSubagentRequest: requests[$0.id]), nowMs: ms) },
                                               titleSupportedCount: selected.count, titleActionableCount: regeneratable.count,
                                               canOperate: selected.allSatisfy { environments.canOperate($0.id.environmentId) },
                                               archivableCount: archivable.count, snoozePresets: presets,
                                               groups: selected.allSatisfy(groupsEnabled)
                                                   ? (anyGrouped: selected.contains { $0.group != nil },
                                                      joinable: ThreadGroups.joinable(groupedThreads, targets: selected)) : nil)
        ThemedItemContextMenu.show(items, in: view, at: view.convert(event.locationInWindow, from: nil)) { [weak self] choice in
            guard let self else { return }
            // 6316 Sidebar.tsx:2978-3095: the selection joins, leaves or makes a group in one go.
            switch choice {
            case "group": self.sidebar?.clearSelection(); self.addToGroup(selected); return
            case "ungroup": self.sidebar?.clearSelection(); self.setGroup(selected, nil); return
            default:
                if choice.hasPrefix("group:"), let target = ThreadGroups.listed(self.groupedThreads).first(where: { "group:\($0.id)" == choice }) {
                    self.sidebar?.clearSelection(); self.setGroup(selected, target); return
                }
            }
            self.performBulk(choice, selected: selected, pinned: pinned, settling: settling, regeneratable: regeneratable, presets: presets)
        }
    }

    private func performBulk(_ choice: String, selected: [ThreadShell], pinned: [ThreadShell], settling: [ThreadShell],
                             regeneratable: [ThreadShell], presets: [SnoozePreset]) {
        let ids = selected.map(\.id)
        if choice != "mark-unread", !checkThreadOperations(choice == "settle" ? settling : selected) { return }
        if choice.hasPrefix("snooze:") {
            let snoozeAll: @MainActor (Date) -> Void = { [weak self] wake in
                guard let self else { return }
                self.sidebar?.clearSelection()
                Task {
                    var done = 0
                    var failures: [Error] = []
                    for id in ids {
                        if let error = await self.performSnooze(id, until: wake, leaving: Set(ids), reportFailure: false) { failures.append(error) } else { done += 1 }
                    }
                    guard let first = failures.first else { return }
                    let n = failures.count
                    self.fail(done > 0 ? "Failed to snooze \(n) thread\(n == 1 ? "" : "s")" : "Failed to snooze threads", first)
                }
            }
            if choice == "snooze:custom" {
                requestCustomSnooze(then: snoozeAll)
            } else if let preset = presets.first(where: { "snooze:\($0.id)" == choice }) {
                snoozeAll(preset.snoozedUntil)
            }
            return
        }
        switch choice {
        case "unpin":
            for t in pinned { unpin(t.id) }
            sidebar?.clearSelection()
        case "settle":
            for t in settling where shell(t.id)?.settledOverride != .settled { settle(t.id) }
            sidebar?.clearSelection()
        case "unsettle":
            for t in selected where shell(t.id)?.settledOverride == .settled { unsettle(t.id) }
            sidebar?.clearSelection()
        case "archive":
            let archivable = selected.filter { SidebarModel.runtimeCanArchive(SidebarModel.shellRuntime($0)) }.map(\.id)
            let run: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                self.sidebar?.clearSelection()
                Task { await self.archiveAll(archivable) }
            }
            let n = archivable.count
            guard ClientSettingsStore.shared.current.bool("confirmThreadArchive") else { return run() }
            confirm("Archive \(n) thread\(n == 1 ? "" : "s")?", then: run)
        case "rewrite-title":
            for id in regeneratable.map(\.id) { rewriteTitle(id) }
            sidebar?.clearSelection()
        case "mark-unread":
            for id in ids { simple(id, ThreadCommands.markUnread(id.localId), failure: nil) }
            sidebar?.clearSelection()
        case "delete":
            let run: @MainActor () -> Void = { [weak self] in
                Task { [weak self] in
                    guard let self else { return }
                    var deleted = Set<ThreadId>()
                    var firstFailure: Error?
                    for id in ids {
                        switch await self.deleteThread(id, deleting: deleted.union([id])) {
                        case .deleted, .skipped: deleted.insert(id)
                        case .failure(let error): if firstFailure == nil { firstFailure = error }
                        }
                    }
                    if let firstFailure { self.fail("Failed to delete threads", firstFailure) }
                    self.sidebar?.deselect(Array(deleted))
                }
            }
            guard ClientSettingsStore.shared.current.bool("confirmThreadDelete"), let window else { return run() }
            let n = ids.count
            ConfirmCopy.present("Delete \(n) thread\(n == 1 ? "" : "s")?\nThis permanently clears conversation history for these threads.",
                                destructive: true, in: window) { yes in if yes { run() } }
        default: break
        }
    }

    private func copy(_ text: String, title: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toast(title, text, .success)
    }

    /// Electron's context menu template (apps/desktop/src/electron/ElectronMenu.ts:142-190): a separator
    /// before `separatorBefore` items, checkbox items for `checked`, submenus for children.
    static func nativeMenu(_ items: [ThreadMenuItem], choose: @escaping @MainActor (String) -> Void) -> NSMenu {
        NativeItemContextMenu.make(items, choose: choose)
    }

    // MARK: Add project (CommandPalette.tsx:2370-2516, 3228-3330)

    /// Add project opens the command palette's add-project flow (`openCommandPalette({open: "add-project"})`).
    var openAddProject: () -> Void = {}

    func addProject() { addProject(fromDraft: nil) }

    /// The draft whose project picker opened Add project; every other entry clears it, so a cancelled pick never
    /// moves the draft later (`openIntent.draftId`, CommandPalette.tsx at 5258, #42889).
    private var addProjectDraftId: String?
    func addProject(fromDraft draftId: String?) {
        addProjectDraftId = draftId
        openAddProject()
    }

    /// `handleAddProjectForEnvironment`: an existing project opens its latest unsettled thread or a
    /// draft; a new one is created with `project.create`, then a draft opens in it.
    func addProject(path: String, environmentId env: String) {
        let projects = (snapshot?.projects ?? []).filter { $0.id.environmentId == env }
        let draftId = addProjectDraftId
        addProjectDraftId = nil
        if let existing = ProjectCommands.existing(projects, workspaceRoot: path) {
            // Adding an archived project's folder again brings the project back (CommandPalette.tsx:2003-2010 at 4928).
            if existing.archivedAt != nil {
                Task { [weak self] in
                    do {
                        _ = try await self?.environments.request(env, "projects.mutate", ProjectOrganization.update(projectId: existing.id.localId.rawValue, archived: false))
                    } catch {
                        self?.fail("Failed to unarchive project", error)
                    }
                }
            }
            if let draftId, threads.moveDraft(draftId, toAdded: existing) { return }
            let latest = (snapshot?.threads ?? []).filter { $0.projectId == existing.id }
                .max { SidebarModel.getThreadSortTimestamp($0, .updatedAt) < SidebarModel.getThreadSortTimestamp($1, .updatedAt) }
            if let latest, latest.settledOverride != .settled { threads.open(latest.id) } else { threads.newThread(in: existing) }
            return
        }
        let projectId = ProjectId(UUID().uuidString.lowercased())
        Task {
            do {
                let result = try await environments.request(env, "projects.mutate", ProjectCommands.create(projectId: projectId, workspaceRoot: path))
                let created = EnvironmentScope.scope(try result.decode(as: ProjectShell.self), env)
                if let draftId, threads.moveDraft(draftId, toAdded: created) { return }
                threads.newThread(in: created)
            } catch {
                fail("Failed to add project", error)
            }
        }
    }

    /// Folders dropped on the sidebar open as projects, one at a time so the last one stays open
    /// (T3 4928 sidebar/SidebarFolderDrop.tsx:36-81, 103-121).
    /// They open on this computer's server (#38722, useOpenLocalWorkspace.ts and primaryEnvironment.ts
    /// `localEnvironmentIdAtom`). Here that is always the primary: CandyWrapper has no setting that turns the local
    /// environment off while another connection shares its T3 home.
    func addDroppedFolders(_ folders: [URL], otherFiles: Int) {
        if otherFiles > 0 { toast("Only folders can be added as projects", "Drop files on a thread to attach them.", .info) }
        guard !folders.isEmpty else { return }
        guard let env = environments.primaryId else {
            toast("This computer's server is not connected yet", "Try again when it connects.", .error)
            return
        }
        for folder in folders { addProject(path: folder.path, environmentId: env) }
    }

    // MARK: Pull Requests and Usage

    enum UtilityPage { case pullRequests, issues, usage, workflows }

    /// The sidebar offers Issues once a connected server can list them (SidebarChrome.tsx:296).
    func syncIssuesEntry() { sidebar?.showsIssues = issuesSupported }


    /// Settings floats over the current utility page; only a floating Usage gives way.
    func prepareForSettings() {
        recordUsageModalClose = false
        usageModal?.close(animated: false)
    }

    /// A usage limit row opens Usage on Limits (#54608).
    func openUsageOnLimits() {
        usage.openOnLimits()
        openUtilityPage(.usage)
    }

    /// Pull Requests and Issues replace the thread panel; Usage floats above the current route.
    func openUtilityPage(_ page: UtilityPage) {
        guard let layout, let sidebar else { return }
        closeSettings()
        if page == .usage, let window {
            if usageModal != nil { return }
            // Usage floats over the route that opened it, including Pull Requests.
            usage.page.header.isRouteModal = true
            recordUsageModalClose = true
            let host = AppRouteModalView.present(label: "Usage", content: usage.page, in: window)
            usageModal = host
            usage.page.header.close.action = { [weak host] in host?.close() }
            host.onDismiss = { [weak self] in
                guard let self else { return }
                self.usageStorage?.didHide()
                self.usageStorage = nil
                self.usageModal = nil
                self.navigationGeneration += 1
                if self.recordUsageModalClose { self.onRouteChange?() }
            }
            usage.didShow()
            navigationGeneration += 1
            onRouteChange?()
            return
        }
        if let usageModal { recordUsageModalClose = false; usageModal.close(animated: false) }
        let view: NSView = page == .issues ? issuesPage.container : page == .workflows ? workflowsPage.page : pullRequestsPage.container
        if utilityKind == .pullRequests && page != .pullRequests { pullRequestsPage.didHide() }
        if utilityKind == .issues && page != .issues { issuesPage.didHide() }
        if utilityKind == .workflows && page != .workflows { workflowsPage.didHide(); restoreSidebarAfterWorkflows() }
        // Workflows takes the sidebar's width while it shows and gives it back on leaving (WorkflowsPage.tsx:134-142).
        if page == .workflows && utilityKind != .workflows && layout.isOpen {
            workflowsClosedSidebar = true
            layout.setOpen(false)
        }
        utilityPage?.removeFromSuperview()
        threads.panel.removeFromSuperview()
        layout.mainContent = view
        utilityPage = view
        utilityKind = page
        setBandAccessories(view)
        // Clears the active row and draft while the page shows.
        sidebar.isOnUtilityPage = true
        sidebar.selectedNavPage = switch page {
        case .pullRequests: .pullRequests
        case .issues: .issues
        // Automations opens scheduled tasks; Workflows is its own page with no nav row, so neither lights.
        case .workflows, .usage: nil
        }
        if page == .pullRequests {
            pullRequestsPage.didShow()
            window?.makeFirstResponder(pullRequestsPage.container)
        }
        if page == .issues {
            issuesPage.didShow()
            window?.makeFirstResponder(issuesPage.container)
        }
        if page == .workflows {
            workflowsPage.didShow()
            window?.makeFirstResponder(workflowsPage.page)
        }
        onRouteChange?()
    }

    /// Redesign's tab band shows a page's own title and controls while it shows (`DitherBandPage`), and the thread's
    /// breadcrumb and header pills again once the thread panel is back.
    private func setBandAccessories(_ page: NSView?) {
        guard let strip = layout?.tabStrip else { return }
        if let band = page as? DitherBandPage {
            strip.leadingAccessory = band.bandLeading
            strip.trailingAccessory = band.bandTrailing
            // The thread's open right panel moved the strip's controls into its card and cut the title short at a sheet.
            // The page has no such card; the thread panel's next layout sets these again.
            strip.accessoryShift = .zero
            strip.sheetStart = nil
            strip.passThrough = nil
            threads.panel.needsLayout = true
        } else {
            strip.leadingAccessory = threads.linkedThreads.bandTitle ?? threads.panel.titlePill
            strip.trailingAccessory = threads.panel.header.pill
        }
    }

    /// Back (`navigateToMainApp`): the thread panel returns as it was. `record` false leaves the route
    /// history to the navigation that follows.
    /// Set while Workflows has the sidebar closed that was open when it showed.
    private var workflowsClosedSidebar = false

    private func restoreSidebarAfterWorkflows() {
        guard workflowsClosedSidebar else { return }
        workflowsClosedSidebar = false
        layout?.setOpen(true)
    }

    func closeUtilityPage(record: Bool = true, byKeyboard: Bool = false) {
        if let usageModal { recordUsageModalClose = record; usageModal.close(animated: record, byKeyboard: byKeyboard); return }
        guard let layout, let page = utilityPage else { return }
        if utilityKind == .pullRequests { pullRequestsPage.didHide() }
        if utilityKind == .issues { issuesPage.didHide() }
        if utilityKind == .workflows { workflowsPage.didHide(); restoreSidebarAfterWorkflows() }
        page.removeFromSuperview()
        utilityPage = nil
        utilityKind = nil
        layout.mainContent = threads.panel
        setBandAccessories(nil)
        sidebar?.isOnUtilityPage = false
        sidebar?.selectedNavPage = nil
        sidebar?.state.activeThreadId = threads.openThreadId
        threads.composer.syncSidebarDrafts()
        threads.focusComposerOnReturn()
        if record { onRouteChange?() }
    }

    /// Runs a navigation to a thread or draft; from a utility page the page closes first and the
    /// history gets one entry, the destination.
    private func leavingUtilityPage(_ navigate: () -> Void) {
        guard usageModal != nil || utilityPage != nil else { return navigate() }
        closeUtilityPage(record: false)
        navigate()
        onRouteChange?()
    }

    /// Escape on Usage or Pull Requests (`useNavigateBack`): history back, else the thread view.
    private func goBack() {
        if !historyBack() { closeUtilityPage() }
    }
}

