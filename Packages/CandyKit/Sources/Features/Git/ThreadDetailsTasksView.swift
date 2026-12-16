import AppKit
import DesignSystem
import T3Store

/// The card's Agent tasks item (6316 ThreadDetailsTasks.tsx, #55118): the agent's latest task list in a
/// `ThreadDetailsSection` (`px-2 pt-2 pb-2.5` under the `border/65` rule). The heading "Tasks" carries a micro
/// ghost button with "2/5" and a chevron; folded, the list keeps only the current step (running, else pending) or
/// "All done"; open, every step, scrolling past `max-h-48`. A compact card draws one `h-6` row instead.
public final class ThreadDetailsTasksSectionView: DSView {
    public var steps: [ThreadTaskStep] = [] { didSet { if steps != oldValue { rebuild() } } }
    /// `density !== "full"`.
    public var compact = false { didSet { if compact != oldValue { rebuild() } } }
    /// Draws the rule over the section (a section shows above it).
    public var separated = true { didSet { rule.isHidden = !separated } }
    public var onResize: (@MainActor () -> Void)?
    /// The section's own `useState`: folded at first.
    var expanded = false { didSet { if expanded != oldValue { rebuild(); onResize?() } } }

    private let rule = CALayer()
    private let heading = LabelView("Tasks", font: DSFont.ui(11, weight: .medium), color: Themed.color(\.mutedForeground))
    private let toggle = TasksToggle()
    private let list = DSView()
    private let scroll: ScrollAreaView
    private var rows: [Row] = []
    /// The compact row: "Tasks", the current step at `foreground/80`, the count.
    private let compactLabel = LabelView("Tasks", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let compactStep = LabelView("", font: DSFont.ui(12), color: Themed.color(\.foreground, 0.8))

    public override init(frame frameRect: NSRect) {
        scroll = ScrollAreaView(documentView: list)
        super.init(frame: frameRect)
        wantsLayer = true
        rule.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(rule)
        heading.lineHeight = 16
        compactLabel.lineHeight = 16
        compactStep.lineHeight = 16
        compactStep.truncates = true
        toggle.action = { [weak self] in self?.expanded.toggle() }
        for v in [heading, toggle, scroll, compactLabel, compactStep] as [NSView] { addSubview(v) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Tasks")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public var isEmpty: Bool { steps.isEmpty }
    var done: Int { steps.filter { $0.status == "completed" }.count }
    /// The step a folded list keeps: the running one, else the first pending one.
    static func current(_ steps: [ThreadTaskStep]) -> ThreadTaskStep? {
        steps.first { $0.status == "running" } ?? steps.first { $0.status == "pending" }
    }
    /// The steps the list shows, or nil for "All done".
    static func shown(_ steps: [ThreadTaskStep], expanded: Bool) -> [ThreadTaskStep]? {
        if expanded { return steps }
        return current(steps).map { [$0] }
    }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        let allDone = !steps.isEmpty && done == steps.count
        toggle.configure(count: "\(done)/\(steps.count)", allDone: allDone, expanded: expanded)
        toggle.setAccessibilityLabel("\(expanded ? "Collapse" : "Expand") tasks, \(done) of \(steps.count) completed")
        compactStep.text = Self.current(steps)?.text ?? "All done"
        if let shown = Self.shown(steps, expanded: expanded) {
            rows = shown.map { Row($0) }
        } else {
            rows = [Row(nil)]
        }
        rows.forEach(list.addSubview)
        for v in [heading, toggle, scroll] as [NSView] { v.isHidden = compact }
        for v in [compactLabel, compactStep] as [NSView] { v.isHidden = !compact }
        needsLayout = true
    }

    private var rowWidth: CGFloat { max(1, (bounds.width > 0 ? bounds.width : 300) - 16) }
    private func listHeight(_ width: CGFloat) -> CGFloat { rows.reduce(0) { $0 + $1.height(forWidth: width) } }

    /// The rule, `pt-2`, the `min-h-8` heading and its `mb-1`, the list up to `max-h-48`, `pb-2.5`.
    public func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard !isEmpty else { return 0 }
        if compact { return 1 + 8 + 24 + 10 }
        return 1 + 8 + 32 + 4 + min(192, listHeight(max(1, width - 16))) + 10
    }
    public var preferredHeight: CGFloat { preferredHeight(forWidth: bounds.width > 0 ? bounds.width : 300) }

    public override func layout() {
        super.layout()
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        let x: CGFloat = 8, w = max(0, bounds.width - 16)
        let countWidth = toggle.countWidth
        if compact {
            // `flex h-6 items-center gap-2 px-2.5 text-xs`.
            let lw = ceil(compactLabel.textWidth) + 1
            compactLabel.frame = NSRect(x: x + 10, y: 1 + 8 + 4, width: lw, height: 16)
            toggle.frame = NSRect(x: x + w - 10 - countWidth, y: 1 + 8 + 4, width: countWidth, height: 16)
            toggle.countOnly = true
            let sx = compactLabel.frame.maxX + 8
            compactStep.frame = NSRect(x: sx, y: 1 + 8 + 4, width: max(0, toggle.frame.minX - 8 - sx), height: 16)
            toggle.isHidden = false
            return
        }
        toggle.countOnly = false
        let tw = toggle.preferredWidth
        toggle.frame = NSRect(x: x + w - 10 - tw, y: 1 + 8 + 6, width: tw, height: 20)
        heading.frame = NSRect(x: x + 10, y: 1 + 8 + 8, width: max(0, toggle.frame.minX - 8 - x - 10), height: 16)
        let lh = listHeight(w)
        scroll.frame = NSRect(x: x, y: 1 + 8 + 32 + 4, width: w, height: min(192, lh))
        list.frame = NSRect(x: 0, y: 0, width: w, height: lh)
        var y: CGFloat = 0
        for r in rows {
            let h = r.height(forWidth: w)
            r.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
    }

    public override func updateLayer() {
        super.updateLayer()
        rule.backgroundColor = Themed.color(\.border, 0.65).cgColor(in: self)
    }

    /// One step (`flex items-start gap-2 px-2.5 py-1`): a 14pt status glyph in an `h-4` box, the text wrapping
    /// anywhere, the duration `text-3xs/4` at `muted-foreground/50` on the right. Nil is the folded "All done".
    final class Row: DSView {
        private let icon: IconView?
        private let text = TextBlockView()
        private let duration: LabelView?

        init(_ step: ThreadTaskStep?) {
            if let step {
                let (name, color): (IconName, NSColor) = switch step.status {
                case "completed": (.check, Themed.color(\.success))
                case "running": (.circleDot, Themed.color(\.primary))
                default: (.circle, Themed.color(\.mutedForeground, 0.4))
                }
                icon = IconView(name: name, size: 14, strokeColor: color)
                duration = step.durationMs.map {
                    let l = LabelView(formatDuration(Double($0)), font: DSFont.ui(10).monospacedDigits, color: Themed.color(\.mutedForeground, 0.5))
                    l.lineHeight = 16
                    return l
                }
            } else {
                icon = nil
                duration = nil
            }
            super.init(frame: .zero)
            text.font = DSFont.ui(12)
            text.lineHeight = 16
            text.text = step?.text ?? "All done"
            text.color = switch step?.status {
            case nil, "completed"?: Themed.color(\.mutedForeground, 0.6)
            case "running"?: Themed.color(\.foreground, 0.9)
            default: Themed.color(\.mutedForeground)
            }
            if let step {
                let state = step.status == "completed" ? "Completed" : step.status == "running" ? "Running" : "Pending"
                text.setAccessibilityLabel("\(state): \(step.text)")
            }
            for v in [icon, text, duration] as [NSView?] { v.map(addSubview) }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        private var textX: CGFloat { icon == nil ? 10 : 10 + 14 + 8 }
        private var durationWidth: CGFloat { duration.map { ceil($0.textWidth) + 1 + 8 } ?? 0 }

        func height(forWidth width: CGFloat) -> CGFloat {
            4 + max(16, text.height(forWidth: max(1, width - textX - 10 - durationWidth))) + 4
        }

        override func layout() {
            super.layout()
            icon?.frame = NSRect(x: 10, y: 4 + 1, width: 14, height: 14)
            let right = bounds.width - 10
            if let duration {
                let dw = durationWidth - 8
                duration.frame = NSRect(x: right - dw, y: 4, width: dw, height: 16)
            }
            text.frame = NSRect(x: textX, y: 4, width: max(0, right - durationWidth - textX), height: max(16, bounds.height - 8))
        }
    }
}

/// The heading's micro `ghost-muted` button: the count (`text-2xs font-medium tabular-nums`, `success-foreground`
/// once every step is done) and a 12pt chevron turned -90 degrees while folded.
final class TasksToggle: ControlView {
    private let count = LabelView("", font: DSFont.ui(11, weight: .medium).monospacedDigits, color: Themed.color(\.mutedForeground))
    private var chevron = IconView(name: .chevronRight, size: 12, strokeColor: Themed.color(\.mutedForeground))
    private var expanded = false
    /// The compact row shows only the count, as text.
    var countOnly = false { didSet { if countOnly != oldValue { chevron.isHidden = countOnly; restyle(); needsLayout = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        count.lineHeight = 16
        addSubview(count)
        addSubview(chevron)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(count text: String, allDone: Bool, expanded: Bool) {
        count.text = text
        count.color = Themed.color(allDone ? \.successForeground : \.mutedForeground)
        if expanded != self.expanded {
            self.expanded = expanded
            chevron.removeFromSuperview()
            chevron = IconView(name: expanded ? .chevronDown : .chevronRight, size: 12, strokeColor: Themed.color(\.mutedForeground))
            chevron.isHidden = countOnly
            addSubview(chevron)
        }
        setAccessibilityExpanded(expanded)
        needsLayout = true
    }

    var countWidth: CGFloat { ceil(count.textWidth) + 1 }
    /// `px-1.5 gap-1.5` around the count and the chevron.
    var preferredWidth: CGFloat { 6 + countWidth + 6 + 12 + 6 }

    override func layout() {
        super.layout()
        if countOnly {
            count.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: bounds.width, height: 16)
            return
        }
        count.frame = NSRect(x: 6, y: (bounds.height - 16) / 2, width: countWidth, height: 16)
        chevron.frame = NSRect(x: count.frame.maxX + 6, y: (bounds.height - 12) / 2, width: 12, height: 12)
    }

    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    override func updateLayer() { super.updateLayer(); restyle() }

    private func restyle() {
        let hover = !countOnly && state.hoverOrPressed
        layer?.cornerRadius = 6
        layer?.backgroundColor = hover ? Themed.color(\.accent).cgColor(in: self) : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { countOnly ? nil : super.hitTest(point) }
}
