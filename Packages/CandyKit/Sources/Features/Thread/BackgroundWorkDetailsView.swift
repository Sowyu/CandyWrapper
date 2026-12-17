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
                watchLinks: [ThreadPullRequestLink], subscribeOutput: BackgroundWorkDetailsBody.Subscribe?) {
        body = BackgroundWorkDetailsBody(sections: sections, childState: childState, watchLinks: watchLinks, subscribeOutput: subscribeOutput)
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
    /// A watched pull request's row was clicked.
    public var onOpenWatch: ((ThreadPullRequestLink) -> Void)?
    /// Output or the watch toggle changed the content's height, so whoever holds it lays out again.
    var onHeightChange: (() -> Void)?
    let watchRows: [WatchRow]
    /// Show N more / Show less beside the watch heading, past `watchPreviewLimit` (`WATCH_PREVIEW_LIMIT`). The list
    /// starts open, as T3's does.
    let watchToggle: ButtonView?
    private let watchRemaining: Int
    private(set) var watchesExpanded = true
    /// The tallest the content gets before it scrolls (`max-h-[calc(100dvh-4rem)]` less the header).
    public var maxHeight: CGFloat = 480 { didSet { invalidateIntrinsicContentSize() } }
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private var blocks: [NSView] = []
    let agentRows: [AgentRow]
    let commandBlocks: [CommandBlock]
    private let headings: [LabelView]
    private let rules: [Separator]

    /// Under the thread's status line (6360 BackgroundWorkDetails.tsx:226-373, #57935) rather than in the dialog:
    /// `text-xs` rows hang off a rail (`BackgroundWorkBranchRow`), "Subagents" is a small muted heading shown only
    /// beside other work, sections sit `pt-1` apart with no rules, and the content scrolls past `max-h-96`.
    public let inline: Bool
    /// Draws every branch row's spine and rounded elbow as one path, so where they meet never darkens twice.
    private let rails = CAShapeLayer()

    public init(sections: BackgroundWorkDetails.Sections, childState: @escaping (ThreadId) -> ChildState,
         watchLinks: [ThreadPullRequestLink], subscribeOutput: Subscribe?, inline: Bool = false) {
        self.inline = inline
        // Rows waiting on the user come first.
        let agents = sections.agents.map { row -> (BackgroundWorkDetails.Row, ChildState) in
            (row, row.childThreadId.map(childState) ?? ChildState())
        }.sorted { ($0.1.request != nil ? 0 : 1) < ($1.1.request != nil ? 0 : 1) }
        agentRows = agents.map { AgentRow(row: $0.0, state: $0.1, inline: inline) }
        commandBlocks = sections.other.map {
            CommandBlock(row: $0, subscribe: subscribeOutput, compact: sections.other.count + sections.agents.count > 1, inline: inline)
        }
        var headings: [LabelView] = [], blocks: [NSView] = []
        func heading(_ text: String) -> LabelView {
            let l = inline ? LabelView(text, font: TL.font(12, .medium)) : LabelView(text, font: TL.font(14, .bold))
            l.lineHeight = inline ? 20 : 28; headings.append(l); return l
        }
        if !agentRows.isEmpty {
            // Inline, the heading shows only when other work follows; screen readers still hear it.
            let shown = !inline || !sections.other.isEmpty || !sections.watches.isEmpty
            if shown { blocks.append(heading("Subagents")) }
            blocks.append(contentsOf: agentRows as [NSView])
        }
        if !commandBlocks.isEmpty { blocks.append(Separator()); blocks.append(contentsOf: commandBlocks as [NSView]) }
        var watchRows: [WatchRow] = []
        if !sections.watches.isEmpty {
            blocks.append(Separator())
            let count = sections.watches.count
            blocks.append(heading(count == 1 ? "Watching 1 pull request" : "Watching \(count) pull requests"))
            let watches = BackgroundWorkDetails.watches(sections.watches, links: watchLinks)
            let showRepository = Set(watches.compactMap { $0.link?.repository }).count > 1
            watchRows = watches.map { WatchRow($0, showRepository: showRepository) }
            blocks.append(contentsOf: watchRows as [NSView])
        }
        self.watchRows = watchRows
        let remaining = sections.watches.count - BackgroundWorkDetails.watchPreviewLimit
        watchToggle = remaining > 0 ? ButtonView("Show less", variant: .link, size: .xs) : nil
        watchRemaining = remaining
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
        if inline {
            maxHeight = 384
            rails.fillColor = nil
            rails.lineWidth = 1
            rails.opacity = 0.45
            rails.actions = ["path": NSNull(), "strokeColor": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
            document.wantsLayer = true
            document.layer?.addSublayer(rails)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel("Background work")
        }
        for block in commandBlocks {
            // Output arriving grows the dialog up to `maxHeight`, then the content scrolls.
            block.onResize = { [weak self] in
                self?.invalidateIntrinsicContentSize()
                self?.needsLayout = true
                self?.superview?.needsLayout = true
                self?.superview?.superview?.needsLayout = true
                self?.onHeightChange?()
            }
        }
        for row in agentRows {
            row.action = { [weak self, weak row] in
                guard let child = row?.row.childThreadId else { return }
                self?.onOpenThread?(child)
            }
        }
        for row in watchRows {
            row.action = { [weak self, weak row] in
                guard let link = row?.watch.link else { return }
                self?.onOpenWatch?(link)
            }
        }
        if let watchToggle {
            document.addSubview(watchToggle)
            watchToggle.action = { [weak self] in self?.toggleWatches() }
        }
        restyle()
    }

    func toggleWatches() {
        watchesExpanded.toggle()
        watchToggle?.title = watchesExpanded ? "Show less" : "Show \(watchRemaining) more"
        watchToggle?.setAccessibilityValue(watchesExpanded ? "expanded" : "collapsed")
        for (i, row) in watchRows.enumerated() { row.isHidden = !watchesExpanded && i >= BackgroundWorkDetails.watchPreviewLimit }
        invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
        superview?.superview?.needsLayout = true
        onHeightChange?()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func blockHeight(_ v: NSView, width: CGFloat) -> CGFloat {
        if v.isHidden { return 0 }
        return switch v {
        case let l as LabelView: l.lineHeight ?? 28
        case let w as WatchRow: w.height
        case is Separator: inline ? 4 : 17
        case let r as AgentRow: r.height
        case let c as CommandBlock: c.height(forWidth: width)
        case let p as Padded: p.height(forWidth: width)
        default: v.frame.height
        }
    }

    /// Inline, the rows sit `ps-6` in from the rail and the content ends `mb-1.5` above whatever follows.
    /// The height it takes at `width`, capped at `maxHeight`.
    func height(forWidth width: CGFloat) -> CGFloat { min(maxHeight, contentHeight(forWidth: width)) }

    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        blocks.reduce(0) { $0 + blockHeight($1, width: width - (inline && isBranch($1) ? 24 : 0)) } + (inline ? 6 : 0)
    }

    private func isBranch(_ v: NSView) -> Bool { v is AgentRow || v is CommandBlock }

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
        let lastBranch = watchRows.isEmpty ? blocks.last(where: isBranch) : nil
        let rail = CGMutablePath()
        for v in blocks {
            let branch = inline && isBranch(v)
            let inset: CGFloat = inline ? (branch || v is LabelView || v is WatchRow ? 24 : 0) : v is LabelView ? 8 : 0
            let h = blockHeight(v, width: width - inset)
            v.frame = NSRect(x: inset, y: y, width: width - inset, height: h)
            if branch {
                // `BackgroundWorkBranchRow`: a spine at `start-2.5` from 1pt above the row to its foot (not under the
                // last row), and an elbow `rounded-es-md` from the top to just past the middle, `w-3` wide.
                let x: CGFloat = 10.5, top = y - 1, foot = top + (h + 1) / 2 + 1 - 0.5, r: CGFloat = 6
                if v !== lastBranch { rail.move(to: CGPoint(x: x, y: top)); rail.addLine(to: CGPoint(x: x, y: y + h)) }
                rail.move(to: CGPoint(x: x, y: top))
                rail.addLine(to: CGPoint(x: x, y: foot - r))
                rail.addQuadCurve(to: CGPoint(x: x + r, y: foot), control: CGPoint(x: x, y: foot))
                rail.addLine(to: CGPoint(x: x + 12 - 0.5, y: foot))
            }
            // The toggle sits at the right of the watch heading (`flex justify-between px-2`).
            if let watchToggle, v === headings.last, !watchRows.isEmpty {
                let tw = ceil(watchToggle.intrinsicContentSize.width)
                watchToggle.frame = NSRect(x: width - 8 - tw, y: y + (h - 20) / 2, width: tw, height: 20)
                v.frame.size.width = max(0, watchToggle.frame.minX - inset - 8)
            }
            y += h
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y, bounds.height))
        if inline {
            rails.frame = document.bounds
            rails.path = rail
            rails.strokeColor = TL.c(\.mutedForeground).cgColor(in: self)
        }
    }

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        headings.forEach { $0.color = inline ? TL.c(\.mutedForeground, 0.75) : TL.c(\.foreground) }
        needsLayout = true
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
    /// Inline (6360 ThreadDetailsControl.tsx:24-25): `h-5.5 px-1.5 text-xs`, the title muted until hovered, the status
    /// at 70%.
    final class AgentRow: ControlView {
        let row: BackgroundWorkDetails.Row
        let child: ChildState
        let inline: Bool
        let title: LabelView
        let trailing = LabelView("", font: TL.font(12))
        var height: CGFloat { inline ? 22 : 32 }
        init(row: BackgroundWorkDetails.Row, state child: ChildState, inline: Bool = false) {
            self.row = row; self.child = child; self.inline = inline
            title = LabelView("", font: TL.font(inline ? 12 : 14))
            super.init(frame: .zero)
            scalesWhenPressed = false
            wantsLayer = true
            title.text = ThreadRelationships.subagentDisplayTitle(row.agentTitle ?? row.title)
            title.lineHeight = inline ? 16 : 20; trailing.lineHeight = 16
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
            let lit = state.hovered && row.childThreadId != nil
            title.color = inline && !lit ? TL.c(\.mutedForeground) : TL.c(\.foreground)
            trailing.color = child.request != nil ? TL.c(\.infoForeground) : TL.c(\.mutedForeground, inline ? 0.7 : 1)
            trailing.isUnderlined = child.request != nil && state.hovered
            let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            let dark = effectiveAppearance.isDark
            layer?.cornerRadius = redesign ? RedesignTokens.Radius.control : 6
            layer?.backgroundColor = !(lit || (inline && state.activeOrPressed && row.childThreadId != nil)) ? nil
                : redesign ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark).cgColor
                : inline ? (dark ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.035)).cgColor
                : TL.c(\.accent, 0.5).cgColor(in: self)
        }
        override func layout() {
            super.layout()
            let tw = ceil(trailing.textWidth)
            let pad: CGFloat = inline ? 6 : 8, gap: CGFloat = inline ? 6 : 8
            let lh = title.lineHeight ?? 20
            trailing.frame = NSRect(x: bounds.width - pad - tw, y: (bounds.height - 16) / 2, width: tw, height: 16)
            title.frame = NSRect(x: pad, y: (bounds.height - lh) / 2, width: max(0, trailing.frame.minX - gap - pad), height: lh)
        }
        override var isFlipped: Bool { true }
    }

    /// A watched pull request (`WatchedPullRequest`, WatchedPullRequests.tsx at 6316): its state icon, title and,
    /// when the thread watches several repositories, the repository; then its status and diff stat. The tooltip has
    /// the number, the branches and the author. A click opens it.
    final class WatchRow: ControlView {
        let watch: BackgroundWorkDetails.Watch
        private var tone: PullRequestStateTone {
            PullRequestStateTone(state: watch.link?.snapshot?.state.rawValue ?? "open", isDraft: watch.link?.snapshot?.isDraft ?? false)
        }
        private let icon: IconView
        private let title = LabelView("", font: TL.font(14))
        private let repository = LabelView("", font: TL.font(12))
        private let status = LabelView("", font: TL.font(12))
        private let added = LabelView("", font: TL.font(12))
        private let removed = LabelView("", font: TL.font(12))
        let height: CGFloat = 32
        init(_ watch: BackgroundWorkDetails.Watch, showRepository: Bool) {
            self.watch = watch
            let s = watch.link?.snapshot
            icon = IconView(name: PullRequestStyle.icon(PullRequestStateTone(state: s?.state.rawValue ?? "open", isDraft: s?.isDraft ?? false)), size: 16)
            super.init(frame: .zero)
            scalesWhenPressed = false
            wantsLayer = true
            title.text = watch.title
            repository.text = showRepository && s != nil ? watch.link?.repository ?? "" : ""
            status.text = watch.status ?? ""
            added.text = s?.additions.map { "+\($0)" } ?? ""
            removed.text = s?.deletions.map { "−\($0)" } ?? ""
            for l in [title, repository, status, added, removed] { l.lineHeight = l === title ? 20 : 16; addSubview(l) }
            addSubview(icon)
            if let link = watch.link {
                var tip = [watch.title, "\(link.repository) #\(link.number)"]
                if let s, !s.baseBranch.isEmpty, !s.headBranch.isEmpty { tip.append("\(s.baseBranch) ← \(s.headBranch)") }
                if let author = watch.author { tip.append("@\(author)") }
                setTooltip(tip.joined(separator: "\n"))
            }
            setAccessibilityRole(watch.link == nil ? .group : .button)
            setAccessibilityLabel(watch.title)
            restyle()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func performAction() { if watch.link != nil { super.performAction() } }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
        private func restyle() {
            let s = watch.link?.snapshot
            icon.strokeColor = PullRequestStyle.color(tone)
            title.color = TL.c(\.foreground)
            repository.color = TL.c(\.mutedForeground)
            status.color = watch.conflicts ? TL.c(\.destructiveForeground)
                : s?.reviewDecision == "approved" ? TL.c(\.successForeground)
                : s?.reviewDecision == "changes-requested" ? TL.c(\.warningForeground) : TL.c(\.mutedForeground)
            added.color = TL.c(\.successForeground)
            removed.color = TL.c(\.destructiveForeground)
            let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            let lit = state.hovered && watch.link != nil
            layer?.cornerRadius = redesign ? RedesignTokens.Radius.control : 6
            layer?.backgroundColor = !lit ? nil
                : redesign ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: effectiveAppearance.isDark).cgColor
                : TL.c(\.accent, 0.5).cgColor(in: self)
        }
        override func layout() {
            super.layout()
            icon.frame = NSRect(x: 8, y: 8, width: 16, height: 16)
            // The right side, `gap-3`: the status, then the diff stat last.
            var right = bounds.width - 8
            for l in [removed, added, status] where !l.text.isEmpty {
                let w = min(ceil(l.textWidth), bounds.width / 3)
                l.frame = NSRect(x: right - w, y: 8, width: w, height: 16)
                right -= w + (l === added ? 12 : l === removed ? 4 : 12)
            }
            let rw = repository.text.isEmpty ? 0 : min(ceil(repository.textWidth), (right - 32) / 3)
            let tw = max(0, min(ceil(title.textWidth), right - 32 - (rw > 0 ? rw + 8 : 0)))
            title.frame = NSRect(x: 32, y: 6, width: tw, height: 20)
            repository.frame = NSRect(x: title.frame.maxX + 8, y: 8, width: rw, height: 16)
        }
        override var isFlipped: Bool { true }
    }

    /// One command or task (`space-y-1.5 px-2 py-1.5 text-sm`): the title and status, then the code block with
    /// `$ command` on `bg-foreground/5` and the output under a border, `font-mono text-xs`.
    /// Inline (6360): `space-y-1 px-1.5 py-0.5 text-xs`, the title in muted `font-medium`.
    final class CommandBlock: DSView {
        let row: BackgroundWorkDetails.Row
        let inline: Bool
        let title: LabelView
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

        init(row: BackgroundWorkDetails.Row, subscribe: Subscribe?, compact: Bool, inline: Bool = false) {
            self.row = row; self.subscribe = subscribe; self.compact = compact; self.inline = inline
            title = LabelView("", font: TL.font(inline ? 12 : 14, .medium))
            super.init(frame: .zero)
            title.text = row.title; title.lineHeight = inline ? 16 : 20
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

        /// Side padding, top and bottom padding, the title's line and the gap under it.
        private var metrics: (pad: CGFloat, edge: CGFloat, titleHeight: CGFloat, gap: CGFloat) { inline ? (6, 2, 16, 4) : (8, 6, 20, 6) }

        func height(forWidth width: CGFloat) -> CGFloat {
            let m = metrics
            let inner = width - 2 * m.pad
            var h = m.edge
            if !row.commandAsTitle { h += m.titleHeight + (hasBox ? m.gap : 0) }
            if hasBox {
                if row.command != nil { h += 6 + command.height(forWidth: inner - 24 - 14 - statusWidth) + 6 }
                if showsOutput { h += 1 + 6 + output.height(forWidth: inner - 24) + 6 }
            }
            return h + m.edge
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
            title.color = inline ? TL.c(\.mutedForeground) : TL.c(\.foreground)
            status.color = TL.c(\.mutedForeground)
            dollar.color = TL.c(\.mutedForeground)
            command.color = TL.c(\.codeForeground)
            output.color = TL.c(\.codeForeground)
        }

        override func layout() {
            super.layout()
            let m = metrics
            let x = m.pad, inner = bounds.width - 2 * m.pad
            var y = m.edge
            if !row.commandAsTitle {
                let sw = ceil(status.textWidth)
                let tw = min(ceil(title.textWidth), inner - sw - 8)
                title.frame = NSRect(x: x, y: y, width: max(0, tw), height: m.titleHeight)
                status.frame = NSRect(x: x + tw + 8, y: y + (m.titleHeight - 16) / 2, width: sw, height: 16)
                y += m.titleHeight + (hasBox ? m.gap : 0)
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
