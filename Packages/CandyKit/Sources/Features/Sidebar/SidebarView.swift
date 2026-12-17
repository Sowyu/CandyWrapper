import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// What the sidebar asks the app to do. Server commands live in the app; the sidebar only calls these.
@MainActor
public struct SidebarActions {
    public var openThread: (ThreadId) -> Void = { _ in }
    public var settle: (ThreadId) -> Void = { _ in }
    public var unsettle: (ThreadId) -> Void = { _ in }
    public var snooze: (ThreadId, NSView) -> Void = { _, _ in }
    public var unsnooze: (ThreadId) -> Void = { _ in }
    public var unpin: (ThreadId) -> Void = { _ in }
    /// A row's Woke pill was clicked (`useAcknowledgeThreadWoke`).
    public var acknowledgeWake: (ThreadId) -> Void = { _ in }
    /// A row's pull request badge was clicked.
    public var openPullRequest: (ThreadId) -> Void = { _ in }
    /// A pull request row in the badge's hover list: open the thread and that pull request in its panel
    /// (`handlePrClick` with a target URL, Sidebar.tsx:1557-1567).
    public var openPullRequestURL: (ThreadId, String) -> Void = { _, _ in }
    /// The issue badge: open the thread with its pull requests and issues tab (T3 4928 SidebarThreadRow.tsx:1118-1121).
    public var openLinkedItems: (ThreadId) -> Void = { _ in }
    /// Right click on a thread row: the row view and the event, for the native menu.
    public var contextMenu: (ThreadId, NSEvent, NSView) -> Void = { _, _, _ in }
    /// Right click on a search result: the thread's menu for that thread alone, without Rename
    /// (Sidebar.tsx `handleSearchResultContextMenu` at 5258, #31545).
    public var searchResultMenu: (ThreadId, NSEvent, NSView) -> Void = { _, _, _ in }
    /// Dither's row hover group: pin, archive, and ⋯, which opens the thread menu under the given button.
    public var pin: (ThreadId) -> Void = { _ in }
    public var archive: (ThreadId) -> Void = { _ in }
    public var moreMenu: (ThreadId, NSView) -> Void = { _, _ in }
    /// A thread group heading's menu (6316 SidebarThreadGroup.tsx:462-568): right click passes the event, the ⋯ button
    /// passes nil and itself as the view.
    public var groupMenu: (SidebarGroupHeaderModel, NSEvent?, NSView) -> Void = { _, _, _ in }
    /// The undo notice's button (`undoLatestThreadAction`).
    public var undo: () -> Void = {}
    /// The footer's Back on a utility page (SidebarChrome.tsx:203-210).
    public var back: () -> Void = {}
    /// The brand, a link to "/" (SidebarChrome.tsx:110-123): the index route's draft landing.
    public var goHome: () -> Void = {}
    public var toggleSidebar: () -> Void = {}
    /// `orchestration.searchThreads {query}`; nil when the request failed or there is no connection, which
    /// leaves title search on its own (threadSearch.ts:58-62).
    public var searchThreads: (String) async -> [ThreadSearchMatch]? = { _ in nil }
    public var clearShellSearch: () -> Void = {}
    public var demandOlderSettled: (Int, Set<ProjectId>?) -> Void = { _, _ in }
    /// Opens a new-thread draft (`/draft/$draftId`, Sidebar.tsx:3188-3201).
    public var openDraft: (String) -> Void = { _ in }
    /// `discardComposerDraft` from a draft row's x.
    public var discardDraft: (String) -> Void = { _ in }
    /// The scope popup's settings button and context menu (`/projects/$projectKey`), with the group key.
    public var openProjectSettings: (String) -> Void = { _ in }
    /// `canPinProjectGroup` (useProjectGroupUpdate.ts at 4928): every member's server has `projectOrganization` and
    /// this connection may change it.
    public var canPinProject: (SidebarModel.ProjectGroup) -> Bool = { _ in false }
    /// Pins or unpins every member of a project group (`setProjectGroupPinned`).
    public var setProjectPinned: (SidebarModel.ProjectGroup, Bool) -> Void = { _, _ in }
    public var addProject: () -> Void = {}
    public var newThread: () -> Void = {}
    public var newThreadInProject: (ProjectShell) -> Void = { _ in }
    public var openSettings: () -> Void = {}
    public var openPullRequests: () -> Void = {}
    /// The Issues page (4928 SidebarChrome.tsx:250-253).
    public var openIssues: () -> Void = {}
    public var openUsage: () -> Void = {}
    /// Dither's nav row: Settings, Scheduled tasks.
    public var openAutomations: () -> Void = {}
    /// Files dropped on a thread row (`handleThreadFileDrop`): open the thread and attach them there.
    public var dropFiles: (ThreadId, [URL]) -> Void = { _, _ in }
    /// Folders dropped outside the rows, to add as projects on this computer's server, and how many plain files came
    /// with them (T3 4928 sidebar/SidebarFolderDrop.tsx:30-123).
    public var dropFolders: ([URL], Int) -> Void = { _, _ in }
    /// The inline rename committed: thread, typed title, title before (`commitThreadRename`).
    public var rename: (ThreadId, String, String) -> Void = { _, _, _ in }
    /// The hover card's provider row and handoff line, from the environment's provider list: the glyph's
    /// driver, the model label (with the instance name when instances need telling apart) and the names of
    /// earlier providers. Nil when the provider is unknown.
    /// The accent is set only when the instance shows a badge (`showInstanceBadge && accentColor`).
    public var hoverProvider: (ThreadShell) -> (driver: String, label: String, handedOffFrom: [String], accent: String?)? = { _ in nil }
    /// The branch a checkout (environment, cwd) is on now, from its VCS status; nil until known. The app starts
    /// watching the checkout on the first ask and calls `checkoutBranchChanged()` when it learns more.
    public var checkoutBranch: (_ environmentId: String, _ cwd: String) -> String? = { _, _ in nil }
    public init() {}
}

/// The thread sidebar's content (`ThreadSidebar`, Sidebar.tsx:4960-5581): the titlebar row with the brand,
/// the fixed search header, the virtualized thread list and the utility footer. It goes inside
/// `SidebarContainerView.content`.
public final class SidebarContentView: DSView {
    public let list = SidebarListView()
    public let scrollArea: ScrollAreaView
    public let trigger = SidebarTriggerView()
    let backdrop = StageBackdropView()
    private let environmentPill = BadgeView("Nightly", variant: .secondary, size: .sm)
    let brand = SidebarBrandView()
    let search = SidebarSearchFieldView()
    /// The project scope trigger: T3 5258's folder button "Projects" (Sidebar.tsx:3136-3171, #33057). Redesign keeps
    /// its filter glyph beside its own Add project button.
    let filterButton = SidebarContentView.headerButton(.folder, "Projects")
    let addProjectButton = SidebarContentView.headerButton(.folderPlus, "Add project")
    let newThreadButton = SidebarContentView.headerButton(.squarePen, "New thread")
    /// Where the footer starts, from the last layout.
    private var footerTopY: CGFloat = .greatestFiniteMagnitude
    /// The footer's empty space drags the window, and its controls keep their clicks (6316 SidebarChrome.tsx:345,
    /// #54980 `drag-region`). A press there reaches this view only when no control took it.
    public override func mouseDown(with event: NSEvent) {
        if let window, convert(event.locationInWindow, from: nil).y >= footerTopY { window.performDrag(with: event); return }
        super.mouseDown(with: event)
    }
    let settingsButton = SidebarContentView.footerButton(.settings, "Settings")
    let pullRequestsButton = SidebarContentView.footerButton(.gitPullRequestArrow, "Pull Requests")
    let usageButton = SidebarContentView.footerButton(.chartNoAxesColumn, "Usage")
    /// Issues, beside Pull requests, once a server has the `issues` capability (SidebarChrome.tsx:296-302).
    let issuesButton = SidebarContentView.footerButton(.circleDot, "Issues")
    let issuesNavRow = SidebarNavRowView(.circleDot, "Issues")
    /// Dither (after Capy): nav rows under the search field.
    let navRows = [SidebarNavRowView(.squarePen, "New thread"), SidebarNavRowView(.gitPullRequestArrow, "Pull requests"),
                   // Named for the page it opens, Settings > Scheduled tasks (round-1 review X6, 2026-11-26: "Automations"
                   // against the page's title).
                   SidebarNavRowView(.calendarClock, "Scheduled tasks"), SidebarNavRowView(.settings, "Settings")]
    /// Dither (after Capy): the account row, a pill floating at the foot of the sidebar.
    public let accountRow = SidebarAccountRowView()
    /// Dither: Capy's "Threads" section label between the nav rows and the list.
    let navSection = LabelView("Threads", font: SB.font(12), color: SB.c(\.sidebarMutedForeground))
    let backButton = SidebarMenuButtonView("Back", icon: .arrowLeft)
    let undoNotice = SidebarUndoNoticeView()
    /// `SidebarProviderUpdatePill` between the undo notice and the utility buttons.
    public let providerUpdatePill = SidebarProviderUpdatePillView()
    /// `SidebarUpdatePill` at the end of the utility row (SidebarChrome.tsx:234). T3 renders it only in the
    /// desktop app (SidebarUpdatePill.tsx:111-113); hidden until the app shows it.
    public let updatePill = SidebarUpdatePillView()
    private var ditherPillWidth: CGFloat = 28
    /// `SidebarHostPressureWarning` after the update pill (SidebarChrome.tsx:327-329 at 6316); hidden while no
    /// connected machine is stalling. Set its machines with `update`.
    public let hostPressureButton = SidebarHostPressureButton()

    public var actions = SidebarActions() { didSet { wireActions() } }
    public private(set) var snapshot: ShellSnapshot?
    public var state = SidebarListState() {
        didSet {
            // Inline, so the fix-up does not run this observer again.
            if isOnUtilityPage { state.activeThreadId = nil; state.activeDraftId = nil }
            if state.activeThreadId != oldValue.activeThreadId, !resolvingRoute {
                routeThreadId = state.activeThreadId
                state.activeThreadId = listedRowId(for: routeThreadId)
            }
            if state.hiddenThreadTags != oldValue.hiddenThreadTags { refreshListSnapshot() }
            if state != oldValue { rebuild(animated: true) }
        }
    }
    /// The thread the route opened. `state.activeThreadId` holds the row standing for it: a subagent, side chat or
    /// task delegated from a listed parent selects its nearest listed ancestor (#37500, threadShell.ts:74-110).
    private var routeThreadId: ThreadId?
    private var resolvingRoute = false

    private func listedRowId(for id: ThreadId?) -> ThreadId? {
        guard let id, let threads = snapshot?.threads else { return id }
        return SidebarModel.resolveListedAncestorThreadId(id, threads: threads)
    }

    /// The snapshot the list draws: `snapshot` without the threads a hidden tag hides (`SidebarModel.hidesForTags`).
    private var listSnapshot: ShellSnapshot?

    private func refreshListSnapshot() {
        let tags = state.hiddenThreadTags
        let hides: (ThreadShell) -> Bool = { SidebarModel.hidesForTags($0, hiddenTags: tags) }
        guard var s = snapshot, !tags.isEmpty, s.threads.contains(where: hides) else { listSnapshot = snapshot; return }
        s.threads.removeAll(where: hides)
        listSnapshot = s
    }
    /// Where the shelves' expansion persists, as T3's `t3code:sidebar:*-expanded` localStorage keys
    /// (Sidebar.tsx:297-301). Nil in tests and previews; the app sets it once, which restores them.
    public var shelfDefaults: UserDefaults? {
        didSet {
            guard let d = shelfDefaults else { return }
            state.settledExpanded = d.bool(forKey: Self.settledExpandedKey)
            state.snoozedExpanded = d.bool(forKey: Self.snoozedExpandedKey)
            state.workingExpanded = d.bool(forKey: Self.workingExpandedKey)
        }
    }
    static let settledExpandedKey = "sidebar.settledExpanded"
    static let snoozedExpandedKey = "sidebar.snoozedExpanded"
    static let workingExpandedKey = "sidebar.workingExpanded"

    static let collapsedProjectsKey = "sidebar.dither.collapsedProjects"
    static let toggledGroupsKey = "sidebar.toggledThreadGroups"

    /// A Dither section dropped before `before` (nil: the end). The order on screen becomes the stored manual order,
    /// and the setting turns to Manual, as T3 only drags projects in Manual (LegacySidebar.tsx:3330-3346).
    func moveProjectGroup(_ key: String, before: String?) {
        guard let snapshot else { return }
        let groups = SidebarModel.buildProjectGroups(snapshot.projects, grouping: state.grouping, preferredEnvironmentId: state.environments.primaryId)
        let shown = SidebarModel.sortProjectGroups(groups, projects: snapshot.projects, threads: snapshot.threads,
                                                   order: state.projectSortOrder, preferred: state.projectOrder)
        let order = SidebarModel.movingProjectGroup(key, before: before, groups: shown, projects: snapshot.projects, preferred: state.projectOrder)
        SidebarProjectOrder.stored = order
        let wasManual = state.projectSortOrder == .manual
        var next = state
        next.projectOrder = order
        next.projectSortOrder = .manual
        state = next
        if !wasManual { ClientSettingsStore.shared.update(["sidebarProjectSortOrder": .string("manual")]) }
    }

    func toggleShelf(_ shelf: SidebarShelf) {
        switch shelf {
        case .settled: state.settledExpanded.toggle(); state.settledVisibleCount = SidebarListBuilder.settledInitialCount
        case .snoozed: state.snoozedExpanded.toggle()
        case .working: state.workingExpanded.toggle()
        }
        saveShelves()
    }

    private func saveShelves() {
        guard let d = shelfDefaults else { return }
        d.set(state.settledExpanded, forKey: Self.settledExpandedKey)
        d.set(state.snoozedExpanded, forKey: Self.snoozedExpandedKey)
        d.set(state.workingExpanded, forKey: Self.workingExpandedKey)
    }

    /// Traffic lights: the brand and toggle sit after `--workspace-controls-left` (90px) on windowed macOS.
    public var windowedMac = true { didSet { needsLayout = true } }
    public var stage: SidebarStage = .nightly { didSet { applyStage() } }
    /// The items the sidebar shows, in builder order: what Settle's forward navigation and the menus walk.
    public var shownItems: [SidebarItem] { list.items }
    public var showsPullRequests = true { didSet { needsLayout = true } }
    /// `useIssuesSupported`: some connected server has the `issues` capability.
    public var showsIssues = false { didSet { if showsIssues != oldValue { needsLayout = true } } }
    /// On Pull Requests or Usage the footer shows only Back (`isSidebarUtilityPage`).
    /// Those pages have no route thread or draft, so no row is active (Sidebar.tsx:2490-2494), whoever sets one.
    public var isOnUtilityPage = false { didSet { if isOnUtilityPage { clearActiveRows() }; needsLayout = true } }
    /// The Redesign nav row whose page shows, drawn selected.
    public enum NavPage: Sendable { case pullRequests, issues, automations }
    public var selectedNavPage: NavPage? {
        didSet {
            navRows[1].isSelected = selectedNavPage == .pullRequests
            issuesNavRow.isSelected = selectedNavPage == .issues
            navRows[2].isSelected = selectedNavPage == .automations
        }
    }

    private func clearActiveRows() {
        if state.activeThreadId != nil { state.activeThreadId = nil }
        if state.activeDraftId != nil { state.activeDraftId = nil }
    }
    /// "Settled 2 threads," with its undo button; nil hides the notice.
    public var undoNoticeText: String? {
        didSet {
            undoNotice.text = undoNoticeText ?? ""
            undoNotice.isHidden = undoNoticeText == nil
            needsLayout = true
        }
    }
    /// The undo button's label, `⌘Z to undo` when `thread.undo` has a shortcut.
    public var undoShortcut: String? = "⌘Z" { didSet { undoNotice.shortcut = undoShortcut } }
    /// The clock, injectable for tests and previews.
    public var now: () -> Date = Date.init


    /// The scope trigger shows the scoped project's favicon in place of the folder (SidebarThreadHeader.tsx:5).
    let filterMonogram = ProjectMonogramView()
    /// Where the project scope persists, as T3's persisted UI store does. Nil in tests and previews.
    public var scopeDefaults: UserDefaults? {
        didSet {
            let saved = scopeDefaults?.stringArray(forKey: Self.scopeDefaultsKey)
                ?? scopeDefaults?.string(forKey: "sidebar.projectScopeKey").map { [$0] } ?? []
            state.projectScopeKeys = SidebarListState.normalizedScopeKeys(saved)
        }
    }
    static let scopeDefaultsKey = "sidebar.projectScopeKeys"
    private var scopePopup: OpenPopup?
    /// Redesign's Settled "when" picker.
    private var rangePopup: OpenPopup?

    /// The search field's text. Searching starts at one non-blank character (Sidebar.tsx:2896).
    public private(set) var searchQuery = ""
    public var isSearching: Bool { !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// `activeSearchResultIndex`.
    public private(set) var searchHighlight = 0
    private var searchMatches: [ThreadSearchMatch] = []
    private var searchPending = false
    private var searchFailed = false
    private(set) var searchTask: Task<Void, Never>?
    /// The wait for a settled query before the server search. Tests replace it to skip the real clock.
    var searchDebounce: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(SidebarModel.threadSearchDebounceMs)) }
    private var searchOrderKey = ""
    /// The open draft as it was when it opened (`frozenActive`, Sidebar.tsx:972-995).
    private var frozenDraft: (id: String?, draft: SidebarDraft?) = (nil, nil)

    public override init(frame frameRect: NSRect) {
        scrollArea = ScrollAreaView(documentView: list, scrollFade: true)
        super.init(frame: frameRect)
        scrollArea.fadeSize = 12
        scrollArea.hideScrollbars = true
        addSubview(backdrop)
        addSubview(environmentPill)
        ClientSettingsStore.shared.observe { [weak self] keys in
            if keys.contains("environmentIdentificationMode") { self?.applyStage() }
            if keys.contains("hiddenNavigationEntries") { self?.needsLayout = true }
        }
        addSubview(scrollArea)
        addSubview(brand)
        addSubview(trigger)
        undoNotice.isHidden = true
        undoNotice.shortcut = undoShortcut
        backButton.isHidden = true
        for v in [search, filterButton, addProjectButton, newThreadButton, settingsButton, pullRequestsButton, issuesButton, usageButton,
                  backButton, undoNotice, providerUpdatePill, updatePill] as [NSView] {
            addSubview(v)
        }
        providerUpdatePill.onVisibilityChange = { [weak self] in self?.needsLayout = true }
        updatePill.onCapsuleLayoutChange = { [weak self] in self?.needsLayout = true }
        list.registerForDraggedTypes([.fileURL, .sidebarThreads])
        list.onVisibleRowsChange = { [weak self] in self?.scheduleLabelTimer() }
        list.onToggleShelf = { [weak self] in self?.toggleShelf($0) }
        list.onNewProjectThread = { [weak self] key in
            guard let self, let group = SidebarListBuilder.projectScopeGroups(snapshot: self.snapshot).first(where: { $0.key == key }) else { return }
            // #41554: a grouped project starts on the viewed thread's machine (Sidebar.tsx:1269-1280 at 5258).
            let viewed = self.state.activeThreadId.flatMap { id in self.snapshot?.threads.first { $0.id == id }?.projectId }
            self.actions.newThreadInProject(SidebarModel.pickerTarget(group, preferred: viewed))
        }
        // Sidebar.tsx:1194-1221 (3814).
        list.onProjectMenu = { [weak self] key, event, view in
            guard let self, let group = SidebarListBuilder.projectScopeGroups(snapshot: self.snapshot).first(where: { $0.key == key }) else { return }
            let project = group.representative
            // Pin or Unpin sits before Project settings where the servers keep pins (Sidebar.tsx:1274-1285 at 4928).
            let pin = self.actions.canPinProject(group)
                ? [group.pinned ? MenuItem("Unpin project", icon: .pinOff) { [weak self] in self?.actions.setProjectPinned(group, false) }
                                : MenuItem("Pin project", icon: .pin) { [weak self] in self?.actions.setProjectPinned(group, true) }]
                : []
            let items = [
                MenuItem("New thread") { [weak self] in self?.actions.newThreadInProject(project) },
                MenuItem("Copy path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(project.workspaceRoot, forType: .string)
                },
            ] + pin + [
                MenuItem("Project settings", icon: .settings) { [weak self] in self?.actions.openProjectSettings(key) },
            ]
            MenuPopupView.showContextMenu(items, in: view, at: view.convert(event.locationInWindow, from: nil))
        }
        list.onToggleProject = { [weak self] key in
            guard let self else { return }
            if self.state.collapsedProjects.remove(key) == nil { self.state.collapsedProjects.insert(key) }
            UserDefaults.standard.set(self.state.collapsedProjects.sorted(),
                                      forKey: Self.collapsedProjectsKey)
        }
        state.collapsedProjects = Set(UserDefaults.standard.stringArray(forKey: Self.collapsedProjectsKey) ?? [])
        // T3's `t3code:sidebar:collapsed-groups` (SidebarThreadGroup.tsx:142-176): keys toggled away from how their
        // section starts, newest last, at most 200.
        list.onToggleGroup = { [weak self] h in
            guard let self else { return }
            let toggled = ThreadGroups.toggle(UserDefaults.standard.stringArray(forKey: Self.toggledGroupsKey) ?? [], h.section, h.groupId)
            UserDefaults.standard.set(toggled, forKey: Self.toggledGroupsKey)
            self.state.toggledGroupKeys = Set(toggled)
        }
        list.onGroupMenu = { [weak self] h, event, view in self?.actions.groupMenu(h, event, view) }
        state.toggledGroupKeys = Set(UserDefaults.standard.stringArray(forKey: Self.toggledGroupsKey) ?? [])
        state.projectOrder = SidebarProjectOrder.stored
        list.projectSectionKey = { [weak self] id in
            guard let self, let snapshot = self.snapshot, let thread = snapshot.threads.first(where: { $0.id == id }) else { return nil }
            let groups = SidebarModel.buildProjectGroups(snapshot.projects, grouping: self.state.grouping, preferredEnvironmentId: self.state.environments.primaryId)
            return groups.first { $0.memberProjectIds.contains(thread.projectId) }?.key ?? "project:\(thread.projectId.rawValue)"
        }
        list.onGroupDrop = { [weak self] key, before in self?.moveProjectGroup(key, before: before) }
        list.sortContextProvider = { [weak self] in
            guard let self else { return SidebarSortPlanner.Context() }
            let shelves = self.snapshot.map { SidebarListBuilder.Context(snapshot: $0, state: self.state, nowMs: self.nowMs).shelves }
            let timeOrdered = self.state.workingShelfEnabled && !self.state.usesProjectFolders
            // Only a list with groups has a thread that can leave one in place.
            let grouped = timeOrdered && !self.state.threadGroupEnvironments.isEmpty
            return SidebarSortPlanner.Context(settledExpanded: self.state.settledExpanded, settledVisibleCount: self.state.settledVisibleCount,
                                              routeThreadId: self.state.activeThreadId, snoozedCount: shelves?.snoozed.count ?? 0,
                                              activeTimeOrdered: timeOrdered,
                                              activeTimeOrder: grouped ? shelves?.active.map(\.id) ?? [] : [])
        }
        list.onShowMore = { [weak self] in self?.state.settledVisibleCount += SidebarListBuilder.settledPageCount }
        list.onShowAnyTime = { [weak self] in self?.setSettledRange(.any) }
        list.onSettledRange = { [weak self] anchor in self?.toggleSettledRangePicker(anchor) }
        list.onHighlightSearchResult = { [weak self] i in self?.setSearchHighlight(i, scroll: false) }
        list.onSearchResultMenu = { [weak self] id, event, view in self?.actions.searchResultMenu(id, event, view) }
        list.onOpenSearchResult = { [weak self] id in self?.selectSearchResult(id) }
        filterButton.addSubview(filterMonogram)
        filterMonogram.isHidden = true
        search.onChange = { [weak self] in self?.setSearchQuery($0) }
        search.onCommand = { [weak self] in self?.searchCommand($0) ?? false }
        reloadSearchHistory()
        search.onClearHistory = { [weak self] in self?.storeSearchHistory([]) }
        search.onClear = { [weak self] in self?.rememberSearch() }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Threads")
        applyStage()
        wireActions()
        // Project grouping follows the client settings everywhere projects are grouped.
        applyClientSettings(ClientSettingsStore.shared.current)
        clientSettingsObserver = ClientSettingsStore.shared.observe { [weak self] keys in
            guard !keys.isDisjoint(with: Self.listSettingKeys) else { return }
            self?.applyClientSettings(ClientSettingsStore.shared.current)
        }
    }

    private var clientSettingsObserver: Int?
    /// The client settings `applyClientSettings` reads; a change to any of them redraws the list.
    static let listSettingKeys: Set<String> = ["sidebarProjectGroupingMode", "sidebarProjectGroupingOverrides", "boringSidebarEnabled",
                                                "boringSidebarMultilineRows", "sidebarWorkingShelfEnabled", "sidebarProjectSortOrder",
                                                "redesignSidebarRows", "sidebarThreadGroupTint", "sidebarRowLayout"]

    /// `selectProjectGroupingSettings`.
    static func projectGrouping(_ c: ClientSettings) -> SidebarModel.ProjectGrouping {
        let overrides = (c["sidebarProjectGroupingOverrides"].objectValue ?? [:]).compactMapValues {
            $0.stringValue.flatMap(SidebarModel.ProjectGroupingMode.init(rawValue:))
        }
        return SidebarModel.ProjectGrouping(mode: SidebarModel.ProjectGroupingMode(rawValue: c.string("sidebarProjectGroupingMode")) ?? .repository,
                                            overrides: overrides)
    }

    private func applyClientSettings(_ c: ClientSettings) {
        let grouping = Self.projectGrouping(c)
        SidebarModel.ProjectGrouping.current = grouping
        if state.grouping != grouping { state.grouping = grouping }
        state.boringSidebarEnabled = c.bool("boringSidebarEnabled")
        state.boringSidebarMultilineRows = c.bool("boringSidebarMultilineRows")
        state.redesignOneLineRows = c.string("redesignSidebarRows") == "one"
        state.groupTint = c.bool("sidebarThreadGroupTint")
        let rowLayout = SidebarRowLayouts.resolve(SidebarRowLayouts.stored(c["sidebarRowLayout"]))
        if state.rowLayout != rowLayout { state.rowLayout = rowLayout; needsLayout = true }
        let working = c.bool("sidebarWorkingShelfEnabled")
        if state.workingShelfEnabled != working {
            // Off resets the tracker; on starts from a fresh baseline (`inboxReturns.observe(null)`).
            state.inboxReturns = working ? SidebarInboxReturnTracker() : nil
            state.workingShelfEnabled = working
        }
        let order = SidebarProjectOrder.sortOrder
        if state.projectSortOrder != order { state.projectSortOrder = order }
    }

    static func headerButton(_ icon: IconName, _ label: String) -> SidebarMenuButtonView {
        let b = SidebarMenuButtonView("", icon: icon, size: .icon)
        b.setAccessibilityLabel(label)
        b.setTooltip(label)
        return b
    }

    static func footerButton(_ icon: IconName, _ label: String) -> SidebarMenuButtonView { headerButton(icon, label) }

    private func applyStage() {
        let mode = ClientSettingsStore.shared.current.string("environmentIdentificationMode")
        // Dither keeps Capy's plain sidebar.
        let artwork = mode == "artwork" && stage == .nightly && !ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        backdrop.isHidden = !artwork
        brand.onBackdrop = artwork
        trigger.mediaTint = artwork ? StageBackdropView.ink() : nil
        environmentPill.title = stage == .dev ? "Dev" : "Nightly"
        environmentPill.isHidden = mode != "pill" || stage == .none
        needsLayout = true
    }

    private func wireActions() {
        list.onOpen = { [weak self] id in self?.rowClicked(id) }
        list.lazyRenameField.configure { [weak self] field in
            field.onCommit = { [weak self] id, title, original in
                guard let self else { return }
                self.endRename()
                self.actions.rename(id, title, original)
            }
            field.onCancel = { [weak self] in self?.endRename() }
        }
        // Rows keep these closures across reuse, so they read `actions` when they fire.
        list.rowActions = SidebarRowActions(
            settle: { [weak self] in self?.actions.settle($0) }, unsettle: { [weak self] in self?.actions.unsettle($0) },
            snooze: { [weak self] in self?.actions.snooze($0, $1) }, unsnooze: { [weak self] in self?.actions.unsnooze($0) },
            unpin: { [weak self] in self?.actions.unpin($0) }, acknowledgeWake: { [weak self] in self?.actions.acknowledgeWake($0) },
            pullRequest: { [weak self] in self?.actions.openPullRequest($0) },
            pullRequestURL: { [weak self] in self?.actions.openPullRequestURL($0, $1) },
            linkedItems: { [weak self] in self?.actions.openLinkedItems($0) },
            contextMenu: { [weak self] in self?.actions.contextMenu($0, $1, $2) },
            pin: { [weak self] in self?.actions.pin($0) }, archive: { [weak self] in self?.actions.archive($0) },
            moreMenu: { [weak self] in self?.actions.moreMenu($0, $1) },
            jumpHint: { [weak self] in self?.jumpHint($0) },
            providerTooltip: { [weak self] in self?.providerTooltip($0) })
        undoNotice.onUndo = { [weak self] in self?.actions.undo() }
        backButton.action = { [weak self] in self?.actions.back() }
        brand.action = { [weak self] in self?.actions.goHome() }
        list.onOpenDraft = { [weak self] id in self?.actions.openDraft(id) }
        list.onAddProject = { [weak self] in self?.actions.addProject() }
        list.onShowAllProjects = { [weak self] in self?.setProjectScopes([]) }
        list.onFileDrop = { [weak self] id, urls in self?.actions.dropFiles(id, urls) }
        list.onFolderDrop = { [weak self] folders, files in self?.actions.dropFolders(folders, files) }
        list.onFolderDragActive = { [weak self] active in self?.setFolderDropOverlay(active) }
        list.hoverCard = { [weak self] id in self?.hoverCardModel(id) }
        list.onDiscardDraft = { [weak self] id in self?.actions.discardDraft(id) }
        trigger.action = { [weak self] in self?.actions.toggleSidebar() }
        filterButton.action = { [weak self] in self?.toggleScopePopup() }
        addProjectButton.action = { [weak self] in self?.actions.addProject() }
        newThreadButton.action = { [weak self] in self?.actions.newThread() }
        if let tip = TooltipController.controller(for: newThreadButton) {
            tip.textProvider = { [weak self] in self?.newThreadTooltip.text ?? "New thread" }
            tip.detailProvider = { [weak self] in self?.newThreadTooltip.detail }
        }
        settingsButton.action = { [weak self] in self?.actions.openSettings() }
        pullRequestsButton.action = { [weak self] in self?.actions.openPullRequests() }
        navRows[0].action = { [weak self] in self?.actions.newThread() }
        navRows[1].action = { [weak self] in self?.actions.openPullRequests() }
        issuesButton.action = { [weak self] in self?.actions.openIssues() }
        issuesNavRow.action = { [weak self] in self?.actions.openIssues() }
        navRows[2].action = { [weak self] in self?.actions.openAutomations() }
        navRows[3].action = { [weak self] in self?.actions.openSettings() }
        accountRow.onOpenSettings = { [weak self] in self?.actions.openSettings() }
        accountRow.onOpenUsage = { [weak self] in self?.actions.openUsage() }
        usageButton.action = { [weak self] in self?.actions.openUsage() }
    }

    // MARK: Data

    /// Shows a snapshot. Unchanged rows keep their views; only rows whose derived model differs reconfigure.
    /// `changedThreadIds` names the only threads that differ from the previous snapshot, when the caller
    /// knows; without it every thread is compared.
    public func setSnapshot(_ snapshot: ShellSnapshot?, animated: Bool = true, changedThreadIds: Set<ThreadId>? = nil) {
        self.snapshot = snapshot
        let row = listedRowId(for: routeThreadId)
        if row != state.activeThreadId {
            resolvingRoute = true
            state.activeThreadId = row
            resolvingRoute = false
        }
        refreshListSnapshot()
        listCache?.noteChanges(changedThreadIds)
        rebuild(animated: animated)
    }

    /// Applies one coalesced store update. An empty change set does nothing.
    public func apply(_ update: ShellUpdate) {
        guard !update.changes.isEmpty || snapshot == nil else { return }
        setSnapshot(update.snapshot)
    }

    /// Drains the store, for the app to call from the store's `onChange` hop to the main actor.
    public func pull(from store: ShellStore) async {
        if let update = await store.takeUpdate() { apply(update) }
    }

    var nowMs: Int64 { TimestampFormat.nowMs(now()) }

    /// A row `thread.previous`, `thread.next` and `thread.jump.N` can land on.
    public enum RowTarget: Equatable, Sendable { case draft(String), thread(ThreadId) }

    /// Draft rows sit above the threads, so jumps and traversal reach them first (`orderedRowKeys`,
    /// Sidebar.tsx:1475-1479 at 5258, #39968). `active` is the open draft's or thread's row.
    public var orderedRowTargets: (rows: [RowTarget], active: RowTarget?) {
        let items = SidebarListBuilder.items(snapshot: listSnapshot, state: state, nowMs: nowMs, cache: listCache)
        var drafts: [RowTarget] = [], threads: [RowTarget] = []
        var active: RowTarget?
        for item in items {
            switch item {
            case .draft(let d): drafts.append(.draft(d.id)); if d.isActive { active = .draft(d.id) }
            case .row(let r): threads.append(.thread(r.id))
            default: break
            }
        }
        return (drafts + threads, active ?? state.activeThreadId.map(RowTarget.thread))
    }

    public var resolvedProjectIds: Set<ProjectId>? {
        guard !state.projectScopeKeys.isEmpty, let snapshot = listSnapshot else { return state.scopedProjectIds }
        let groups = SidebarModel.buildProjectGroups(snapshot.projects, grouping: state.grouping,
                                                     preferredEnvironmentId: state.environments.primaryId)
        let selected = state.scopeGroups(groups)
        return selected.isEmpty ? state.scopedProjectIds : Set(selected.flatMap(\.memberProjectIds))
    }

    /// Keeps the list's threads, shelves and row models between rebuilds.
    public let listCache: SidebarListCache? = SidebarContentView.timing == "nocache" ? nil : SidebarListCache()

    /// Development: with CANDY_SIDEBAR_TIMING set, each rebuild prints its time to stderr; set to `nocache`,
    /// the list builds from scratch every time, as it did before `SidebarListCache`.
    private static let timing = ProcessInfo.processInfo.environment["CANDY_SIDEBAR_TIMING"]

    /// Dither's Cmd-click: open the thread in a new tab.
    public var onOpenInNewTab: ((ThreadId) -> Void)?

    /// Called whenever the active thread, draft or snapshot may have changed (Dither's tab strip follows it).
    public var onListChange: (() -> Void)?

    func rebuild(animated: Bool) {
        defer {
            onListChange?()
            actions.demandOlderSettled(state.settledExpanded && !isSearching ? state.settledVisibleCount : 0, resolvedProjectIds)
        }
        guard Self.timing != nil else { return rebuildNow(animated: animated) }
        let start = DispatchTime.now().uptimeNanoseconds, built = listCache?.rowModelBuilds ?? 0
        rebuildNow(animated: animated)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        FileHandle.standardError.write(Data(String(format: "sidebar rebuild %.2f ms, %d items, %d rows built\n", ms, list.items.count,
                                                   (listCache?.rowModelBuilds ?? 0) - built).utf8))
    }

    private var lastShelfExpansion: [Bool] = []
    private var folderDropOverlay: SidebarFolderDropOverlay?

    /// The drop zone covers the thread list, `inset-1.5`, while a folder drag is over it.
    private func setFolderDropOverlay(_ active: Bool) {
        guard active else { folderDropOverlay?.removeFromSuperview(); folderDropOverlay = nil; return }
        let overlay = folderDropOverlay ?? SidebarFolderDropOverlay()
        folderDropOverlay = overlay
        overlay.frame = scrollArea.frame.insetBy(dx: 6, dy: 6)
        if overlay.superview !== self { addSubview(overlay, positioned: .above, relativeTo: scrollArea) }
    }

    private func rebuildNow(animated: Bool) {
        let ms = nowMs
        list.nowMs = ms
        // `inboxReturns.observe(workingShelfEnabled ? threads : null)` on every list rebuild.
        if !state.usesProjectFolders, let tracker = state.inboxReturns, let snapshot {
            let requests = PendingSubagentRequests.byThread(snapshot.threads)
            tracker.observe(snapshot.threads.filter { $0.archivedAt == nil && $0.deletedAt == nil }
                .map { SidebarThread($0, pendingSubagentRequest: requests[$0.id], launching: state.launchingThreadIds.contains($0.id)) }, nowMs: ms)
        }
        if isSearching {
            var items = searchItems(nowMs: ms)
            // A new result order puts the highlight back on the first result (Sidebar.tsx:2924-2930).
            let order = items.map(\.key).joined(separator: "\0")
            if order != searchOrderKey {
                searchOrderKey = order
                if searchHighlight != 0 { searchHighlight = 0; items = searchItems(nowMs: ms) }
            }
            list.setItems(items, animated: false, generation: nil)
        } else {
            searchOrderKey = ""
            // A thread changed in place or a label stepped: patch those rows of the list it already shows.
            var patched = false
            if let cache = listCache, let snapshot = listSnapshot, list.itemsGeneration == cache.generation,
               let patch = cache.patch(snapshot: snapshot, state: state, nowMs: ms) {
                patched = list.patchItems(patch)
            }
            if !patched {
                let items = SidebarListBuilder.items(snapshot: listSnapshot, state: state, nowMs: ms, cache: listCache)
                // Shelf rows would travel over the headers below a bottom-anchored shelf, so a shelf that opens or
                // closes moves the list without motion (T3 4928 Sidebar.tsx, #25384).
                let shelves = [state.workingExpanded, state.snoozedExpanded, state.settledExpanded]
                let shelvesUnchanged = shelves == lastShelfExpansion
                lastShelfExpansion = shelves
                list.settledRange = state.settledRange
                list.setItems(items, animated: animated && shelvesUnchanged, generation: listCache?.generation)
                // An unchanged header keeps its view, so the "when" button learns a new range here.
                (list.view(forKey: "shelf:settled") as? SidebarShelfRowView)?.range = state.settledRange
            }
        }
        // The results `ul` is a listbox named "Thread search results" (Sidebar.tsx:5151-5156).
        list.setAccessibilityLabel(isSearching ? "Thread search results" : nil)
        updateScopeTrigger()
        scheduleLabelTimer()
        revealRouteRow()
    }

    // MARK: Route reveal (Sidebar.tsx:1118-1153, sidebar/routeReveal.ts)

    private var revealObservedId: ThreadId?
    private var revealPendingId: ThreadId?
    private var initialRevealOwed = true

    /// History, the command palette and links can open a thread the project scope hides or the list has scrolled
    /// away. Each new active thread scrolls its row into view once, widening the scope first when only the scope
    /// hides it. The first active row after launch scrolls into view too, without widening.
    private func revealRouteRow() {
        let routeId = state.activeThreadId
        if let routeId, routeId != revealObservedId {
            revealObservedId = routeId
            revealPendingId = routeId
        }
        let pending = routeId == nil ? nil : revealPendingId
        // Search results replace the thread list; reveal once the list returns.
        guard !isSearching, let id = pending ?? (initialRevealOwed ? routeId : nil) else { return }
        guard let thread = snapshot?.threads.first(where: { $0.id == id }) else { return }
        if pending != nil, !state.projectScopeKeys.isEmpty, let scoped = resolvedProjectIds {
            let row = [SidebarThread(thread)]
            if SidebarModel.filterSidebarV2VisibleThreads(row, scopedProjectIds: scoped).isEmpty,
               SidebarModel.filterSidebarV2VisibleThreads(row).count == 1 {
                // The row shows under the widened scope; that rebuild scrolls to it. Async, so the scope
                // change doesn't rebuild inside this rebuild.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revealPendingId == id, !self.state.projectScopeKeys.isEmpty else { return }
                    self.setProjectScope(nil)
                }
                return
            }
        }
        guard list.rowFrame(id) != nil else { return }
        // The row shows, so this route never widens the scope again, even if the user narrows it.
        revealPendingId = nil
        // Before the list is on screen with a size, every row reads as out of view; the launch reveal waits for one.
        guard window != nil, list.visibleRect.height > 0 else { return }
        initialRevealOwed = false
        // `row.scrollIntoView({ block: "nearest" })` on the card, not its `py-0.5` item (routeReveal.ts:66,
        // SidebarThreadRow.tsx:1541-1560).
        list.scrollItemToVisible("thread:\(id.rawValue)", inset: 2)
    }

    private func searchItems(nowMs: Int64) -> [SidebarItem] {
        SidebarListBuilder.searchItems(snapshot: listSnapshot, state: state, query: searchQuery, matches: searchMatches,
                                       pending: searchPending, failed: searchFailed, highlighted: searchHighlight, nowMs: nowMs)
    }

    // MARK: Search (Sidebar.tsx:2893-2937, 3203-3250)

    /// Types into the search field programmatically (tests, previews).
    public func setSearchText(_ query: String) {
        search.text = query
        setSearchQuery(query)
    }

    func setSearchQuery(_ query: String) {
        actions.clearShellSearch()
        searchQuery = query
        needsLayout = true
        searchHighlight = 0
        searchTask?.cancel()
        searchMatches = []
        searchFailed = false
        // `useThreadSearch`: the server search waits for a settled query of two or more characters.
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchPending = q.count >= SidebarModel.threadSearchMinLength
        if searchPending {
            searchTask = Task { [weak self] in
                await self?.searchDebounce()
                guard !Task.isCancelled, let search = self?.actions.searchThreads else { return }
                let matches = await search(q)
                guard !Task.isCancelled, let self,
                      self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
                self.searchMatches = matches ?? []
                self.searchFailed = matches == nil
                self.searchPending = false
                self.rebuild(animated: false)
            }
        }
        // The results list replaces the thread list outright; neither slides.
        rebuild(animated: false)
    }

    public func clearSearch() {
        rememberSearch()
        search.text = ""
        setSearchQuery("")
    }

    /// Where recent searches live. The app sets it at launch; nil keeps none, so test renders never show the button.
    @MainActor public static var searchHistoryDefaults: UserDefaults?

    public func reloadSearchHistory() {
        search.history = SearchQueryHistory.read(Self.searchHistoryDefaults?.array(forKey: SearchQueryHistory.defaultsKey))
    }

    /// 6316 Sidebar.tsx:1672-1694: the query counts as a search once a result opens, the search clears, or Return
    /// finds nothing.
    func rememberSearch() {
        storeSearchHistory(SearchQueryHistory.remember(search.history, searchQuery))
    }

    private func storeSearchHistory(_ history: [String]) {
        guard let defaults = Self.searchHistoryDefaults, history != search.history else { return }
        search.history = history
        defaults.set(history, forKey: SearchQueryHistory.defaultsKey)
    }

    func setSearchHighlight(_ index: Int, scroll: Bool) {
        guard isSearching, index != searchHighlight else { return }
        searchHighlight = index
        rebuild(animated: false)
        if scroll, let item = list.items.first(where: { if case .searchResult(let r) = $0 { r.index == index } else { false } }) {
            list.scrollItemToVisible(item.key) // `scrollIntoView({ block: "nearest" })`
        }
    }

    private var searchResultCount: Int {
        list.items.reduce(0) { n, item in if case .searchResult = item { n + 1 } else { n } }
    }

    /// `selectThreadSearchResult` (6316 Sidebar.tsx:1679-1689, #30278): the results stay, so the next one is a click away.
    func selectSearchResult(_ id: ThreadId) {
        rememberSearch()
        state.activeThreadId = id
        actions.openThread(id)
    }

    /// `handleThreadSearchKeyDown`: Escape clears, arrows move the highlight with wrap, Enter opens it.
    /// Focus stays in the field.
    func searchCommand(_ selector: Selector) -> Bool {
        guard isSearching else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) { clearSearch(); return true }
        let n = searchResultCount
        if n == 0, selector == #selector(NSResponder.insertNewline(_:)) { rememberSearch() }
        guard n > 0 else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): setSearchHighlight((searchHighlight + 1) % n, scroll: true)
        case #selector(NSResponder.moveUp(_:)): setSearchHighlight((searchHighlight - 1 + n) % n, scroll: true)
        case #selector(NSResponder.insertNewline(_:)):
            for case .searchResult(let r) in list.items where r.index == searchHighlight { selectSearchResult(r.id) }
        default: return false
        }
        return true
    }

    // MARK: Selection and rename (Sidebar.tsx:3255-3320, threadSelectionStore.ts)

    /// The Shift-click range anchor (`anchorThreadKey`).
    public private(set) var selectionAnchor: ThreadId?
    public var selectedThreadIds: Set<ThreadId> { state.selectedThreadIds }

    /// `handleThreadClick`: Cmd toggles the row in the selection, Shift selects the range from the anchor,
    /// the second click of a double click renames, a plain click clears the selection and opens the thread.
    func rowClicked(_ id: ThreadId) {
        let event = NSApp.currentEvent
        let mouse = event.map { $0.type == .leftMouseUp || $0.type == .leftMouseDown } ?? false
        let flags = mouse ? event?.modifierFlags ?? [] : []
        // Dither (after Capy): Cmd-click opens the thread in a new tab, as in a browser, instead of adding it to a selection.
        if flags.contains(.command), ThemeRuntime.isDither(dark: effectiveAppearance.isDark), let onOpenInNewTab {
            clearSelection()
            onOpenInNewTab(id)
            return
        }
        if flags.contains(.command) { toggleSelection(id); return }
        if flags.contains(.shift) { selectRange(to: id); return }
        // Quick clicks keep counting across rows, so only the open row's second click renames (Sidebar.tsx:1632-1635 at 5258, #41258).
        if mouse, (event?.clickCount ?? 1) >= 2, state.activeThreadId == id { startRename(id); return }
        clearSelection()
        selectionAnchor = id
        state.activeThreadId = id
        actions.openThread(id)
    }

    func toggleSelection(_ id: ThreadId) {
        var next = state.selectedThreadIds
        if next.remove(id) == nil {
            next.insert(id)
            selectionAnchor = id
        } else if selectionAnchor == id {
            // A row deselected with Cmd-click stops being Shift-click's anchor (threadSelectionStore.ts at 6347, #51936).
            selectionAnchor = nil
        }
        state.selectedThreadIds = next
    }

    /// `rangeSelectTo`: every row between the anchor and `id` in list order; without an anchor in the
    /// list, `id` alone, which becomes the anchor.
    func selectRange(to id: ThreadId) {
        let ordered = list.items.compactMap { if case .row(let r) = $0 { r.id } else { nil } }
        var next = state.selectedThreadIds
        if let anchor = selectionAnchor, let a = ordered.firstIndex(of: anchor), let b = ordered.firstIndex(of: id) {
            next.formUnion(ordered[min(a, b)...max(a, b)])
        } else {
            next.insert(id)
            selectionAnchor = id
        }
        state.selectedThreadIds = next
    }

    /// Dither's hover badge: the `thread.jump.N` shortcut for one of the first nine rows, as `orderedRowTargets` counts them.
    func jumpHint(_ id: ThreadId) -> String? {
        // Drafts take the first numbers (#39968).
        var n = list.items.reduce(0) { if case .draft = $1 { $0 + 1 } else { $0 } }
        if n >= 9 { return nil }
        for item in list.items {
            guard case .row(let r) = item else { continue }
            n += 1
            if r.id == id { return ActiveKeymap.keymap.label(for: "thread.jump.\(n)") }
            if n == 9 { return nil }
        }
        return nil
    }

    /// `navigateToThread` (Sidebar.tsx:3144-3158) for opens that don't come from a row click, such as
    /// `thread.jump.N` and `thread.previous`/`next` (Sidebar.tsx:4881-4889): drops the selection and
    /// moves the Shift-click anchor to the opened thread.
    public func navigated(to id: ThreadId) {
        if !state.selectedThreadIds.isEmpty { state.selectedThreadIds = [] }
        selectionAnchor = id
    }

    /// Escape drops a multi-selection (_chat.tsx:98-102), but an open dialog takes it first: base-ui's dismiss
    /// listener sits on the document, ahead of the chat layout's window listener, and closes the dialog.
    public func escapeClearsSelection(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, !state.selectedThreadIds.isEmpty, !ModalHost.isPresented(in: event.window) else { return false }
        clearSelection()
        return true
    }

    public func clearSelection() {
        guard !state.selectedThreadIds.isEmpty || selectionAnchor != nil else { return }
        state.selectedThreadIds = []
        selectionAnchor = nil
    }

    /// Deselects threads (deleted ones, `removeFromSelection`).
    public func deselect(_ ids: [ThreadId]) {
        state.selectedThreadIds.subtract(ids)
        if let anchor = selectionAnchor, ids.contains(anchor) { selectionAnchor = nil }
    }

    /// `startThreadRename`: the row's title turns into a field holding the title, selected.
    public func startRename(_ id: ThreadId) {
        guard let thread = snapshot?.threads.first(where: { $0.id == id }) else { return }
        list.renameField.begin(id, title: thread.title)
        state.renamingThreadId = id
        list.closeHoverCard()
        if let frame = list.rowFrame(id) { list.scrollToVisible(frame) }
        list.needsLayout = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.renamingThreadId == id else { return }
            self.list.layoutSubtreeIfNeeded()
            self.list.renameField.focus()
        }
    }

    public var renamingThreadId: ThreadId? { state.renamingThreadId }

    func endRename() {
        state.renamingThreadId = nil
    }

    // MARK: Hover card

    /// A checkout's branch arrived or changed: the open card shows or hides its mismatch line.
    public func checkoutBranchChanged() { list.refreshHoverCard() }

    /// The row's provider stack, named: the current model, then earlier providers, most recent first. The shell keeps
    /// only the current model, so earlier ones go by their provider's name.
    func providerTooltip(_ id: ThreadId) -> String? {
        guard let thread = snapshot?.threads.first(where: { $0.id == id }), let p = actions.hoverProvider(thread) else { return nil }
        var seen = Set<String>()
        return ([p.label] + p.handedOffFrom.reversed()).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    /// `SidebarThreadTooltip`'s props for a thread.
    func hoverCardModel(_ id: ThreadId) -> SidebarThreadHoverCardModel? {
        // A row being renamed shows no hover card over its field (T3 4928 SidebarThreadRow.tsx, #31009).
        guard state.renamingThreadId != id, let snapshot, let thread = snapshot.threads.first(where: { $0.id == id }) ?? snapshot.archivedThreads.first(where: { $0.id == id })
        else { return nil }
        var m = SidebarThreadHoverCardModel(title: thread.title)
        let project = snapshot.projects.first { $0.id == thread.projectId }
        let group = SidebarModel.buildProjectGroups(snapshot.projects, preferredEnvironmentId: state.environments.primaryId)
            .first { $0.memberProjectIds.contains(thread.projectId) }
        m.projectLabel = group?.label ?? project?.title
        m.projectIcon = project.map(ProjectIconSource.init)
        if let env = id.environmentId {
            m.environmentLabel = state.environments.labels[env]
            m.environmentMachine = state.environments.machine(env)
        }
        m.branch = thread.branch
        m.worktree = SidebarThreadHoverCardModel.worktreeDisplay(thread.worktreePath)
        m.hostPressureNote = state.hostPressureNotes[id]
        // Sidebar.tsx:1243-1255, 1350-1355: the checkout's status when the thread has a branch; only a
        // Current checkout thread (no worktree) can be on another branch.
        if thread.branch != nil, thread.worktreePath == nil, let env = id.environmentId, let root = project?.workspaceRoot {
            m.branchMismatch = BranchToolbarLogic.localCheckoutBranchMismatch(
                envMode: .local, worktreePath: nil, threadBranch: thread.branch, currentBranch: actions.checkoutBranch(env, root)) != nil
        }
        if let provider = actions.hoverProvider(thread) {
            m.provider = (provider.driver, provider.label)
            m.providerAccent = provider.accent
            m.handedOffFrom = provider.handedOffFrom
        }
        m.terminalProcessCount = state.terminalProcesses[id] ?? 0
        if let runtime = SidebarModel.shellRuntime(thread), runtime.lastError != nil {
            m.errorIsUsageLimit = runtime.lastErrorClass == .usageLimit
        }
        if !(thread.pullRequests ?? []).isEmpty { m.pullRequests = SidebarPullRequestBadge(thread) }
        return m
    }

    // MARK: Drafts

    /// The composer's drafts with a prompt, and the open one. The open draft's row keeps the content it had
    /// when it opened and never repaints while the user types; a draft opened empty shows no row until
    /// it is left (`SidebarDraftBlock`, Sidebar.tsx:962-1034).
    public func setDrafts(_ drafts: [SidebarDraft], activeDraftId: String?) {
        let activeDraftId = isOnUtilityPage ? nil : activeDraftId
        if activeDraftId != frozenDraft.id {
            frozenDraft = (activeDraftId, drafts.first { $0.id == activeDraftId && !SidebarListBuilder.draftPreview($0.prompt).isEmpty })
        }
        var shown = drafts.filter { $0.id != activeDraftId }
        // Gated on the live draft, so a send or discard removes the row at once.
        if let frozen = frozenDraft.draft, drafts.contains(where: { $0.id == frozen.id }) { shown.append(frozen) }
        var next = state
        next.drafts = shown
        next.activeDraftId = activeDraftId
        state = next
    }

    // MARK: Project scope

    public func setProjectScope(_ key: String?) { setProjectScopes(key.map { [$0] } ?? []) }

    public func setProjectScopes(_ keys: [String]) {
        clearSelection()
        let next = SidebarListState.normalizedScopeKeys(keys)
        // A new filter starts its list at the top (T3 4928 Sidebar.tsx, #27327).
        if next != state.projectScopeKeys { scrollArea.scroll(to: .zero) }
        state.projectScopeKeys = next
        scopeDefaults?.set(state.projectScopeKeys, forKey: Self.scopeDefaultsKey)
        scopeDefaults?.removeObject(forKey: "sidebar.projectScopeKey")
    }

    public func toggleProjectScope(_ key: String) {
        setProjectScopes(state.projectScopeKeys.contains(key) ? state.projectScopeKeys.filter { $0 != key } : state.projectScopeKeys + [key])
    }

    private var scopedGroups: [SidebarModel.ProjectGroup] {
        guard let snapshot else { return [] }
        return state.scopeGroups(SidebarModel.buildProjectGroups(snapshot.projects, grouping: state.grouping,
            preferredEnvironmentId: state.environments.primaryId))
    }

    /// The scope New starts in: none with the Boring sidebar, whose header button always opens the picker
    /// (Sidebar.tsx:3045-3050 at 5258).
    public var newThreadScopedGroups: [SidebarModel.ProjectGroup] { state.boringSidebarEnabled ? [] : scopedGroups }

    /// The New button's tooltip, read as it opens: its shortcut, and the Shift+click hint while New opens the project
    /// picker (SidebarThreadHeader.tsx:55-57, :102-117 and Sidebar.tsx:3079-3084, :3322-3328 at 5258).
    private var newThreadTooltip: (text: String, detail: String?) {
        let all = snapshot.map { SidebarModel.buildProjectGroups($0.projects, grouping: state.grouping, preferredEnvironmentId: state.environments.primaryId) } ?? []
        return Self.newThreadTooltip(pickableGroups: ProjectOrganization.pickable(all).count, allGroups: all.count,
                                     newLabel: ActiveKeymap.label(for: "chat.new"), newLocalLabel: ActiveKeymap.label(for: "chat.newLocal"))
    }

    static func newThreadTooltip(pickableGroups: Int, allGroups: Int, newLabel: String?, newLocalLabel: String?) -> (text: String, detail: String?) {
        // `shouldCreateNewThreadInCurrentProject(false, ...)` (Sidebar.logic.ts:816-822).
        let inProject = pickableGroups == 1 || allGroups == 0
        let shortcut = newLabel ?? (inProject ? newLocalLabel : nil)
        let text = shortcut.map { "New thread (\($0))" } ?? "New thread"
        guard !inProject else { return (text, nil) }
        return (text, newLocalLabel.map { "New thread in current project: Shift+click (\($0))" } ?? "New thread in current project: Shift+click")
    }

    private var scopedGroup: SidebarModel.ProjectGroup? { scopedGroups.count == 1 ? scopedGroups.first : nil }

    func updateScopeTrigger() {
        let group = scopedGroup
        filterMonogram.isHidden = group == nil
        if let group { filterMonogram.projectTitle = group.representative.title; filterMonogram.source = ProjectIconSource(group.representative) }
        let icon: IconName? = group == nil ? scopeIcon : nil
        if filterButton.icon != icon { filterButton.icon = icon }
        let selected = scopedGroups
        filterButton.isActive = !selected.isEmpty
        let label = selected.isEmpty ? "Projects" : "Projects: " + selected.map(\.label).joined(separator: ", ")
        filterButton.setAccessibilityLabel(label)
        filterButton.setTooltip(label)
        let hasProjects = !(snapshot?.projects.isEmpty ?? true)
        if filterButton.isHidden == hasProjects { needsLayout = true }
    }

    /// Opens the scope combobox under its filter button, or closes it when it is open. T3 anchors it to the
    /// trigger at `w-[min(18rem,var(--available-width))]`, aligned to its start and shifted into the window
    /// (115739c1e0, Sidebar.tsx:3064-3067 at 4928).
    func toggleScopePopup() {
        let trigger: NSView = filterButton
        guard let host = trigger.popupHost else { return }
        if let open = scopePopup, host.popups.contains(where: { $0 === open }) { host.close(open); return }
        let groups = SidebarListBuilder.projectScopeGroups(snapshot: snapshot, primaryEnvironmentId: state.environments.primaryId,
                                                           order: SidebarProjectOrder.sortOrder, preferred: state.projectOrder)
        let view = SidebarProjectScopeView(
            groups: groups, selectedKey: state.projectScopeKey, minimumWidth: SidebarProjectScopeView.maxWidth, environments: state.environments,
            selectedKeys: state.projectScopeKeys, canPin: actions.canPinProject)
        view.onTogglePin = { [weak self] key, pinned in
            if let group = groups.first(where: { $0.key == key }) { self?.actions.setProjectPinned(group, pinned) }
        }
        view.onSelect = { [weak self] key in
            if let key { self?.toggleProjectScope(key) } else { self?.setProjectScopes([]) }
        }
        view.onAddProject = { [weak self] in
            self?.closeScopePopup()
            self?.actions.addProject()
        }
        view.onSettings = { [weak self] key in
            self?.closeScopePopup()
            self?.actions.openProjectSettings(key)
        }
        var placement = PopupPlacement.dropdown
        placement.collision = .shift
        let popup = host.open(PickerPopupView(view), trigger: trigger, placement: placement, swallowsOutsideClick: true)
        popup.onClose = { [weak self] in self?.scopePopup = nil }
        scopePopup = popup
        window?.makeFirstResponder(view.search)
    }

    /// Settled's "when" picker, under the header's button (or over it, near the window's foot).
    func toggleSettledRangePicker(_ anchor: NSView) {
        guard let host = anchor.popupHost else { return }
        if let open = rangePopup, host.popups.contains(where: { $0 === open }) { host.close(open); return }
        let body = SettledRangePickerView(current: state.settledRange)
        body.onSelect = { [weak self] range in
            guard let self else { return }
            if let open = self.rangePopup { host.close(open) }
            self.setSettledRange(range)
        }
        var placement = PopupPlacement.dropdown
        placement.align = .end
        let popup = host.open(PickerPopupView(body), trigger: anchor, placement: placement, swallowsOutsideClick: true)
        popup.onClose = { [weak self] in self?.rangePopup = nil }
        rangePopup = popup
    }

    /// A new range starts Settled's paging over.
    func setSettledRange(_ range: SettledRange) {
        guard state.settledRange != range else { return }
        var next = state
        next.settledRange = range
        next.settledVisibleCount = SidebarListBuilder.settledInitialCount
        state = next
    }

    /// The open "when" picker, for tests.
    var settledRangePickerView: SettledRangePickerView? { (rangePopup?.content as? PickerPopupView)?.body as? SettledRangePickerView }

    private func closeScopePopup() {
        if let scopePopup { filterButton.popupHost?.close(scopePopup) }
        scopePopup = nil
    }

    /// The open scope popup's body, for tests.
    var scopePopupView: SidebarProjectScopeView? { (scopePopup?.content as? PickerPopupView)?.body as? SidebarProjectScopeView }

    // MARK: Label refresh

    /// One tick on the shared `LabelClock`, aimed at the next moment a visible label changes. The clock
    /// holds it while the window is hidden or occluded and delivers it as soon as the window shows
    /// again, so labels are fresh after a hidden stretch. None when no visible label can change.
    func scheduleLabelTimer() {
        guard window != nil else { LabelClock.shared.cancel(self); return }
        let ms = nowMs, rows = list.visibleRowModels
        // The earliest wake too, 50 ms late, so the Snoozed shelf empties the moment a snooze ends even while its rows
        // are collapsed or scrolled away (Sidebar.tsx:3008-3022).
        // A lazy filter/map chain repeatedly copies the large ThreadShell value while advancing its
        // iterator. Read only the two fields this scan needs, without intermediate thread values.
        var earliestWake: Int64?
        if let threads = snapshot?.threads {
            for i in threads.indices {
                guard threads[i].archivedAt == nil, let wake = threads[i].snoozedUntil?.epochMs,
                      wake > ms, !SnoozePresets.isIndefinite(wake) else { continue }
                earliestWake = min(earliestWake ?? wake, wake)
            }
        }
        let wakeAt = earliestWake.map { $0 + 50 }
        // A thread held on the Working shelf after it stopped leaves it when its grace ends (threadInbox.ts:138-162).
        let graceEnd = state.inboxReturns?.nextDeadline
        let rebuildAt = [SidebarListBuilder.nextLabelChange(rows, nowMs: ms, working: false), wakeAt, graceEnd].compactMap { $0 }.min()
        let workingAt = SidebarListBuilder.nextLabelChange(rows, nowMs: ms, relative: false)
        guard let next = [rebuildAt, workingAt].compactMap({ $0 }).min() else { LabelClock.shared.cancel(self); return }
        LabelClock.shared.schedule(self, in: Double(next - ms) / 1000) { [weak self] in self?.labelTimerFired(rebuildAt: rebuildAt) }
    }

    /// Exposed so tests can see whether a tick is pending and when.
    public var pendingLabelRefresh: Date? { LabelClock.shared.due(for: self) }

    /// A relative time or snooze label can move rows between sections, so its change rebuilds the list
    /// (without motion after a hidden stretch). A Working duration only redraws its own row, as T3's
    /// self-ticking `WorkingDuration` does (Sidebar.tsx:361-372).
    private func labelTimerFired(rebuildAt: Int64?) {
        let ms = nowMs
        if let rebuildAt, rebuildAt <= ms {
            rebuild(animated: ms - rebuildAt < 2_000)
        } else {
            list.nowMs = ms
            scheduleLabelTimer()
        }
        list.tickWorkingRows()
    }

    /// The y of the candy's centre: midway between the traffic lights' bottom and the search icon's top, or
    /// between the sidebar's top and the search icon with no lights (full screen). Whole points, so it stays crisp.
    static func brandCentre(lightsBottom: CGFloat?, searchIconTop: CGFloat) -> CGFloat {
        (((lightsBottom ?? 0) + searchIconTop) / 2).rounded()
    }

    /// The bottom of the window's close button: the 14pt lights centred in the 52pt top bar, where
    /// `MainWindow.layoutTrafficLights` puts them. Nil in full screen or with the buttons hidden. Measuring the button
    /// read the system's spot instead, because the window moves the lights after this view's layout, and the candy
    /// sat 10pt high (release check 1.16.0, m4).
    private func trafficLightsBottom() -> CGFloat? {
        if window?.styleMask.contains(.fullScreen) == true { return nil }
        let close = window?.standardWindowButton(.closeButton)
        if close?.isHiddenOrHasHiddenAncestor == true || (close == nil && !windowedMac) { return nil }
        return SidebarMetrics.topbarHeight / 2 + 7
    }

    private var fullScreenObservers: [NSObjectProtocol] = []

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
        fullScreenObservers = []
        if let window {
            // The lights leave in full screen; the candy re-centres on each transition.
            fullScreenObservers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.needsLayout = true }
                }
            }
        }
        scheduleLabelTimer()
        DispatchQueue.main.async { [weak self] in self?.revealRouteRow() }
        applyStage()
        syncDither()
    }

    /// Dither's rows and project sections follow the sidebar's own appearance; a change rebuilds the list.
    private func syncDither() {
        let dither = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let pullRequestsLabel = DesignGeometry.usesClassic(self) ? "Pull Requests" : "Pull requests"
        if pullRequestsButton.title != pullRequestsLabel { pullRequestsButton.title = pullRequestsLabel }
        if state.dither != dither { state.dither = dither }
    }

    /// A sidebar shown again after a collapse catches up a tick it skipped while hidden.
    public override func viewDidUnhide() {
        super.viewDidUnhide()
        LabelClock.shared.visibilityChanged()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStage() // Dither hides the artwork
        syncDither()
        updateScopeTrigger()
        needsLayout = true
    }

    /// Redesign's list controls sit by the "Threads" label: Add project and a filter glyph. The default themes follow
    /// 5258, where the folder button's menu holds Add project.
    private var scopeIcon: IconName { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? .listFilter : .folder }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        // Titlebar row, 52px. The candy wash dissolves behind the search row.
        backdrop.frame = NSRect(x: 0, y: 0, width: w, height: 112)
        let controlsLeft = SidebarMetrics.controlsLeft(windowedMac: windowedMac)
        // Dither (after Capy): the traffic lights keep the titlebar row to themselves; the brand and the collapse
        // button take the row under it.
        let capyBrand = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        // 24pt: the candy keeps its centre between the lights and Search with about 11pt clear on each side.
        let brandRow: CGFloat = capyBrand ? 24 : 0
        brand.markOnly = capyBrand
        let bs = brand.intrinsicContentSize
        if capyBrand {
            // One left edge for the whole sidebar: the 16pt icon column of the search and nav rows. The candy
            // centres in the gap between the traffic lights and the search icon (the user, r6). The collapse button
            // sits on the traffic lights' row before back and forward, as in Capy (`SidebarLayoutView.historyGap`).
            let searchIconTop = 52 + brandRow + (SidebarNavRowView.height - 16) / 2
            let centre = Self.brandCentre(lightsBottom: trafficLightsBottom(), searchIconTop: searchIconTop)
            let gap = SidebarLayoutView.historyGap
            trigger.frame = NSRect(x: w - 8 - 3 * 28 - 2 * gap, y: (SidebarMetrics.topbarHeight - 28) / 2, width: 28, height: 28)
            brand.frame = NSRect(x: 16, y: centre - brand.markCentreY, width: min(bs.width, max(0, w - 16 - 44)), height: 28)
        } else {
            trigger.frame = NSRect(x: controlsLeft + 1, y: (52 - 28) / 2, width: 28, height: 28)
            brand.frame = NSRect(x: SidebarMetrics.titlebarContentLeft(windowedMac: windowedMac), y: 12, width: min(bs.width, max(0, w - 12 - 130)), height: 28)
        }
        let pillSize = environmentPill.intrinsicContentSize
        environmentPill.frame = NSRect(x: brand.frame.maxX + 12, y: brand.frame.midY - pillSize.height / 2, width: pillSize.width, height: pillSize.height)
        environmentPill.alphaValue = environmentPill.frame.maxX <= w - 12 ? 1 : 0
        // Fixed header group, `p-2`: search, then the 28px icon buttons.
        // Dither: search is the first of the 28pt nav rows, 2pt apart.
        let rowY: CGFloat = capyBrand ? 52 + brandRow : 52 + 8
        let searchHeight: CGFloat = capyBrand ? SidebarNavRowView.height : 32
        var right = w - 8
        // Without projects there is nothing to scope, so scope and add project stay out (SidebarThreadHeader.tsx:127-135).
        let hasProjects = !(snapshot?.projects.isEmpty ?? true)
        let capyHeader = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        for b in [newThreadButton, addProjectButton, filterButton] {
            // 5258 moves Add project into the folder button's menu (SidebarThreadHeader.tsx:100, #33057); Redesign keeps it.
            b.isHidden = b !== newThreadButton && !hasProjects || capyHeader && b === newThreadButton || !capyHeader && b === addProjectButton
            if b.isHidden || capyHeader { continue }
            b.frame = NSRect(x: right - 28, y: rowY + 2, width: 28, height: 28)
            right -= 28
        }
        filterMonogram.frame = NSRect(x: 6, y: 6, width: 16, height: 16)
        search.frame = NSRect(x: 8, y: rowY, width: max(0, right - 4 - 8), height: searchHeight)
        // Footer: `flex-col gap-2 px-2 pt-1 pb-2`: 32px icon buttons 4px apart, the undo notice after them.
        // Dither (after Capy): the account row takes the footer, a 44pt pill floating 8 in from the sidebar's edges.
        let accountFooter = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) && !isOnUtilityPage
        // T3 4928 ui/sidebar.tsx:675 (#22027): `pt-1 pb-[--sidebar-content-inset]`, 8 under the buttons.
        // Redesign: a pass's capsule takes its own line inside the account card, so the name keeps the full row.
        let capsuleWidth = w - 2 * SidebarAccountRowView.inset - 16
        let capsuleLine = accountFooter && !updatePill.isHidden && updatePill.capsuleWidth(available: max(28, capsuleWidth), side: 28) > 28
        let accountHeight = SidebarAccountRowView.height + (capsuleLine ? SidebarAccountRowView.capsuleLine : 0)
        let menuTop = accountFooter ? h - 8 - accountHeight : h - 40
        var footerTop = accountFooter ? menuTop - 8 : h - 44
        var stackTop = menuTop
        if !providerUpdatePill.isHidden {
            providerUpdatePill.frame = NSRect(x: 8, y: stackTop - 8 - 28, width: w - 16, height: 28)
            stackTop = providerUpdatePill.frame.minY
            footerTop = stackTop - 4
        }
        // T3 4928 sidebar/SidebarChrome.tsx:310: the notice fills the utility row's free space, laid out below.
        // Redesign's account footer has no such row, so the notice keeps its own row above it.
        undoNotice.inFooterRow = !accountFooter
        if !undoNotice.isHidden, accountFooter {
            let nh = undoNotice.height(forWidth: w - 16)
            undoNotice.frame = NSRect(x: 8, y: stackTop - 8 - nh, width: w - 16, height: nh)
            footerTop = undoNotice.frame.minY - 4
        }
        let capy = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        var listTop: CGFloat = capyBrand ? rowY + searchHeight + 2 : 100
        // Settings > General > Navigation entries (6316 SidebarChrome.tsx:241-320) hides these links on this device.
        let navSettings = ClientSettingsStore.shared.current
        let showsPullRequests = self.showsPullRequests && NavigationEntries.isShown("pullRequests", navSettings)
        let showsIssues = self.showsIssues && NavigationEntries.isShown("issues", navSettings)
        let showsUsage = NavigationEntries.isShown("usage", navSettings)
        for row in [navRows[0], navRows[1], issuesNavRow, navRows[2], navRows[3]] {
            if row.superview == nil { addSubview(row) }
            row.isHidden = !capy || row === navRows[1] && !showsPullRequests || row === issuesNavRow && !showsIssues
            if row.isHidden { continue }
            row.frame = NSRect(x: 8, y: listTop, width: max(0, w - 16), height: SidebarNavRowView.height)
            listTop += SidebarNavRowView.height + 2
        }
        if navSection.superview == nil { navSection.lineHeight = 16; addSubview(navSection) }
        navSection.isHidden = !capy
        if capy {
            // One rhythm: rows 30pt apart inside a group (28 and a 2pt gap), and `Space.s` more between groups, centre
            // to centre: Settings to the "Threads" label, and that label to the first project.
            let groupPitch = SidebarNavRowView.height + 2 + RedesignTokens.Space.s
            let lastCentre = listTop - 2 - SidebarNavRowView.height / 2
            let labelCentre = lastCentre + groupPitch
            // On the icon column's ink: a Tabler glyph leaves 2 of its 24 units clear, 1pt at 16pt.
            let x = 16 + (16 * 2 / 24 as CGFloat).rounded()
            navSection.frame = NSRect(x: x, y: labelCentre - 8, width: max(0, w - x - 16), height: 16)
            // The list's own controls at the label's right, their 16pt icons ending 16 in like the collapse button's.
            var bx = w - RedesignTokens.Space.l + (24 - 16) / 2
            for b in [addProjectButton, filterButton] where !b.isHidden {
                b.frame = NSRect(x: bx - 24, y: labelCentre - 12, width: 24, height: 24)
                bx -= 24 + 2
            }
            listTop = labelCentre + groupPitch - SidebarProjectHeaderRowView.nameCentre
        }
        var fx: CGFloat = 8
        for b in [settingsButton, pullRequestsButton, issuesButton, usageButton] {
            // Dither's nav rows hold Settings, Pull requests and Issues.
            b.isHidden = isOnUtilityPage || b === pullRequestsButton && !showsPullRequests || b === issuesButton && !showsIssues
                || b === usageButton && !showsUsage || capy && b !== usageButton
            if b.isHidden { continue }
            b.frame = NSRect(x: fx, y: menuTop, width: 32, height: 32)
            fx += 36
        }
        // The account surface covers the list; its update button stays above that surface.
        if accountRow.superview == nil {
            addSubview(accountRow, positioned: .above, relativeTo: scrollArea)
            addSubview(updatePill, positioned: .above, relativeTo: accountRow)
            addSubview(hostPressureButton, positioned: .above, relativeTo: accountRow)
        }
        // The warning keeps the row's last slot, so the update pill and the rest make room for it.
        let warnSide: CGFloat = accountFooter ? 28 : 32
        let warnRoom: CGFloat = hostPressureButton.isHidden ? 0 : warnSide + 4
        accountRow.isHidden = !accountFooter
        if accountFooter {
            for b in [settingsButton, pullRequestsButton, issuesButton, usageButton] { b.isHidden = true }
            // The update button sits inside the row at its right, a quiet 28pt control (the user, 2026-10-22).
            // A pass that grows it into a capsule moves it to a line of its own under the name, the card's width.
            ditherPillWidth = capsuleLine ? max(28, capsuleWidth) : 28
            accountRow.trailingReserve = (updatePill.isHidden || capsuleLine ? 0 : ditherPillWidth + 4) + warnRoom
            accountRow.frame = NSRect(x: SidebarAccountRowView.inset, y: menuTop, width: max(0, w - 2 * SidebarAccountRowView.inset),
                                      height: accountHeight)
        }
        backButton.isHidden = !isOnUtilityPage
        // `SidebarMenu` is a `gap-1` row; Back is `flex-1`, the update pill `ml-auto shrink-0`.
        let noticeInRow = !accountFooter && !undoNotice.isHidden
        var pillRoom: CGFloat = updatePill.isHidden ? 0 : 32 + 4
        // A pass's capsule sits in a `@container/sidebar-update ml-auto flex min-w-8 flex-1` item (SidebarUpdatePill.tsx:445),
        // so it shares the row's free width with Back and the undo notice.
        if updatePill.capsule != nil, !updatePill.isHidden, !accountFooter {
            let start = isOnUtilityPage ? 8 : fx
            let flex: CGFloat = 1 + (isOnUtilityPage ? 1 : 0) + (noticeInRow ? 1 : 0)
            pillRoom = max(32, (w - 8 - warnRoom - start - (flex - 1) * 4) / flex) + 4
            // Redesign: Back keeps only its own width, so the capsule's status isn't cut to a word or two.
            if capy, isOnUtilityPage, !noticeInRow {
                pillRoom = max(32, w - 8 - 8 - warnRoom - backButton.fittingWidth - 4) + 4
            }
        }
        let rowEnd = w - 8 - pillRoom - warnRoom
        // Back and the notice are both `flex-1 min-w-0`, so they split the row.
        let backWidth = max(0, noticeInRow ? (rowEnd - 8 - 4) / 2 : rowEnd - 8)
        backButton.frame = NSRect(x: 8, y: menuTop, width: backWidth, height: 32)
        if noticeInRow {
            let x = isOnUtilityPage ? backButton.frame.maxX + 4 : fx
            undoNotice.frame = NSRect(x: x, y: menuTop + 4, width: max(0, rowEnd - x), height: 24)
        }
        if accountFooter {
            let pillY = capsuleLine ? menuTop + SidebarAccountRowView.height : menuTop + (SidebarAccountRowView.height - 28) / 2
            // A capsule on its own line leaves the name row's end to the warning.
            let pillWarnRoom = capsuleLine ? 0 : warnRoom
            updatePill.frame = NSRect(x: w - 8 - 8 - pillWarnRoom - ditherPillWidth, y: pillY, width: ditherPillWidth, height: 28)
            hostPressureButton.frame = NSRect(x: w - 8 - 8 - 28, y: menuTop + (SidebarAccountRowView.height - 28) / 2, width: 28, height: 28)
        } else {
            let pw = updatePill.capsule == nil ? 32 : updatePill.capsuleWidth(available: max(32, pillRoom - 4), side: 32)
            updatePill.frame = NSRect(x: w - 8 - warnRoom - pw, y: menuTop, width: pw, height: 32)
            hostPressureButton.frame = NSRect(x: w - 8 - 32, y: menuTop, width: 32, height: 32)
        }
        // Redesign's 48pt rows: a 12pt fade left a cut row reading as a clipped line, so its edges fade over half a row.
        let fade = capy ? RedesignTokens.Space.xl : 12
        if scrollArea.fadeSize != fade { scrollArea.fadeSize = fade }
        scrollArea.frame = NSRect(x: 0, y: listTop, width: w, height: max(0, footerTop - listTop))
        footerTopY = footerTop
        list.frame.size.width = w
        // Fit's growing titles wrap at the cards' width, so their heights follow it.
        let cardWidth = !state.dither && SidebarCardLines.titleGrows(state.rowLayout) ? w - 2 * SidebarListView.padding : 0
        if state.cardWidth != cardWidth { state.cardWidth = cardWidth }
        list.needsLayout = true
        // T3 scrolls the open row into view on mount (sidebar/routeReveal.ts:36-66). A snapshot set before the
        // sidebar had a window reveals on its first sized layout instead of waiting for the next rebuild.
        if initialRevealOwed, window != nil, state.activeThreadId != nil, scrollArea.frame.height > 0 {
            list.layoutSubtreeIfNeeded()
            revealRouteRow()
        }
    }
}

