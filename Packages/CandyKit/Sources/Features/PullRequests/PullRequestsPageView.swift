import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The Pull Requests page (routes/_chat.pull-requests.tsx `PullRequestsRouteView` and
/// `PullRequestsColumn`): the 52pt header with the title, then a `max-w-6xl` page whose first row
/// is the search, Sort, Filters, provider and refresh controls, and under it the list: grouped
/// rows, the ghost while loading, the empty and unavailable states. The right panel with the
/// selected pull requests sits beside the column; `PullRequestsController` owns both.
public final class PullRequestsPageView: DSView {
    /// What the list body shows (`listBody`, _chat.pull-requests.tsx:1888-1984).
    public enum Body: Equatable, Sendable {
        case ghost(caption: String?)
        case unavailable(title: String, message: String, retry: Bool)
        case noProjects
        case searchEmpty(query: String)
        case empty(filtered: Bool, canLoadMore: Bool)
        case list
    }

    public struct HostOption: Equatable, Sendable {
        public var value: String
        public var label: String
        public var kind: String?
        public var unavailable: String?
        public init(value: String, label: String, kind: String?, unavailable: String? = nil) {
            self.value = value; self.label = label; self.kind = kind; self.unavailable = unavailable
        }
    }

    public struct ProjectOption: Equatable, Sendable {
        public var key: String
        public var title: String
        public var unavailable: String?
        /// The project's favicon (`PullRequestFilterOptionIcon`, PullRequestListFilters.tsx:64-74).
        public var icon: ProjectIconSource?
        public init(key: String, title: String, unavailable: String? = nil, icon: ProjectIconSource? = nil) {
            self.key = key; self.title = title; self.unavailable = unavailable; self.icon = icon
        }
    }

    /// Everything the page draws. The controller rebuilds it on every change.
    public struct Model: Equatable, Sendable {
        public var body: Body = .ghost(caption: nil)
        public var groups: [PullRequestListLogic.Group] = []
        /// Search text for `matched in the description` (rows scoring 10 or less).
        public var searchText = ""
        public var showProvider = false
        public var selectedKey: String?
        /// The list's footer: truncated, loading more, nothing more to load.
        public var truncated = false
        public var loadingMore = false
        public var canLoadMore = false
        /// The warning above a list that failed to refresh (`listQuery.error && shownCount > 0`).
        public var errorBanner: String?
        public var refreshing = false
        public var searchBusy = false
        public var speedMode = false
        /// Rows a close sweep is closing (`usePullRequestCloseBatch`'s `closingKeys`).
        public var closingKeys: Set<String> = []
        /// Each host's reported actions (`pullRequestHostActions`), which narrow the quick actions.
        public var hostActions: [String: Set<String>] = [:]
        // Controls.
        public var sort = "ready"
        public var state = "open"
        public var involvement = "all"
        public var host: String?
        public var menuFilters = PullRequestListFilters()
        public var hostOptions: [HostOption] = []
        /// "All servers" then each environment that lists pull requests, `kind` its machine (6360 PullRequestsPage.tsx:1484).
        public var serverOptions: [HostOption] = []
        /// The environment the list reads, from the Server filter or the chosen project.
        public var server: String?
        var showsServerFilter: Bool { serverOptions.count > 2 }
        public var projects: [ProjectOption] = []
        public var projectKey: String?
        public var authors: [PullRequestListLogic.AuthorFacet] = []
        public var labels: [PullRequestListLogic.LabelFacet] = []
        public var nowMs: Int64 = 0
        /// The header's right panel toggle (6347 PullRequestsPage.tsx:1320-1338): nil hides it while no host lists pull requests.
        public var panelAvailable: Bool?
        public var panelOpen = false
        public init() {}

        /// `filterCount` (PullRequestListFilters.tsx:425-436).
        public var filterCount: Int {
            // A hidden Server filter is not counted (#53821).
            [state != "open", involvement != "all", host != nil, showsServerFilter && server != nil, projectKey != nil].filter { $0 }.count
                + [menuFilters.draft, menuFilters.review, menuFilters.checks, menuFilters.author].compactMap { $0 }.count
                + (menuFilters.labels ?? []).flatMap { $0 }.count
        }
    }

    public var model = Model() { didSet { if model != oldValue { apply(old: oldValue) } } }

    // Callbacks.
    public var onQuery: ((String) -> Void)?
    public var onQuerySubmit: ((String) -> Void)?
    public var onSort: ((String) -> Void)?
    public var onState: ((String) -> Void)?
    public var onInvolvement: ((String) -> Void)?
    public var onHost: ((String?) -> Void)?
    public var onProject: ((String?) -> Void)?
    public var onServer: ((String?) -> Void)?
    public var onFilters: ((PullRequestListFilters) -> Void)?
    /// `pullRequests.filterOptions` for the Author and Labels searches: a kind and a trimmed query, empty for none.
    public var filterOptionSearch: ((_ kind: String, _ query: String) async throws -> PullRequestFilterOptions)?
    public var onRefresh: (() -> Void)?
    public var onRetry: (() -> Void)?
    public var onLoadMore: (() -> Void)?
    public var onAddProject: (() -> Void)?
    public var onSelect: ((PullRequestListEntry) -> Void)?
    public var onSpeedAction: ((PullRequestListEntry, String) -> Void)?
    /// A close sweep's release over open rows of one group: close them all.
    public var onCloseBatch: (([PullRequestListEntry]) -> Void)?
    public var onCopyLink: ((String) -> Void)?
    public var onOpenURL: ((String) -> Void)?
    /// A row's checks glyph: open the checks popover over it (the caller reads the detail).
    public var onShowChecks: ((PullRequestListEntry, NSView) -> Void)?
    /// A row's `n/m` stack count: open the stack menu over it (the caller reads the stack).
    public var onShowStack: ((PullRequestListEntry, NSView) -> Void)?
    public var onTogglePanel: (() -> Void)?

    public let header = SettingsHeaderView()
    /// Redesign: the title as a pill in the tab band (`DitherBandPage`).
    let bandTitle = DitherThreadTitleView()
    /// `PanelLayoutControls`' right panel toggle; "Select a pull request first" until one is picked.
    let panelToggle = ButtonView(nil, icon: .panelRight, variant: .ghost, size: .iconSm)
    /// Redesign: the toggle as a pill in the tab band.
    let bandControls = DitherBandControls()
    public let search = InputGroupView(placeholder: "Search pull requests, or label:bug", leading: .icon(.search))
    let sortButton = ButtonView("Sort", icon: .arrowDownUp, variant: .outline).menuTrigger()
    let filtersButton = ButtonView("Filters", icon: .listFilter, variant: .outline).menuTrigger()
    let filterCount = CountPill()
    let providerButton = ButtonView("All", icon: .plug2, variant: .outline).menuTrigger()
    /// Saved filter views (4928 SavedViewsMenu, `PULL_REQUEST_SAVED_VIEWS`, #37963).
    public let views = SavedViewsMenuController(kind: .pullRequests)
    let refreshButton = ButtonView(nil, icon: .refreshCw, variant: .outline, size: .icon)
    private let document = Document()
    private let scroll: ScrollAreaView
    private var groupViews: [GroupHeaderView] = []
    private var rowViews: [String: PullRequestRowView] = [:]
    private var bodyView: NSView?
    private let footerLabel = LabelView("", font: DSFont.ui(12))
    private let loadMoreButton = ButtonView("Load more pull requests", variant: .outline, size: .sm)
    private let banner = BannerView()
    /// Lays out the page's content, the right panel's region excluded.
    public var contentInsetRight: CGFloat = 0 { didSet { needsLayout = true } }

    public override init(frame frameRect: NSRect) {
        scroll = ScrollAreaView(documentView: document, scrollbars: .native) // `scrollbar-gutter-both overflow-y-auto` (_chat.pull-requests.tsx:2671)
        super.init(frame: frameRect)
        // 6316 PullRequestsColumn.tsx:195.
        header.plainTitle = "Pull requests"
        // Only Redesign draws the band, in the sidebar's sentence case.
        bandTitle.set(project: "", title: "Pull requests")
        addSubview(scroll)
        addSubview(header)
        addSubview(panelToggle)
        panelToggle.iconSize = 16
        panelToggle.action = { [weak self] in self?.onTogglePanel?() }
        bandControls.toggle.action = { [weak self] in self?.onTogglePanel?() }
        search.input.setAccessibilityLabel("Search pull requests")
        // Esc clears the query first; only an Esc on an empty field leaves the page (PullRequestListFilters.tsx at 5258, #41931).
        search.input.escapeClears = true
        search.input.onChange = { [weak self] text in self?.onQuery?(text) }
        // T3 3814 PullRequestListFilters.tsx:121-134 submits Return and completed text pastes immediately.
        search.input.onSubmit = { [weak self] in guard let self else { return }; onQuerySubmit?(search.input.text) }
        search.input.onPaste = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in guard let self else { return }; onQuerySubmit?(search.input.text) }
            return false
        }
        filtersButton.accessory = filterCount
        sortButton.setAccessibilityLabel("Sort pull requests")
        providerButton.setAccessibilityLabel("Filter by provider")
        refreshButton.setAccessibilityLabel("Refresh pull requests")
        for v in [search, sortButton, filtersButton, views.button, providerButton, refreshButton, footerLabel, loadMoreButton, banner] as [NSView] { document.addSubview(v) }
        views.onResize = { [weak self] in self?.needsLayout = true }
        footerLabel.lineHeight = 16
        footerLabel.alignment = .center
        sortButton.action = { [weak self] in self?.showSortMenu() }
        filtersButton.action = { [weak self] in self?.showFiltersMenu() }
        providerButton.action = { [weak self] in self?.showProviderMenu() }
        refreshButton.action = { [weak self] in self?.onRefresh?() }
        loadMoreButton.action = { [weak self] in self?.onLoadMore?() }
        banner.retry.action = { [weak self] in self?.onRetry?() }
        apply(old: nil)
    }

    public override var acceptsFirstResponder: Bool { true }

    /// Mod+F focuses the search (`PullRequestsColumn`'s window listener).
    public func focusSearch() {
        window?.makeFirstResponder(search.input)
    }

    // MARK: Model

    private func apply(old: Model?) {
        let m = model
        let tip = m.panelAvailable == true ? (m.panelOpen ? "Close right panel" : "Open right panel") : "Select a pull request first"
        for toggle in [panelToggle, bandControls.toggle] {
            toggle.isEnabled = m.panelAvailable == true
            toggle.setTooltip(tip)
            toggle.setAccessibilityLabel(tip)
        }
        bandControls.isHidden = m.panelAvailable == nil
        needsLayout = true
        if var old {
            old.speedMode = m.speedMode
            if old == m {
                rowViews.values.forEach { $0.setSpeedMode(m.speedMode) }
                return
            }
        }
        search.leading = m.searchBusy ? .icon(.loaderCircle) : .icon(.search)
        filterCount.count = m.filterCount
        filtersButton.accessory = m.filterCount > 0 ? filterCount : nil
        let hostOption = m.hostOptions.first { $0.value == (m.host ?? "") }
        if let host = m.host, let hostOption {
            providerButton.title = nil
            providerButton.size = .icon
            // GitCafe's mark is not in the icon set, so it draws from its definition.
            let mark = hostOption.kind == "gitcafe" ? SourceControlMarks.mark("gitcafe") : nil
            providerButton.icon = mark == nil ? hostOption.kind.map(PullRequestStyle.providerIcon) ?? .plug2 : nil
            providerButton.iconDefinition = mark
            providerButton.setTooltip("Filter by provider: \(hostOption.label)")
            _ = host
        } else {
            providerButton.size = .default
            providerButton.title = "All"
            providerButton.iconDefinition = nil
            providerButton.icon = .plug2
            providerButton.setTooltip(nil)
        }
        refreshButton.isEnabled = !m.refreshing
        refreshButton.setAccessibilityLabel(m.refreshing ? "Refreshing pull requests" : "Refresh pull requests")
        views.preferences = preferences
        rebuildBody(old: old)
        needsLayout = true
    }

    /// The list controls a saved view keeps (`pullRequestListPreferences`).
    public var preferences: [String: JSONValue] {
        let m = model
        var p: [String: JSONValue] = ["involvement": .string(m.involvement), "state": .string(m.state)]
        if let k = m.projectKey { p["project"] = .string(k) }
        if let h = m.host { p["host"] = .string(h) }
        let q = search.input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { p["q"] = .string(q) }
        let f = m.menuFilters
        for (key, value) in [("draft", f.draft), ("review", f.review), ("checks", f.checks), ("author", f.author)] {
            if let value { p[key] = .string(value) }
        }
        let labels = (f.labels ?? []).flatMap { $0 }
        if !labels.isEmpty { p["labels"] = .array(labels.map { .string($0) }) }
        if m.sort != "ready" { p["sort"] = .string(m.sort) }
        return p
    }

    private func rebuildBody(old: Model?) {
        let m = model
        if old?.body != m.body || bodyView == nil || (m.body == .list) != (old?.body == .list) {
            bodyView?.removeFromSuperview()
            bodyView = nil
            switch m.body {
            case .ghost(let caption):
                bodyView = PullRequestListGhostView(rows: caption == nil ? 7 : 5, caption: caption)
            case .unavailable(let title, let message, let retry):
                let empty = EmptyView(title: title, message: message, icon: .gitPullRequestArrow)
                empty.redesign = StateErrorText.describe(raw: message, title: title, icon: .gitPullRequestArrow)
                if retry {
                    let b = ButtonView("Retry", icon: .refreshCw, variant: .outline, size: .sm)
                    b.action = { [weak self] in self?.onRetry?() }
                    empty.content = ButtonRow([b])
                }
                bodyView = empty
            case .noProjects:
                let empty = EmptyView(title: "No projects in this workspace", message: "Add a project, and the pull requests from its repository appear here.")
                empty.illustration = BranchMarkView(joined: false)
                let b = ButtonView("Add project", icon: .plus, variant: .default, size: .sm)
                b.action = { [weak self] in self?.onAddProject?() }
                empty.content = ButtonRow([b])
                bodyView = empty
            case .searchEmpty(let query):
                let shown = query.count > 48 ? String(query.prefix(48)) + "…" : query
                let empty = EmptyView(title: "Nothing matches “\(shown)”",
                                      message: "The hosts were searched for it. Try fewer words, or search by number, author or branch.")
                empty.illustration = BranchMarkView(joined: false)
                let clear = ButtonView("Clear search", icon: .search, variant: .outline, size: .sm)
                clear.action = { [weak self] in self?.search.input.text = ""; self?.onQuery?("") }
                empty.content = ButtonRow([clear, checkAgainButton()])
                bodyView = empty
            case .empty(let filtered, let canLoadMore):
                let empty = EmptyView(title: filtered ? "Nothing under these filters" : "No pull requests",
                                      message: filtered ? "Widen the state, involvement or project filter to see more."
                                          : "Pull requests from every project in this workspace appear here.")
                empty.illustration = BranchMarkView(joined: false)
                var buttons: [ButtonView] = []
                if canLoadMore {
                    let more = ButtonView(m.loadingMore ? "Loading..." : "Load more pull requests", variant: .outline, size: .sm)
                    more.isEnabled = !m.loadingMore
                    more.action = { [weak self] in self?.onLoadMore?() }
                    buttons.append(more)
                }
                buttons.append(checkAgainButton())
                empty.content = ButtonRow(buttons)
                bodyView = empty
            case .list:
                bodyView = nil
            }
            if let bodyView { document.addSubview(bodyView) }
        }
        // Rows and group headers, reused by key.
        guard m.body == .list else {
            groupViews.forEach { $0.removeFromSuperview() }; groupViews = []
            rowViews.values.forEach { $0.removeFromSuperview() }; rowViews = [:]
            return
        }
        while groupViews.count < m.groups.count { let g = GroupHeaderView(); document.addSubview(g); groupViews.append(g) }
        while groupViews.count > m.groups.count { groupViews.removeLast().removeFromSuperview() }
        var keep = Set<String>()
        for (i, group) in m.groups.enumerated() {
            groupViews[i].set(group, visible: !group.label.isEmpty && m.involvement == "all")
            for entry in group.entries {
                let key = PullRequestListLogic.key(entry)
                keep.insert(key)
                let row = rowViews[key] ?? {
                    let r = PullRequestRowView()
                    r.onSelect = { [weak self] e in self?.onSelect?(e) }
                    r.onSpeedAction = { [weak self] e, a in self?.onSpeedAction?(e, a) }
                    r.onCloseSweep = { [weak self] e, event in self?.beginCloseSweep(e, event: event) }
                    r.onChecks = { [weak self] e, v in self?.onShowChecks?(e, v) }
                    r.onStack = { [weak self] e, v in self?.onShowStack?(e, v) }
                    r.onNumberMenu = { [weak self, weak r] e, event in
                        guard let self, let r else { return }
                        self.showLinkMenu(url: e.url, provider: e.provider, in: r, event: event)
                    }
                    document.addSubview(r)
                    rowViews[key] = r
                    return r
                }()
                let elsewhere = !m.searchText.isEmpty && PullRequestListLogic.score(entry, m.searchText) <= PullRequestListLogic.matchedElsewhereScore
                row.configure(entry, selected: m.selectedKey == key, showProvider: m.showProvider, matchedElsewhere: elsewhere,
                              speedMode: m.speedMode, hostActions: m.hostActions, closing: m.closingKeys.contains(key), nowMs: m.nowMs)
            }
        }
        for (key, row) in rowViews where !keep.contains(key) { row.removeFromSuperview(); rowViews[key] = nil }
    }

    private func checkAgainButton() -> ButtonView {
        let b = ButtonView(model.refreshing ? "Checking..." : "Check again", icon: .refreshCw, variant: .outline, size: .sm)
        b.isEnabled = !model.refreshing
        b.action = { [weak self] in self?.onRefresh?() }
        return b
    }

    // MARK: Menus

    private func showSortMenu() {
        let items = PullRequestListLogic.sortOptions.map { o -> MenuItem in
            var item = MenuItem.radio(o.label, checked: o.value == model.sort) { [weak self] _ in self?.onSort?(o.value) }
            item.icon = PullRequestStyle.optionIcon(o.icon)
            item.closesOnClick = true
            return item
        }
        MenuPopupView.show(items, from: sortButton, placement: .dropdown)
    }

    private func showProviderMenu() {
        let items = model.hostOptions.map { o -> MenuItem in
            var item = MenuItem.radio(o.label, checked: o.value == (model.host ?? "")) { [weak self] _ in self?.onHost?(o.value.isEmpty ? nil : o.value) }
            item.icon = o.kind.map(PullRequestStyle.providerIcon) ?? .plug2
            item.closesOnClick = true
            item.isDisabled = o.unavailable != nil
            item.tooltip = o.unavailable
            return item
        }
        MenuPopupView.show(items, from: providerButton, placement: .dropdown)
    }

    /// `PullRequestFiltersMenu`: State, Involvement, then Author, Labels, Draft, Review, Checks, then
    /// Host (two or more), then Project, each a radio submenu with its current value.
    private func showFiltersMenu() {
        let m = model
        func radios(_ label: String, _ options: [PullRequestListLogic.Option], _ value: String, _ pick: @escaping (String) -> Void) -> MenuItem {
            let current = options.first { $0.value == value } ?? options[0]
            var sub = [MenuItem.label(label)]
            sub += options.map { o in
                var item = MenuItem.radio(o.label, checked: o.value == value) { _ in pick(o.value) }
                item.icon = PullRequestStyle.optionIcon(o.icon)
                item.closesOnClick = true
                return item
            }
            var item = MenuItem.submenu("\(label)  ·  \(current.label)", icon: PullRequestStyle.optionIcon(current.icon), sub)
            item.title = label
            item.subtitle = nil
            item.trailingDetail = current.label
            return item
        }
        var f = m.menuFilters
        let update: (PullRequestListFilters) -> Void = { [weak self] next in self?.onFilters?(next) }
        var items: [MenuItem] = [
            radios("State", PullRequestListLogic.stateOptions, m.state) { [weak self] in self?.onState?($0) },
            radios("Involvement", PullRequestListLogic.involvementOptions, m.involvement) { [weak self] in self?.onInvolvement?($0) },
            .separator,
        ]
        // Author and Labels search the loaded rows and the host as you type (6360 PullRequestListFilters.tsx:319-509).
        let authorSearch = HostedFilterSearch(kind: "authors", search: filterOptionSearch)
        let authorItems: @MainActor (String) -> [MenuItem] = { query in
            let hosted = authorSearch.answer(for: query)
            let login = f.author?.lowercased() ?? ""
            let chosen = PullRequestListLogic.selectedAuthor(m.authors, hosted: authorSearch.seenAuthors, value: f.author)
            let visible = ((chosen.map { [$0] } ?? []) + PullRequestListLogic.authorChoices(m.authors, hosted: hosted.authors, query: query)
                .filter { $0.actor.login.lowercased() != login }).prefix(30)
            var anyone = MenuItem.radio("Anyone", checked: f.author == nil) { _ in var n = f; n.author = nil; update(n) }
            anyone.icon = .layers
            anyone.closesOnClick = true
            var rows = [anyone] + visible.map { a in
                var item = MenuItem.radio(a.actor.login, checked: a.actor.login.lowercased() == login) { _ in
                    guard a.actor.login.lowercased() != login else { return }
                    var n = f; n.author = a.actor.login; update(n)
                }
                // `PullRequestActorAvatar`, `size-4`; a host author keeps the avatar its search found (#43918).
                item.leading = { let v = PullRequestAvatarView(); v.actor = a.actor; return v }
                item.leadingSize = 16
                if a.mergedCount > 0 { item.trailingDetail = "\(a.mergedCount) \(a.mergedCount == 1 ? "merge" : "merges") loaded" }  // #37651
                item.closesOnClick = true
                return item
            }
            if visible.isEmpty, !hosted.pending {
                rows.append(MenuItem(hosted.failed ? "Couldn't search authors on the host" : "No authors found", disabled: true))
            }
            return rows
        }
        var author = MenuItem.submenu("Author", icon: .userRound, [])
        author.submenuSearch = MenuSearch(placeholder: "Search authors", reload: authorSearch.reload, filter: authorItems)
        author.trailingDetail = f.author ?? "Anyone"
        items.append(author)
        let labelSearch = HostedFilterSearch(kind: "labels", search: filterOptionSearch)
        let selected = (f.labels ?? []).flatMap { $0 }
        let labelItems: @MainActor (String) -> [MenuItem] = { query in
            let hosted = labelSearch.answer(for: query)
            let choices = PullRequestListLogic.labelChoices(m.labels, hosted: hosted.labels, query: query)
            let held = PullRequestListLogic.selectedLabels(m.labels, hosted: labelSearch.seenLabels, values: selected)
                .filter { l in !choices.contains { $0.name.lowercased() == l.name.lowercased() } }
            var rows: [MenuItem] = (held + choices).map { l in
                let on = selected.contains { $0.lowercased() == l.name.lowercased() }
                var item = MenuItem.checkbox(l.name, checked: on) { next in
                    var names = selected.filter { $0.lowercased() != l.name.lowercased() }
                    if next { names.append(l.name) }
                    var n = f
                    n.labels = names.isEmpty ? nil : names.prefix(10).map { [$0] }
                    update(n)
                }
                let dot = PullRequestListLogic.labelColor(l.color).flatMap(PullRequestStyle.hex)
                item.leading = { LabelDotView(dot) }
                item.leadingSize = 10
                if l.count > 0 { item.trailingDetail = "\(l.count)" }
                return item
            }
            if rows.isEmpty, !hosted.pending {
                rows = [MenuItem(hosted.failed ? "Couldn't search labels on the host" : "No labels found", disabled: true)]
            }
            return rows
        }
        var labels = MenuItem.submenu("Labels", icon: .tag, [])
        labels.submenuSearch = MenuSearch(placeholder: "Search labels", reload: labelSearch.reload, filter: labelItems)
        labels.trailingDetail = selected.isEmpty ? "Any" : "\(selected.count) selected"
        items.append(labels)
        items.append(radios("Draft", PullRequestListLogic.draftOptions, f.draft ?? "all") { v in var n = f; n.draft = v == "all" ? nil : v; update(n) })
        items.append(radios("Review", PullRequestListLogic.reviewOptions, f.review ?? "all") { v in var n = f; n.review = v == "all" ? nil : v; update(n) })
        items.append(radios("Checks", PullRequestListLogic.checksOptions, f.checks ?? "all") { v in var n = f; n.checks = v == "all" ? nil : v; update(n) })
        if m.hostOptions.count > 2 {
            items.append(.separator)
            let current = m.hostOptions.first { $0.value == (m.host ?? "") }
            var sub = [MenuItem.label("Host")]
            sub += m.hostOptions.map { o in
                var item = MenuItem.radio(o.label, checked: o.value == (m.host ?? "")) { [weak self] _ in self?.onHost?(o.value.isEmpty ? nil : o.value) }
                item.closesOnClick = true
                item.isDisabled = o.unavailable != nil
                return item
            }
            var host = MenuItem.submenu("Host", icon: .plug2, sub)
            host.trailingDetail = current?.label
            items.append(host)
        }
        // Server, with two or more servers (6360 PullRequestListFilters.tsx:721-737).
        if m.showsServerFilter {
            items.append(.separator)
            let value = m.server ?? ""
            var sub = [MenuItem.label("Server")]
            sub += m.serverOptions.map { o in
                var item = MenuItem.radio(o.label, checked: o.value == value) { [weak self] _ in self?.onServer?(o.value.isEmpty ? nil : o.value) }
                if o.value.isEmpty { item.icon = .layers } else if let kind = o.kind { item.glyph = EnvironmentMachineIcon.definition(kind) }
                item.closesOnClick = true
                return item
            }
            // `PullRequestFilterRadioSubmenu` shows the current option's icon on its trigger.
            let current = m.serverOptions.first { $0.value == value }
            var server = MenuItem.submenu("Server", icon: value.isEmpty ? .layers : nil, sub)
            if !value.isEmpty, let kind = current?.kind { server.glyph = EnvironmentMachineIcon.definition(kind) }
            server.trailingDetail = current?.label
            items.append(server)
        }
        items.append(.separator)
        var projectItems = [MenuItem.label("Project")]
        var all = MenuItem.radio("All projects", checked: m.projectKey == nil) { [weak self] _ in self?.onProject?(nil) }
        all.icon = .layers
        all.closesOnClick = true
        projectItems.append(all)
        for p in m.projects.sorted(by: { ($0.unavailable != nil ? 1 : 0) < ($1.unavailable != nil ? 1 : 0) }) {
            var item = MenuItem.radio(p.unavailable == nil ? p.title : "\(p.title) · Unavailable", checked: m.projectKey == p.key) { [weak self] _ in self?.onProject?(p.key) }
            if let source = p.icon {
                item.leading = { ProjectMonogramView(source, size: 14) } // `size-3.5`
                item.leadingSize = 14
            } else {
                item.icon = .folderGit2
            }
            item.closesOnClick = true
            item.isDisabled = p.unavailable != nil
            item.tooltip = p.unavailable
            projectItems.append(item)
        }
        var project = MenuItem.submenu("Project", icon: .folderGit2, projectItems)
        project.trailingDetail = m.projects.first { $0.key == m.projectKey }?.title ?? "All projects"
        items.append(project)
        MenuPopupView.show(items, from: filtersButton, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none))
    }

    /// `showPullRequestLinkContextMenu`: Copy link, then Open on the host.
    func showLinkMenu(url: String, provider: String, in view: NSView, event: NSEvent) {
        var copy = MenuItem("Copy link", icon: .copy)
        copy.action = { [weak self] in self?.onCopyLink?(url) }
        var open = MenuItem(PullRequestDetailLogic.openOnHostLabel(provider))
        open.action = { [weak self] in self?.onOpenURL?(url) }
        MenuPopupView.showContextMenu([copy, open], in: view, at: view.convert(event.locationInWindow, from: nil))
    }

    // MARK: Layout

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    public override func layout() {
        super.layout()
        let width = max(0, bounds.width - contentInsetRight)
        // Redesign: the title sits in the tab band above the page as a pill, so the page starts at its top.
        let band = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        header.isHidden = band
        panelToggle.isHidden = band || model.panelAvailable == nil
        let top: CGFloat = band ? 0 : 52
        header.frame = NSRect(x: 0, y: 0, width: width, height: 52)
        // An open panel's container holds the toggle over the panel's tab bar.
        if panelToggle.superview === self { panelToggle.frame = NSRect(x: width - 12 - 28, y: 12, width: 28, height: 28) }
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        layoutDocument(width: scroll.bounds.width)
    }

    private func layoutDocument(width: CGFloat) {
        // `scrollbar-gutter-both` 6px, `max-w-6xl`, `px-6 pt-6 pb-12`.
        let inner = max(0, width - 12)
        let container = min(1152, inner)
        let x0 = 6 + (inner - container) / 2 + 24
        let w = max(0, container - 48)
        var y: CGFloat = 24
        // Controls: `flex flex-wrap gap-2`; the search takes its own line under `@lg` (512).
        let buttons: [ButtonView] = [sortButton, filtersButton, views.button, providerButton, refreshButton]
        let widths = buttons.map { ceil($0.intrinsicContentSize.width) }
        let buttonsWidth = widths.reduce(0, +) + CGFloat(buttons.count - 1) * 8
        if w >= 512 {
            let sw = max(0, w - buttonsWidth - 8)
            search.frame = NSRect(x: x0, y: y, width: sw, height: 32)
            var bx = x0 + sw + 8
            for (b, bw) in zip(buttons, widths) { b.frame = NSRect(x: bx, y: y, width: bw, height: 32); bx += bw + 8 }
            y += 32
        } else {
            search.frame = NSRect(x: x0, y: y, width: w, height: 32)
            y += 40
            var bx = x0
            for (b, bw) in zip(buttons, widths) {
                if bx > x0, bx + bw > x0 + w { bx = x0; y += 40 }
                b.frame = NSRect(x: bx, y: y, width: bw, height: 32); bx += bw + 8
            }
            y += 32
        }
        // The marker (`-mt-3 h-px`) then `gap-4`.
        y += 1 + 16
        let viewportHeight = scroll.bounds.height
        if model.body == .list {
            var gi = 0
            for group in model.groups {
                guard gi < groupViews.count else { break }
                let g = groupViews[gi]
                if g.isVisibleHeader {
                    g.frame = NSRect(x: x0, y: y, width: w, height: 20)
                    g.isHidden = false
                    y += 20 + 2
                } else {
                    g.isHidden = true
                }
                for entry in group.entries {
                    guard let row = rowViews[PullRequestListLogic.key(entry)] else { continue }
                    row.frame = NSRect(x: x0, y: y, width: w, height: PullRequestRowView.height)
                    y += PullRequestRowView.height + 2
                }
                y += 12 - 2
                gi += 1
            }
            y -= 12
            if let error = model.errorBanner {
                y += 16
                banner.isHidden = false
                banner.text = error
                banner.frame = NSRect(x: x0, y: y, width: w, height: banner.height(forWidth: w))
                y += banner.frame.height
            } else {
                banner.isHidden = true
            }
            // The footer (`py-3 text-xs`).
            if model.truncated && !model.groups.isEmpty {
                y += 16
                if model.loadingMore || !model.canLoadMore {
                    loadMoreButton.isHidden = true
                    footerLabel.isHidden = false
                    footerLabel.text = model.loadingMore ? "Loading more" : "Narrow your search to find more pull requests."
                    footerLabel.frame = NSRect(x: x0, y: y + 12, width: w, height: 16)
                    y += 40
                } else {
                    footerLabel.isHidden = true
                    loadMoreButton.isHidden = false
                    let bw = ceil(loadMoreButton.intrinsicContentSize.width)
                    loadMoreButton.frame = NSRect(x: x0 + (w - bw) / 2, y: y + 12, width: bw, height: 28)
                    y += 52
                }
            } else {
                footerLabel.isHidden = true
                loadMoreButton.isHidden = true
            }
        } else {
            banner.isHidden = true
            footerLabel.isHidden = true
            loadMoreButton.isHidden = true
            if let ghost = bodyView as? PullRequestListGhostView {
                ghost.frame = NSRect(x: x0, y: y, width: w, height: ghost.height)
                y += ghost.height
            } else if let empty = bodyView as? EmptyView {
                // `Empty` is `flex-1 justify-center`: it fills what the page leaves.
                let h = max(empty.height(forWidth: w), viewportHeight - y - 48)
                empty.frame = NSRect(x: x0, y: y, width: w, height: h)
                y += h
            }
        }
        y += 48
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(viewportHeight, y))
    }

    final class Document: DSView {}

    // MARK: Close sweep

    /// `startCloseSweep` (6360 PullRequestsPage.tsx:1084-1180): a Close pressed and dragged closes every open row
    /// between the press and the pointer in the pressed row's group. Covered rows show their busy quick actions;
    /// leaving the list sideways drops the sweep, and Escape ends it.
    func beginCloseSweep(_ origin: PullRequestListEntry, event: NSEvent) {
        guard let window else { return }
        let originKey = PullRequestListLogic.key(origin)
        let m = model
        guard let group = m.groups.first(where: { $0.entries.contains { PullRequestListLogic.key($0) == originKey } }),
              !m.closingKeys.contains(originKey) else { return }
        let order = m.groups.flatMap { $0.entries.map(PullRequestListLogic.key) }
        let inGroup = Dictionary(group.entries.map { (PullRequestListLogic.key($0), $0) }, uniquingKeysWith: { a, _ in a })
        func canClose(_ key: String) -> Bool {
            guard let e = inGroup[key], e.state == "open", !model.closingKeys.contains(key) else { return false }
            return PullRequestListLogic.quickActions(state: e.state, isDraft: e.isDraft, host: e.host, provider: e.provider,
                                                     byHost: model.hostActions).contains("close")
        }
        var swept: [String] = []
        var target: String?
        func show(_ keys: [String]) {
            swept = keys
            let set = Set(keys)
            for (key, row) in rowViews { row.setSweeping(set.contains(key)) }
        }
        func outside(_ windowPoint: NSPoint) -> Bool {
            let p = scroll.convert(windowPoint, from: nil)
            return p.x < 0 || p.x > scroll.bounds.width
        }
        func move(_ windowPoint: NSPoint) {
            if outside(windowPoint) { target = nil; if !swept.isEmpty { show([]) }; return }
            let p = document.convert(windowPoint, from: nil)
            let shown = document.visibleRect
            let y = shown.isEmpty ? p.y : min(max(p.y, shown.minY), shown.maxY - 1)
            var key: String?
            for k in order {
                guard let row = rowViews[k] else { continue }
                if key != nil, row.frame.minY > y { break }
                key = k
            }
            guard let key, key != target else { return }
            target = key
            show(SidebarListView.sweepIds(order, from: originKey, to: key, canApply: canClose))
        }
        target = originKey
        show(SidebarListView.sweepIds(order, from: originKey, to: originKey, canApply: canClose))
        move(event.locationInWindow)
        func finish(close: Bool) {
            let batch = close ? swept.filter(canClose).compactMap { inGroup[$0] } : []
            show([])
            if !batch.isEmpty { onCloseBatch?(batch) }
        }
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown], timeout: .infinity, mode: .eventTracking) { e, stop in
            guard let e else { return }
            switch e.type {
            case .leftMouseDragged: move(e.locationInWindow)
            case .keyDown:
                // Escape ends the sweep and closes nothing.
                if e.keyCode == 53 { stop.pointee = true; finish(close: false) }
            default:
                stop.pointee = true
                finish(close: !outside(e.locationInWindow))
            }
        }
    }
}

/// `PullRequestGroupHeader`: glyph, name, count and a rule to the edge
/// (`flex items-center gap-2 px-3 pb-1 text-xs font-medium text-muted-foreground/70`).
final class GroupHeaderView: DSView {
    private var icon = IconView(name: .layers, size: 14)
    private let label = LabelView("", font: DSFont.ui(12, weight: .medium))
    private let count = LabelView("", font: DSFont.ui(12, weight: .medium))
    private let rule = CALayer()
    private(set) var isVisibleHeader = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        rule.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(rule)
        label.lineHeight = 16
        count.lineHeight = 16
        [icon, label, count].forEach(addSubview)
    }

    func set(_ group: PullRequestListLogic.Group, visible: Bool) {
        isVisibleHeader = visible
        icon.removeFromSuperview()
        icon = IconView(name: group.key == .authored ? .penLine : group.key == .reviewRequested ? .eye : .users, size: 14,
                        strokeColor: Themed.color(\.mutedForeground, 0.7))
        addSubview(icon)
        label.text = group.label
        count.text = "\(group.entries.count)"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 12
        icon.frame = NSRect(x: x, y: 1, width: 14, height: 14); x += 14 + 8
        let lw = ceil(label.textWidth)
        label.frame = NSRect(x: x, y: 0, width: lw + 1, height: 16); x += lw + 8
        let cw = ceil(count.textWidth)
        count.frame = NSRect(x: x, y: 0, width: cw + 1, height: 16); x += cw + 8
        rule.frame = CGRect(x: x, y: 7.5, width: max(8, bounds.width - 12 - x), height: 1)
    }

    override func updateLayer() {
        label.color = Themed.color(\.mutedForeground, 0.7)
        count.color = Themed.color(\.mutedForeground, 0.5)
        rule.backgroundColor = Themed.color(\.border).cgColor(in: self)
    }
}

/// One list row (PullRequestRow.tsx with PullRequestListRow.tsx's lines): the state glyph, then
/// `#n title` with the checks and verdict glyphs and the diff counts on the right, and under it the
/// author, repository and labels with the time on the right. `px-3 py-2.5`, `rounded-md`,
/// `bg-accent` selected, `hover:bg-accent/60`. Shift shows the quick actions.
final class PullRequestRowView: DSView, NSDraggingSource {
    private var dragged = false
    private var canDragContext = true
    static let height: CGFloat = 56
    /// The linked pull requests panel's row (`PULL_REQUEST_ROW_CLASS`, `py-1 pr-1`,
    /// stepping in `1.25rem` per stack layer): 44pt.
    static let panelHeight: CGFloat = 44
    /// Nil on the page; the stack depth in the thread's panel.
    var panelDepth: Int? { didSet { needsLayout = true } }
    /// `head → base` in the panel's meta line.
    private let branches = LabelView("", font: DSFont.mono(11))
    private let connector = CALayer()
    private let glyph = PullRequestStateGlyphView()
    private let number = LabelView("", font: DSFont.mono(12))
    private let title = LabelView("", font: DSFont.ui(14))
    private let watch = IconView(name: .eye, size: 14, strokeColor: Themed.color(\.mutedForeground))
    private var watchTooltip: TooltipController?
    private let checks = CheckStatusGlyph()
    private let review = CheckStatusGlyph()
    private let stack = LabelView("", font: DSFont.ui(12))
    private let stackIcon = IconView(name: .layers, size: 12)
    private let diffStat = PullRequestDiffStatView()
    private let elsewhere = MatchedElsewhereView()
    private let provider = IconView(name: .brandGitHub, size: 12)
    private let avatar = PullRequestAvatarView()
    private let login = LabelView("", font: DSFont.ui(11))
    private let repository = LabelView("", font: DSFont.ui(11))
    private var labelChips: [BadgeView] = []
    private let time = LabelView("", font: DSFont.ui(11))
    private var speedButtons: [ButtonView] = []
    private var speedEnabled: [Bool] = []
    private(set) var configurationCount = 0
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private(set) var entry: PullRequestListEntry?
    private var selected = false
    private var showProvider = false
    private var speedMode = false
    /// No author to show: a linked pull request the host has not been read for.
    private var authorless = false
    var onSelect: ((PullRequestListEntry) -> Void)?
    var onSpeedAction: ((PullRequestListEntry, String) -> Void)?
    /// Close pressed and dragged: the page runs the close sweep.
    var onCloseSweep: ((PullRequestListEntry, NSEvent) -> Void)?
    /// `closing` (a close sweep runs on this row) and `sweeping` (the sweep covers it) show the quick actions busy.
    private var closing = false
    private var sweeping = false
    var onNumberMenu: ((PullRequestListEntry, NSEvent) -> Void)?
    /// The checks glyph pressed (`PullRequestChecksPopover variant="icon"`); the click does not select the row.
    var onChecks: ((PullRequestListEntry, NSView) -> Void)? {
        didSet {
            checks.onClick = onChecks == nil ? nil : { [weak self] glyph in if let self, let e = self.entry { self.onChecks?(e, glyph) } }
        }
    }
    /// The stack count pressed (`PullRequestStackPopover`).
    var onStack: ((PullRequestListEntry, NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 8
        number.lineHeight = 20
        title.lineHeight = 20
        for l in [stack, login, repository, time] { l.lineHeight = 16 }
        diffStat.lineHeight = 16
        [glyph, number, title, watch, checks, review, stackIcon, stack, diffStat, elsewhere, provider, avatar, login, repository, time, branches].forEach(addSubview)
        watch.isHidden = true
        watch.setAccessibilityLabel("Watching")
        watchTooltip = TooltipController.attach(to: watch, text: "Watching: the agent wakes when checks finish, someone comments, or the branch conflicts")
        branches.lineHeight = 16
        branches.truncation = .middle
        connector.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(connector)
        setAccessibilityRole(.button)
    }

    /// A linked pull request's row (ThreadPullRequestsPanel.tsx `LinkRow`): the snapshot, or the
    /// link alone while the host has not been read.
    func configure(link line: ThreadPullRequests.Line, nowMs: Int64) {
        let link = line.link
        // The newest read wins over the snapshot saved with the link (#48696 at 6360).
        let status = PullRequestSummaryStore.merged(link, summary: PullRequestSummaryStore.shared.summary(link))
        let snap = status
        let e = status ?? PullRequestListEntry(provider: "github", host: link.host, projectId: "", repository: link.repository,
                                               number: link.number, title: link.repository, url: link.url,
                                               headBranch: "", baseBranch: "", mergeability: "unknown", updatedAt: "")
        panelDepth = line.depth
        configure(e, selected: false, showProvider: false, matchedElsewhere: false, speedMode: false, nowMs: nowMs)
        canDragContext = snap != nil
        watch.isHidden = link.watch == nil || (snap != nil && snap?.state != "open")
        // Not synced yet: the muted glyph ("Waiting for host state") and `host/repository` in mono.
        authorless = snap == nil || e.author == nil
        repository.font = snap == nil ? DSFont.mono(11) : DSFont.ui(11)
        if snap == nil {
            checks.isHidden = true; review.isHidden = true
            repository.text = "\(link.host)/\(link.repository)"
            glyph.setWaiting()
        }
        branches.text = snap.map { "\($0.headBranch) → \($0.baseBranch)" } ?? ""
        stack.isHidden = line.stackSize == nil
        stackIcon.isHidden = line.stackSize == nil
        if let size = line.stackSize { stack.text = "\(size)" }
        time.text = snap.flatMap { $0.updatedAt.isEmpty ? nil : TimestampFormat.formatRelativeTimeLabel($0.updatedAt, nowMs: nowMs) } ?? ""
        let sources: [String: String] = ["manual": "Linked by you", "created": "Created from this thread", "agent": "Linked by the agent",
                                         "stack": "Found in the stack", "stack-dismissed": "Dismissed"]
        number.setTooltip("\(sources[link.source.rawValue] ?? link.source.rawValue) · \(TimestampFormat.formatRelativeTimeLabel(link.linkedAt.raw, nowMs: nowMs))")
        needsLayout = true
    }

    func configure(_ e: PullRequestListEntry, selected: Bool, showProvider: Bool, matchedElsewhere: Bool, speedMode: Bool,
                   hostActions: [String: Set<String>] = [:], closing: Bool = false, nowMs: Int64) {
        configurationCount += 1
        self.closing = closing
        canDragContext = true
        watch.isHidden = true
        branches.text = ""
        authorless = false
        repository.font = DSFont.ui(11)
        entry = e
        self.selected = selected
        self.showProvider = showProvider
        self.speedMode = speedMode
        glyph.set(state: e.state, isDraft: e.isDraft, mergeability: e.mergeability, baseBranch: e.baseBranch)
        number.text = "#\(e.number)"
        title.text = e.title
        if let s = e.checksState {
            let p = PullRequestStyle.checksState(s)
            checks.set(icon: p.icon, color: p.color)
            checks.isHidden = false
            checks.setTooltip(PullRequestDetailLogic.checksStateLabel(s))
        } else { checks.isHidden = true }
        if let d = e.reviewDecision, let p = PullRequestStyle.reviewDecision(d) {
            review.set(icon: p.icon, color: p.color)
            review.isHidden = false
            review.setTooltip(p.label)
        } else { review.isHidden = true }
        stack.isHidden = e.stack == nil
        stackIcon.isHidden = e.stack == nil
        if let s = e.stack { stack.text = "\(s.position)/\(s.size)" }
        diffStat.additions = e.additions
        diffStat.deletions = e.deletions
        elsewhere.isHidden = !matchedElsewhere
        provider.isHidden = !showProvider
        avatar.actor = e.author
        login.text = e.author?.login ?? "ghost"
        avatar.setTooltip(e.author.map { a in a.name.map { n in n != a.login ? "\(n) (@\(a.login))" : a.login } ?? a.login } ?? "ghost")
        repository.text = e.repository
        labelChips.forEach { $0.removeFromSuperview() }
        // Three slots, each shown once the meta line is wide enough; the last visible one carries "+N".
        labelChips = e.labels.prefix(3).enumerated().map { i, label in PullRequestLabelChip.make(label, overflow: 0) }
        labelChips.forEach(addSubview)
        time.text = TimestampFormat.formatRelativeTimeLabel(e.updatedAt, nowMs: nowMs)
        // Shift's quick actions (2994 PullRequestSpeedActions.tsx:76-78), the ones the row's host can take.
        speedButtons.forEach { $0.removeFromSuperview() }
        speedButtons = []
        do {
            let labels: [String: (String, IconName)] = ["close": ("Close", .gitPullRequestClosed), "merge": ("Merge", .gitMerge),
                                                        "ready": ("Ready for review", .gitPullRequestArrow), "reopen": ("Reopen", .gitPullRequestArrow)]
            let actions = PullRequestListLogic.quickActions(state: e.state, isDraft: e.isDraft, host: e.host, provider: e.provider, byHost: hostActions)
            speedButtons = actions.compactMap { action in labels[action].map { (action, $0.0, $0.1) } }.map { action, label, icon in
                let b = ButtonView(label, icon: icon, variant: action == "close" ? .destructiveOutline : .outline, size: .xs)
                b.iconSize = 12
                b.isEnabled = !(action == "merge" && e.stack != nil)
                b.setTooltip(action == "merge" && e.stack != nil ? "Open this \(ChangeRequestTerminology.of(kind: e.provider).singular) to merge its stack"
                             : action == "close" && onCloseSweep != nil ? "Close immediately, or drag across rows to close several" : "\(label) immediately")
                b.setAccessibilityLabel("\(label) #\(e.number)")
                b.action = { [weak self] in if let entry = self?.entry { self?.onSpeedAction?(entry, action) } }
                if action == "close", onCloseSweep != nil {
                    b.onSweep = { [weak self] event in if let self, let entry = self.entry { self.onCloseSweep?(entry, event) } }
                }
                addSubview(b)
                return b
            }
            speedEnabled = speedButtons.map(\.isEnabled)
            applyBusy()
        }
        setAccessibilityLabel("#\(e.number) \(e.title)")
        restyle()
        needsLayout = true
        needsDisplay = true
    }

    func setSpeedMode(_ visible: Bool) {
        guard speedMode != visible else { return }
        speedMode = visible
        applyBusy()
    }

    func setSweeping(_ on: Bool) {
        guard sweeping != on else { return }
        sweeping = on
        applyBusy()
    }

    /// `SpeedModeGroup` (6360 PullRequestSpeedActions.tsx:166-185): shown while Shift is held or the row is busy;
    /// a busy row's buttons are disabled and show a spinner.
    private func applyBusy() {
        let busy = closing || sweeping
        for (b, enabled) in zip(speedButtons, speedEnabled) {
            b.isHidden = !(speedMode || busy)
            b.showsSpinner = busy
            b.isEnabled = enabled && !busy
        }
        needsLayout = true
    }

    private var speedShown: Bool { speedMode || closing || sweeping }

    private func restyle() {
        number.color = Themed.color(\.mutedForeground)
        title.color = Themed.color(\.foreground)
        for l in [login, repository, time, stack] { l.color = Themed.color(\.mutedForeground) }
        stackIcon.strokeColor = Themed.color(\.mutedForeground)
        branches.color = Themed.color(\.mutedForeground)
        connector.backgroundColor = Themed.color(\.border, 0.7).cgColor(in: self)
        provider.strokeColor = Themed.color(\.mutedForeground)
    }

    override func layout() {
        super.layout()
        var right = bounds.width
        // Speed actions sit outside the row's button, `gap-1 pr-3`.
        if speedShown && !speedButtons.isEmpty {
            right -= 12
            for b in speedButtons.reversed() {
                let bw = ceil(b.intrinsicContentSize.width)
                b.frame = NSRect(x: right - bw, y: (bounds.height - 24) / 2, width: bw, height: 24)
                right -= bw + 4
            }
            right += 4
        }
        let panel = panelDepth != nil
        let x0: CGFloat = panel ? 8 + CGFloat(min(panelDepth ?? 0, 3)) * 20 : 12, top: CGFloat = panel ? 4 : 10
        connector.isHidden = (panelDepth ?? 0) == 0
        connector.frame = CGRect(x: x0 - 8, y: (bounds.height - 24) / 2, width: 1, height: 24)
        glyph.frame = NSRect(x: x0, y: top + 3, width: 16, height: 16)
        let lx = x0 + 16 + 8
        let lr = right - (panel ? 4 : 12)
        // Line 1.
        var r = lr
        let dw = diffStat.width
        if dw > 0 { diffStat.frame = NSRect(x: r - dw, y: top + 2, width: dw, height: 16); r -= dw + 6 }
        if !stack.isHidden {
            let sw = ceil(stack.textWidth)
            stack.frame = NSRect(x: r - sw, y: top + 2, width: sw + 1, height: 16)
            stackIcon.frame = NSRect(x: r - sw - 4 - 12, y: top + 4, width: 12, height: 12)
            r -= sw + 16 + 6
        }
        let nw = ceil(number.textWidth)
        number.frame = NSRect(x: lx, y: top, width: nw + 1, height: 20)
        var x = lx + nw - 1 + 6
        let signals = ([watch, checks, review] as [NSView]).filter { !$0.isHidden }
        let signalsWidth = signals.isEmpty ? 0 : CGFloat(signals.count) * 14 + CGFloat(signals.count - 1) * 4 + 6
        let tw = min(ceil(title.textWidth) + 1, max(0, r - x - signalsWidth))
        title.frame = NSRect(x: x, y: top, width: tw, height: 20)
        x += tw + 6
        for s in signals { s.frame = NSRect(x: x, y: top + 3, width: 14, height: 14); x += 18 }
        // Line 2 (`text-2xs`, 16pt).
        let y2 = top + 20
        let tmw = ceil(time.textWidth)
        time.frame = NSRect(x: lr - tmw, y: y2, width: tmw + 1, height: 16)
        var mx = lx
        let metaRight = lr - tmw - 6
        if !elsewhere.isHidden {
            let ew = min(elsewhere.preferredWidth(metaWidth: metaRight - lx), max(0, metaRight - mx))
            elsewhere.frame = NSRect(x: mx, y: y2 + 0.25, width: ew, height: 16)
            mx += ew + 6
        }
        if !provider.isHidden { provider.frame = NSRect(x: mx, y: y2 + 2.25, width: 12, height: 12); mx += 12 + 6 }
        // `@xs/pr-row-meta` (320): narrower rows show the avatar alone.
        let metaWidth = lr - lx // the `@container/pr-row-meta` line, time included
        avatar.isHidden = authorless
        login.isHidden = authorless || (!panel && metaWidth < 320)
        if !avatar.isHidden {
            avatar.frame = NSRect(x: mx, y: y2 + 1.25, width: 14, height: 14)
            mx += 14 + 4
            if !login.isHidden {
                let w = min(ceil(login.textWidth) + 1, (panel ? 112 : 160) - 18)
                login.frame = NSRect(x: mx, y: y2, width: w, height: 16)
                mx += w + 6
            } else { mx += 2 }
        }
        let rw = min(ceil(repository.textWidth) + 1, max(0, metaRight - mx), panel && !authorless ? 128 : .greatestFiniteMagnitude)
        repository.frame = NSRect(x: mx, y: y2, width: rw, height: 16)
        mx += rw + 6
        branches.isHidden = branches.text.isEmpty
        if !branches.isHidden {
            branches.frame = NSRect(x: mx, y: y2, width: min(ceil(branches.textWidth) + 1, max(0, metaRight - mx)), height: 16)
            mx = branches.frame.maxX + 6
        }
        // Label slots at `@xl` (576) and `@3xl` (768).
        let slots = metaWidth >= 768 ? 3 : metaWidth >= 576 ? 2 : 1
        let shown = min(slots, labelChips.count)
        for (i, chip) in labelChips.enumerated() {
            guard i < shown, let entry else { chip.isHidden = true; continue }
            chip.isHidden = false
            let remaining = entry.labels.count - i - 1
            if i == shown - 1, remaining > 0 {
                let replacement = PullRequestLabelChip.make(entry.labels[i], overflow: remaining)
                chip.title = replacement.title
            } else {
                chip.title = entry.labels[i].name
            }
            let cw = min(160, ceil(chip.intrinsicContentSize.width), max(0, metaRight - mx))
            chip.frame = NSRect(x: mx, y: y2 + 0.25, width: cw, height: 16)
            mx += cw + 4
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = DesignGeometry.radius(8, in: self)
        let fill: NSColor? = selected ? Themed.color(\.accent) : hovered ? Themed.color(\.accent, 0.6) : nil
        layer?.backgroundColor = fill?.cgColor(in: self)
        restyle()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let entry, let url = URL(string: entry.url),
              ["http", "https"].contains(url.scheme ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
    override func mouseDown(with event: NSEvent) { dragged = false }
    override func mouseDragged(with event: NSEvent) {
        guard !dragged, canDragContext, let entry else { return }
        dragged = true
        let pr = PullRequestReference(number: entry.number, title: entry.title, url: entry.url,
            headBranch: entry.headBranch, baseBranch: entry.baseBranch, state: entry.state, isDraft: entry.isDraft)
        guard let data = try? JSONEncoder().encode(pr) else { return }
        let board = NSPasteboardItem()
        board.setData(data, forType: PullRequestDrag.type)
        board.setString(entry.url, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: board)
        let image = NSImage(size: bounds.size)
        image.lockFocus(); title.draw(title.bounds); image.unlockFocus()
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    /// `PULL_REQUEST_PAGE_ROW_CLASS`: `cursor-pointer` (PullRequestListRow.tsx at 6347, #46553).
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseUp(with event: NSEvent) {
        guard !dragged else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let entry, bounds.contains(p) else { return }
        if let onStack, !stack.isHidden, stack.frame.union(stackIcon.frame).insetBy(dx: -2, dy: -4).contains(p) {
            onStack(entry, stack)
            return
        }
        onSelect?(entry)
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let entry, number.frame.insetBy(dx: -2, dy: -2).contains(convert(event.locationInWindow, from: nil)) else { return }
        onNumberMenu?(entry, event)
    }
    override func accessibilityPerformPress() -> Bool { if let entry { onSelect?(entry) }; return true }
}

/// "matched in the description" (PullRequestRow.tsx:189-202): a search glyph in a rounded border,
/// the words from `@xs/pr-row-meta`.
final class MatchedElsewhereView: DSView {
    private let icon = IconView(name: .search, size: 12)
    private let label = LabelView("matched in the description", font: DSFont.ui(10))
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        label.lineHeight = 14
        addSubview(icon); addSubview(label)
        setTooltip("Matched in the description")
    }
    func preferredWidth(metaWidth: CGFloat) -> CGFloat { metaWidth >= 320 ? 4 + 12 + 4 + ceil(label.textWidth) + 4 + 2 : 24 }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 5, y: 2, width: 12, height: 12)
        label.isHidden = bounds.width < 30
        label.frame = NSRect(x: 21, y: 1, width: max(0, bounds.width - 25), height: 14)
    }
    override func updateLayer() {
        layer?.borderColor = Themed.color(\.border, 0.6).cgColor(in: self)
        icon.strokeColor = Themed.color(\.mutedForeground)
        label.color = Themed.color(\.mutedForeground)
    }
}

/// The Filters button's count (`rounded-full bg-muted px-1.5 text-xs text-muted-foreground`).
final class CountPill: DSView {
    private let label = LabelView("", font: DSFont.ui(12))
    var count = 0 { didSet { label.text = "\(count)"; invalidateIntrinsicContentSize(); needsLayout = true } }
    override init(frame frameRect: NSRect) { super.init(frame: frameRect); label.lineHeight = 16; addSubview(label) }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.textWidth) + 12, height: 16) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); layer?.cornerRadius = bounds.height / 2; label.frame = NSRect(x: 6, y: 0, width: bounds.width - 12 + 1, height: 16) }
    override func updateLayer() { layer?.backgroundColor = Themed.color(\.muted).cgColor(in: self); label.color = Themed.color(\.mutedForeground) }
}

/// A centered `flex flex-wrap justify-center gap-2` of buttons, as an `EmptyContent`.
final class ButtonRow: DSView {
    let buttons: [ButtonView]
    init(_ buttons: [ButtonView]) {
        self.buttons = buttons
        super.init(frame: .zero)
        buttons.forEach(addSubview)
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: buttons.map { ceil($0.intrinsicContentSize.width) }.reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 8,
               height: buttons.map(\.intrinsicContentSize.height).max() ?? 0)
    }
    override func layout() {
        super.layout()
        var x = (bounds.width - intrinsicContentSize.width) / 2
        for b in buttons {
            let s = b.intrinsicContentSize
            b.frame = NSRect(x: x, y: 0, width: ceil(s.width), height: s.height)
            x += ceil(s.width) + 8
        }
    }
}

/// The warning row over a list that failed to refresh (`rounded-lg border border-warning/30
/// bg-warning-surface px-3 py-2 text-xs`) with Retry.
final class BannerView: DSView {
    private let label = TextBlockView()
    let retry = ButtonView("Retry", variant: .outline, size: .xs)
    /// The words after the error; the Issues page says "Showing the issues that loaded." (IssuesPage.tsx:508).
    var suffix = " Showing the last pull requests loaded."
    var text = "" { didSet { label.text = text + suffix; needsLayout = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        label.font = DSFont.ui(12)
        label.lineHeight = 16
        addSubview(label)
        addSubview(retry)
    }
    func height(forWidth w: CGFloat) -> CGFloat { max(24, label.height(forWidth: w - 24 - 12 - ceil(retry.intrinsicContentSize.width))) + 16 }
    override func layout() {
        super.layout()
        let rw = ceil(retry.intrinsicContentSize.width)
        retry.frame = NSRect(x: bounds.width - 12 - rw, y: (bounds.height - 24) / 2, width: rw, height: 24)
        let lw = bounds.width - 24 - 12 - rw
        label.frame = NSRect(x: 12, y: 8, width: lw, height: label.height(forWidth: lw))
    }
    override func updateLayer() {
        layer?.cornerRadius = DesignGeometry.radius(10, in: self)
        layer?.borderColor = Themed.color(\.warning, 0.3).cgColor(in: self)
        layer?.backgroundColor = Themed.color(\.warningSurface).cgColor(in: self)
        label.color = Themed.color(\.foreground)
    }
}

/// `PullRequestListGhost` (PullRequestGhosts.tsx:58-93): skeleton rows, the caption where a group
/// header would speak.
final class PullRequestListGhostView: DSView {
    static let titleWidths: [CGFloat] = [0.72, 0.56, 0.64, 0.48, 0.68, 0.52, 0.6]
    static let metaWidths: [CGFloat] = [0.4, 0.32, 0.36, 0.28, 0.44, 0.3, 0.38]
    private let rows: Int
    private let caption: LabelView?
    private var bars: [SkeletonView] = []

    init(rows: Int, caption: String?) {
        self.rows = rows
        self.caption = caption.map { LabelView($0, font: DSFont.ui(12, weight: .medium)) }
        super.init(frame: .zero)
        if let c = self.caption { c.lineHeight = 16; addSubview(c) }
        for _ in 0..<(rows * 5) { let b = SkeletonView(shape: .pill); bars.append(b); addSubview(b) }
        setAccessibilityLabel(caption ?? "Loading pull requests")
    }

    var height: CGFloat { (caption == nil ? 0 : 20) + CGFloat(rows) * 56 + CGFloat(rows - 1) * 2 }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        if let caption { caption.frame = NSRect(x: 12, y: 0, width: bounds.width - 24, height: 16); y = 20 }
        let w = bounds.width
        for i in 0..<rows {
            let b = Array(bars[(i * 5)..<(i * 5 + 5)])
            let inner = w - 24 - 16 - 8 - 8 - 64
            b[0].frame = NSRect(x: 12, y: y + 20, width: 16, height: 16)
            b[0].layer?.cornerRadius = 8
            b[1].frame = NSRect(x: 36, y: y + 10, width: inner * Self.titleWidths[i % 7], height: 16)
            b[2].frame = NSRect(x: 36, y: y + 32, width: inner * Self.metaWidths[i % 7], height: 14)
            b[3].frame = NSRect(x: w - 12 - 48, y: y + 13, width: 48, height: 12)
            b[4].frame = NSRect(x: w - 12 - 64, y: y + 31, width: 64, height: 12)
            y += 58
        }
    }

    override func updateLayer() { caption?.color = Themed.color(\.mutedForeground, DesignGeometry.usesClassic(self) ? 0.7 : 1) }
}

/// `BranchMark` (PullRequestListEmptyState.tsx:24-73): the base line and a branch stopped short of
/// rejoining it, 128 by 80 on a 120 by 72 view box.
final class BranchMarkView: DSView {
    private let joined: Bool
    private let base = CAShapeLayer()
    private let dots = CAShapeLayer()
    private let branch = CAShapeLayer()
    private let dashed = CAShapeLayer()
    private let node = CAShapeLayer()

    init(joined: Bool) {
        self.joined = joined
        super.init(frame: NSRect(x: 0, y: 0, width: 128, height: 80))
        for l in [base, dots, branch, dashed, node] {
            l.lineCap = .round; l.lineJoin = .round; l.fillColor = nil
            l.actions = ["path": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull()]
            layer?.addSublayer(l)
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 128, height: 80) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        // `preserveAspectRatio` meet: 120x72 into 128x80 scales by 1.0667 (width bound), centered.
        let s = min(bounds.width / 120, bounds.height / 72)
        var t = CGAffineTransform(translationX: (bounds.width - 120 * s) / 2, y: (bounds.height - 72 * s) / 2).scaledBy(x: s, y: s)
        let basePath = CGMutablePath(); basePath.move(to: CGPoint(x: 10, y: 58)); basePath.addLine(to: CGPoint(x: 110, y: 58))
        base.path = basePath.copy(using: &t)
        let dotPath = CGMutablePath()
        dotPath.addEllipse(in: CGRect(x: 5, y: 53, width: 10, height: 10))
        dotPath.addEllipse(in: CGRect(x: 105, y: 53, width: 10, height: 10))
        dots.path = dotPath.copy(using: &t)
        let b = CGMutablePath()
        if joined {
            b.move(to: CGPoint(x: 30, y: 58)); b.addCurve(to: CGPoint(x: 54, y: 32), control1: CGPoint(x: 30, y: 40), control2: CGPoint(x: 38, y: 32))
            b.addLine(to: CGPoint(x: 66, y: 32)); b.addCurve(to: CGPoint(x: 90, y: 58), control1: CGPoint(x: 82, y: 32), control2: CGPoint(x: 90, y: 40))
        } else {
            b.move(to: CGPoint(x: 30, y: 58)); b.addCurve(to: CGPoint(x: 54, y: 32), control1: CGPoint(x: 30, y: 40), control2: CGPoint(x: 38, y: 32))
            b.addLine(to: CGPoint(x: 58, y: 32))
            let d = CGMutablePath()
            d.move(to: CGPoint(x: 90, y: 58)); d.addCurve(to: CGPoint(x: 66, y: 32), control1: CGPoint(x: 90, y: 40), control2: CGPoint(x: 82, y: 32))
            d.addLine(to: CGPoint(x: 62, y: 32))
            dashed.path = d.copy(using: &t)
        }
        branch.path = b.copy(using: &t)
        let r: CGFloat = joined ? 5 : 4
        node.path = CGPath(ellipseIn: CGRect(x: 60 - r, y: 32 - r, width: 2 * r, height: 2 * r), transform: &t)
        for l in [base, dots, branch, dashed, node] { l.lineWidth = 2 * s }
        dashed.lineDashPattern = [NSNumber(value: Double(2 * s)), NSNumber(value: Double(7 * s))]
        dashed.isHidden = joined
    }

    override func updateLayer() {
        // `text-muted-foreground/60`; the base `/30`; the dashed half `/50`; the open node `/45`.
        let c60 = Themed.color(\.mutedForeground, 0.6)
        base.strokeColor = Themed.color(\.mutedForeground, 0.3).cgColor(in: self)
        dots.strokeColor = c60.cgColor(in: self)
        dots.fillColor = Themed.color(\.mutedForeground, 0.6 * 0.25).cgColor(in: self)
        branch.strokeColor = c60.cgColor(in: self)
        dashed.strokeColor = Themed.color(\.mutedForeground, 0.5).cgColor(in: self)
        node.strokeColor = (joined ? c60 : Themed.color(\.mutedForeground, 0.45)).cgColor(in: self)
        node.fillColor = joined ? Themed.color(\.mutedForeground, 0.6 * 0.25).cgColor(in: self) : nil
    }
}
