import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `WorkflowReferenceChip` (6316 components/workflows/WorkflowReferences.tsx:52-86): a thing the run touched, as a
/// pill that opens it. `rounded-full border bg-card`, `py-0.5 ps-2 pe-2.5 text-xs`, or `py-px ps-1.5 pe-2 text-2xs`
/// and no title when `small`; the mark, the muted label, then the title. `open` rings it in primary.
/// Redesign draws it as its own cards: the card fill and border at the control radius.
final class WorkflowReferenceChipView: DSView {
    var onOpen: (() -> Void)?
    var open = false { didSet { if open != oldValue { needsDisplay = true; setAccessibilityValue(open ? "pressed" : nil) } } }
    private let small: Bool
    private let mark: IconView
    private let markTone: () -> NSColor
    private let label: LabelView
    private let title: LabelView
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    /// What the chip opens, as the viewer names it.
    let item: WorkflowLinkedItem

    /// `state` is nil for a run's subject, which says nothing of where it stands.
    init(_ reference: WorkflowRunSubject, state: String?, small: Bool = false) {
        self.small = small
        item = .reference(kind: reference.kind, key: reference.key)
        let glyph = Self.glyph(reference, state: state)
        mark = IconView(name: glyph.icon, size: 12)
        markTone = glyph.tone
        let font = DSFont.ui(small ? 10 : 12)
        let text = WorkflowInboxLogic.label(reference)
        label = LabelView(text, font: font, color: Themed.color(\.mutedForeground))
        let shownTitle = reference.title == text ? "" : reference.title
        title = LabelView(small ? "" : shownTitle, font: font, color: Themed.color(\.foreground))
        super.init(frame: .zero)
        for l in [label, title] { l.lineHeight = small ? 14 : 16 }
        title.isHidden = title.text.isEmpty
        [mark, label, title].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(shownTitle.isEmpty ? text : "\(text) \(shownTitle)")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// `referenceGlyph` (:27-46): a pull request in its state's icon and ink, an issue as an open dot or a closed
    /// check, anything else a link; muted while the state is unknown.
    static func glyph(_ r: WorkflowRunSubject, state: String?) -> (icon: IconName, tone: () -> NSColor) {
        let muted = { Themed.color(\.mutedForeground) }
        if WorkflowInboxLogic.pullRequestNumber(r) != nil {
            let tone: PullRequestStateTone = state == "closed" ? .closed : state == "merged" ? .merged : .open
            return (PullRequestStyle.icon(tone), state == nil ? muted : { PullRequestStyle.color(tone) })
        }
        if WorkflowInboxLogic.isIssue(r) {
            if state == "closed" { return (.circleCheck, { PullRequestStyle.color(.merged) }) }
            return (.circleDot, state == nil ? muted : { PullRequestStyle.color(.open) })
        }
        return (.link, muted)
    }

    private var padStart: CGFloat { small ? 6 : 8 }
    private var padEnd: CGFloat { small ? 8 : 10 }
    var height: CGFloat { small ? 16 : 22 }

    /// `max-w-72`.
    var preferredWidth: CGFloat {
        let content = 12 + 6 + ceil(label.textWidth) + 1 + (title.isHidden ? 0 : 6 + ceil(title.textWidth) + 1)
        return min(288, padStart + content + padEnd + 2)
    }

    override func layout() {
        super.layout()
        let h = bounds.height, lh: CGFloat = small ? 14 : 16
        var x = 1 + padStart
        mark.frame = NSRect(x: x, y: (h - 12) / 2, width: 12, height: 12)
        x += 12 + 6
        let right = bounds.width - 1 - padEnd
        let lw = min(ceil(label.textWidth) + 1, max(0, right - x))
        label.frame = NSRect(x: x, y: (h - lh) / 2, width: lw, height: lh)
        x += lw + 6
        title.frame = NSRect(x: x, y: (h - lh) / 2, width: max(0, right - x), height: lh)
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        let dither = ThemeRuntime.isDither(dark: dark)
        mark.strokeColor = markTone()
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = dither ? RedesignTokens.Radius.control : rect.height / 2
        let path = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        if dither {
            (hovered ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark) : RedesignTokens.Card.fill).setFill()
        } else {
            (hovered ? Themed.color(\.accent) : Themed.color(\.card)).setFill()
        }
        path.fill()
        path.lineWidth = 1
        (open ? Themed.color(\.primary) : dither ? RedesignTokens.Card.border : Themed.color(\.border)).setStroke()
        path.stroke()
        if open {
            // `ring-1 ring-primary` outside the border.
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: -0.5, dy: -0.5), xRadius: r + 1, yRadius: r + 1)
            ring.lineWidth = 1
            ring.stroke()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
