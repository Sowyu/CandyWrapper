import AppKit
import DesignSystem
import T3Store

/// The Pull Requests route's main area (_chat.pull-requests.tsx:2195-2320): the list column, and
/// beside it the page's own right panel whose tabs are the pull requests opened from the list. The
/// panel is session state (`PULL_REQUESTS_PANEL_REF`, not persisted), half the window wide by default.
public final class PullRequestsPageContainer: DSView, DitherBandPage {
    public var bandLeading: DitherStripLeading? { page.bandTitle }
    public var bandTrailing: NSView? { page.bandControls }
    public let page = PullRequestsPageView()
    public let toasts = ToastViewport()
    let rightPanel = RightPanelView()
    public var detail: PullRequestDetailView { rightPanel.pullRequest }
    public var lazyDetail: LazyView<PullRequestDetailView> { rightPanel.lazyPullRequest }
    public private(set) var panelState = RightPanelState()
    /// The panel changed: activate, close, close others.
    public var onPanelChange: ((RightPanelState) -> Void)?
    public var pullRequestStatus: [String: PullRequestStateTone] {
        get { rightPanel.pullRequestStatus }
        set { rightPanel.pullRequestStatus = newValue }
    }
    /// `RightPanelMaximizeControl`, left of the panel toggle while the panel is open (PullRequestsPage.tsx:1339-1355 at 6360).
    let maximize = ToggleView(nil, icon: .maximize2, variant: .ghost, size: .sm)
    /// The page's own `useState`, not the panel store: it ends when the panel closes (PullRequestsPage.tsx:1181-1183 at 6360).
    public private(set) var maximized = false {
        didSet {
            guard maximized != oldValue else { return }
            maximize.isPressed = maximized
            maximize.icon = maximized ? .minimize2 : .maximize2
            let label = maximized ? "Restore panel size" : "Maximize panel"
            maximize.setAccessibilityLabel(label)
            maximize.setTooltip(label)
            needsLayout = true
        }
    }
    /// The list column is squeezed away (`maximizedAway`): its Mod+F stops working.
    public var maximizedAway: Bool { panelState.isOpen && maximized }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(page)
        addSubview(rightPanel)
        addSubview(maximize)
        maximize.isHidden = true
        maximize.setAccessibilityLabel("Maximize panel")
        maximize.setTooltip("Maximize panel")
        maximize.onPressedChange = { [weak self] _ in self?.toggleMaximized() }
        addSubview(toasts)
        toasts.layer?.zPosition = 3
        rightPanel.isHidden = true
        rightPanel.filesAvailable = false
        rightPanel.diffAvailable = false
        lazyDetail.set(\.context, .page)
        lazyDetail.configure { [weak self] detail in detail.guide.onTourShown = { self?.guideShown() } }
        rightPanel.onActivate = { [weak self] id in self?.mutate { $0.activate(id) } }
        rightPanel.onClose = { [weak self] id in self?.mutate { _ = $0.close(id) } }
        rightPanel.onCloseOthers = { [weak self] id in self?.mutate { _ = $0.closeOthers(id) } }
        rightPanel.onCloseToRight = { [weak self] id in self?.mutate { _ = $0.closeToRight(id) } }
        rightPanel.onCloseAll = { [weak self] in self?.mutate { _ = $0.closeAll() } }
        rightPanel.onMove = { [weak self] id, index in self?.mutate { $0.move(id, to: index) } } // _chat.pull-requests.tsx:2282-2285 in 2994
        rightPanel.onCloseSelected = { [weak self] ids in self?.mutate { _ = $0.close(Set(ids)) } }
        rightPanel.onMoveSelected = { [weak self] ids, target in self?.mutate { $0.move(ids, to: target) } }
    }

    /// Tabs a change closed, for Mod+Shift+T (`useClosedViewStore` with the page's panel ref, 5258
    /// reopenClosedView.ts, #42875, #42745).
    public var onClosed: (([RightPanelSurface]) -> Void)?

    public func mutate(_ change: (inout RightPanelState) -> Void) {
        var next = panelState
        change(&next)
        let removed = panelState.surfaces.filter { s in !next.surfaces.contains { $0.id == s.id } }
        setPanelState(next)
        onPanelChange?(next)
        if !removed.isEmpty { onClosed?(removed) }
    }

    /// `toggleRightPanelMaximized` (PullRequestsPage.tsx:1184-1193 at 6360): a closed panel opens straight into
    /// maximized, if a pull request is there to show.
    public func toggleMaximized() {
        if panelState.isOpen { maximized.toggle(); return }
        guard panelState.active?.pullRequest != nil else { maximize.isPressed = maximized; return }
        mutate { $0.isOpen = true }
        maximized = true
    }

    /// The Guide tab showed a loaded tour (`onGuideShown`, PullRequestsPage.tsx:1194 at 6360).
    public func guideShown() { if panelState.isOpen { maximized = true } }

    public func setPanelState(_ state: RightPanelState) {
        panelState = state
        if !state.isOpen { maximized = false }
        rightPanel.isHidden = !state.isOpen
        rightPanel.apply(state)
        needsLayout = true
    }

    /// `defaultWidth` half the window, clamped like `getPreviewPanelMaxWidth`.
    static func panelWidth(window: CGFloat, container: CGFloat) -> CGFloat {
        let maxWidth = max(RightPanelView.minWidth, min((window * 0.7).rounded(.down), container.rounded(.down) - 360))
        return min(max((window / 2).rounded(.down), RightPanelView.minWidth), maxWidth)
    }

    public override func layout() {
        super.layout()
        let open = panelState.isOpen
        let away = maximizedAway
        let pw = !open ? 0 : away ? bounds.width : Self.panelWidth(window: window?.frame.width ?? bounds.width, container: bounds.width)
        // `inert` and `w-0` (PullRequestsColumn.tsx:179-183 at 6360).
        page.isHidden = away
        page.frame = NSRect(x: 0, y: 0, width: bounds.width - pw, height: bounds.height)
        rightPanel.frame = NSRect(x: bounds.width - pw, y: 0, width: pw, height: bounds.height)
        rightPanel.isMaximized = away
        // With the panel open the page's controls sit over the panel's tab bar, `mr-px` from the right, `gap-1`
        // (`openPanelControls`, PullRequestsPage.tsx:1339-1355). Closed, the toggle goes back to the list's header.
        let toggle = page.panelToggle
        let host: NSView = open ? self : page
        if toggle.superview !== host { host.addSubview(toggle, positioned: .below, relativeTo: open ? toasts : nil) }
        maximize.isHidden = !open
        if open {
            let mid: CGFloat = 26
            var x = bounds.width - 12 - 1
            // Redesign's toggle lives in the tab band, so maximize takes the corner.
            let band = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            for control in band ? [maximize] : [toggle, maximize] {
                let size = control === toggle ? NSSize(width: 28, height: 28) : control.intrinsicContentSize
                x -= size.width
                control.frame = NSRect(x: x, y: (mid - size.height / 2).rounded(), width: size.width, height: size.height)
                x -= 4
            }
        } else {
            page.needsLayout = true
        }
        toasts.frame = ToastViewport.frame(in: bounds, dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark))
    }

    public override var acceptsFirstResponder: Bool { true }

    /// Escape goes back (`useEscapeToGoBack`, _chat.pull-requests.tsx:349) once nothing inside took it.
    public var onEscape: (() -> Void)?
    public override func cancelOperation(_ sender: Any?) { onEscape?() }
}
