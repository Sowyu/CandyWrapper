import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The inline right panel (RightPanelTabs.tsx, PreviewPanelShell.tsx): a 52px tab bar (`pl-2`,
/// one tab per surface, the + menu) over the active surface, or the "Open a surface" launcher when
/// nothing is active. The window's panel controls sit at the bar's right edge while it is open;
/// `ThreadPanelView` places them. Surfaces here: the diff, the files explorer and file tabs.
final class RightPanelView: DSView {
    static let tabBarHeight: CGFloat = 52
    /// `PREVIEW_PANEL_DEFAULT_WIDTH`, `_MIN_WIDTH` and the sibling column's floor
    /// (usePreviewPanelInlineSize.ts).
    static let defaultWidth: CGFloat = 540
    static let minWidth: CGFloat = 360

    /// T3's chat column floor, `SIBLING_COLUMN_MIN_WIDTH` (usePreviewPanelInlineSize.ts:17).
    static let chatMinWidth: CGFloat = 360

    /// The inline width: the default, at most 70% of the viewport and leaving the chat column
    /// `chatMin` (T3's 360px), never under 360 (`getPreviewPanelMaxWidth`, usePreviewPanelInlineSize.ts:68-73).
    static func width(viewport: CGFloat, container: CGFloat, preferred: CGFloat = defaultWidth,
                      chatMin: CGFloat = chatMinWidth) -> CGFloat {
        let maxWidth = max(minWidth, min((viewport * 0.7).rounded(.down), container.rounded(.down) - chatMin))
        return min(max(preferred, minWidth), maxWidth)
    }

    /// Whether the panel opens as a sheet over the thread: T3's `(max-width: 980px)` (rightPanelLayout.ts:1,
    /// ChatView.tsx:764). Redesign passes a wider `chatMin` and also gets a sheet when the container can't hold that
    /// beside the panel's narrowest; T3's own floor never turns the panel into a sheet, so T3's themes keep T3's rule.
    static func isSheet(viewport: CGFloat, container: CGFloat, chatMin: CGFloat = chatMinWidth) -> Bool {
        viewport <= 980 || (chatMin > chatMinWidth && container.rounded(.down) - chatMin < minWidth)
    }

    var onRenameDevice: ((String, String) -> Void)?
    let device = DevicePanelView()
    /// The surfaces below are built the first time they show (`LazyView`); wire and feed them
    /// through the lazy holders so a closed panel builds nothing.
    let lazyDiff = LazyView { DiffPanelView() }
    let lazyFiles = LazyView { FilesPanelView() }
    let lazyFile = LazyView { FileSurfaceView() }
    let lazyLauncher = LazyView { SurfaceLauncherView() }
    /// A `pull-request` tab's surface and the thread's linked pull requests.
    let lazyPullRequest = LazyView { PullRequestDetailView() }
    let lazyLinkedPullRequests = LazyView { ThreadPullRequestsListView() }
    /// An `issue` tab's surface (4928 IssueDetailPanel).
    let lazyIssue = LazyView { IssueDetailView() }
    /// The Subagents tab's surface (6316 ThreadSubagentsPanel), built when the tab first shows and released when the
    /// panel closes.
    public let lazySubagents = LazyView { SubagentsPanelView() }
    /// The Subagents tab came into view (true) or left it (false): the app feeds the panel only while it shows.
    public var onSubagentsShown: ((Bool) -> Void)?
    private var subagentsShown = false
    var diff: DiffPanelView { lazyDiff.view }
    var files: FilesPanelView { lazyFiles.view }
    var file: FileSurfaceView { lazyFile.view }
    var launcher: SurfaceLauncherView { lazyLauncher.view }
    public var pullRequest: PullRequestDetailView { lazyPullRequest.view }
    public var linkedPullRequests: ThreadPullRequestsListView { lazyLinkedPullRequests.view }
    /// A browser tab's surface; the app shows the active tab's server stream in it.
    public let browser = BrowserPanelView()
    /// A terminal tab's surface (`PersistentThreadTerminalPanel`, ChatView.tsx:1383-1530); the
    /// terminal controller fills it with the active tab's panes.
    public let terminal: TerminalDrawerView = {
        let view = TerminalDrawerView()
        view.isPanel = true
        return view
    }()
    /// Terminal tab titles by surface id: the server's label for the tab's active terminal.
    var terminalTitles: [String: String] = [:] { didSet { if terminalTitles != oldValue { apply(state) } } }
    /// Browser tab titles and favicons by surface id (`surfaceTitle`, `PreviewFavicon`).
    var browserTitles: [String: String] = [:] { didSet { if browserTitles != oldValue { apply(state) } } }
    var browserFavicons: [String: NSImage] = [:] { didSet { if browserFavicons != oldValue { apply(state) } } }
    /// The state a pull request tab's glyph wears, by surface id (`PullRequestSurfaceIcon`).
    var pullRequestStatus: [String: PullRequestStateTone] = [:] { didSet { if pullRequestStatus != oldValue { apply(state) } } }
    /// The state an issue tab's glyph wears, once its detail is read (`IssueSurfaceIcon`, RightPanelTabs.tsx:786-812).
    var issueStatus: [String: IssueState] = [:] { didSet { if issueStatus != oldValue { apply(state) } } }
    /// Side chat tabs' titles and state dots, by surface id (RightPanelTabs.tsx:963-969, :739-760).
    public var sideChatTitles: [String: String] = [:] { didSet { if sideChatTitles != oldValue { apply(state) } } }
    public var sideChatStates: [String: SideChats.TabState] = [:] { didSet { if sideChatStates != oldValue { apply(state) } } }
    /// Side chat tabs that show a subagent, which wear the bot.
    public var subagentTabs: Set<String> = [] { didSet { if subagentTabs != oldValue { apply(state) } } }
    /// The Subagents tab's dot (`subagentsTabStatus`, 6316 ChatView.tsx:2441-2447).
    public var subagentsTabState: SideChats.TabState? { didSet { if subagentsTabState != oldValue { apply(state) } } }
    /// A side chat tab's surface: the app puts the side chat's pane in it while the tab shows.
    public let sideChatHost = SideChatHostView()
    /// The side chat the panel shows now, nil when none does; called when it changes.
    public var onSideChatShown: ((ThreadId?) -> Void)?
    private var shownSideChat: ThreadId?
    /// The linked thread tab showing in `sideChatHost`, read only (5258 LinkedThreadPane.tsx).
    public var onLinkedThreadShown: ((LinkedThreadSurfaceTarget?) -> Void)?
    private var shownLinkedThread: String?
    /// `sideChatsOffered` and why one can't start now (ChatView.tsx:2847-2885): the + menu's Side chat row.
    public var sideChatOffered = false { didSet { syncLauncherSideChat() } }
    public var sideChatDisabledReason: String? { didSet { syncLauncherSideChat() } }
    /// The + menu's and launcher's Subagents row: nil off a server thread, false until the thread has subagents.
    public var subagentsSurface: Bool? { didSet { if subagentsSurface != oldValue { lazyLauncher.set(\.subagents, subagentsSurface) } } }
    /// The launcher lists Side chat where the + menu does (RightPanelTabs.tsx:410-422, passed at :1635-1654).
    private func syncLauncherSideChat() { lazyLauncher.set(\.sideChat, sideChatOffered ? sideChatDisabledReason == nil : nil) }
    let add = ButtonView(nil, icon: .plus, variant: .ghostMuted, size: .iconXs).menuTrigger()
    private var tabs: [PanelTabView] = []
    var tabViews: [PanelTabView] { tabs }
    /// The tab list (`ScrollArea` with hidden scrollbars): clips at `pr-28`, the room the window's
    /// panel controls take, and keeps the active tab in view.
    private let strip = RightPanelTabStripView()
    private let scrollLeft = ButtonView(nil, icon: .chevronLeft, variant: .ghostMuted, size: .iconXs)
    private let scrollRight = ButtonView(nil, icon: .chevronRight, variant: .ghostMuted, size: .iconXs)
    private var revealActiveTab = true
    private var stripOffset: CGFloat = 0
    private let border = CALayer()
    private(set) var state = RightPanelState()

    /// The user picked a tab, closed one, opened a kind from the + menu or the launcher, or asked
    /// for a tab's menu action.
    var onActivate: ((String) -> Void)?
    var onClose: ((String) -> Void)?
    var onAdd: ((RightPanelSurface.Kind) -> Void)?
    var onCloseOthers: ((String) -> Void)?
    var onDuplicateBrowser: ((String) -> Void)?
    var onCloseToRight: ((String) -> Void)?
    var onCloseAll: (() -> Void)?
    var onCopyPath: ((String) -> Void)?
    /// Keep a preview file tab, by surface id.
    var onKeepFile: ((String) -> Void)?
    /// Close or move a shift-click range of tabs (`onCloseSelectedSurfaces`, `onMoveSurfaces`, #43946).
    var onCloseSelected: (([String]) -> Void)?
    var onMoveSelected: (([String], String) -> Void)?
    /// The shift-click range: the tab active when it started and the far end (`selection`, RightPanelTabs.tsx at 6316).
    /// It holds only while its anchor is still the active tab.
    // ponytail: the range is kept by surface ids, not per thread, so two threads that both show diff and files keep it across a switch; add T3's selectionScope if that shows up
    private var selection: (anchor: String, end: String)?
    /// The selected tabs in strip order, empty without a range.
    var selectedIds: [String] {
        guard let (anchor, end) = selection, state.isOpen, anchor == state.activeSurfaceId,
              let a = state.surfaces.firstIndex(where: { $0.id == anchor }),
              let e = state.surfaces.firstIndex(where: { $0.id == end }) else { return [] }
        return state.surfaces[min(a, e)...max(a, e)].map(\.id)
    }

    /// Shift-click: a range from the active tab, or none when it is the active tab itself.
    func extendSelection(to id: String) {
        guard let active = state.activeSurfaceId else { setSelectionEnd(nil); onActivate?(id); return }
        setSelectionEnd(id == active ? nil : id)
    }

    /// `closeSelectedTabs`: false without a range, so `rightPanel.close` closes the active tab instead.
    func closeSelectedTabs() -> Bool {
        let ids = selectedIds
        guard !ids.isEmpty else { return false }
        setSelectionEnd(nil)
        onCloseSelected?(ids)
        return true
    }

    private func setSelectionEnd(_ id: String?) {
        if let anchor = state.activeSurfaceId, let id { selection = (anchor, id) } else { selection = nil }
        let selected = Set(selectedIds)
        for (tab, surface) in zip(tabs, state.surfaces) { tab.isSelected = selected.contains(surface.id) }
    }

    /// Escape in the tab strip drops the range first (RightPanelTabs.tsx `onKeyDown`).
    private func clearSelection() -> Bool {
        guard !selectedIds.isEmpty else { return false }
        setSelectionEnd(nil)
        return true
    }

    /// A tab was dragged to a new index (`onMoveSurface`). Tabs drag only while it is set: the owner must
    /// keep the new order (RightPanelTabs.tsx:130-131 in 2994).
    var onMove: ((String, Int) -> Void)?
    /// What the + menu and the launcher may open (`filesAvailable`, `diffAvailable`).
    var filesAvailable = true { didSet { lazyLauncher.set(\.filesAvailable, filesAvailable) } }
    var diffAvailable = true { didSet { lazyLauncher.set(\.diffAvailable, diffAvailable) } }
    var pullRequestAvailable = false { didSet { lazyLauncher.set(\.pullRequestAvailable, pullRequestAvailable) } }
    var pullRequestsAvailable = false { didSet { lazyLauncher.set(\.pullRequestsAvailable, pullRequestsAvailable) } }
    /// `browserAvailable`: the environment hosts browser tabs (`serverBrowser`).
    var browserAvailable = false { didSet { lazyLauncher.set(\.browserAvailable, browserAvailable) } }
    /// `terminalAvailable`: the thread has a project.
    var terminalAvailable = false { didSet { lazyLauncher.set(\.terminalAvailable, terminalAvailable) } }
    /// The browser profiles (`useBrowserDefaults().profiles`); with more than one the launcher's Browser row offers them.
    var browserProfiles: [(id: String, name: String)] = [] { didSet { lazyLauncher.set(\.browserProfiles, browserProfiles) } }
    var onAddBrowserInProfile: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        add.iconSize = 14
        add.setAccessibilityLabel("Add panel surface")
        TooltipController.redesign(add, "Add to panel") { ActiveKeymap.label(for: "rightPanel.new") }
        add.action = { [weak self] in self?.showAddMenu() }
        border.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(border)
        lazyLauncher.configure { [weak self] launcher in
            launcher.onPick = { [weak self] kind in self?.onAdd?(kind) }
            launcher.onPickBrowserProfile = { [weak self] id in self?.onAddBrowserInProfile?(id) }
        }
        lazyFile.configure { [weak self] file in file.explorer = self?.files }
        strip.onScroll = { [weak self] delta in self?.scrollTabs(delta) }
        scrollLeft.action = { [weak self] in guard let self else { return }; self.scrollTabs(-max(120, self.strip.bounds.width * 0.75)) }
        scrollRight.action = { [weak self] in guard let self else { return }; self.scrollTabs(max(120, self.strip.bounds.width * 0.75)) }
        scrollLeft.setAccessibilityLabel("Scroll tabs left"); scrollRight.setAccessibilityLabel("Scroll tabs right")
        scrollLeft.setTooltip("Scroll tabs left"); scrollRight.setTooltip("Scroll tabs right")
        scrollLeft.iconSize = 14; scrollRight.iconSize = 14
        strip.clipsToBounds = true
        strip.addSubview(add)
        [strip, scrollLeft, scrollRight].forEach(addSubview)
        clipsToBounds = true
    }

    /// Shows `state`'s tabs and its active surface. Inactive surfaces leave the view tree, so a
    /// hidden file tab's web view or player stops.
    func apply(_ state: RightPanelState) {
        revealActiveTab = self.state.activeSurfaceId != state.activeSurfaceId || self.state.surfaces != state.surfaces
        // A tab opened or closed mid-drag (an agent closing a preview) invalidates the drag's indices: drop it.
        if drag != nil, self.state.surfaces != state.surfaces { drag = nil; setAutoScroll(0) }
        self.state = state
        let selected = selectedIds
        if selected.isEmpty { selection = nil }
        tabs.forEach { $0.removeFromSuperview() }
        tabs = state.surfaces.map { surface in
            let favicon = browserFavicons[surface.id]
            let tab = PanelTabView(title: browserTitles[surface.id] ?? terminalTitles[surface.id] ?? sideChatTitles[surface.id] ?? surface.title, identity: icon(for: surface),
                                   tinted: surface.kind != .file && surface.kind != .pullRequest && surface.kind != .issue && favicon == nil)
            tab.isActive = surface.id == state.activeSurfaceId
            tab.isSelected = selected.contains(surface.id)
            tab.onSelect = { [weak self] in self?.setSelectionEnd(nil); self?.onActivate?(surface.id) }
            tab.onShiftSelect = { [weak self] in self?.extendSelection(to: surface.id) }
            tab.onEscape = { [weak self] in self?.clearSelection() ?? false }
            if surface.deviceTarget != nil {
                tab.onRename = { [weak self] value in self?.onRenameDevice?(surface.id, value) }
            }
            if state.isPreviewFile(surface.id) { tab.onKeep = { [weak self] in self?.onKeepFile?(surface.id) } }
            tab.close.action = { [weak self] in self?.onClose?(surface.id) }
            tab.onMenu = { [weak self, weak tab] event in if let tab { self?.showTabMenu(surface, tab: tab, event: event) } }
            tab.onMiddleClick = { [weak self] in self?.onClose?(surface.id) }
            tab.onDrag = { [weak self] phase in self?.dragTab(surface.id, phase) }
            return tab
        }
        tabs.forEach(strip.addSubview)
        let active = state.active
        // A closed panel shows nothing, so it builds nothing.
        let shown = state.isOpen ? active?.kind : nil
        show(lazyDiff, shown == .diff)
        show(lazyFile, shown == .file)
        // A file tab hosts the explorer inside it; only the files tab's own copy leaves here.
        if shown == .files { show(lazyFiles, true) } else if let files = lazyFiles.loaded, files.superview === self { files.removeFromSuperview() }
        show(lazyPullRequest, shown == .pullRequest)
        show(lazyLinkedPullRequests, shown == .pullRequests)
        show(lazyIssue, shown == .issue)
        show(lazySubagents, shown == .subagents)
        show(lazyLauncher, state.isOpen && active == nil)
        if !state.isOpen {
            // A closed panel gives back what its surfaces hold; their controllers refill a rebuilt
            // one. The diff keeps its selected turn, so it stays.
            // ponytail: the diff panel stays built after its first use; release it once it can restore its turn selection
            [lazyFile.release, lazyFiles.release, lazyPullRequest.release, lazyLinkedPullRequests.release, lazyIssue.release,
             lazySubagents.release, lazyLauncher.release].forEach { $0() }
        }
        if (shown == .subagents) != subagentsShown {
            subagentsShown = shown == .subagents
            onSubagentsShown?(subagentsShown)
        }
        if active?.kind == .browser { if browser.superview !== self { addSubview(browser) } } else { browser.removeFromSuperview() }
        if active?.kind == .terminal { if terminal.superview !== self { addSubview(terminal) } } else { terminal.removeFromSuperview() }
        if active?.kind == .device { if device.superview !== self { addSubview(device) } } else { device.removeFromSuperview(); device.viewer.clear() }
        let sideChat = state.isOpen ? active?.sideChatThreadId : nil
        let linked = state.isOpen ? active?.linkedThread : nil
        if sideChat != nil || linked != nil { if sideChatHost.superview !== self { addSubview(sideChatHost, positioned: .below, relativeTo: strip) } } else { sideChatHost.removeFromSuperview() }
        // The old pane goes before the new one comes, so a switch between the two kinds never holds both.
        if linked?.surfaceId != shownLinkedThread, linked == nil { shownLinkedThread = nil; onLinkedThreadShown?(nil) }
        if sideChat != shownSideChat { shownSideChat = sideChat; onSideChatShown?(sideChat) }
        if linked?.surfaceId != shownLinkedThread { shownLinkedThread = linked?.surfaceId; onLinkedThreadShown?(linked) }
        needsLayout = true
    }

    private func show<V: NSView>(_ surface: LazyView<V>, _ shown: Bool) {
        guard shown else { surface.loaded?.removeFromSuperview(); return }
        let view = surface.view
        if view.superview !== self { addSubview(view, positioned: .below, relativeTo: strip) }
    }

    func icon(for surface: RightPanelSurface) -> NSView {
        if case .pullRequest = surface {
            let tone = pullRequestStatus[surface.id]
            return IconView(name: tone.map(PullRequestStyle.icon) ?? .gitPullRequestArrow, size: 12,
                            strokeColor: tone.map(PullRequestStyle.color) ?? Themed.color(\.mutedForeground))
        }
        if case .issue = surface {
            let status = issueStatus[surface.id]
            return IconView(name: status.map(IssueListLogic.icon) ?? .circleDot, size: 12,
                            strokeColor: status.map(IssueListLogic.color) ?? Themed.color(\.foreground))
        }
        if case .sideChat = surface {
            return SideChatTabIcon(state: sideChatStates[surface.id], glyph: subagentTabs.contains(surface.id) ? .bot : .messagesSquare)
        }
        if case .subagents = surface { return SideChatTabIcon(state: subagentsTabState, glyph: .bot) }
        if let image = browserFavicons[surface.id] {
            // `size-3 rounded-sm object-contain`.
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.wantsLayer = true
            view.layer?.cornerRadius = 2
            view.layer?.masksToBounds = true
            view.frame = NSRect(x: 0, y: 0, width: 12, height: 12)
            return view
        }
        return Self.icon(for: surface)
    }

    static func icon(for surface: RightPanelSurface) -> IconView {
        switch surface {
        case .device, .deviceTarget: IconView(name: .smartphone, size: 12, strokeColor: Themed.color(\.foreground))
        case .diff: IconView(name: .fileDiff, size: 12, strokeColor: Themed.color(\.foreground))
        case .files: IconView(name: .files, size: 12, strokeColor: Themed.color(\.foreground))
        case .file(let path, _, _): FileTypeIcon.view(for: path, size: 12)
        case .attachment(let a): FileTypeIcon.view(for: a.name, size: 12)
        case .pullRequest: IconView(name: .gitPullRequestArrow, size: 12, strokeColor: Themed.color(\.mutedForeground))
        case .pullRequests: IconView(name: .link2, size: 12, strokeColor: Themed.color(\.foreground))
        case .issue: IconView(name: .circleDot, size: 12, strokeColor: Themed.color(\.foreground))
        case .browser: IconView(name: .globe2, size: 12, strokeColor: Themed.color(\.foreground))
        case .terminal: IconView(name: .terminalSquare, size: 12, strokeColor: Themed.color(\.foreground))
        case .sideChat: IconView(name: .messagesSquare, size: 12, strokeColor: Themed.color(\.foreground))
        // RightPanelTabs.tsx:726-727 at 5258.
        case .linkedThread: IconView(name: .messagesSquare, size: 12, strokeColor: Themed.color(\.foreground))
        // RightPanelTabs.tsx at 6316: the subagents tab wears the bot.
        case .subagents: IconView(name: .bot, size: 12, strokeColor: Themed.color(\.foreground))
        }
    }

    /// The + menu (RightPanelTabs.tsx:1248-1335): every kind with its letter; only the ones this
    /// app draws are enabled. Letters pick while the menu is open.
    func showAddMenu(fromShortcut: Bool = false) {
        let actions = SurfaceLauncherView.actions(filesAvailable: filesAvailable, diffAvailable: diffAvailable,
                                                  pullRequestAvailable: pullRequestAvailable, pullRequestsAvailable: pullRequestsAvailable,
                                                  browserAvailable: browserAvailable, terminalAvailable: terminalAvailable,
                                                  subagents: subagentsSurface,
                                                  sideChat: sideChatOffered ? sideChatDisabledReason == nil : nil)
        let items = actions.map { action -> MenuItem in
            // An available Browser row is a submenu of the profiles; a click on it opens the default (RightPanelTabs.tsx:1856-1895).
            let profiles = action.kind == .browser ? browserProfiles.map { profile in
                MenuItem(profile.name) { [weak self] in self?.onAddBrowserInProfile?(profile.id) }
            } : []
            var item = profiles.isEmpty ? MenuItem(action.label, icon: action.icon, shortcut: action.shortcut, disabled: action.kind == nil)
                : MenuItem(action.label, icon: action.icon, shortcut: action.shortcut, kind: .submenu(profiles))
            if action.label == "Side chat", action.kind == nil { item.tooltip = sideChatDisabledReason ?? SurfaceLauncherView.sideChatHint }
            item.action = { [weak self] in if let kind = action.kind { self?.onAdd?(kind) } }
            return item
        }
        let menu = MenuPopupView.show(items, from: add, placement: .dropdown)
        // `rightPanel.new` opens the menu through its state (`setAddSurfaceMenuOpen(true)`,
        // RightPanelTabs.tsx:824-827), not a keyboard press on the trigger, so nothing is highlighted.
        if fromShortcut { menu?.highlightedIndex = nil }
        menu?.characterOverride = { [weak self, weak menu] c in
            guard let action = actions.first(where: { $0.shortcut.lowercased() == c.lowercased() }) else { return false }
            if let kind = action.kind { menu?.closeTree(); self?.onAdd?(kind) }
            return true
        }
    }

    /// The tab context menu (RightPanelTabs.tsx:939-1010).
    private func showTabMenu(_ surface: RightPanelSurface, tab: NSView, event: NSEvent) {
        let index = state.surfaces.firstIndex { $0.id == surface.id } ?? 0
        var items: [MenuItem] = []
        if surface.deviceTarget != nil {
            var rename = MenuItem("Rename")
            rename.action = { [weak self] in
                (tab as? PanelTabView)?.beginRename()
            }
            items.append(rename)
        }
        if state.isPreviewFile(surface.id) {
            var keep = MenuItem("Keep open")
            keep.action = { [weak self] in self?.onKeepFile?(surface.id) }
            items.append(keep)
        }
        if let path = surface.filePath {
            var copy = MenuItem("Copy path")
            copy.action = { [weak self] in self?.onCopyPath?(path) }
            items.append(copy)
        }
        // RightPanelTabs.tsx:1531-1536 at 6360. ponytail: no "Mute tab", whose overlay is the desktop app's own tab.
        if surface.kind == .browser {
            let tabId = surface.browserTabId
            var duplicate = MenuItem("Duplicate", disabled: !browserAvailable || tabId == nil || onDuplicateBrowser == nil)
            duplicate.action = { [weak self] in if let tabId { self?.onDuplicateBrowser?(tabId) } }
            items.append(duplicate)
        }
        var close = MenuItem("Close"); close.action = { [weak self] in self?.onClose?(surface.id) }
        if selectedIds.contains(surface.id) {
            close = MenuItem("Close selected tabs"); close.action = { [weak self] in _ = self?.closeSelectedTabs() }
        }
        var others = MenuItem("Close others", disabled: state.surfaces.count <= 1); others.action = { [weak self] in self?.onCloseOthers?(surface.id) }
        var right = MenuItem("Close to the right", disabled: index >= state.surfaces.count - 1); right.action = { [weak self] in self?.onCloseToRight?(surface.id) }
        var all = MenuItem("Close all", disabled: state.surfaces.isEmpty); all.action = { [weak self] in self?.onCloseAll?() }
        items += [close, others, right, all]
        MenuPopupView.showContextMenu(items, in: tab, at: tab.convert(event.locationInWindow, from: nil))
    }

    /// The tab being dragged: its index, how far the pointer moved, the index it would drop at, where the tabs
    /// rest along the scrolled content and where the dragged one started in the strip.
    private var drag: (index: Int, offset: CGFloat, over: Int, rest: [NSRect], start: CGFloat)?
    /// dnd-kit's scroll intent (`useScrollIntent`): the strip scrolls only toward a side the pointer has moved to.
    private var dragIntent: (left: Bool, right: Bool) = (false, false)
    /// Where the press landed in the dragged tab.
    private var dragGrab: CGFloat = 0
    /// Auto-scroll while the pointer sits near an edge: points per 5 ms tick, signed.
    private(set) var autoScrollSpeed: CGFloat = 0
    private var autoScrollLink: CADisplayLink?
    var isAutoScrolling: Bool { autoScrollLink != nil }
    var tabStripOffset: CGFloat { stripOffset }
    private var autoScrollLast: CFTimeInterval?

    /// `SortableTabList` (RightPanelTabs.tsx:813-866 in 2994, dnd-kit): the tab follows the pointer along the
    /// strip and stays inside it (`restrictToHorizontalAxis`, `restrictToFirstScrollableAncestor`), above its
    /// neighbours (`z-10`). The drop target is the tab whose resting center is closest to the dragged tab's
    /// (`closestCenter`); the tabs in between slide aside by its width and the 4px gap
    /// (`horizontalListSortingStrategy`) over 200 ms `ease`. The order commits on release and everything
    /// lands in place at once, as dnd-kit drops without an overlay.
    private func dragTab(_ id: String, _ phase: PanelTabView.DragPhase) {
        guard let index = state.surfaces.firstIndex(where: { $0.id == id }), tabs.indices.contains(index) else { return }
        switch phase {
        case .began(let grab):
            guard onMove != nil else { return }
            if !selectedIds.contains(id) { setSelectionEnd(nil) }
            drag = (index, 0, index, tabs.map { $0.frame.offsetBy(dx: stripOffset, dy: 0) }, tabs[index].frame.minX)
            dragIntent = (false, false)
            dragGrab = grab
            tabs[index].layer?.zPosition = 10
        case .moved(let dx):
            guard let current = drag, current.index == index else { return }
            if dx < current.offset { dragIntent.left = true } else if dx > current.offset { dragIntent.right = true }
            drag?.offset = dx
            layoutDrag()
            updateAutoScroll()
        case .ended:
            guard let ended = drag, ended.index == index else { return }
            drag = nil
            setAutoScroll(0)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for tab in tabs {
                tab.layer?.removeAnimation(forKey: "tab-sort")
                tab.layer?.setAffineTransform(.identity)
                tab.layer?.zPosition = 0
            }
            CATransaction.commit()
            needsLayout = true
            guard ended.over != index else { return }
            // A selected tab takes the rest of the selection with it (`onMoveSurfaces`, #43946).
            let selected = selectedIds, target = state.surfaces[ended.over].id
            if selected.count > 1, selected.contains(id), let onMoveSelected {
                if !selected.contains(target) { onMoveSelected(selected, target); Haptics.tap(.generic) }
            } else {
                onMove?(id, ended.over); Haptics.tap(.generic)
            }
        }
    }

    /// Places the dragged tab and its neighbours for the current pointer offset. The dragged tab moves its
    /// frame, so hit testing follows it; the neighbours only slide their layers.
    private func layoutDrag() {
        guard let drag, drag.index < tabs.count, drag.rest.count == tabs.count else { return }
        let rest = drag.rest
        let dragged = rest[drag.index]
        // The tab stays under the pointer while the strip scrolls under it; targets compare along the content.
        let x = min(max(drag.start + drag.offset, 0), max(0, strip.bounds.width - dragged.width))
        let center = x + stripOffset + dragged.width / 2
        let over = rest.indices.min { abs(rest[$0].midX - center) < abs(rest[$1].midX - center) } ?? drag.index
        if over != drag.over { Haptics.tap(.alignment) } // a new drop slot
        self.drag?.over = over
        tabs[drag.index].setFrameOrigin(NSPoint(x: x, y: dragged.minY))
        // A dragged tab inside a selection takes the whole range along (`tabSortingStrategy`, RightPanelTabs.tsx:975-996
        // at 6316): the other selected tabs follow it without a transition, and the tabs it passes slide by the range's
        // width and one gap.
        let ids = selectedIds
        var block = drag.index...drag.index
        if ids.count > 1, let first = state.surfaces.firstIndex(where: { $0.id == ids[0] }),
           (first...(first + ids.count - 1)).contains(drag.index), first + ids.count <= rest.count {
            block = first...(first + ids.count - 1)
        }
        let shift = block.count > 1 ? rest[block.upperBound].maxX - rest[block.lowerBound].minX + (rest[block.lowerBound + 1].minX - rest[block.lowerBound].maxX)
            : dragged.width + 4
        let carried = x + stripOffset - dragged.minX
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for i in block where i != drag.index {
            tabs[i].layer?.removeAnimation(forKey: "tab-sort")
            tabs[i].layer?.setAffineTransform(CGAffineTransform(translationX: carried, y: 0))
            tabs[i].layer?.zPosition = 10
        }
        for (i, tab) in tabs.enumerated() where !block.contains(i) {
            let target: CGFloat = i > block.upperBound && i <= over ? -shift : i < block.lowerBound && i >= over ? shift : 0
            guard let layer = tab.layer, layer.affineTransform().tx != target else { continue }
            let shown = (layer.presentation() ?? layer).affineTransform().tx
            layer.setAffineTransform(CGAffineTransform(translationX: target, y: 0))
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = shown
            slide.toValue = target
            slide.duration = 0.2
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1) // CSS `ease`
            layer.add(slide, forKey: "tab-sort")
        }
        CATransaction.commit()
    }

    /// dnd-kit's auto-scroller with the defaults T3 keeps (its `DndContext` sets no `autoScroll`,
    /// RightPanelTabs.tsx:833-839 in 2994). The pointer starts it inside the outer 20% of the strip
    /// (`defaultThreshold`). The speed ramps linearly from 0 at the zone's inner edge to `acceleration` 10 px at
    /// the strip's edge, applied every `interval` of 5 ms, so up to 2,000 px a second (@dnd-kit/core 6.3.1
    /// core.esm.js:827-890, 1765-1860). Only a side the pointer moved toward scrolls (`useScrollIntent`,
    /// core.esm.js:1886-1913), and it stops at either end. Here the display link steps it, scaled to 5 ms ticks,
    /// and lives only while the pointer sits in a zone.
    private func updateAutoScroll() {
        guard let drag else { return setAutoScroll(0) }
        // `AutoScrollActivator.Pointer`: the pointer itself, not the clamped tab.
        let pointer = drag.start + dragGrab + drag.offset
        let width = strip.bounds.width, threshold = width * 0.2
        guard threshold > 0 else { return setAutoScroll(0) }
        let content = tabs.reduce(0) { $0 + $1.frame.width } + CGFloat(tabs.count) * 4 + 24
        let atLeft = stripOffset <= 0, atRight = stripOffset + width >= content - 0.5
        if !atRight, dragIntent.right, pointer >= width - threshold {
            setAutoScroll(10 * abs((width - threshold - pointer) / threshold))
        } else if !atLeft, dragIntent.left, pointer <= threshold {
            setAutoScroll(-10 * abs((threshold - pointer) / threshold))
        } else {
            setAutoScroll(0)
        }
    }

    private func setAutoScroll(_ speed: CGFloat) {
        autoScrollSpeed = speed
        if speed == 0 {
            autoScrollLink?.invalidate(); autoScrollLink = nil; autoScrollLast = nil
        } else if autoScrollLink == nil, window != nil {
            let link = strip.displayLink(target: self, selector: #selector(autoScrollFired))
            link.add(to: .main, forMode: .common)
            autoScrollLink = link
        }
    }

    @objc private func autoScrollFired(_ link: CADisplayLink) {
        let dt = autoScrollLast.map { link.targetTimestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
        autoScrollLast = link.targetTimestamp
        if !stepAutoScroll(dt) { setAutoScroll(0) }
    }

    /// One auto-scroll step of `dt` seconds. False once the strip is at its end. Tests call it directly.
    @discardableResult
    func stepAutoScroll(_ dt: CFTimeInterval) -> Bool {
        guard autoScrollSpeed != 0 else { return false }
        let before = stripOffset
        revealActiveTab = false
        stripOffset += autoScrollSpeed * CGFloat(dt / 0.005)
        needsLayout = true
        layoutSubtreeIfNeeded() // clamps to the ends and places the dragged tab again
        return stripOffset != before
    }

    private func scrollTabs(_ delta: CGFloat) {
        revealActiveTab = false
        stripOffset += delta
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // `border-l border-border`; the content is `width - 1` wide right of it. Maximized, the panel
        // meets the sidebar's own border and draws none (PreviewPanelShell.tsx:114-118).
        // Redesign's card draws its own rim on every side, so it needs no left border.
        let edge: CGFloat = isMaximized || isCard ? 0 : 1
        border.isHidden = isMaximized || isCard
        border.frame = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
        // Redesign's card shares its top row with the header pill (`CardTopRow`); elsewhere the bar is 52 tall.
        let row = isCard ? cardRow : nil
        let barHeight = row?.tabs.height ?? Self.tabBarHeight
        let contentTop = row?.height ?? Self.tabBarHeight
        if let row {
            strip.frame = NSRect(x: edge + row.tabs.minX, y: row.tabs.minY, width: row.tabs.width, height: row.tabs.height)
        } else {
            strip.frame = NSRect(x: edge + 8, y: 0, width: max(0, bounds.width - edge - 8 - 112), height: Self.tabBarHeight)
        }
        let widths = tabs.map(\.preferredWidth)
        let overflow = widths.reduce(0, +) + CGFloat(tabs.count) * 4 + 24 > strip.bounds.width
        // In the card, overflowing tabs scroll on their own and the + stays put after them, so it is always in reach.
        let pinAdd = row != nil && overflow
        if pinAdd {
            strip.frame.size.width = max(0, strip.frame.width - 28)
            if add.superview !== self { addSubview(add) }
        } else if add.superview !== strip {
            strip.addSubview(add)
        }
        let total = widths.reduce(0, +) + CGFloat(tabs.count) * 4 + (pinAdd ? -4 : 24)
        // In the card a narrower strip keeps the active tab in view.
        if strip.frame.width != lastStripWidth { lastStripWidth = strip.frame.width; if row != nil { revealActiveTab = true } }
        // In the card the arrows go when they would leave less than one tab and the +; the fade and the wheel remain.
        let arrows = overflow && (row == nil || strip.frame.width - 48 >= CardTopRow.minTabRoom - 28)
        scrollLeft.isHidden = !arrows; scrollRight.isHidden = !arrows
        if arrows { strip.frame.size.width = max(0, strip.frame.width - 48) }
        let arrowY = strip.frame.midY - 12
        let arrowX = strip.frame.maxX + (pinAdd ? 28 : 0)
        scrollLeft.frame = NSRect(x: arrowX, y: arrowY, width: 24, height: 24)
        scrollRight.frame = NSRect(x: arrowX + 24, y: arrowY, width: 24, height: 24)
        if revealActiveTab, let i = tabs.firstIndex(where: \.isActive) {
            let start = widths[..<i].reduce(0, +) + CGFloat(i) * 4
            let end = start + widths[i] + (i == tabs.count - 1 && !pinAdd ? 4 + 24 : 0)
            if start < stripOffset { stripOffset = start }
            if end > stripOffset + strip.bounds.width { stripOffset = end - strip.bounds.width }
        }
        stripOffset = max(0, min(stripOffset, total - strip.bounds.width))
        revealActiveTab = false
        scrollLeft.isEnabled = stripOffset > 1
        scrollRight.isEnabled = stripOffset + strip.bounds.width < total - 1
        syncStripFade(left: row != nil && scrollLeft.isEnabled, right: row != nil && scrollRight.isEnabled)
        let tabY = (barHeight - 24) / 2
        var x: CGFloat = -stripOffset
        for (tab, w) in zip(tabs, widths) {
            tab.frame = NSRect(x: x, y: tabY, width: w, height: 24)
            x += w + 4
        }
        layoutDrag()
        add.frame = pinAdd ? NSRect(x: strip.frame.maxX + 4, y: strip.frame.midY - 12, width: 24, height: 24)
            : NSRect(x: x, y: tabY, width: 24, height: 24)
        let content = NSRect(x: edge, y: contentTop, width: max(0, bounds.width - edge), height: max(0, bounds.height - contentTop))
        lazyDiff.loaded?.frame = content
        if let files = lazyFiles.loaded, files.superview === self { files.frame = content }
        lazyFile.loaded?.frame = content
        lazyPullRequest.loaded?.frame = content
        lazyLinkedPullRequests.loaded?.frame = content
        lazyIssue.loaded?.frame = content
        lazySubagents.loaded?.frame = content
        browser.frame = content
        terminal.frame = content
        device.frame = content
        sideChatHost.frame = content
        // The launcher centers against the whole panel (`pb-(--workspace-topbar-height)`).
        lazyLauncher.loaded?.frame = NSRect(x: edge, y: content.minY, width: content.width, height: max(0, content.height - contentTop))
        // The card clips every surface to its corners, the WKWebView and the terminal included.
        if let layer {
            layer.cornerRadius = isCard ? RedesignTokens.Radius.panel : 0
            layer.cornerCurve = .continuous
            layer.masksToBounds = isCard
            layer.borderWidth = isCard ? 1 : 0
        }
    }

    /// Redesign draws the panel as a card inset from the window (the user, 2026-11-21: "do the curve out at the corners
    /// and also extend it upwards"): rounded, clipped, with a rim and no left border.
    var isCard = false { didSet { if isCard != oldValue { needsLayout = true; needsDisplay = true } } }
    /// Redesign's card's top row: its tabs share it with the header pill, which floats in the card's top right corner,
    /// and the maximize button left of the pill. The panel's owner sets it from the card's width and the pill's.
    var cardRow: CardTopRow? { didSet { if cardRow != oldValue { needsLayout = true } } }

    /// Fades the tab strip's edges where more tabs sit past them.
    private func syncStripFade(left: Bool, right: Bool) {
        guard let layer = strip.layer else { return }
        guard left || right, strip.bounds.width > 0 else { layer.mask = nil; return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stripFade.frame = layer.bounds
        stripFade.startPoint = CGPoint(x: 0, y: 0.5); stripFade.endPoint = CGPoint(x: 1, y: 0.5)
        let f = NSNumber(value: Double(min(0.4, RedesignTokens.Space.l / strip.bounds.width)))
        let clear = NSColor.clear.cgColor, opaque = NSColor.black.cgColor
        stripFade.colors = [left ? clear : opaque, opaque, opaque, right ? clear : opaque]
        stripFade.locations = [0, f, NSNumber(value: 1 - f.doubleValue), 1]
        layer.mask = stripFade
        CATransaction.commit()
    }
    private let stripFade = CAGradientLayer()
    private var lastStripWidth: CGFloat = -1

    /// Over the thread in a narrow window.
    var isSheet = false { didSet { if isSheet != oldValue { needsDisplay = true } } }
    var isMaximized = false { didSet { if isMaximized != oldValue { needsLayout = true } } }

    override func updateLayer() {
        layer?.backgroundColor = (isSheet ? Themed.color(\.background) : Themed.color(\.background)).cgColor(in: self)
        border.backgroundColor = Themed.color(\.border).cgColor(in: self)
        // A terminal tab with the keyboard turns the card's rim a step whiter, as the drawer's card does.
        let dark = effectiveAppearance.isDark, keyed = terminal.superview === self && terminal.hasKeyFocus
        layer?.borderColor = isCard ? (keyed ? RedesignTokens.Surface.keyRim(dark: dark) : RedesignTokens.Surface.rim(dark: dark)).cgColor : nil
    }
}

/// One panel tab: `h-6 max-w-36 rounded-md pl-1.5 pr-2 gap-0.5 text-xs`, the identity glyph that
/// turns into a close button on hover, the title; `bg-accent` when active, `hover:bg-accent/60`.
final class PanelTabView: DSView {
    let close: PanelTabCloseButton
    private let title: LabelView
    private var renameInput: InputView?
    var onRename: ((String) -> Void)?
    /// A preview file tab: its title is italic and a double click keeps it (RightPanelTabs.tsx at 6347, #49834).
    var onKeep: (() -> Void)? {
        didSet { title.font = onKeep == nil ? DSFont.ui(12) : NSFontManager.shared.convert(DSFont.ui(12), toHaveTrait: .italicFontMask) }
    }
    var isActive = true { didSet { restyle() } }
    /// In a shift-click range: `bg-primary/15 ring-1 ring-inset ring-primary/50 hover:bg-primary/20` (#43946).
    var isSelected = false { didSet { if isSelected != oldValue { restyle() } } }
    private var hovered = false { didSet { if hovered != oldValue { close.isTabHovered = hovered; restyle() } } }
    private var tracking: NSTrackingArea?
    var onSelect: (@MainActor () -> Void)?
    var onShiftSelect: (@MainActor () -> Void)?
    /// Escape while the tab has focus; true when it was used.
    var onEscape: (@MainActor () -> Bool)?
    private var pressShift = false
    var onMenu: (@MainActor (NSEvent) -> Void)?
    var onMiddleClick: (@MainActor () -> Void)?
    /// `began` carries where the press landed in the tab; `moved` how far the pointer has gone since.
    enum DragPhase { case began(CGFloat), moved(CGFloat), ended }
    /// Drag to reorder. The tab starts dragging once the pointer moves 6px from the press (`PointerSensor`
    /// `activationConstraint: { distance: 6 }`, RightPanelTabs.tsx:822 in 2994); a drag selects nothing.
    var onDrag: (@MainActor (DragPhase) -> Void)?
    private var press: NSPoint?
    private var dragging = false
    /// The tab bar drags the window, its tabs don't (`[-webkit-app-region:no-drag]`, RightPanelTabs.tsx:1220).
    /// In the transparent title bar AppKit still moved the window on a drag from a view that refuses first
    /// responder (measured on macOS 27); the title is a focusable button in T3 anyway.
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    /// A lucide glyph takes the tab's text color (`text-muted-foreground` until
    /// active); file icons keep theirs.
    private let tintedIdentity: IconView?

    init(title text: String, identity: NSView, tinted: Bool = false) {
        tintedIdentity = tinted ? identity as? IconView : nil
        title = LabelView(text, font: DSFont.ui(12))
        close = PanelTabCloseButton(identity: identity, label: "Close \(text)")
        super.init(frame: .zero)
        layer?.cornerRadius = 8
        title.lineHeight = 16
        addSubview(close)
        addSubview(title)
        setLiveTooltip { [weak self] in self.flatMap { $0.title.isTruncated ? $0.title.text : nil } }
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(text)
        restyle()
    }

    convenience init(title text: String, icon: IconName) {
        self.init(title: text, identity: IconView(name: icon, size: 12, strokeColor: Themed.color(\.foreground)), tinted: true)
    }

    var preferredWidth: CGFloat { if renameInput != nil { return 128 }; return min(144, 6 + 16 + 2 + ceil(title.textWidth) + 8) }

    private func restyle() {
        layer?.cornerRadius = DesignGeometry.radius(8, in: self)
        title.color = Themed.color(isActive || isSelected || hovered ? \.foreground : \.mutedForeground)
        tintedIdentity?.strokeColor = title.color
        setAccessibilityValue(isActive || isSelected)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        close.frame = NSRect(x: 6, y: (bounds.height - 16) / 2, width: 16, height: 16)
        title.frame = NSRect(x: 24, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 24 - 8), height: 16)
        renameInput?.frame = NSRect(x: 24, y: 1, width: max(0, bounds.width - 28), height: 22)
    }

    override func updateLayer() {
        let fill: NSColor? = isSelected ? Themed.color(\.primary, hovered ? 0.2 : 0.15)
            : isActive ? Themed.color(\.accent) : hovered ? Themed.color(\.accent, 0.6) : nil
        layer?.backgroundColor = fill?.cgColor(in: self)
        layer?.borderWidth = isSelected ? 1 : 0
        layer?.borderColor = isSelected ? Themed.color(\.primary, 0.5).cgColor(in: self) : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    func beginRename() {
        guard onRename != nil, renameInput == nil else { return }
        let input = InputView(text: title.text, size: .inline)
        input.setAccessibilityLabel("Device tab name")
        renameInput = input; title.isHidden = true; addSubview(input)
        input.onCommit = { [weak self] value in self?.finishRename(value) }
        input.onSubmit = { [weak self, weak input] in self?.finishRename(input?.text) }
        input.onCommand = { [weak self] selector in
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            self?.finishRename(nil); return true
        }
        superview?.superview?.needsLayout = true; needsLayout = true
        window?.makeFirstResponder(input)
    }
    private func finishRename(_ value: String?) {
        guard let input = renameInput else { return }
        renameInput = nil; input.onCommit = nil; input.removeFromSuperview(); title.isHidden = false
        if let value { onRename?(value) }
        superview?.superview?.needsLayout = true
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {
        press = nil
        pressShift = event.modifierFlags.contains(.shift)
        // A shift double-click extends the range instead of renaming a device tab.
        if event.clickCount == 2, !pressShift, let onKeep { onKeep(); press = event.locationInWindow }
        else if event.clickCount == 2, !pressShift, onRename != nil { beginRename() }
        else if event.modifierFlags.contains(.control) { onMenu?(event) } else { press = event.locationInWindow }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, onEscape?() == true { return }
        super.keyDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let press, renameInput == nil else { return }
        let point = event.locationInWindow
        if !dragging {
            guard hypot(point.x - press.x, point.y - press.y) >= 6 else { return }
            dragging = true
            onDrag?(.began(convert(press, from: nil).x))
        }
        onDrag?(.moved(point.x - press.x))
    }
    /// The title is a button (`onClick`, RightPanelTabs.tsx:1305): the tab activates on release, unless it was dragged.
    override func mouseUp(with event: NSEvent) {
        defer { press = nil; dragging = false }
        if dragging { onDrag?(.ended) } else if press != nil { if pressShift, let onShiftSelect { onShiftSelect() } else { onSelect?() } }
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
    // `onAuxClick`: a middle click closes the tab.
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onMiddleClick?() } }
}

/// "Open a surface" (RightPanelTabs.tsx `RightPanelEmptyState`): `max-w-xs py-6`, the heading,
/// then `h-8 gap-2.5 px-2.5 text-sm` rows with a 16px icon and the letter in a Kbd. Unavailable
/// rows are at 50%. A letter opens its surface while the launcher shows.
final class SurfaceLauncherView: DSView {
    struct Action {
        var label: String
        var icon: IconName
        var shortcut: String
        /// Nil: a kind this app does not draw yet, shown disabled.
        var kind: RightPanelSurface.Kind?
    }

    static func actions(filesAvailable: Bool, diffAvailable: Bool, pullRequestAvailable: Bool = false, pullRequestsAvailable: Bool = false,
                        browserAvailable: Bool = false, terminalAvailable: Bool = false, subagents: Bool? = nil, sideChat: Bool? = nil) -> [Action] {
        [Action(label: "Browser", icon: .globe2, shortcut: "B", kind: browserAvailable ? .browser : nil),
         Action(label: "Terminal", icon: .terminalSquare, shortcut: "T", kind: terminalAvailable ? .terminal : nil),
         Action(label: "Files", icon: .files, shortcut: "F", kind: filesAvailable ? .files : nil),
         Action(label: "Diff", icon: .fileDiff, shortcut: "D", kind: diffAvailable ? .diff : nil),
         Action(label: "Pull request", icon: .gitPullRequestArrow, shortcut: "P", kind: pullRequestAvailable ? .pullRequest : nil),
         Action(label: "Linked items", icon: .link, shortcut: "L", kind: pullRequestsAvailable ? .pullRequests : nil),
         Action(label: "Device", icon: .smartphone, shortcut: "M", kind: .device)]
        // Listed on server threads, enabled once the thread has subagents (RightPanelTabs.tsx:459-470, ChatView.tsx:2415-2421).
        + (subagents.map { [Action(label: "Subagents", icon: .bot, shortcut: "A", kind: $0 ? .subagents : nil)] } ?? [])
        // Listed only where side chats are offered (RightPanelTabs.tsx:410-422); nil leaves it out.
        + (sideChat.map { [Action(label: "Side chat", icon: .messagesSquare, shortcut: "S", kind: $0 ? .sideChat : nil)] } ?? [])
    }
    /// `SURFACE_UNAVAILABLE_HINTS.sideChat` (RightPanelTabs.tsx:190).
    static let sideChatHint = "Side chats start after the first message."


    var filesAvailable = true { didSet { rebuild() } }
    var diffAvailable = true { didSet { rebuild() } }
    var pullRequestAvailable = false { didSet { if pullRequestAvailable != oldValue { rebuild() } } }
    var pullRequestsAvailable = false { didSet { if pullRequestsAvailable != oldValue { rebuild() } } }
    var browserAvailable = false { didSet { if browserAvailable != oldValue { rebuild() } } }
    var terminalAvailable = false { didSet { if terminalAvailable != oldValue { rebuild() } } }
    /// Nil where side chats are not offered; false while one can't start yet.
    var sideChat: Bool? { didSet { if sideChat != oldValue { rebuild() } } }
    /// Nil off a server thread; false until the thread has subagents.
    var subagents: Bool? { didSet { if subagents != oldValue { rebuild() } } }
    var browserProfiles: [(id: String, name: String)] = [] { didSet { rebuild() } }
    var onPick: ((RightPanelSurface.Kind) -> Void)?
    var onPickBrowserProfile: ((String) -> Void)?
    private let heading = LabelView("Open a surface", font: DSFont.ui(14, weight: .medium))
    private var rows: [LauncherRow] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heading.alignment = .center
        heading.lineHeight = 20
        addSubview(heading)
        setAccessibilityLabel("Open a surface")
        rebuild()
    }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = Self.actions(filesAvailable: filesAvailable, diffAvailable: diffAvailable, pullRequestAvailable: pullRequestAvailable,
                            pullRequestsAvailable: pullRequestsAvailable, browserAvailable: browserAvailable,
                            terminalAvailable: terminalAvailable, subagents: subagents, sideChat: sideChat).map { action in
            // The profile chooser beside the Browser row, once there is a choice (RightPanelTabs.tsx:526-555).
            let profiles = action.kind == .browser && browserProfiles.count > 1 ? browserProfiles : []
            let row = LauncherRow(action, profiles: profiles)
            row.onClick = { [weak self] in if let kind = action.kind { self?.onPick?(kind) } }
            row.onProfile = { [weak self] id in self?.onPickBrowserProfile?(id) }
            return row
        }
        rows.forEach(addSubview)
        needsLayout = true
    }

    /// The letter keys (`surfaceShortcutActionForKey`), outside typing contexts.
    func handleKey(_ characters: String) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, window != nil,
              let action = Self.actions(filesAvailable: filesAvailable, diffAvailable: diffAvailable, pullRequestAvailable: pullRequestAvailable,
                                        pullRequestsAvailable: pullRequestsAvailable, browserAvailable: browserAvailable,
                            terminalAvailable: terminalAvailable, subagents: subagents, sideChat: sideChat)
                .first(where: { $0.shortcut.lowercased() == characters.lowercased() }), let kind = action.kind else { return false }
        onPick?(kind)
        return true
    }

    override func layout() {
        super.layout()
        let width = min(320, max(0, bounds.width - 48))
        let height = 24 + 20 + 12 + CGFloat(rows.count) * 32 + CGFloat(max(0, rows.count - 1)) * 2 + 24
        var y = max(0, (bounds.height - height) / 2) + 24
        let x = (bounds.width - width) / 2
        heading.frame = NSRect(x: x, y: y, width: width, height: 20)
        y += 20 + 12
        for row in rows {
            row.frame = NSRect(x: x, y: y, width: width, height: 32)
            y += 34
        }
    }

    override func updateLayer() {
        heading.color = Themed.color(\.foreground)
    }
}

final class LauncherRow: DSView {
    let action: SurfaceLauncherView.Action
    private let icon: IconView
    private let label: LabelView
    private let kbd: KbdView
    private let profiles: [(id: String, name: String)]
    /// `size="icon-xs" variant="ghost-muted"` with a 14px chevron, `right-8` and centered.
    private lazy var chooser: ButtonView = {
        let b = ButtonView(icon: .chevronDown, variant: .ghostMuted, size: .iconXs)
        b.setAccessibilityLabel("Open browser in a profile")
        TooltipController.redesign(b, "Open browser in a profile")
        b.action = { [weak self] in self?.showProfiles() }
        return b
    }()
    var onProfile: ((String) -> Void)?
    // `transition-colors group-hover:bg-accent/60` (RightPanelTabs.tsx:511).
    private var hovered = false { didSet { if hovered != oldValue { redisplay(transitioning: .colors) } } }
    private var tracking: NSTrackingArea?
    var onClick: (() -> Void)?

    init(_ action: SurfaceLauncherView.Action, profiles: [(id: String, name: String)] = []) {
        self.action = action
        self.profiles = profiles
        icon = IconView(name: action.icon, size: 16, strokeColor: Themed.color(\.foreground))
        label = LabelView(action.label, font: DSFont.ui(14), color: Themed.color(\.foreground))
        kbd = KbdView(action.shortcut)
        super.init(frame: .zero)
        label.lineHeight = 20
        layer?.cornerRadius = 8
        [icon, label, kbd].forEach(addSubview)
        if !profiles.isEmpty { addSubview(chooser) }
        alphaValue = action.kind == nil ? 0.5 : 1
        setAccessibilityRole(.button)
        setAccessibilityLabel(action.label)
    }

    @MainActor required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 10, y: 8, width: 16, height: 16)
        let k = kbd.intrinsicContentSize
        kbd.frame = NSRect(x: bounds.width - 10 - k.width, y: (32 - k.height) / 2, width: k.width, height: k.height)
        // `pr-7` keeps the label clear of the chooser.
        label.frame = NSRect(x: 36, y: 6, width: max(0, kbd.frame.minX - 10 - 36 - (profiles.isEmpty ? 0 : 28)), height: 20)
        if !profiles.isEmpty { chooser.frame = NSRect(x: bounds.width - 32 - 24, y: 4, width: 24, height: 24) }
    }

    /// `MenuPopup align="end" side="bottom" sideOffset={6}`, one item per profile.
    // ponytail: no `max-w-56` cap, so a 48-character profile name widens the menu; cap MenuPopupView if one shows up
    private func showProfiles() {
        let items = profiles.map { profile -> MenuItem in
            var item = MenuItem(profile.name)
            item.action = { [weak self] in self?.onProfile?(profile.id) }
            return item
        }
        MenuPopupView.show(items, from: chooser, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 6, fallbackAxisSide: .none))
    }

    override func updateLayer() {
        Motion.setBackground(layer, hovered && action.kind != nil ? Themed.color(\.accent, 0.6).cgColor(in: self) : nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() } }
}

/// Wheel scrolling belongs to the tab strip, not the active surface.
private final class RightPanelTabStripView: DSView {
    var onScroll: ((CGFloat) -> Void)?
    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        onScroll?(-delta * (event.hasPreciseScrollingDeltas ? 1 : 16))
    }
}
