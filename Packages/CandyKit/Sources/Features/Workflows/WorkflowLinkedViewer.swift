import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// What the viewer over a run shows (`WorkflowPaneTab`, 6316 components/workflows/workflowPane.logic.ts:7-11): an
/// agent's thread, with the environment it is on when not the run's own, or one of the run's references.
public enum WorkflowLinkedItem: Hashable, Sendable {
    case thread(WorkflowThreadTarget)
    case reference(kind: String, key: String)
}

/// `LinkedViewer` (6316 components/workflows/WorkflowInbox.tsx:1977-2071): a thread, issue or pull request opened
/// beside its run covers the detail (`absolute inset-0 z-20 bg-background`). A 36pt bar (`h-9 gap-1 border-b px-2`)
/// holds "Back to run" or "Back to question" with Esc inside the button, then "Open on its own page" for an item
/// that has a page of its own and "Open on the web" for one with an address; under it, the view the app hands in.
final class WorkflowLinkedViewer: DSView {
    var onBack: (() -> Void)?
    var onOpenURL: ((String) -> Void)?
    /// `useOpenReferencePage` (WorkflowReferences.tsx:101-151): nil hides the Maximize button, as for a thread or a
    /// kind with no page.
    var onOpenPage: (() -> Void)? { didSet { page.isHidden = onOpenPage == nil; needsLayout = true } }
    let item: WorkflowLinkedItem
    let url: String?
    private let back: ButtonView
    private let page = ButtonView(nil, icon: .maximize2, variant: .ghost, size: .iconXs)
    private let web = ButtonView(nil, icon: .externalLink, variant: .ghost, size: .iconXs)
    let content: NSView

    init(item: WorkflowLinkedItem, url: String?, content: NSView, backTo: String) {
        self.item = item
        self.url = url
        self.content = content
        back = ButtonView(backTo == "run" ? "Back to run" : "Back to question", icon: .arrowLeft, variant: .ghost, size: .compact)
        // `<Kbd>Esc</Kbd>` is a child of the Button (:2017-2021).
        back.accessory = KbdView("Esc")
        super.init(frame: .zero)
        back.action = { [weak self] in self?.onBack?() }
        page.setAccessibilityLabel("Open on its own page")
        page.setTooltip("Open on its own page")
        page.isHidden = true
        page.action = { [weak self] in self?.onOpenPage?() }
        web.setAccessibilityLabel("Open on the web")
        web.setTooltip("Open on the web")
        web.isHidden = url == nil
        web.action = { [weak self] in if let url = self?.url { self?.onOpenURL?(url) } }
        content.setAccessibilityLabel("Linked item")
        [content, back, page, web].forEach(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The bar's buttons, for tests.
    var barLabels: [String] { [back, page, web].filter { !$0.isHidden }.compactMap { $0.accessibilityLabel() ?? $0.title } }

    override func layout() {
        super.layout()
        let w = bounds.width
        back.frame = NSRect(x: 8, y: 4, width: back.fittingSize.width, height: 28)
        // `<span className="flex-1" />`, then the icon buttons with `gap-1`.
        var x = w - 8
        for b in [web, page] where !b.isHidden {
            b.frame = NSRect(x: x - 24, y: 6, width: 24, height: 24)
            x -= 24 + 4
        }
        content.frame = NSRect(x: 0, y: 37, width: w, height: max(0, bounds.height - 37))
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        let dither = ThemeRuntime.isDither(dark: dark)
        // The page's own ground in Redesign too: an agent's composer fades into it. The top 5pt stay clear there, since
        // the tab band's controls reach that far over the page, and the detail starts lower.
        Themed.color(\.background).setFill()
        (dither ? NSRect(x: 0, y: 5, width: bounds.width, height: max(0, bounds.height - 5)) : bounds).fill()
        (dither ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: 36, width: bounds.width, height: 1).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    // Clicks stay in the viewer instead of reaching the decision under it.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    /// The body takes the keyboard when the item opens (`attachViewerScroll`, WorkflowInbox.tsx:519-530), so Esc goes
    /// back at once. Keys it has no use for go on to the list behind it.
    override var acceptsFirstResponder: Bool { true }
    var onFocusChange: (() -> Void)?
    override func becomeFirstResponder() -> Bool { onFocusChange?(); return true }
    override func resignFirstResponder() -> Bool { onFocusChange?(); return true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let scroll = Self.scroller(in: content) else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 125: Self.scroll(scroll, by: 40)
        case 126: Self.scroll(scroll, by: -40)
        case 121: Self.scroll(scroll, by: scroll.contentView.bounds.height * 0.875)
        case 116: Self.scroll(scroll, by: -scroll.contentView.bounds.height * 0.875)
        default: super.keyDown(with: event)
        }
    }

    /// The item's own scroll area: the largest one showing.
    static func scroller(in view: NSView) -> NSScrollView? {
        guard !view.isHidden else { return nil }
        if let s = view as? NSScrollView { return s }
        return view.subviews.compactMap { scroller(in: $0) }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private static func scroll(_ s: NSScrollView, by dy: CGFloat) {
        guard let document = s.documentView else { return }
        var b = s.contentView.bounds
        b.origin.y += document.isFlipped ? dy : -dy
        s.contentView.scroll(to: s.contentView.constrainBoundsRect(b).origin)
        s.reflectScrolledClipView(s.contentView)
    }
}

/// A status line in the viewer's body (`p-3 text-xs text-muted-foreground`, WorkflowThreadPane.tsx:74-77, or `p-4`
/// for a reference, WorkflowInbox.tsx:2056-2059): "Loading the thread…" or "This thread is no longer there."
public final class WorkflowViewerStatusView: DSView {
    public let label = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let inset: CGFloat
    public init(_ text: String, inset: CGFloat = 12) {
        self.inset = inset
        super.init(frame: .zero)
        label.text = text
        label.lineHeight = 16
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    public var text: String {
        get { label.text }
        set { label.text = newValue; setAccessibilityLabel(newValue); needsLayout = true }
    }
    public override var isFlipped: Bool { true }
    public override func layout() {
        super.layout()
        label.frame = NSRect(x: inset, y: inset, width: max(0, bounds.width - inset * 2), height: 16)
    }
}

/// A kind this client has no view for (WorkflowReferences.tsx:177-203): what the run knows of it, and where it lives.
/// `space-y-2 p-4`: the title (`text-base font-semibold`), the mark, the kind and its state (`text-xs
/// text-muted-foreground`, `gap-1.5`), and an outline "Open" when it has an address.
final class WorkflowReferenceCardView: DSView {
    var onOpenURL: ((String) -> Void)?
    private let title = TextBlockView()
    private let mark: IconView
    private let markTone: () -> NSColor
    private let words: LabelView
    private let open = ButtonView("Open", variant: .outline, size: .sm)
    private let url: String?

    /// `state` comes from the run's references; nil when they have not loaded.
    init(_ subject: WorkflowRunSubject, state: String?) {
        url = subject.url
        let reference = subject
        let glyph = WorkflowReferenceChipView.glyph(subject, state: state)
        mark = IconView(name: glyph.icon, size: 12)
        markTone = glyph.tone
        words = LabelView(([reference.kind] + (state.map { ["·", $0] } ?? [])).joined(separator: "  "),
                          font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        words.lineHeight = 16
        super.init(frame: .zero)
        title.text = reference.title.isEmpty ? WorkflowInboxLogic.label(subject) : reference.title
        title.font = DSFont.ui(16, weight: .semibold)
        title.color = Themed.color(\.foreground)
        title.lineHeight = 24
        open.trailingIcon = .externalLink
        open.isHidden = url == nil
        open.action = { [weak self] in if let url = self?.url { self?.onOpenURL?(url) } }
        mark.strokeColor = markTone()
        setAccessibilityLabel("Linked item")
        [title, mark, words, open].forEach(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let w = max(0, bounds.width - 32)
        var y: CGFloat = 16
        let th = title.height(forWidth: w)
        title.frame = NSRect(x: 16, y: y, width: w, height: th)
        y += th + 8
        mark.frame = NSRect(x: 16, y: y + 2, width: 12, height: 12)
        words.frame = NSRect(x: 16 + 12 + 6, y: y, width: max(0, w - 18), height: 16)
        y += 16 + 8
        open.frame = NSRect(x: 16, y: y, width: open.fittingSize.width, height: 32)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); mark.strokeColor = markTone() }
}
