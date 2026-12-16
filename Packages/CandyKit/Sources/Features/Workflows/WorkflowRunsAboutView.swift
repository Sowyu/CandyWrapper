import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `WorkflowRunsAbout` (6316 components/workflows/WorkflowRunsAbout.tsx): the workflow runs about an issue or pull
/// request, or that touched it, on any connected server, under the item's meta line. `mt-3 space-y-1`, the
/// "Workflow runs" heading in `text-xs font-medium text-muted-foreground`, then one link per run with `space-y-0.5`.
/// Nothing shows while no run is about the item.
public final class WorkflowRunsAboutView: DSView {
    public struct Row: Equatable, Sendable {
        public var environmentId: String
        public var node: WorkflowRunNode
        public init(environmentId: String, node: WorkflowRunNode) { self.environmentId = environmentId; self.node = node }
    }

    /// `workflowRunsAboutEverywhere` (client-runtime state/server.ts:2012-2032): each environment's answer grouped
    /// as the run list groups runs, in the order the environments come.
    public static func rows(_ answers: [(environmentId: String, about: WorkflowRunsAbout)]) -> [Row] {
        answers.flatMap { env, about in
            WorkflowRuns.all(WorkflowRuns.group([], about.runs, about.questions)).map { Row(environmentId: env, node: $0) }
        }
    }

    public var rows: [Row] = [] { didSet { if rows != oldValue { rebuild() } } }
    /// Opens the Workflows page on the run (`search={{ env, run }}`).
    public var onOpen: ((_ environmentId: String, _ runId: String) -> Void)?
    private let heading = LabelView("Workflow runs", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))
    private var rowViews: [WorkflowRunAboutRowView] = []

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heading.lineHeight = 16
        addSubview(heading)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Workflow runs")
    }

    private func rebuild() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = rows.map { row in
            let v = WorkflowRunAboutRowView(row.node)
            v.onClick = { [weak self] in self?.onOpen?(row.environmentId, row.node.run.runId) }
            addSubview(v)
            return v
        }
        isHidden = rows.isEmpty
        needsLayout = true
    }

    /// `mt-3`, the heading, `space-y-1`, rows of `py-1` 16pt lines with `space-y-0.5`.
    public func height(forWidth width: CGFloat) -> CGFloat {
        rows.isEmpty ? 0 : 12 + 16 + 4 + CGFloat(rows.count) * 24 + CGFloat(rows.count - 1) * 2
    }

    public override func layout() {
        super.layout()
        heading.frame = NSRect(x: 0, y: 12, width: bounds.width, height: 16)
        var y: CGFloat = 12 + 16 + 4
        for v in rowViews {
            v.frame = NSRect(x: 0, y: y, width: bounds.width, height: 24)
            y += 24 + 2
        }
    }
    public override var isFlipped: Bool { true }
}

/// One run: `flex items-center gap-1.5 rounded-md px-1.5 py-1 text-xs hover:bg-accent/50`, the chip, the title, the
/// first open question's title (`max-w-1/2`), and the state word.
final class WorkflowRunAboutRowView: DSView {
    var onClick: (() -> Void)?
    private let chip = WorkflowChipView()
    private let title = LabelView("", font: DSFont.ui(12), color: Themed.color(\.foreground))
    private let question = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let state = WorkflowStateWordView()
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    init(_ node: WorkflowRunNode) {
        super.init(frame: .zero)
        chip.name = node.run.workflow
        title.text = node.run.title
        title.lineHeight = 16
        question.text = node.questions.first.map { WorkflowRuns.read($0).title } ?? ""
        question.lineHeight = 16
        question.isHidden = question.text.isEmpty
        state.set(node)
        for v in [chip, title, question, state] as [NSView] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel([node.run.title, question.text, WorkflowRuns.state(node).word].filter { !$0.isEmpty }.joined(separator: ", "))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x: CGFloat = 6
        chip.frame = NSRect(x: x, y: (h - 16) / 2, width: 16, height: 16)
        x += 16 + 6
        var right = bounds.width - 6
        let sw = state.width
        state.frame = NSRect(x: right - sw, y: (h - 16) / 2, width: sw, height: 16)
        right -= sw + 6
        if !question.isHidden {
            let qw = min(ceil(question.textWidth) + 1, (right - x) / 2)
            question.frame = NSRect(x: right - qw, y: (h - 16) / 2, width: qw, height: 16)
            right -= qw + 6
        }
        title.frame = NSRect(x: x, y: (h - 16) / 2, width: max(0, right - x), height: 16)
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        let dark = effectiveAppearance.isDark
        let dither = ThemeRuntime.isDither(dark: dark)
        if dither { RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark).setFill() } else { Themed.color(\.accent, 0.5).setFill() }
        let r = dither ? RedesignTokens.Radius.control : DesignGeometry.radius(6, in: self)
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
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
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
