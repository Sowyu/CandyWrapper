import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The "Background work" dialog (6316 BackgroundWorkDetails.tsx:207-356, `max-w-2xl`): a Subagents section whose
/// rows open the child, approvals and questions first; a Commands or Tasks section with each task's title, its
/// "Running" or "Waiting" status and elapsed time, the `$ command` in a code block and the live output; and the
/// pull requests the thread watches. A command's output streams only while its block is in a window and shows.
@MainActor
public final class BackgroundWorkDetailsDialog {
    public let dialog = DialogView(kind: .dialog, title: "Background work")
    public let body: BackgroundWorkDetailsBody

    public init(sections: BackgroundWorkDetails.Sections, childState: @escaping (ThreadId) -> BackgroundWorkDetailsBody.ChildState,
                watchTitle: @escaping (PendingBackgroundTask) -> String?, subscribeOutput: BackgroundWorkDetailsBody.Subscribe?) {
        body = BackgroundWorkDetailsBody(sections: sections, childState: childState, watchTitle: watchTitle, subscribeOutput: subscribeOutput)
        dialog.maxWidth = 672
        dialog.panelContent = [body]
    }
}

/// The dialog's scrolling content.
public final class BackgroundWorkDetailsBody: DSView {
    public struct ChildState: Equatable {
        public var status: String?
        public var request: PendingSubagentRequest?
        public init(status: String? = nil, request: PendingSubagentRequest? = nil) { self.status = status; self.request = request }
    }
    public typealias Subscribe = @MainActor (String, String, @escaping @MainActor (Result<CommandOutputFrame, Error>) -> Void) -> Task<Void, Never>

    public var onOpenThread: ((ThreadId) -> Void)?
    /// The tallest the content gets before it scrolls (`max-h-[calc(100dvh-4rem)]` less the header).
    public var maxHeight: CGFloat = 480 { didSet { invalidateIntrinsicContentSize() } }
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private var blocks: [NSView] = []
    let agentRows: [AgentRow]
    let commandBlocks: [CommandBlock]
    private let headings: [LabelView]
    private let rules: [Separator]

    init(sections: BackgroundWorkDetails.Sections, childState: @escaping (ThreadId) -> ChildState,
         watchTitle: @escaping (PendingBackgroundTask) -> String?, subscribeOutput: Subscribe?) {
        // Rows waiting on the user come first.
        let agents = sections.agents.map { row -> (BackgroundWorkDetails.Row, ChildState) in
            (row, row.childThreadId.map(childState) ?? ChildState())
        }.sorted { ($0.1.request != nil ? 0 : 1) < ($1.1.request != nil ? 0 : 1) }
        agentRows = agents.map { AgentRow(row: $0.0, state: $0.1) }
        commandBlocks = sections.other.map { CommandBlock(row: $0, subscribe: subscribeOutput, compact: sections.other.count + sections.agents.count > 1) }
        var headings: [LabelView] = [], blocks: [NSView] = []
        func heading(_ text: String) -> LabelView {
            let l = LabelView(text, font: TL.font(14, .bold)); l.lineHeight = 28; headings.append(l); return l
        }
        if !agentRows.isEmpty { blocks.append(heading("Subagents")); blocks.append(contentsOf: agentRows as [NSView]) }
        if !commandBlocks.isEmpty { blocks.append(Separator()); blocks.append(contentsOf: commandBlocks as [NSView]) }
        if !sections.watches.isEmpty {
            blocks.append(Separator())
            let count = sections.watches.count
            blocks.append(heading(count == 1 ? "Watching 1 pull request" : "Watching \(count) pull requests"))
            for task in sections.watches {
                let l = TextBlockView(); l.text = watchTitle(task) ?? task.description ?? ""; l.font = TL.font(14); l.lineHeight = 20
                blocks.append(Padded(l, insets: NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)))
            }
        }
        // The first block never draws a rule.
        if let first = blocks.first as? Separator { first.removeFromSuperview(); blocks.removeFirst() }
        self.headings = headings
        rules = blocks.compactMap { $0 as? Separator }
        self.blocks = blocks
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        blocks.forEach(document.addSubview)
        for block in commandBlocks {
            // Output arriving grows the dialog up to `maxHeight`, then the content scrolls.
            block.onResize = { [weak self] in
                self?.invalidateIntrinsicContentSize()
                self?.needsLayout = true
                self?.superview?.needsLayout = true
                self?.superview?.superview?.needsLayout = true
            }
        }
        for row in agentRows {
            row.action = { [weak self, weak row] in
                guard let child = row?.row.childThreadId else { return }
                self?.onOpenThread?(child)
            }
        }
        restyle()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func blockHeight(_ v: NSView, width: CGFloat) -> CGFloat {
        switch v {
        case let l as LabelView: l.lineHeight ?? 28
        case is Separator: 17
        case let r as AgentRow: r.height
        case let c as CommandBlock: c.height(forWidth: width)
        case let p as Padded: p.height(forWidth: width)
        default: v.frame.height
        }
    }

    func contentHeight(forWidth width: CGFloat) -> CGFloat { blocks.reduce(0) { $0 + blockHeight($1, width: width) } }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: min(maxHeight, contentHeight(forWidth: bounds.width)))
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { invalidateIntrinsicContentSize() }
    }

    public override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = bounds.width
        var y: CGFloat = 0
        for v in blocks {
            let h = blockHeight(v, width: width)
            let inset: CGFloat = v is LabelView ? 8 : 0
            v.frame = NSRect(x: inset, y: y, width: width - inset, height: h)
            y += h
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y, bounds.height))
    }

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        headings.forEach { $0.color = TL.c(\.foreground) }
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        rules.forEach { $0.rule.fill = redesign ? RedesignTokens.Surface.rim(dark: effectiveAppearance.isDark) : TL.c(\.border, 0.7) }
    }

    final class FlippedView: NSView { override var isFlipped: Bool { true } }

    /// `divide-y divide-border/70` between sections, with `pt-2`/`pb-2` around it.
    final class Separator: DSView {
        let rule = FillView()
        override init(frame: NSRect) { super.init(frame: frame); addSubview(rule) }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() { super.layout(); rule.frame = NSRect(x: 0, y: 8, width: bounds.width, height: 1) }
    }

    final class Padded: DSView {
        let text: TextBlockView
        let insets: NSEdgeInsets
        init(_ text: TextBlockView, insets: NSEdgeInsets) { self.text = text; self.insets = insets; super.init(frame: .zero); addSubview(text) }
        required init?(coder: NSCoder) { fatalError() }
        func height(forWidth w: CGFloat) -> CGFloat { insets.top + text.height(forWidth: w - insets.left - insets.right) + insets.bottom }
        override func layout() {
            super.layout()
            text.frame = NSRect(x: insets.left, y: insets.top, width: bounds.width - insets.left - insets.right,
                                height: bounds.height - insets.top - insets.bottom)
            text.color = TL.c(\.foreground)
        }
    }

    /// A subagent (`ThreadDetailsControl part="backgroundAgent"`): its title, and "Open approval" or "Open question"
    /// in `text-info-foreground` when it waits on the user, else its status. Opens the child.
    final class AgentRow: ControlView {
        let row: BackgroundWorkDetails.Row
        let child: ChildState
        let title = LabelView("", font: TL.font(14))
        let trailing = LabelView("", font: TL.font(12))
        let height: CGFloat = 32
        init(row: BackgroundWorkDetails.Row, state child: ChildState) {
            self.row = row; self.child = child
            super.init(frame: .zero)
            scalesWhenPressed = false
            wantsLayer = true
            title.text = ThreadRelationships.subagentDisplayTitle(row.agentTitle ?? row.title)
            title.lineHeight = 20; trailing.lineHeight = 16
            trailing.text = switch child.request {
            case .approval?: "Open approval"
            case .userInput?: "Open question"
            case nil: ThreadRelationships.statusLabel(child.status ?? row.itemStatus)
            }
            addSubview(title); addSubview(trailing)
            setAccessibilityRole(row.childThreadId == nil ? .group : .button)
            setAccessibilityLabel(title.text)
            restyle()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func performAction() { if row.childThreadId != nil { super.performAction() } }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
        private func restyle() {
            title.color = TL.c(\.foreground)
            trailing.color = child.request != nil ? TL.c(\.infoForeground) : TL.c(\.mutedForeground)
            trailing.isUnderlined = child.request != nil && state.hovered
            let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            let lit = state.hovered && row.childThreadId != nil
            layer?.cornerRadius = redesign ? RedesignTokens.Radius.control : 6
            layer?.backgroundColor = !lit ? nil
                : redesign ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: effectiveAppearance.isDark).cgColor
                : TL.c(\.accent, 0.5).cgColor(in: self)
        }
        override func layout() {
            super.layout()
            let tw = ceil(trailing.textWidth)
            trailing.frame = NSRect(x: bounds.width - 8 - tw, y: 8, width: tw, height: 16)
            title.frame = NSRect(x: 8, y: 6, width: max(0, trailing.frame.minX - 8 - 8), height: 20)
        }
        override var isFlipped: Bool { true }
    }

    /// One command or task (`space-y-1.5 px-2 py-1.5 text-sm`): the title and status, then the code block with
    /// `$ command` on `bg-foreground/5` and the output under a border, `font-mono text-xs`.
    final class CommandBlock: DSView {
        let row: BackgroundWorkDetails.Row
        let title = LabelView("", font: TL.font(14, .medium))
        let status = LabelView("", font: TL.tabular(12))
        /// The output's height changed, so the dialog measures again.
        var onResize: (() -> Void)?
        let dollar = LabelView("$", font: DSFont.mono(12))
        let command = TextBlockView()
        let output = TextBlockView()
        private let box = CALayer()
        private let commandFill = CALayer()
        private let outputRule = CALayer()
        private let subscribe: Subscribe?
        private var task: Task<Void, Never>?
        private var buffer = CommandOutputBuffer()
        /// `resizable="compact"` when the dialog lists more than this task: the output keeps to 12 lines.
        private let compact: Bool

        init(row: BackgroundWorkDetails.Row, subscribe: Subscribe?, compact: Bool) {
            self.row = row; self.subscribe = subscribe; self.compact = compact
            super.init(frame: .zero)
            title.text = row.title; title.lineHeight = 20
            status.lineHeight = 16
            command.text = row.command ?? ""; command.font = DSFont.mono(12); command.lineHeight = 16
            // `line-clamp-4`.
            // ponytail: no Show more under a clamped command, add it when long commands get cut off here
            command.maxLines = 4
            output.font = DSFont.mono(12); output.lineHeight = 16
            output.maxLines = compact ? 12 : 40
            for l in [box, commandFill, outputRule] {
                l.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull()]
            }
            layer?.addSublayer(box)
            // Inside the rounded box, which clips them, under its border.
            box.addSublayer(commandFill); box.addSublayer(outputRule)
            box.borderWidth = 1; box.masksToBounds = true
            [title, status, dollar, command, output].forEach(addSubview)
            title.isHidden = row.commandAsTitle
            dollar.isHidden = row.command == nil; command.isHidden = row.command == nil
            output.isHidden = true
            output.setAccessibilityLabel("Output")
            tick()
        }
        required init?(coder: NSCoder) { fatalError() }

        var hasBox: Bool { row.command != nil || row.outputItemId != nil }
        var showsOutput: Bool { row.outputItemId != nil && !buffer.text.isEmpty }

        func height(forWidth width: CGFloat) -> CGFloat {
            let inner = width - 16
            var h: CGFloat = 6
            if !row.commandAsTitle { h += 20 + (hasBox ? 6 : 0) }
            if hasBox {
                if row.command != nil { h += 6 + command.height(forWidth: inner - 24 - 14 - statusWidth) + 6 }
                if showsOutput { h += 1 + 6 + output.height(forWidth: inner - 24) + 6 }
            }
            return h + 6
        }
        private var statusWidth: CGFloat { row.commandAsTitle ? ceil(status.textWidth) + 8 : 0 }

        /// "Running · 2m" or "Waiting", ticking only while it shows and has a start time.
        func tick() {
            let label = row.waiting ? "Waiting" : "Running"
            let now = SubagentClock.nowMs
            let ms = row.startedAt?.epochMs.map { max(0, now - $0) }
            let text = [label, ms.map { ThreadRelationships.compactElapsed(seconds: Double($0) / 1000) }].compactMap { $0 }.joined(separator: " · ")
            if status.text != text { status.text = text; needsLayout = true }
            guard let ms, window != nil, !isHiddenOrHasHiddenAncestor else { LabelClock.shared.cancel(self); return }
            LabelClock.shared.schedule(self, in: Double(ThreadRelationships.msUntilElapsedChanges(ms, compact: true)) / 1000) { [weak self] in self?.tick() }
        }

        /// The output streams while the block shows; a hidden or closed dialog holds no subscription.
        private func syncStream() {
            let wanted = window != nil && !isHiddenOrHasHiddenAncestor
            if !wanted { task?.cancel(); task = nil; return }
            guard task == nil, let item = row.outputItemId, let subscribe else { return }
            task = subscribe(row.outputThreadId, item) { [weak self] result in
                guard let self, self.task != nil, case .success(let frame) = result else { return }
                self.buffer.apply(frame)
                self.output.text = self.buffer.text
                self.output.isHidden = self.buffer.text.isEmpty
                self.needsLayout = true
                self.onResize?()
            }
        }
        deinit { task?.cancel() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncStream(); tick() }
        override func viewDidHide() { super.viewDidHide(); syncStream(); LabelClock.shared.cancel(self) }
        override func viewDidUnhide() { super.viewDidUnhide(); syncStream(); tick() }

        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            box.cornerRadius = redesign ? RedesignTokens.Radius.control : 8
            box.borderColor = (redesign ? RedesignTokens.Surface.rim(dark: effectiveAppearance.isDark) : TL.c(\.border)).cgColor(in: self)
            box.backgroundColor = TL.c(\.codeBackground).cgColor(in: self)
            commandFill.backgroundColor = TL.c(\.foreground, 0.05).cgColor(in: self)
            outputRule.backgroundColor = TL.c(\.border).cgColor(in: self)
            title.color = TL.c(\.foreground)
            status.color = TL.c(\.mutedForeground)
            dollar.color = TL.c(\.mutedForeground)
            command.color = TL.c(\.codeForeground)
            output.color = TL.c(\.codeForeground)
        }

        override func layout() {
            super.layout()
            let x: CGFloat = 8, inner = bounds.width - 16
            var y: CGFloat = 6
            if !row.commandAsTitle {
                let sw = ceil(status.textWidth)
                let tw = min(ceil(title.textWidth), inner - sw - 8)
                title.frame = NSRect(x: x, y: y, width: max(0, tw), height: 20)
                status.frame = NSRect(x: x + tw + 8, y: y + 2, width: sw, height: 16)
                y += 20 + (hasBox ? 6 : 0)
            }
            guard hasBox else { box.frame = .zero; return }
            let top = y
            if row.command != nil {
                let cw = inner - 24 - 14 - statusWidth
                let ch = command.height(forWidth: cw)
                commandFill.frame = CGRect(x: 0, y: y - top, width: inner, height: ch + 12)
                dollar.frame = NSRect(x: x + 12, y: y + 6, width: 10, height: 16)
                command.frame = NSRect(x: x + 12 + 14, y: y + 6, width: cw, height: ch)
                if row.commandAsTitle {
                    let sw = ceil(status.textWidth)
                    status.frame = NSRect(x: x + inner - 12 - sw, y: y + 6, width: sw, height: 16)
                }
                y += ch + 12
            } else {
                commandFill.frame = .zero
            }
            if showsOutput {
                outputRule.frame = CGRect(x: 0, y: y - top, width: inner, height: row.command == nil ? 0 : 1)
                let oh = output.height(forWidth: inner - 24)
                output.frame = NSRect(x: x + 12, y: y + 1 + 6, width: inner - 24, height: oh)
                y += 1 + 6 + oh + 6
            } else {
                outputRule.frame = .zero
            }
            box.frame = CGRect(x: x, y: top, width: inner, height: y - top)
        }
        override var isFlipped: Bool { true }
    }
}
