import AppKit
import DesignSystem

/// `LabsWarning` (6316 apps/web/src/components/settings/LabsSettingsPanel.tsx:67-117, #54902): shown once per device
/// over the Labs rows until `I understand`. A `bg-background/40` layer with 16pt side and 40pt top and bottom padding,
/// and a centred card at most 448pt wide: `rounded-2xl`, 1pt border, `dialog-glass`, 24pt padding; the flask at 24pt,
/// the 18pt semibold title, two 14pt muted paragraphs, then `Go back` and `I understand` at the end (stacked below
/// `sm`, `I understand` on top). Redesign draws the card as its settings cards, with its rim and fill.
final class LabsWarningView: DSView {
    static let title = "Labs features are not stable"
    static let paragraphs = [
        "Everything in Labs is still being built. Features here can change, break, or go away in any update, and some act on your threads and machines.",
        "Turn on only what you want to try. You can turn any of them off here later.",
    ]

    /// `text-lg leading-tight`: 18pt at 1.25.
    static let headingLine: CGFloat = 22.5
    let card = BoxView()
    private let icon = IconView(name: .flaskConical, size: 24, strokeColor: Themed.color(\.mutedForeground))
    private let heading = LabelView(LabsWarningView.title, font: DSFont.ui(18, weight: .semibold), color: Themed.color(\.foreground))
    private let texts: [TextBlockView] = LabsWarningView.paragraphs.map { _ in TextBlockView() }
    let goBack = ButtonView("Go back", variant: .outline)
    let accept = ButtonView("I understand")
    /// The width the page's breakpoints read (`sm`, 640pt).
    var viewportWidth: CGFloat = 1024

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heading.lineHeight = Self.headingLine
        for (text, string) in zip(texts, Self.paragraphs) {
            text.text = string
            text.font = DSFont.ui(14)
            text.lineHeight = 20
            text.color = Themed.color(\.mutedForeground)
        }
        addSubview(card)
        ([icon, heading] + texts + [goBack, accept]).forEach(card.addSubview)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(Self.title)
        restyle()
    }

    /// `autoFocus` on `I understand` (LabsSettingsPanel.tsx:111), after the click or search that opened the page has
    /// settled its own focus.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHiddenOrHasHiddenAncestor else { return }
            self.window?.makeFirstResponder(self.accept)
        }
    }

    private var isDither: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        layer?.backgroundColor = Themed.color(\.background, 0.4).cgColor(in: self)
        var box = BoxStyle()
        if isDither {
            box.radius = DitherChrome.cardRadius
            box.border = NSColor(name: nil) { RedesignTokens.Surface.rim(dark: $0.isDark) }
            box.fill = Themed.pick(light: Themed.color(\.card), dark: RedesignTokens.Card.fill)
        } else {
            // ponytail: `dialog-glass` drawn as DialogView does, solid background; real blur if content shows through.
            box.radius = DesignGeometry.radius(16, in: self)
            box.fill = WindowGlass.floating(stock: Themed.color(\.background))
            box.border = Themed.pick(light: Themed.color(\.contrastForeground, 0.1), dark: Themed.white(0.08))
            box.shadows = [BoxShadow(y: 1, color: Themed.pick(light: .clear, dark: Themed.white(0.04)), inset: true)]
        }
        card.boxStyle = box
    }

    private var stacked: Bool { viewportWidth < 640 }

    func cardHeight(width: CGFloat) -> CGFloat {
        let inner = width - 48
        let top: CGFloat = 24 + 24 + 16 + Self.headingLine + 8
        let paragraphs: CGFloat = texts.reduce(CGFloat(0)) { $0 + $1.height(forWidth: inner) } + 8 * CGFloat(texts.count - 1)
        let b: CGFloat = accept.intrinsicContentSize.height
        let buttons: CGFloat = stacked ? b * 2 + 8 : b
        return top + paragraphs + 24 + buttons + 24
    }

    /// The height the layer needs around the card.
    func neededHeight(width: CGFloat) -> CGFloat { cardHeight(width: cardWidth(width)) + 80 }

    private func cardWidth(_ width: CGFloat) -> CGFloat { min(448, max(0, width - 32)) }

    override func layout() {
        super.layout()
        let w = cardWidth(bounds.width)
        let h = cardHeight(width: w)
        // `items-center-safe`: centred, but never above the top padding.
        let y = max(40, (bounds.height - h) / 2)
        card.frame = NSRect(x: (bounds.width - w) / 2, y: y, width: w, height: h)
        let inner = w - 48
        icon.frame = NSRect(x: 24, y: 24, width: 24, height: 24)
        var top: CGFloat = 24 + 24 + 16
        heading.frame = NSRect(x: 24, y: top, width: inner, height: Self.headingLine)
        top += Self.headingLine + 8
        for text in texts {
            let th = text.height(forWidth: inner)
            text.frame = NSRect(x: 24, y: top, width: inner, height: th)
            top += th + 8
        }
        top += 16
        let a = accept.intrinsicContentSize, g = goBack.intrinsicContentSize
        if stacked {
            accept.frame = NSRect(x: 24, y: top, width: inner, height: a.height)
            goBack.frame = NSRect(x: 24, y: top + a.height + 8, width: inner, height: g.height)
        } else {
            accept.frame = NSRect(x: 24 + inner - a.width, y: top, width: a.width, height: a.height)
            goBack.frame = NSRect(x: accept.frame.minX - 8 - g.width, y: top, width: g.width, height: g.height)
        }
    }

    /// The rows behind are inert: every click lands on the layer or the card.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }
}
