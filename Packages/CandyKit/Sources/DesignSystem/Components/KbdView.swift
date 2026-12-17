import AppKit

/// T3's `Kbd` (`apps/web/src/components/ui/kbd.tsx`): a 20px key cap on `foreground/7`.
/// Spec: docs/research/recovered/ui-components-a.md section 8.
public final class KbdView: DSView {
    public var keys: String { didSet { label.text = keys; invalidateIntrinsicContentSize() } }
    public var icon: IconName? { didSet { updateIcon() } }
    /// `rounded` (4px); InputGroup addons use 5px.
    public var radius: CGFloat = 4 { didSet { needsDisplay = true } }
    /// Overrides for parents that restyle keys, such as the command footer (`bg-foreground/8 text-foreground`).
    public var fillOverride: NSColor? { didSet { needsDisplay = true } }
    public var textOverride: NSColor? { didSet { applyColors() } }
    /// `variant="outline"`: a physical key, `border border-b-2 border-foreground/15 px-1.5` with no fill (kbd.tsx at 4928).
    public var outline = false { didSet { outlineLayer.isHidden = !outline; invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true } }
    /// `pointer-events-none` (kbd.tsx:16): a click on the key reaches the field or button it sits on.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private lazy var outlineLayer: CAShapeLayer = {
        let l = CAShapeLayer()
        l.fillRule = .evenOdd
        layer?.addSublayer(l)
        return l
    }()
    /// Off inside glass popups, whose text Chromium draws without subpixel smoothing.
    public var smoothsFont: Bool {
        get { label.smoothsFont }
        set { label.smoothsFont = newValue }
    }

    /// A 16pt cap in 11pt type, for a tooltip's shortcut.
    public var compact = false { didSet { label.font = DSFont.ui(compact ? 11 : 12, weight: .medium); label.lineHeight = compact ? 14 : 16; invalidateIntrinsicContentSize(); needsLayout = true } }

    private let label = LabelView()
    private var iconView: IconView?

    public init(_ keys: String = "", icon: IconName? = nil) {
        self.keys = keys
        super.init(frame: .zero)
        label.text = keys
        label.font = DSFont.ui(12, weight: .medium)
        label.lineHeight = 16
        label.truncates = false
        addSubview(label)
        self.icon = icon
        updateIcon()
        applyColors()
    }

    public override var intrinsicContentSize: NSSize {
        // `min-w-5 px-1`; content is the text advance or a 12px icon (`gap-1` between them).
        var content = keys.isEmpty ? 0 : label.textWidth
        if iconView != nil { content += 12 + (keys.isEmpty ? 0 : 4) }
        if compact { return NSSize(width: max(16, content + 8), height: 16) }
        return NSSize(width: max(20, content + (outline ? 14 : 8)), height: 20)
    }

    public override func layout() {
        super.layout()
        let textWidth = keys.isEmpty ? 0 : label.textWidth
        let content = textWidth + (iconView != nil ? 12 + (keys.isEmpty ? 0 : 4) : 0)
        var x = (bounds.width - content) / 2
        if let iconView {
            iconView.frame = NSRect(x: x, y: (bounds.height - 12) / 2, width: 12, height: 12)
            x += 16
        }
        let line = label.lineHeight ?? 16
        label.frame = NSRect(x: x, y: (bounds.height - line) / 2, width: textWidth, height: line)
        if outline {
            // The border box: 1px on three sides, 2px at the bottom, so the text centers 0.5px high (`items-center`).
            label.frame.origin.y -= 0.5
            let path = CGMutablePath()
            path.addRoundedRect(in: bounds, cornerWidth: radius, cornerHeight: radius)
            path.addRoundedRect(in: CGRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - 3), cornerWidth: radius - 1, cornerHeight: radius - 1)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            outlineLayer.frame = bounds
            outlineLayer.path = path
            CATransaction.commit()
        }
    }

    public override func updateLayer() {
        layer?.backgroundColor = outline ? nil : (fillOverride ?? (DesignGeometry.usesClassic(self) ? Themed.color(\.muted) : Themed.color(\.contrastForeground, 0.07))).cgColor(in: self)
        if outline { outlineLayer.fillColor = Themed.color(\.foreground, 0.15).cgColor(in: self) }
        layer?.cornerRadius = radius
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        label.color = textOverride ?? Themed.color(\.contrastMutedForeground)
        iconView?.strokeColor = textOverride ?? Themed.color(\.contrastMutedForeground)
    }

    private func updateIcon() {
        iconView?.removeFromSuperview()
        iconView = icon.map { IconView(name: $0, size: 12, strokeColor: textOverride ?? Themed.color(\.contrastMutedForeground)) }
        if let iconView { addSubview(iconView) }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}

/// T3's `KbdGroup`: keys in a row, 4px apart.
public final class KbdGroupView: DSView {
    public let keys: [KbdView]

    public init(_ keys: [KbdView]) {
        self.keys = keys
        super.init(frame: .zero)
        keys.forEach(addSubview)
    }

    public convenience init(keys: [String]) { self.init(keys.map { KbdView($0) }) }

    public override var intrinsicContentSize: NSSize {
        let widths = keys.map(\.intrinsicContentSize.width)
        return NSSize(width: widths.reduce(0, +) + 4 * CGFloat(max(0, keys.count - 1)), height: 20)
    }

    public override func layout() {
        super.layout()
        var x: CGFloat = 0
        for key in keys {
            let size = key.intrinsicContentSize
            key.frame = NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + 4
        }
    }
}
