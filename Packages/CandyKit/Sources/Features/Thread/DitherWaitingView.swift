import AppKit
import DesignSystem

/// Dither: the background work banner as Capy's quiet indicator under the composer, beside the context ring. A 3x3
/// dot grid (Capy's subagent mark, seen in Capy 2026-10-22) and a short label like "Waiting on subagent", as a quiet
/// control like the machine row and the ring beside it (`DitherPill.quietPatch`; the user, 2026-11-29: not a pill).
/// A click opens a menu with the full title, Show or Open for each subagent, and Stop.
public final class DitherWaitingView: ControlView {
    public private(set) var title = ""
    /// The work holds the thread's completion: the dots ripple. Otherwise they sit still.
    public private(set) var waiting = false
    /// The menu's rows; the controller rebuilds them with each banner update.
    private var entries: [PickerMenuEntry] = []
    private var signature: [String] = []

    /// A menu row: Show, a subagent's title, or Stop.
    public struct Action {
        public var title: String
        public var enabled: Bool
        public var run: @MainActor () -> Void
        public init(_ title: String, enabled: Bool = true, run: @escaping @MainActor () -> Void) {
            self.title = title; self.enabled = enabled; self.run = run
        }
    }
    /// False at narrow widths: only the dots show.
    public var showsLabel = true { didSet { if showsLabel != oldValue { label.isHidden = !showsLabel; needsLayout = true } } }

    private let surface: DitherPillSurface = { let s = DitherPillSurface(); s.quiet = true; return s }()
    /// The hover fill on the quiet patch, as on the machine row.
    private let hoverFill = DSView()
    private let label = LabelView("", font: DSFont.ui(13), color: Themed.color(\.foreground, RedesignTokens.Text.quiet))
    private let dots: [CALayer] = (0..<9).map { _ in CALayer() }
    /// Holds the dots above the pill; AppKit orders a view's own sublayers under its subviews.
    private let grid = DSView()
    private weak var menuPopup: OpenPopup?

    static let dot: CGFloat = 2, pitch: CGFloat = 3.5
    private static var gridSize: CGFloat { 2 * pitch + dot }
    /// The grid centred in the row's 14pt glyph box, so it lines up with the ring and the machine glyph.
    private static var gridX: CGFloat { DitherPill.pad + ((DitherPill.glyph - gridSize) / 2).rounded() }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        layer?.masksToBounds = false
        addSubview(surface)
        hoverFill.isHidden = true
        addSubview(hoverFill)
        label.lineHeight = 16
        addSubview(label)
        addSubview(grid)
        for d in dots {
            d.cornerRadius = RedesignTokens.Radius.capsule(Self.dot)
            d.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
            grid.layer?.addSublayer(d)
        }
        setAccessibilityRole(.popUpButton)
        action = { [weak self] in self?.toggleMenu() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Sets the label, the motion and the menu: `header` (the banner's full title), then `links`, then `stop`. An open
    /// menu takes the new rows.
    public func configure(title: String, waiting: Bool, header: String, links: [Action], stop: Action?) {
        var entries: [PickerMenuEntry] = [.label(header)]
        entries += links.map { a in .option(a.title, checked: false, disabled: !a.enabled, onPick: a.run) }
        if let stop {
            if !links.isEmpty { entries.append(.separator) }
            entries.append(.option(stop.title, checked: false, disabled: !stop.enabled, onPick: stop.run))
        }
        self.entries = entries
        let signature = entries.map { "\($0.kind)|\($0.title)|\($0.disabled)" }
        let changed = signature != self.signature
        self.signature = signature
        if title != self.title {
            self.title = title
            label.text = title
            setAccessibilityLabel(title)
            superview?.needsLayout = true
        }
        if waiting != self.waiting { self.waiting = waiting; updateMotion() }
        if changed, menuPopup != nil { closeMenu(); openMenu() }
    }

    public func width(showingLabel: Bool) -> CGFloat {
        showingLabel ? ceil(DitherPill.textX + label.textWidth + DitherPill.pad) : DitherPill.height
    }

    public override func layout() {
        super.layout()
        surface.frame = bounds
        let gx = showsLabel ? Self.gridX : ((bounds.width - Self.gridSize) / 2).rounded()
        let gy = ((bounds.height - Self.gridSize) / 2).rounded()
        grid.frame = NSRect(x: gx, y: gy, width: Self.gridSize, height: Self.gridSize)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let fill = hoverFill.layer { DitherPill.placeFill(fill, in: bounds, quiet: true) }
        for (i, d) in dots.enumerated() {
            d.frame = CGRect(x: CGFloat(i % 3) * Self.pitch, y: CGFloat(i / 3) * Self.pitch, width: Self.dot, height: Self.dot)
        }
        CATransaction.commit()
        label.frame = NSRect(x: DitherPill.textX, y: ((bounds.height - 16) / 2).rounded(), width: max(0, bounds.width - DitherPill.textX - DitherPill.pad), height: 16)
    }

    public override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = nil
        let lit = state.hoverOrPressed
        let rest = waitsOnUser ? Themed.color(\.infoForeground) : Themed.color(\.foreground, RedesignTokens.Text.quiet)
        let dot = (lit ? Themed.color(\.foreground, 0.85) : rest).cgColor(in: self)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for d in dots { d.backgroundColor = dot }
        hoverFill.layer?.backgroundColor = RedesignTokens.State.fill(state, dark: effectiveAppearance.isDark)?.cgColor
        CATransaction.commit()
        label.color = lit ? Themed.color(\.foreground) : rest
    }

    /// Work only the user can finish: the label and dots take the info color, as T3 tints its
    /// "Waiting on you" icon `text-info-foreground` (ThreadActivityBanners.tsx:310-311 at 6316).
    public var waitsOnUser = false { didSet { if waitsOnUser != oldValue { needsDisplay = true } } }

    public override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        needsDisplay = true
        hoverFill.isHidden = !state.hoverOrPressed
    }


    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    // MARK: Motion

    /// A wave across the grid, one 1.2s loop, only while waiting, shown and on screen; hidden views run nothing.
    private func updateMotion() {
        let runs = waiting && window != nil && !isHiddenOrHasHiddenAncestor && !Motion.reduced
        for (i, d) in dots.enumerated() {
            guard runs else { d.removeAnimation(forKey: "wave"); d.opacity = waiting ? 1 : 0.6; continue }
            guard d.animation(forKey: "wave") == nil else { continue }
            d.opacity = 1
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [0.25, 1, 0.25]
            a.keyTimes = [0, 0.5, 1]
            a.duration = RedesignTokens.Motion.loop
            a.repeatCount = .infinity
            // Diagonal order, so the light runs from one corner to the other.
            a.beginTime = CACurrentMediaTime() + Double(i % 3 + i / 3) * 0.12
            a.fillMode = .backwards
            d.add(a, forKey: "wave")
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { closeMenu() }
        updateMotion()
    }
    public override func viewDidHide() { super.viewDidHide(); closeMenu(); updateMotion() }
    public override func viewDidUnhide() { super.viewDidUnhide(); updateMotion() }

    // MARK: Menu

    private func toggleMenu() {
        if menuPopup != nil { closeMenu() } else { openMenu() }
    }

    private func openMenu() {
        guard !entries.isEmpty, let host = popupHost else { return }
        let list = PickerMenuView(entries: entries, style: .menu, minimumWidth: 200)
        let popup = host.open(PickerPopupView(list), trigger: self,
                              placement: PopupPlacement(side: .top, align: .end, sideOffset: 6, fallbackAxisSide: .none),
                              swallowsOutsideClick: true)
        list.onClose = { [weak self] in self?.closeMenu() }
        if NSApp.currentEvent?.type == .keyDown { list.highlightedIndex = list.selectableIndices.first }
        menuPopup = popup
    }

    private func closeMenu() {
        guard let open = menuPopup else { return }
        menuPopup = nil
        popupHost?.close(open)
    }
}
