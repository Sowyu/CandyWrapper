import AppKit
import DesignSystem
import T3Protocol

/// `LinkedViewer` (6316 components/workflows/WorkflowInbox.tsx:1977-2071): an issue or pull request opened beside
/// its run covers the detail (`absolute inset-0 z-20 bg-background`). A 36pt bar (`h-9 gap-1 border-b px-2`) holds
/// "Back to run" or "Back to question" with Esc, then "Open on the web"; under it, the Issues or Pull requests
/// page's own view of the item, which the app hands in.
final class WorkflowLinkedViewer: DSView {
    var onBack: (() -> Void)?
    var onOpenURL: ((String) -> Void)?
    let reference: WorkflowRunSubject
    private let back: ButtonView
    private let esc = KbdView("Esc")
    private let web = ButtonView(nil, icon: .externalLink, variant: .ghost, size: .iconXs)
    let content: NSView

    init(reference: WorkflowRunSubject, content: NSView, backTo: String) {
        self.reference = reference
        self.content = content
        back = ButtonView(backTo == "run" ? "Back to run" : "Back to question", icon: .arrowLeft, variant: .ghost, size: .compact)
        super.init(frame: .zero)
        back.action = { [weak self] in self?.onBack?() }
        web.setAccessibilityLabel("Open on the web")
        web.setTooltip("Open on the web")
        web.isHidden = reference.url == nil
        web.action = { [weak self] in if let url = self?.reference.url { self?.onOpenURL?(url) } }
        content.setAccessibilityLabel("Linked item")
        [content, back, esc, web].forEach(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        // The Kbd sits inside T3's button; here it follows the button.
        let bw = back.fittingSize.width, ks = esc.intrinsicContentSize
        back.frame = NSRect(x: 8, y: 4, width: bw, height: 28)
        esc.frame = NSRect(x: 8 + bw + 2, y: 18 - ks.height / 2, width: ks.width, height: ks.height)
        web.frame = NSRect(x: w - 8 - 24, y: 6, width: 24, height: 24)
        content.frame = NSRect(x: 0, y: 37, width: w, height: max(0, bounds.height - 37))
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        let dither = ThemeRuntime.isDither(dark: dark)
        (dither ? RedesignTokens.Card.fill : Themed.color(\.background)).setFill()
        bounds.fill()
        (dither ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: 36, width: bounds.width, height: 1).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    // Clicks stay in the viewer instead of reaching the decision under it.
    override func mouseDown(with event: NSEvent) {}
}
