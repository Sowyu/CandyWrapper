import AppKit
import DesignSystem

/// The settings pages in T3's nav order (settingsSearch.ts `SETTINGS_SECTION_LABELS`, SettingsSidebarNav.tsx
/// icons). "Project" only shows while a project scope is chosen (`isSettingsOverviewVisible`).
public enum SettingsSection: String, CaseIterable, Sendable {
    case general, appearance, chat, diffs, keybindings, voice, snapShots, providers, tools, threads, browser, devices, scheduledTasks, projects, sourceControl, worktrees, connections, access, secrets, maintenance, beta, about, archive
    case integrations, storage
    /// CandyWrapper's own: the Redesign switch and every Redesign-only setting. Its other experiments sit in Labs.
    case redesign
    /// Reached from General > Diagnostics; not in the nav (`SETTINGS_BREADCRUMB_LABELS`).
    case diagnostics, licenses

    public var label: String {
        switch self {
        case .projects: "Projects"
        case .chat: "Chat"
        case .diffs: "Diffs & pull requests"
        case .threads: "Threads"
        case .browser: "Browser"
        case .devices: "Devices"
        case .worktrees: "Worktrees"
        case .access: "Sharing & access"
        case .secrets: "Secrets"
        case .maintenance: "Maintenance"
        case .about: "About"
        case .general: "General"
        case .appearance: "Appearance"
        case .keybindings: "Keybindings"
        case .voice: "Voice"
        case .snapShots: RedesignCopy.word("SnapShots", "Snapshots")
        case .providers: "Providers"
        case .tools: "Tools"
        case .integrations: "Integrations"
        case .scheduledTasks: "Scheduled tasks"
        case .sourceControl: "Source control & issues"
        case .storage: "Storage"
        case .connections: "Environments"
        case .beta: "Labs"
        case .archive: "Archive"
        case .redesign: "Redesign"
        case .diagnostics: "Diagnostics"
        case .licenses: "Open source licenses"
        }
    }

    var icon: IconName {
        switch self {
        case .projects: .panelsTopLeft
        case .chat: .messageSquareText
        case .diffs: .fileDiff
        case .threads: .messagesSquare
        case .browser: .globe
        case .devices: .smartphone
        case .worktrees: .folderTree
        case .access: .shieldCheck
        case .secrets: .keyRound
        case .maintenance: .wrench
        case .about: .info
        case .general: .settings2
        case .appearance: .palette
        case .keybindings: .keyboard
        case .voice: .volume2 // The default nav draws lucide `mic` (`micIcon`); Redesign uses this.
        case .snapShots: .camera
        case .providers: .bot
        case .tools: .plug // SettingsSidebarNav.tsx:114
        case .integrations: .blocks
        case .scheduledTasks: .calendarClock
        case .sourceControl: .gitBranch
        case .storage: .hardDrive
        case .connections: .server
        case .beta: .flaskConical
        case .archive: .archive
        case .redesign: .paintbrush
        case .diagnostics: .activity
        case .licenses: .fileText
        }
    }

    /// Native deep links keep the pre-3814 aliases while opening the new concern pages.
    public static func fromPath(_ path: String) -> SettingsSection? {
        guard path == "/settings" || path.hasPrefix("/settings/") else { return nil }
        let name = path.dropFirst("/settings".count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch name {
        // The Experimental page merged into Labs (round 3), so its old links land there.
        case "labs", "beta", "experimental": return .beta
        case "archived": return .archive
        case "scheduled-tasks": return .scheduledTasks
        case "snap-shot": return .snapShots
        case "source-control": return .sourceControl
        case "open-source-licenses": return .licenses
        case "integrations": return .browser
        case "storage": return .maintenance
        default: return SettingsSection(rawValue: name) ?? .general
        }
    }

    /// Pages that work.
    public var isAvailable: Bool { true }

    /// T3's nav (settingsSearch.ts:132-175 at 4928) with CandyWrapper's Redesign page after it. The nav lists Project
    /// only for a project scope (`isSettingsOverviewVisible`).
    static let defaultNavGroups: [(label: String?, sections: [SettingsSection])] = [
        (nil, [.general, .appearance, .chat, .diffs, .keybindings, .voice, .snapShots]),
        // 6316 puts Tools after Providers (settingsSearch.ts:158-167), shown only while `showsTools`.
        ("Agents", [.providers, .tools, .threads, .browser, .devices, .scheduledTasks]),
        ("Code", [.projects, .sourceControl, .worktrees]),
        ("Connections", [.connections, .access, .secrets]),
        (nil, [.maintenance, .beta, .about, .archive, .redesign]),
    ]
    /// Redesign's own order, every group labelled. App: the look (Redesign beside Appearance) and the composer's inputs
    /// (Chat, Voice, SnapShots' window capture). Agents: what runs threads, with Archive's archived threads beside Threads.
    /// Code: repositories, their diffs and pull requests, worktrees. System: upkeep, previews, then About last.
    static let redesignNavGroups: [(label: String?, sections: [SettingsSection])] = [
        ("App", [.general, .appearance, .redesign, .keybindings, .chat, .voice, .snapShots]),
        ("Agents", [.providers, .tools, .threads, .archive, .scheduledTasks, .browser, .devices]),
        ("Code", [.projects, .sourceControl, .diffs, .worktrees]),
        ("Connections", [.connections, .access, .secrets]),
        ("System", [.maintenance, .beta, .about]),
    ]
    static func navGroups(dither: Bool) -> [(label: String?, sections: [SettingsSection])] {
        dither ? redesignNavGroups : defaultNavGroups
    }
    static func navSections(dither: Bool) -> [SettingsSection] { navGroups(dither: dither).flatMap(\.sections) }
    static let navSections = navSections(dither: false)

    /// SettingsSidebarNav.tsx `SnapShotIcon` (a `createLucideIcon` glyph outside the generated set).
    static let snapShotIcon = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M8 3H6a3 3 0 0 0-3 3v2M16 3h2a3 3 0 0 1 3 3v2M21 16v2a3 3 0 0 1-3 3h-2M8 21H6a3 3 0 0 1-3-3v-2")),
        IconElement(.rect(x: 7, y: 8, w: 10, h: 8, rx: 2, ry: 2)),
        IconElement(.circle(cx: 12, cy: 12, r: 1.5)),
    ])
}

/// The sidebar while settings are open (AppSidebarLayout.tsx: `SidebarChromeHeader` plus
/// `SettingsSidebarNav`): the brand row, the settings search, one row per page, and "Back" in the footer.
public final class SettingsSidebarView: DSView {
    public let trigger = SidebarTriggerView()
    let backdrop = StageBackdropView()
    private let environmentPill = BadgeView("Nightly", variant: .secondary, size: .sm)
    let brand = SidebarBrandView()
    let search = SidebarSearchFieldView()
    private let searchKbd = KbdView("/")
    public private(set) var items: [SettingsSection: SidebarMenuButtonView] = [:]
    let back = SidebarMenuButtonView("Back", icon: .arrowLeft)
    /// Dither (after Capy): the "← Settings" row under the traffic lights, its nav rows and group labels.
    let ditherHeader = DitherSettingsNavRow("Settings", icon: .arrowLeft)
    private var concernRows: [SettingsSection: DitherSettingsNavRow] = [:]
    private var groupLabels: [String: LabelView] = [:]
    private let navDocument = DSView()
    private lazy var navScroll = ScrollAreaView(documentView: navDocument)
    let ditherBack = DitherSettingsNavRow("Back", icon: .arrowLeft)
    let ditherSignIn = DitherSettingsNavRow("Sign in to T3 Connect", icon: .logIn)
    private let searchFill = CALayer()
    /// Redesign: the hairline between the scrolling nav and the sign-in row under it, so rows cut off at the
    /// nav's foot read as more to scroll rather than the end of the list.
    private let footerRule = CALayer()
    private var isDither: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    /// `T3ConnectSidebarSignIn`: shown while signed out of T3 Connect.
    public let signIn = SidebarMenuButtonView("Sign in to T3 Connect", icon: .logIn)
    /// `T3ConnectSidebarAvatar`: Clerk's `UserButton`, shown while signed in. Opens the account menu.
    public let avatar = T3ConnectAvatarButton()

    /// The footer's T3 Connect slot. `.unavailable` hides both, as T3 does without cloud config.
    public enum T3ConnectSlot: Equatable { case unavailable, signedOut, signedIn(String) }
    public var t3Connect: T3ConnectSlot = .unavailable {
        didSet {
            signIn.isHidden = t3Connect != .signedOut
            if case .signedIn(let identifier) = t3Connect { avatar.email = identifier; avatar.isHidden = false } else { avatar.isHidden = true }
            needsLayout = true
        }
    }
    public var onSignIn: (() -> Void)?
    public var onAccount: ((NSView) -> Void)?
    public var isRouteModal = false {
        didSet {
            for item in Array(items.values) + [signIn] { item.sidebarContext = !isRouteModal }
            if isRouteModal, isDither { revealsSelected = true }
            needsLayout = true
            needsDisplay = true
        }
    }
    public var windowedMac = true { didSet { needsLayout = true } }
    public var stage: SidebarStage = .nightly { didSet { applyStage() } }

    public var selected: SettingsSection = .connections {
        didSet {
            for (section, item) in items { item.isActive = section == selected }
            for (section, item) in concernRows { item.isActive = section == selected }
            // Redesign's modal opens on any page, so its row comes into view too; a row already in view stays put.
            if isRouteModal, isDither, selected != oldValue { revealSelected() }
        }
    }
    /// A search jump can land on a page whose row sits below the nav's fold: the next layout brings it into view. In the
    /// default themes only a jump asks, so picking a page from the nav, or opening one, leaves the nav where it is, as T3 does.
    public func revealSelected() { revealsSelected = true; needsLayout = true }
    private var revealsSelected = false
    /// A project is picked in the scope: the nav lists Project first.
    public var showsProject = false {
        didSet { guard showsProject != oldValue else { return }; needsLayout = true }
    }
    /// Tools while an environment has MCP servers to manage or the gateway on (`useHasMcpGatewayEnvironment`).
    /// Secrets shows while a connected environment enables secret providers (6360 settingsSearch.ts:184-197).
    public var showsSecrets = false {
        didSet { guard showsSecrets != oldValue else { return }; needsLayout = true }
    }
    public var showsTools = false {
        didSet { guard showsTools != oldValue else { return }; needsLayout = true }
    }
    /// `{n} MCP server(s) need(s) attention`, one row per environment above the groups (6316 SettingsSidebarNav.tsx:455-505).
    public var mcpIssues: [McpAttentionNavRow.Issue] = [] {
        didSet {
            guard mcpIssues != oldValue else { return }
            mcpRows.forEach { $0.removeFromSuperview() }
            mcpRows = mcpIssues.map { issue in
                let row = McpAttentionNavRow(issue, showsLabel: mcpIssues.count > 1)
                row.action = { [weak self] in self?.onMcpIssue?(issue.environmentId) }
                navDocument.addSubview(row)
                return row
            }
            needsLayout = true
        }
    }
    /// Opens Tools for that environment.
    public var onMcpIssue: ((String) -> Void)?
    private var mcpRows: [McpAttentionNavRow] = []
    public var onSelect: ((SettingsSection) -> Void)?
    public var onBack: (() -> Void)?
    /// The brand's link to "/" (SidebarChrome.tsx:110-123).
    public var onHome: (() -> Void)?
    public var onToggleSidebar: (() -> Void)?
    /// A search result was chosen (`handleSearchResultClick`): the page opens at its anchor.
    public var onSearchResult: ((SettingsSearchItem) -> Void)?

    /// The items search runs over (`useAvailableSettingsSearchItems`).
    public var searchItems: [SettingsSearchItem] = SettingsSearch.available(SettingsSearchAvailability()) { didSet { runSearch() } }
    public private(set) var results: [SettingsSearchItem] = []
    public private(set) var activeResult = 0
    private(set) var resultRows: [SettingsSearchResultRow] = []
    private let noResults = LabelView("No settings found", font: DSFont.ui(12), color: Themed.color(\.sidebarMutedForeground, sidebar: true))
    private var isSearching: Bool { !search.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(backdrop)
        addSubview(environmentPill)
        ClientSettingsStore.shared.observe { [weak self] keys in
            if keys.contains("environmentIdentificationMode") { self?.applyStage() }
        }
        addSubview(brand)
        addSubview(trigger)
        search.field.setAccessibilityLabel("Search settings")
        search.clearButton.setAccessibilityLabel("Clear settings search")
        search.onChange = { [weak self] _ in self?.activeResult = 0; self?.runSearch() }
        search.onCommand = { [weak self] selector in self?.searchCommand(selector) ?? false }
        addSubview(search)
        addSubview(searchKbd)
        noResults.alignment = .center
        noResults.lineHeight = 16
        noResults.isHidden = true
        addSubview(noResults)
        for section in SettingsSection.navSections {
            let item = SidebarMenuButtonView(section.label, icon: section.icon)
            if section == .snapShots { item.iconDefinition = SettingsSection.snapShotIcon }
            if section == .voice { item.iconDefinition = SettingsSection.micIcon }
            item.isEnabled = section.isAvailable
            item.isActive = section == selected
            item.isHidden = section == .projects && !showsProject
            item.action = { [weak self] in self?.select(section) }
            items[section] = item
            addSubview(item)
        }
        // T3 Connect's sidebar sign-in sits above the utility row (SettingsSidebarNav.tsx:352-362), WP6.4.
        back.action = { [weak self] in self?.onBack?() }
        brand.action = { [weak self] in self?.onHome?() }
        addSubview(back)
        signIn.action = { [weak self] in self?.onSignIn?() }
        signIn.isHidden = true
        addSubview(signIn)
        avatar.action = { [weak self] in guard let self else { return }; self.onAccount?(self.avatar) }
        avatar.isHidden = true
        addSubview(avatar)
        trigger.action = { [weak self] in self?.onToggleSidebar?() }
        searchFill.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull(), "hidden": NSNull()]
        searchFill.cornerRadius = DitherChrome.controlRadius
        searchFill.borderWidth = 0.5
        layer?.insertSublayer(searchFill, at: 0)
        footerRule.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(footerRule)
        addSubview(navScroll)
        navScroll.scrollsHorizontally = false
        navScroll.hideScrollbars = true
        for item in items.values { navDocument.addSubview(item) }
        for group in SettingsSection.defaultNavGroups + SettingsSection.redesignNavGroups {
            if let title = group.label, groupLabels[title] == nil {
                let label = LabelView(title, font: DSFont.ui(12, weight: .medium), color: Themed.color(\.sidebarMutedForeground, sidebar: true))
                label.lineHeight = 16
                label.color = Themed.color(\.sidebarMutedForeground, 0.8, sidebar: true)
                groupLabels[title] = label
                navDocument.addSubview(label)
            }
        }
        // Added in Redesign's order, so Tab walks the rows top to bottom.
        for section in SettingsSection.navSections(dither: true) {
            let row = DitherSettingsNavRow(section.label, icon: section.icon)
            row.action = { [weak self] in self?.select(section) }
            concernRows[section] = row
            navDocument.addSubview(row)
        }
        ditherHeader.action = { [weak self] in self?.onBack?() }
        ditherBack.action = { [weak self] in self?.onBack?() }
        ditherSignIn.action = { [weak self] in self?.onSignIn?() }
        for v in [ditherHeader, ditherBack, ditherSignIn] { addSubview(v) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Settings")
        applyStage()
    }

    private func select(_ section: SettingsSection) {
        guard section.isAvailable else { return }
        selected = section
        onSelect?(section)
    }

    /// `/` focuses and selects the search (SettingsSidebarNav.tsx:139-167).
    public func focusSearch() {
        window?.makeFirstResponder(search.field)
        search.field.currentEditor()?.selectAll(nil)
    }

    /// The search consumes its first Escape before the route modal dismisses (SettingsSidebarNav.tsx:227-233).
    func consumeSearchEscape() -> Bool {
        // Any typed text, spaces too, clears before Esc closes Settings (#42093, SettingsSidebarNav.tsx at 5258).
        guard !search.text.isEmpty else { return false }
        // Escape on the Clear button clears too and returns to the field (#53280).
        if window?.firstResponder === search.clearButton {
            _ = searchCommand(#selector(NSResponder.cancelOperation(_:)))
            focusSearch()
            return true
        }
        guard let editor = search.field.currentEditor(), window?.firstResponder === editor else { return false }
        return searchCommand(#selector(NSResponder.cancelOperation(_:)))
    }

    /// Sets the query as if typed (tests, captures).
    func setQuery(_ query: String) { search.text = query; activeResult = 0; runSearch() }

    private func runSearch() {
        results = isSearching ? SettingsSearch.search(search.text, in: searchItems) : []
        activeResult = min(activeResult, max(results.count - 1, 0))
        while resultRows.count < results.count {
            let row = SettingsSearchResultRow()
            navDocument.addSubview(row)
            resultRows.append(row)
        }
        for (i, row) in resultRows.enumerated() {
            row.isHidden = i >= results.count
            guard i < results.count else { continue }
            let item = results[i]
            row.configure(item, dither: isDither)
            row.isActive = i == activeResult
            row.action = { [weak self] in self?.choose(item) }
            row.onHover = { [weak self] in self?.setActive(i) }
        }
        noResults.isHidden = !(isSearching && results.isEmpty)
        searchKbd.isHidden = isSearching
        for (section, item) in items { item.isHidden = isSearching }
        if isSearching { revealsResult = true }
        needsLayout = true
    }

    /// Arrow keys keep the active result in view; the pointer is already on the one it picks.
    private var revealsResult = false

    private func setActive(_ i: Int, reveal: Bool = false) {
        guard i != activeResult, results.indices.contains(i) else { return }
        activeResult = i
        for (j, row) in resultRows.enumerated() { row.isActive = j == i }
        if reveal { revealInNav(resultRows[i], margin: 0) }
    }

    /// The query stays after opening a result (#52955); T3 clears it only in the narrow icon rail, which we lack.
    private func choose(_ item: SettingsSearchItem) {
        onSearchResult?(item)
    }

    /// `handleSearchKeyDown`: Escape clears, arrows move the active result, Return opens it.
    private func searchCommand(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            guard !search.text.isEmpty else { return false }
            search.text = ""
            activeResult = 0
            runSearch()
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard !results.isEmpty else { return false }
            setActive((activeResult + 1) % results.count, reveal: true)
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard !results.isEmpty else { return false }
            setActive((activeResult - 1 + results.count) % results.count, reveal: true)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            guard results.indices.contains(activeResult) else { return false }
            choose(results[activeResult])
            return true
        default:
            return false
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStage()
        needsDisplay = true
    }

    public override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = nil
        // Capy's search field: a `--section` fill under a `--border-1` hairline.
        searchFill.backgroundColor = Themed.color(light: \.foreground, 0.04, dark: \.foreground, 0.035).cgColor(in: self)
        searchFill.borderColor = Themed.color(light: \.foreground, 0.08, dark: \.foreground, 0.08).cgColor(in: self)
        footerRule.backgroundColor = RedesignTokens.Surface.rim(dark: effectiveAppearance.isDark).cgColor
    }

    private func applyStage() {
        let mode = ClientSettingsStore.shared.current.string("environmentIdentificationMode")
        // Dither keeps Capy's plain sidebar.
        let artwork = mode == "artwork" && stage == .nightly && !isDither
        backdrop.isHidden = !artwork
        brand.onBackdrop = artwork
        trigger.mediaTint = artwork ? StageBackdropView.ink() : nil
        environmentPill.title = stage == .dev ? "Dev" : "Nightly"
        environmentPill.isHidden = mode != "pill" || stage == .none
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let dither = isDither
        brand.isHidden = dither
        searchKbd.isHidden = dither || isSearching
        back.isHidden = dither
        for item in items.values { item.isHidden = dither || isSearching }
        signIn.isHidden = dither || t3Connect != .signedOut
        for v in [ditherHeader, ditherBack] as [NSView] { v.isHidden = !dither }
        concernRows.values.forEach { $0.isHidden = !dither || isSearching }
        groupLabels.values.forEach { $0.isHidden = isSearching }
        ditherSignIn.isHidden = !dither || t3Connect != .signedOut
        searchFill.isHidden = !dither
        footerRule.isHidden = !dither || ditherSignIn.isHidden || isSearching
        if dither { layoutDither(); return }
        if isRouteModal { layoutModal(); return }
        let w = bounds.width, h = bounds.height
        // `SidebarChromeHeader`, as in the thread sidebar.
        backdrop.frame = NSRect(x: 0, y: 0, width: w, height: 80)
        let controlsLeft = SidebarMetrics.controlsLeft(windowedMac: windowedMac)
        trigger.frame = NSRect(x: controlsLeft + 1, y: (52 - 28) / 2, width: 28, height: 28)
        let bs = brand.intrinsicContentSize
        brand.frame = NSRect(x: SidebarMetrics.titlebarContentLeft(windowedMac: windowedMac), y: 12, width: min(bs.width, max(0, w - 12 - 130)), height: 28)
        let pillSize = environmentPill.intrinsicContentSize
        environmentPill.frame = NSRect(x: brand.frame.maxX + 12, y: 18, width: pillSize.width, height: pillSize.height)
        environmentPill.alphaValue = environmentPill.frame.maxX <= w - 12 ? 1 : 0
        // `SidebarGroup` (p-2), `flex-col gap-2`: the h-8 search row, then `SidebarMenu` rows 4px apart.
        search.frame = NSRect(x: 8, y: 60, width: w - 16, height: 32)
        let kbd = searchKbd.intrinsicContentSize
        searchKbd.frame = NSRect(x: w - 8 - 8 - kbd.width, y: 60 + (32 - kbd.height) / 2, width: kbd.width, height: kbd.height)
        let y: CGFloat = 60 + 32 + 8
        if isSearching {
            // "No settings found" (`px-2 py-6 text-center text-xs`), then the results (`min-h-10`, p-2, gap-1).
            noResults.frame = NSRect(x: 16, y: y + 24, width: w - 32, height: 16)
        }
        layoutConcernNavigation(top: y, bottom: h - (t3Connect == .signedOut ? 88 : 48), dither: false)
        // `SidebarFooter` (`px-2 py-1 gap-2`): the sign-in row above `flex items-center gap-1` of Back and the avatar.
        let row: CGFloat = avatar.isHidden ? 32 : 36
        let rowY = h - 4 - row
        back.frame = NSRect(x: 8, y: rowY + (row - 32) / 2, width: w - 16 - (avatar.isHidden ? 0 : 36 + 4), height: 32)
        avatar.frame = NSRect(x: w - 8 - 36, y: rowY, width: 36, height: 36)
        signIn.frame = NSRect(x: 8, y: rowY - 8 - 32, width: w - 16, height: 32)
    }

    /// SettingsSidebarNav.tsx:255-438, without the thread sidebar's titlebar and Back row.
    private func layoutModal() {
        let w = bounds.width, h = bounds.height
        noResults.color = Themed.color(\.sidebarMutedForeground)
        avatar.sidebarContext = false
        for v in [brand, trigger, backdrop, environmentPill, back] as [NSView] { v.isHidden = true }
        search.frame = NSRect(x: 8, y: 8, width: max(0, w - 16), height: 32)
        let kbd = searchKbd.intrinsicContentSize
        searchKbd.frame = NSRect(x: w - 16 - kbd.width, y: 8 + (32 - kbd.height) / 2, width: kbd.width, height: kbd.height)
        if isSearching {
            noResults.frame = NSRect(x: 16, y: 72, width: max(0, w - 32), height: 16)
        }
        layoutConcernNavigation(top: 48, bottom: h - (avatar.isHidden ? (signIn.isHidden ? 0 : 48) : 52), dither: false)
        // #26180: the account hit area has its own px-2 py-1 inside SidebarFooter's px-2 py-1.
        avatar.frame = NSRect(x: 8, y: h - 44, width: 36, height: 36)
        signIn.frame = NSRect(x: 8, y: h - 40, width: max(0, w - 16), height: 32)
    }


    /// Dither, after Capy's settings sidebar: the traffic lights keep the 52pt titlebar row (the window draws back and
    /// forward at its right end), then "← Settings" with the collapse button, a filled search field and 28pt nav rows
    /// in labelled groups; Sign in and Back as rows in the footer. In the route modal the page's close control
    /// replaces the titlebar row, the "← Settings" row and Back, so the search field leads.
    private func layoutDither() {
        let w = bounds.width, h = bounds.height
        let rowH = DitherSettingsNavRow.height
        avatar.sidebarContext = !isRouteModal
        for v in [ditherHeader, ditherBack, trigger] as [NSView] { v.isHidden = isRouteModal }
        var y: CGFloat = 8
        if !isRouteModal {
            y = DitherChrome.band
            ditherHeader.frame = NSRect(x: 8, y: y, width: max(0, w - 16 - 28 - 4), height: rowH)
            trigger.frame = NSRect(x: w - 8 - 28, y: y, width: 28, height: 28)
            y += rowH + 6
        }
        search.frame = NSRect(x: 8, y: y, width: max(0, w - 16), height: rowH)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        searchFill.frame = search.frame
        CATransaction.commit()
        y += rowH + 10
        if isSearching {
            noResults.frame = NSRect(x: 16, y: y + 24, width: w - 32, height: 16)
        }
        let footer: CGFloat = avatar.isHidden ? rowH : 36
        let rowY = h - 8 - footer
        if isRouteModal {
            // The nav scrolls inside the modal and stops 8pt above its edge, or above the pinned foot row. A rule marks
            // the foot whenever rows run under it, so a cut-off row reads as more to scroll.
            let foot: CGFloat = avatar.isHidden ? (ditherSignIn.isHidden ? 8 : rowH + 16) : 52
            // A row cut at either edge fades out, so the nav reads as scrolling.
            if navScroll.scrollFade != isDither { navScroll.fadeSize = RedesignTokens.Space.l; navScroll.scrollFade = isDither }
            layoutConcernNavigation(top: y, bottom: h - foot, dither: true)
            avatar.frame = NSRect(x: 8, y: h - 44, width: 36, height: 36)
            ditherSignIn.frame = NSRect(x: 8, y: h - 8 - rowH, width: max(0, w - 16), height: rowH)
            footerRule.frame = CGRect(x: 16, y: h - foot + 3.5, width: max(0, w - 32), height: 1)
            footerRule.isHidden = isSearching || (ditherSignIn.isHidden && navDocument.frame.height <= navScroll.frame.height)
            return
        }
        layoutConcernNavigation(top: y, bottom: h - (t3Connect == .signedOut ? 88 : 48), dither: true)
        ditherBack.frame = NSRect(x: 8, y: rowY + (footer - rowH) / 2, width: w - 16 - (avatar.isHidden ? 0 : 36 + 4), height: rowH)
        avatar.frame = NSRect(x: w - 8 - 36, y: rowY, width: 36, height: 36)
        ditherSignIn.frame = NSRect(x: 8, y: rowY - 2 - rowH, width: w - 16, height: rowH)
        footerRule.frame = CGRect(x: 16, y: ditherSignIn.frame.minY - 4.5, width: max(0, w - 32), height: 1)
    }
    private func layoutConcernNavigation(top: CGFloat, bottom: CGFloat, dither: Bool) {
        navScroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bottom - top))
        var y: CGFloat = 0
        groupLabels.values.forEach { $0.isHidden = true }
        if isSearching { layoutResults(); return }
        // `flex flex-col gap-4`: the warnings come first, a gap above the groups.
        for row in mcpRows {
            row.isHidden = isSearching
            guard !isSearching else { continue }
            row.frame = NSRect(x: 8, y: y, width: max(0, bounds.width - 16), height: McpAttentionNavRow.height)
            y += McpAttentionNavRow.height + (row === mcpRows.last ? (dither ? 12 : 16) : 16)
        }
        for (index, group) in SettingsSection.navGroups(dither: dither).enumerated() {
            if index > 0 { y += dither ? 12 : 16 }
            if let title = group.label, let label = groupLabels[title] {
                label.isHidden = isSearching
                // Nightly 3754 SettingsSidebarNav.tsx:368-380: 16px heading, then gap-1.
                label.color = Themed.color(\.sidebarMutedForeground, dither ? 1 : 0.8, sidebar: !isRouteModal)
                label.frame = NSRect(x: 16, y: y + (dither ? 4 : 0), width: max(0, bounds.width - 32), height: 16)
                y += dither ? 28 : 20
            }
            for section in group.sections {
                let row: NSView? = dither ? concernRows[section] : items[section]
                if section == .tools, !showsTools || isSearching { row?.isHidden = true; continue }
                if section == .secrets, !showsSecrets || isSearching { row?.isHidden = true; continue }
                row?.frame = NSRect(x: 8, y: y, width: max(0, bounds.width - 16), height: dither ? 28 : 32)
                y += dither ? 30 : 36
            }
            // SettingsSidebarNav.tsx:379-400: gap-1 separates rows; gap-4 separates groups.
            if !DesignGeometry.usesClassic(self), !group.sections.isEmpty { y -= 4 }
        }
        navDocument.frame.size = NSSize(width: bounds.width, height: y)
        if revealsSelected, let row: NSView = dither ? concernRows[selected] : items[selected], navScroll.bounds.height > 0 {
            revealsSelected = false
            revealInNav(row, margin: 8)
        }
    }

    /// The results take the nav's place and scroll there, so a long list never runs over the footer.
    private func layoutResults() {
        for row in mcpRows { row.isHidden = true }
        var y: CGFloat = 0
        for row in resultRows where !row.isHidden {
            row.frame = NSRect(x: 8, y: y, width: max(0, bounds.width - 16), height: SettingsSearchResultRow.height)
            y += SettingsSearchResultRow.height + 4
        }
        navDocument.frame.size = NSSize(width: bounds.width, height: max(0, y - 4))
        guard revealsResult else { return }
        revealsResult = false
        if resultRows.indices.contains(activeResult), results.indices.contains(activeResult) { revealInNav(resultRows[activeResult], margin: 0) }
    }

    /// Scrolls the nav just far enough to show `row`.
    private func revealInNav(_ row: NSView, margin: CGFloat) {
        // From the nav's own height, since the inner scroll view takes its new size only on its next layout.
        let height = navScroll.bounds.height, top = navScroll.scrollView.contentView.bounds.origin.y
        let rowTop = navDocument.isFlipped ? row.frame.minY : navDocument.bounds.height - row.frame.maxY
        var y = top
        if rowTop < top { y = rowTop - margin } else if rowTop + row.frame.height > top + height { y = rowTop + row.frame.height + margin - height }
        if y != top {
            navScroll.layoutSubtreeIfNeeded()
            let flippedY = navDocument.isFlipped ? y : navDocument.bounds.height - height - y
            navScroll.scroll(to: NSPoint(x: 0, y: max(0, min(flippedY, navDocument.bounds.height - height))))
        }
    }

}

/// Dither's settings nav row (after Capy's sidebar nav): 28pt, a 16pt icon and a 13pt medium label, 6pt corners,
/// Capy's translucent fill on hover and when selected.
final class DitherSettingsNavRow: ControlView {
    static let height: CGFloat = 28
    private var icon: IconView
    private let label: LabelView
    var isActive = false { didSet { setAccessibilitySelected(isActive); needsDisplay = true } }
    var iconDefinition: IconDefinition? {
        didSet {
            guard let iconDefinition else { return }
            icon.removeFromSuperview()
            icon = IconView(definition: iconDefinition, size: 16, color: Themed.color(\.sidebarMutedForeground, sidebar: true))
            addSubview(icon)
            needsLayout = true
            needsDisplay = true
        }
    }

    init(_ text: String, icon name: IconName) {
        icon = IconView(name: name, size: 16)
        label = LabelView(text, font: DSFont.ui(13, weight: .medium), color: Themed.color(\.sidebarForeground, sidebar: true))
        super.init(frame: .zero)
        scalesWhenPressed = false
        label.lineHeight = 20
        addSubview(icon)
        addSubview(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        label.frame = NSRect(x: 32, y: (bounds.height - 20) / 2, width: max(0, bounds.width - 40), height: 20)
    }

    override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }

    override func updateLayer() {
        layer?.cornerRadius = DitherChrome.controlRadius
        let fill: NSColor? = isActive ? Themed.color(\.sidebarRowSelected, sidebar: true)
            : state.hoverOrPressed ? Themed.color(\.sidebarRowHover, sidebar: true) : nil
        layer?.backgroundColor = fill?.cgColor(in: self)
        // Keyboard focus shows T3's ring (`focus-visible:ring-2 ring-ring`), as Dither's tabs do.
        layer?.borderWidth = state.focusVisible ? 2 : 0
        layer?.borderColor = state.focusVisible ? Themed.color(\.ring).cgColor(in: self) : nil
        // Capy: muted labels that brighten on hover and selection; icons stay muted.
        let lit = isActive || state.hoverOrPressed
        label.color = Themed.color(\.sidebarForeground, lit ? 1 : 0.82, sidebar: true)
        if iconDefinition == nil { icon.strokeColor = Themed.color(\.sidebarMutedForeground, sidebar: true) }
    }
}

/// One settings search result (SettingsSidebarNav.tsx:296-322): `SidebarMenuButton size="sm"` with
/// `h-auto min-h-10 items-start`, the page's icon (`size-4`, sidebar icon color), the title (14px
/// medium) over the page label (`text-2xs`, muted at 75%). The active result is `data-active`.
final class SettingsSearchResultRow: ControlView {
    static let height: CGFloat = 8 + 20 + 16 + 8
    private let decoration = BoxDecorationLayer()
    private var icon = IconView(name: .settings2, size: 14)
    private let title = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.sidebarForeground))
    private let subtitle = LabelView("", font: DSFont.ui(11), color: Themed.color(\.sidebarMutedForeground, 0.75))
    var isActive = false { didSet { restyle() } }
    private var dither = false
    var onHover: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        decoration.host = self
        layer?.addSublayer(decoration)
        title.lineHeight = 20
        subtitle.lineHeight = 16
        for v in [icon, title, subtitle] as [NSView] { addSubview(v) }
        icon.strokeColor = Themed.color(\.sidebarMutedForeground, 0.6, sidebar: dither)
        setAccessibilityRole(.button)
        restyle()
    }

    /// A search result row: its title over the name of the page it opens.
    func configure(_ item: SettingsSearchItem, dither: Bool = false) {
        self.dither = dither
        title.color = Themed.color(\.sidebarForeground, sidebar: dither)
        subtitle.color = Themed.color(\.sidebarMutedForeground, 0.75, sidebar: dither)
        // The result names the nav page it opens, as the nav lists it in either look.
        let label = item.to.label
        title.text = item.title
        subtitle.text = label
        icon.removeFromSuperview()
        let color = dither ? Themed.color(\.sidebarMutedForeground, 0.6, sidebar: dither) : Themed.color(\.sidebarIconColor, sidebar: dither)
        icon = (item.to == .snapShots ? IconView(definition: SettingsSection.snapShotIcon, size: dither ? 14 : 16, color: color)
                : IconView(name: item.to.icon, size: dither ? 14 : 16, strokeColor: color))
        addSubview(icon)
        restyle()
        needsLayout = true
        setAccessibilityLabel("\(item.title), \(label)")
    }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        if state.hovered && !old.hovered { onHover?() }
        restyle()
    }

    private func restyle() {
        var box = BoxStyle()
        box.radius = dither ? RedesignTokens.Radius.control : 8
        if state.hovered { box.fill = Themed.color(\.sidebarRowHover, sidebar: dither) }
        if isActive { box.fill = Themed.color(\.sidebarRowSelected, sidebar: dither) }
        decoration.boxStyle = box
        // `hover:[&>svg]` and `data-[active=true]:[&>svg]:text-sidebar-foreground` beat the icon's own muted class.
        icon.strokeColor = isActive || state.hovered ? Themed.color(\.sidebarForeground, sidebar: dither)
            : (dither ? Themed.color(\.sidebarMutedForeground, 0.6, sidebar: dither) : Themed.color(\.sidebarIconColor, sidebar: dither))
    }

    override func layout() {
        super.layout()
        decoration.layout(boxSize: bounds.size)
        // SettingsSidebarNav.tsx (#38944): the 16pt icon sits in a 20pt box, centered on the title's line.
        icon.frame = NSRect(x: 8, y: dither ? 11 : 10, width: dither ? 14 : 16, height: dither ? 14 : 16)
        let textX: CGFloat = dither ? 30 : 32
        title.frame = NSRect(x: textX, y: 8, width: max(0, bounds.width - textX - 8), height: 20)
        subtitle.frame = NSRect(x: textX, y: 28, width: max(0, bounds.width - textX - 8), height: 16)
    }
}

/// Clerk's `UserButton` trigger (`rounded-lg p-1 hover:bg-sidebar-row-hover`, avatar `size-7`).
public final class T3ConnectAvatarButton: ControlView {
    var sidebarContext = true { didSet { if sidebarContext != oldValue { needsDisplay = true } } }
    private let avatar = ClerkAvatarView(size: 28)
    public var email = "" {
        didSet {
            setAccessibilityLabel("Open user button")
            setTooltip(email)
        }
    }
    /// The account image, decoded at display size, or nil for the initials.
    public var image: CGImage? { get { avatar.image } set { avatar.image = newValue } }
    public var initials: String { get { avatar.initials } set { avatar.initials = newValue } }
    public var seed: String { get { avatar.seed } set { avatar.seed = newValue } }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        layer?.cornerRadius = 10
        addSubview(avatar)
        setAccessibilityRole(.button)
    }

    public override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }

    public override func updateLayer() {
        layer?.cornerRadius = sidebarContext ? 10 : 8
        layer?.backgroundColor = state.hoverOrPressed ? Themed.color(\.sidebarRowHover, sidebar: sidebarContext).cgColor(in: self) : nil
    }

    public override func layout() {
        super.layout()
        avatar.frame = NSRect(x: 4, y: 4, width: 28, height: 28)
    }
}

/// Clerk's `Avatar` (clerk-js `ui/elements/Avatar.tsx`): the user's image in a circle, or their initials
/// when there is no image or it failed to load.
public final class ClerkAvatarView: DSView {
    private let circle = CALayer()
    private let initialsLabel: LabelView
    private let size: CGFloat
    public var image: CGImage? { didSet { circle.contents = image; initialsLabel.isHidden = image != nil; needsDisplay = true } }
    public var initials = "" { didSet { initialsLabel.text = initials } }
    /// The account's stable id. Without an image Redesign draws its `PixelSprites` avatar in place of the initials.
    public var seed = "" { didSet { if seed != oldValue { needsDisplay = true } } }

    public init(size: CGFloat) {
        self.size = size
        initialsLabel = LabelView("", font: DSFont.ui(size * 0.43, weight: .semibold), color: Themed.color(\.foreground))
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        circle.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "backgroundColor": NSNull()]
        circle.contentsGravity = .resizeAspectFill
        circle.masksToBounds = true
        layer?.addSublayer(circle)
        initialsLabel.lineHeight = ceil(size * 0.57)
        initialsLabel.alignment = .center
        addSubview(initialsLabel)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func updateLayer() {
        let dark = effectiveAppearance.isDark
        let sprite = image == nil && !seed.isEmpty && ThemeRuntime.drawsSprites(dark: dark)
        let scale = window?.backingScaleFactor ?? 2
        circle.contentsScale = scale
        circle.magnificationFilter = sprite ? .nearest : .linear
        circle.contents = image ?? (sprite ? PixelSprites.image(seed: seed, points: size, px: Int(size * scale), dark: dark) : nil)
        initialsLabel.isHidden = circle.contents != nil
        circle.backgroundColor = circle.contents == nil ? Themed.color(\.primary, 0.18).cgColor(in: self) : nil
        circle.cornerRadius = cornerRadius
    }

    /// A circle, or under Redesign the rounded square of its sidebar account avatar.
    private var cornerRadius: CGFloat {
        ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? RedesignTokens.Radius.control : bounds.width / 2
    }

    public override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        circle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        circle.cornerRadius = cornerRadius
        circle.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
        let lh = initialsLabel.lineHeight ?? 16
        initialsLabel.frame = NSRect(x: 0, y: (bounds.height - lh) / 2, width: bounds.width, height: lh)
    }
}

/// The settings content area (settings.tsx `SettingsContentLayout`): the 52px `WorkspacePageHeader` with
/// the `Settings / <page>` breadcrumb, then the page in a scroll view (`SettingsPageContainer`,
/// `WorkspacePageContainer`: `scrollbar-gutter: stable both-edges` of 6px, `max-w-5xl` for "wide",
/// `px-6 pt-6 pb-12`, sections `gap-8`).
public final class SettingsPageView: DSView {
    public let header = SettingsHeaderView()
    public let toasts = ToastViewport()
    private let document = PageDocument()
    let scroll: ScrollAreaView
    /// Redesign's card: a hairline under the fixed top row, shown only once the page has scrolled under it.
    let rowRule = CALayer()
    /// Dither (after Capy's settings): the page's own large title at the top of the column, in place of the breadcrumb.
    let ditherTitle = LabelView("", font: DSFont.ui(22, weight: .medium), color: Themed.color(\.foreground))
    /// Capy's line under the title (`text-sm text-muted-foreground`), for a Redesign section.
    let ditherSubtitle = LabelView("", font: DSFont.ui(13), color: Themed.color(\.mutedForeground))
    /// A Redesign section's title and description; nil titles the page with its T3 label.
    public var ditherHeading: (title: String, subtitle: String)? { didSet { needsLayout = true } }
    /// Escape goes back (`useEscapeToGoBack`).
    public var onEscape: (() -> Void)?
    /// Redesign's route modal holds the page in a rounded card (`AppRouteModalView.pageCard`): no header bar, a fixed
    /// 40pt top row with the close and Restore buttons at its right, and the page scrolling below that row.
    public var inCard = false { didSet { if inCard != oldValue { header.floating = inCard; needsLayout = true } } }
    /// `WorkspacePageContainer` width: `max-w-4xl` (readable), `max-w-5xl` (wide), `max-w-6xl` (expanded).
    public var containerWidth: CGFloat = 896 { didSet { needsLayout = true } }

    public var page: (NSView & SettingsGroupRow)? {
        didSet {
            oldValue?.removeFromSuperview()
            if page !== oldValue { pendingReveal = nil }
            if let page { document.addSubview(page) }
            header.section = page == nil ? nil : header.section
            needsLayout = true
        }
    }

    public override init(frame frameRect: NSRect) {
        scroll = ScrollAreaView(documentView: document, scrollbars: .native) // `scrollbar-gutter-both overflow-y-auto` (settingsLayout.tsx:574)
        super.init(frame: frameRect)
        addSubview(scroll)
        addSubview(header)
        addSubview(toasts)
        ditherTitle.lineHeight = 28
        ditherTitle.isHidden = true
        document.addSubview(ditherTitle)
        ditherSubtitle.lineHeight = 20
        ditherSubtitle.isHidden = true
        document.addSubview(ditherSubtitle)
        toasts.layer?.zPosition = 3
        rowRule.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        rowRule.isHidden = true
        layer?.addSublayer(rowRule)
        // Selector observers are removed automatically when the view is deallocated.
        NotificationCenter.default.addObserver(self, selector: #selector(pageScrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.scrollView.contentView)
    }

    /// The card's top row scrolls the page as the bar-less card did before it had a row.
    public override func scrollWheel(with event: NSEvent) {
        if inCard { scroll.scrollView.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    @objc private func pageScrolled() {
        let under = inCard && scroll.scrollView.contentView.bounds.minY > 0
        if rowRule.isHidden == under { rowRule.isHidden = !under }
    }

    public override var acceptsFirstResponder: Bool { true }
    public override func cancelOperation(_ sender: Any?) { onEscape?() }

    /// Lays the page out again after its content changed height.
    public func pageChanged() {
        needsLayout = true; layoutSubtreeIfNeeded()
        if let target = pendingReveal, !target.isHiddenOrHasHiddenAncestor { pendingReveal = nil; reveal(target, highlight: pendingHighlight) }
    }

    /// A search target whose section waits on its data (Issue trackers loads after Source control opens). T3 scrolls
    /// from the target's ref callback, when the element mounts (`useSettingsSearchTarget`, settingsLayout.tsx:159-170
    /// at 4928); here the next height change that shows it scrolls to it once. Another page, another jump or a scroll
    /// to the top drops it.
    private weak var pendingReveal: NSView?
    private var pendingHighlight = true

    /// Scrolls `target` (a row or section of the page) to the middle and pulses it, as a search jump does
    /// (settingsLayout.tsx `scrollAndFocusSettingsTarget`, `block: "center"`).
    public func reveal(_ target: NSView, highlight: Bool = true) {
        pendingReveal = nil
        pageChanged()
        guard !target.isHiddenOrHasHiddenAncestor else { pendingReveal = target; pendingHighlight = highlight; return }
        let rect = document.convert(target.bounds, from: target)
        let visible = scroll.scrollView.contentView.bounds.height
        let y = max(0, min(rect.midY - visible / 2, document.frame.height - visible))
        scroll.scroll(to: NSPoint(x: 0, y: y))
        if highlight { pulseSettingsTarget(target) }
    }

    /// Back to the top for a newly opened page.
    public func scrollToTop() { pendingReveal = nil; scroll.scroll(to: .zero) }

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    /// Dither shows its art under Settings, dimmer than under a thread (`DitherArtView`).
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DitherArtView.setEmphasis(window == nil ? nil : .settings, from: self)
    }

    public override func layout() {
        super.layout()
        let dither = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let bar = inCard ? SettingsHeaderView.floatingHeight : header.barHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bar)
        scroll.frame = NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))
        // Redesign fades a row cut at either edge, as the nav does, so a page that runs on reads as scrolling (G1, round 2).
        if scroll.scrollFade != dither { scroll.fadeSize = RedesignTokens.Space.l; scroll.scrollFade = dither }
        let gutter: CGFloat = 6
        let inner = max(0, bounds.width - 2 * gutter)
        // Dither: Capy's centred column, about 800pt of content; the two-pane pages keep their width.
        let container = min(dither && containerWidth <= 896 ? 848 : containerWidth, inner)
        let contentWidth = max(0, container - 48)
        let x = gutter + (inner - container) / 2 + 24
        let pageHeight = page?.height(forWidth: contentWidth) ?? 0
        ditherTitle.isHidden = !dither || page == nil
        ditherTitle.text = ditherHeading?.title ?? header.plainTitle ?? header.section?.label ?? ""
        ditherSubtitle.text = ditherHeading?.subtitle ?? ""
        ditherSubtitle.isHidden = ditherTitle.isHidden || ditherHeading == nil
        // Capy's title (`text-xl font-medium`) and its description, then 28pt to the first section.
        let subtitleHeight: CGFloat = ditherSubtitle.isHidden ? 0 : 2 + 20
        // In the card the title sits in the fixed top row, centred on close and Restore, while it fits beside them;
        // else it heads the scrolling page right under the row. The page scrolls only below the row, so no row ever
        // runs under the buttons.
        let titleX = (x + 16).rounded()
        var titleWidth = max(0, contentWidth - 32)
        var titleTop: CGFloat = 8
        var inRow = false
        if inCard {
            header.layoutSubtreeIfNeeded()
            let room = header.controlsMinX - 8 - titleX
            inRow = ceil(ditherTitle.textWidth) + 1 <= room
            if inRow { titleWidth = min(titleWidth, room) }
            // In the row: the title's 28pt line centred in it, in document space (above the scroll's top).
            titleTop = inRow ? (bar - 28) / 2 - bar : 0
        }
        let titleHost: NSView = inRow ? self : document
        if ditherTitle.superview !== titleHost { titleHost.addSubview(ditherTitle) }
        let subtitleTop = max(0, titleTop + 28 + 2)
        let top: CGFloat = dither ? (ditherSubtitle.isHidden ? titleTop + 28 : subtitleTop + 20) + 28 : 24
        ditherTitle.frame = NSRect(x: titleX, y: inRow ? titleTop + bar : titleTop, width: titleWidth, height: 28)
        ditherSubtitle.frame = NSRect(x: titleX, y: subtitleTop, width: max(0, contentWidth - 32), height: 20)
        document.frame = NSRect(x: 0, y: 0, width: scroll.bounds.width, height: max(scroll.bounds.height, top + pageHeight + 48))
        page?.frame = NSRect(x: x.rounded(), y: top, width: contentWidth, height: pageHeight)
        toasts.frame = ToastViewport.frame(in: bounds, dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rowRule.frame = NSRect(x: 0, y: bar - 1, width: bounds.width, height: 1)
        rowRule.backgroundColor = RedesignTokens.Surface.rim(dark: effectiveAppearance.isDark).cgColor
        CATransaction.commit()
        pageScrolled()
    }

    final class PageDocument: DSView {}
}

/// `WorkspacePageHeader` with `SettingsBreadcrumb`: "Settings / Connections", 14px medium, `gap-3`,
/// 20px gutter. The bar drags the window.
public final class SettingsHeaderView: TopbarDragView {
    static let height: CGFloat = 52
    public var isRouteModal = false { didSet { close.isHidden = !isRouteModal; needsLayout = true; needsDisplay = true } }
    public var barHeight: CGFloat { isRouteModal ? 48 : Self.height }
    public let close = ButtonView(nil, icon: .x, variant: .ghost, size: .iconSm)
    /// Redesign's page card: no bar, only the close and Restore buttons at the right of the card's fixed top row.
    public var floating = false { didSet { if floating != oldValue { needsLayout = true; needsDisplay = true } } }
    /// The card's top row: the page scrolls below it; a 24pt close button 8pt in from the card's top and right.
    static let floatingHeight: CGFloat = 40
    /// The left edge of the floating buttons, for the page title to keep clear of.
    var controlsMinX: CGFloat { restore.isHidden ? close.frame.minX : restore.frame.minX }
    private let root = LabelView("Settings", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.mutedForeground))
    private let slash = LabelView("/", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.iconMuted))
    private let current = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    /// "Restore device defaults" (settings.tsx `RestoreDeviceDefaultsButton`), on General only: `xs ghost`
    /// with a 14pt rotate-ccw glyph in `mx-1`.
    public let restore = ButtonView("Restore device defaults", icon: .rotateCcw, variant: .ghost, size: .xs)

    public var section: SettingsSection? = .connections {
        didSet { current.text = plainTitle ?? section?.label ?? "Settings"; needsLayout = true }
    }
    /// "Pull Requests" as "Pull requests": every word after the first that is a capital and then lowercase letters
    /// loses its capital, so names in capitals or with inner capitals ("PR", "GitHub") stay.
    nonisolated static func sentenceCase(_ title: String) -> String {
        let words = title.split(separator: " ", omittingEmptySubsequences: false)
        return words.enumerated().map { i, w in
            guard i > 0, let first = w.first, first.isUppercase, w.dropFirst().allSatisfy({ $0.isLowercase }) else { return String(w) }
            return first.lowercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    /// A one-crumb page such as "Pull Requests" (`WorkspaceBreadcrumbItem current`).
    public var plainTitle: String? {
        didSet { if plainTitle != nil { section = nil }; current.text = plainTitle ?? section?.label ?? "Settings"; needsLayout = true }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [root, slash, current] { l.lineHeight = 20; addSubview(l) }
        current.text = section?.label ?? "Settings"
        setAccessibilityLabel("Settings breadcrumb")
        restore.iconSize = 14
        restore.isHidden = true
        addSubview(restore)
        close.isHidden = true
        close.setTooltip("Close", shortcut: "Esc")
        close.setAccessibilityLabel("Close")
        addSubview(close)
    }

    public override var mouseDownCanMoveWindow: Bool { !isRouteModal }
    public override func mouseDown(with event: NSEvent) { if !isRouteModal { super.mouseDown(with: event) } }
    /// In the card's top row only the buttons take the pointer; a scroll over the rest of the row reaches the page.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return floating && hit === self ? nil : hit
    }
    public override func mouseUp(with event: NSEvent) { if !isRouteModal { super.mouseUp(with: event) } }
    public override func updateLayer() {
        super.updateLayer()
        layer?.borderWidth = 0
    }
    public override var wantsUpdateLayer: Bool { false }
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isRouteModal, !floating {
            Themed.color(\.border).setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
    }
    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    public override func layout() {
        super.layout()
        let y = (barHeight - 20) / 2
        var x = isRouteModal ? 20 : contentStart
        // Dither: Capy's settings have no breadcrumb, the page shows its own title (`SettingsPageView.ditherTitle`).
        let crumbless = section != nil && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        current.isHidden = crumbless
        // Redesign titles its pills in the sidebar's sentence case ("Pull requests"); T3's own casing stays elsewhere.
        let title = plainTitle ?? section?.label ?? "Settings"
        let shown = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? Self.sentenceCase(title) : title
        if current.text != shown { current.text = shown }
        root.isHidden = section == nil || crumbless
        slash.isHidden = section == nil || crumbless
        if section != nil {
            root.frame = NSRect(x: x, y: y, width: ceil(root.textWidth), height: 20)
            x += ceil(root.textWidth) + 12
            slash.frame = NSRect(x: x, y: y, width: ceil(slash.textWidth), height: 20)
            x += ceil(slash.textWidth) + 12
        }
        current.frame = NSRect(x: x, y: y, width: max(0, min(ceil(current.textWidth) + 1, bounds.width - 20 - x)), height: 20)
        let rw = restore.intrinsicContentSize.width + 8
        if floating {
            for l in [root, slash, current] { l.isHidden = true }
            close.frame = NSRect(x: bounds.width - 8 - 24, y: 8, width: 24, height: 24)
            restore.frame = NSRect(x: close.frame.minX - 4 - rw, y: 8, width: rw, height: 24)
            return
        }
        close.frame = NSRect(x: bounds.width - 8 - 28, y: (barHeight - 28) / 2, width: 28, height: 28)
        restore.frame = NSRect(x: bounds.width - (isRouteModal ? 40 : 20) - rw, y: (barHeight - 24) / 2, width: rw, height: 24)
    }
}
