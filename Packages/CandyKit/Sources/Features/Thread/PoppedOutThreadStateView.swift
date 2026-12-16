import AppKit
import DesignSystem

/// `PoppedOutThreadState` (6316 ThreadPopoutHost.tsx:186-204): the main window's chat for a thread that is in its own
/// window. T3 draws an `Empty` with "Bring back here" and an outline "Show window". Redesign has one action per state, so
/// it offers the way back and says that opening the thread again brings its window forward.
public final class PoppedOutThreadStateView: DSView {
    private let header = NoActiveThreadHeaderView()
    let empty = EmptyView(title: "This thread is in its own window")
    public var onBringBack: (() -> Void)?
    public var onShowWindow: (() -> Void)?
    private var buttonRow: ButtonRow!

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        header.label.isHidden = true
        let back = ButtonView("Bring back here", variant: .default, size: .sm)
        back.action = { [weak self] in self?.onBringBack?() }
        let show = ButtonView("Show window", variant: .outline, size: .sm)
        show.action = { [weak self] in self?.onShowWindow?() }
        buttonRow = ButtonRow([back, show])
        empty.redesign = StateCopy(title: "In its own window", detail: "Open the thread again to bring its window forward.",
                                   icon: .pictureInPicture2)
        empty.action = StateAction("Bring back here") { [weak self] in self?.onBringBack?() }
        addSubview(empty)
        addSubview(header)
        setAccessibilityLabel("This thread is in its own window")
    }

    public override func layout() {
        super.layout()
        let h = NoActiveThreadStateView.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        if (empty.content == nil) != redesign { empty.content = redesign ? nil : buttonRow }
        let w = min(max(0, bounds.width), 384 + 96)
        let eh = empty.height(forWidth: w)
        empty.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: max(h, ((bounds.height - eh) / 2).rounded()), width: w, height: eh)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
        DitherArtView.syncOverlayPage(self)
    }
    public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); DitherArtView.syncOverlayPage(self) }

    public override func updateLayer() {
        layer?.backgroundColor = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? NSColor.clear.cgColor
            : Themed.color(\.background).cgColor(in: self)
    }
}
