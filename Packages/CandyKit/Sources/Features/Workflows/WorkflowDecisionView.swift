import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `InboxPreview` (6316 WorkflowInbox.tsx:1587-1868): the picked question, decided in place. Its header with the run's
/// title, kind, workflow, age and linked items; the question and what the run did; then the choices, the reason and
/// a line that says what the keys do now.
final class WorkflowDecisionView: DSView {
    var onSubmit: ((WorkflowQuestionChoice) -> Void)?
    /// A choice armed or disarmed (nil) by its Cancel.
    var onArm: ((String?) -> Void)?
    var onReason: ((String) -> Void)?
    var onReasonFocus: ((Bool) -> Void)?
    var onReasonCommand: ((Selector) -> Bool)?
    var onOpenRun: (() -> Void)?
    var onBack: (() -> Void)?
    var onOpenLink: ((WorkflowRunSubject) -> Void)?
    /// The run's references' states by `kind:key`, for the chips' marks; a subject alone has none.
    var linkStates: [String: String] = [:]
    var onOpenURL: ((String) -> Void)?

    private let back = ButtonView(nil, icon: .arrowLeft, variant: .ghost, size: .iconSm)
    private let heading = TextBlockView()
    private let meta = WorkflowWordsRow()
    private var linkViews: [NSView] = []
    private let openRun = ButtonView("Open run", icon: .panelsTopLeft, variant: .ghost, size: .compact)
    private let openRunKey = KbdView("O")
    private let bodyDocument = WorkflowsDocument()
    let scroll: ScrollAreaView
    private let questionTitle = TextBlockView()
    private let body = TextBlockView()
    private let evidenceTitle = LabelView("What the run did", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))
    private var evidence: [(name: LabelView, line: LabelView)] = []
    private let footer = WorkflowDecisionFooter()
    private var choices: [WorkflowChoiceTile] = []
    private let reason: TextareaView = {
        let t = TextareaView(placeholder: "Reason (r). Goes with whichever answer you pick.", size: .sm)
        t.rows = 2
        return t
    }()
    private let hint = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let hintKey = KbdView("Enter")
    private let cancel = ButtonView("Cancel", variant: .ghost, size: .xs)
    private let cancelKey = KbdView("Esc")
    private let settled = TextBlockView()
    private let settledCheck = IconView(name: .check, size: 16, strokeColor: Themed.color(\.successForeground))
    private var view: WorkflowQuestionView?
    private var narrow = false
    private var runOpen = false
    private var settledState = false

    override init(frame frameRect: NSRect) {
        scroll = ScrollAreaView(documentView: bodyDocument)
        super.init(frame: frameRect)
        heading.font = DSFont.ui(14, weight: .semibold)
        heading.lineHeight = 20
        questionTitle.font = DSFont.ui(14, weight: .medium)
        questionTitle.lineHeight = 20
        body.font = DSFont.ui(14)
        body.lineHeight = 20
        evidenceTitle.lineHeight = 16
        hint.lineHeight = 16
        settled.font = DSFont.ui(14)
        settled.lineHeight = 20
        back.setAccessibilityLabel("Back to the list")
        back.action = { [weak self] in self?.onBack?() }
        openRun.action = { [weak self] in self?.onOpenRun?() }
        cancel.action = { [weak self] in self?.onArm?(nil) }
        reason.onChange = { [weak self] in self?.onReason?($0) }
        reason.onStateChange = { [weak self] s in self?.onReasonFocus?(s.focused) }
        reason.onCommand = { [weak self] sel in self?.onReasonCommand?(sel) ?? false }
        for v in [questionTitle, body, evidenceTitle] as [NSView] { bodyDocument.addSubview(v) }
        cancel.accessory = cancelKey
        for v in [reason, hint, hintKey, cancel, settled, settledCheck] as [NSView] { footer.addSubview(v) }
        openRun.accessory = openRunKey
        for v in [back, heading, meta, openRun, scroll, footer] as [NSView] { addSubview(v) }
    }

    override var isFlipped: Bool { true }

    func focusReason() { window?.makeFirstResponder(reason) }

    func set(row: WorkflowInboxRow, ask: WorkflowInboxAsk, kindLabel: String, answered: String?, closedElsewhere: Bool,
             pending: String?, error: String?, armed: String?, reason text: String, reasonFocused: Bool, canAnswer: Bool,
             keysHere: Bool, steps: [WorkflowStep], links: WorkflowInboxLinks, narrow: Bool, runOpen: Bool, nowMs: Int64) {
        let v = ask.view
        let newQuestion = view != v
        view = v
        self.narrow = narrow
        self.runOpen = runOpen
        back.isHidden = !narrow || runOpen
        // The run's own header stands in for this one while the run shows.
        for x in [heading, meta, openRun, scroll] as [NSView] { x.isHidden = runOpen }
        heading.text = row.run?.title ?? v.title
        meta.parts = [kindLabel] + (row.run.map { [$0.workflow] } ?? []) + ["asked \(TimestampFormat.formatRelativeTimeLabel(ask.question.askedAt, nowMs: nowMs))"]
        if newQuestion || linkViews.count != links.inApp.count + links.external.count + (links.inApp.isEmpty ? 0 : 1) {
            linkViews.forEach { $0.removeFromSuperview() }
            linkViews = []
            for (i, r) in links.inApp.enumerated() {
                // WorkflowInbox.tsx:1684-1698: the reference keeps the state the run's detail knows.
                let b = WorkflowReferenceChipView(r, state: linkStates["\(r.kind):\(r.key)"])
                b.onOpen = { [weak self] in self?.onOpenLink?(r) }
                linkViews.append(b)
                if i == 0 { linkViews.append(KbdView("L")) }
            }
            for l in links.external {
                let b = ButtonView(l.label, variant: .ghost, size: .micro)
                b.trailingIcon = .externalLink
                b.action = { [weak self] in self?.onOpenURL?(l.url) }
                linkViews.append(b)
            }
            linkViews.forEach { addSubview($0); $0.isHidden = runOpen }
        }
        linkViews.forEach { $0.isHidden = runOpen }
        questionTitle.text = v.title
        body.text = v.body ?? ""
        body.isHidden = v.body == nil
        let lines = WorkflowInboxLogic.evidence(steps)
        evidenceTitle.isHidden = lines.isEmpty
        evidence.forEach { $0.name.removeFromSuperview(); $0.line.removeFromSuperview() }
        evidence = lines.map { l in
            let n = LabelView(l.name, font: DSFont.ui(12, weight: .medium), color: l.failed ? Themed.color(\.destructive) : Themed.color(\.foreground))
            let t = LabelView(l.line, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            n.lineHeight = 16; t.lineHeight = 16
            bodyDocument.addSubview(n); bodyDocument.addSubview(t)
            return (n, t)
        }
        if newQuestion { scroll.scroll(to: .zero) }

        // The decision below.
        let locked = answered != nil || closedElsewhere || pending != nil || !canAnswer
        settledState = closedElsewhere || answered != nil
        settled.isHidden = !settledState
        settledCheck.isHidden = answered == nil || closedElsewhere
        settled.text = closedElsewhere
            ? "This question was closed somewhere else, so nothing here can answer it. Press J for the next one."
            : "Answered \(answered ?? ""). The run goes on without you."
        settled.color = closedElsewhere ? Themed.color(\.mutedForeground) : Themed.color(\.foreground)
        if newQuestion || choices.count != v.choices.count {
            choices.forEach { $0.removeFromSuperview() }
            choices = v.choices.enumerated().map { i, c in
                let tile = WorkflowChoiceTile(number: i + 1, choice: c)
                tile.action = { [weak self] in self?.onSubmit?(c) }
                footer.addSubview(tile)
                return tile
            }
        }
        for t in choices {
            t.isHidden = settledState
            t.isEnabled = !locked
            t.armed = t.choice.value == armed
            t.pending = t.choice.value == pending
        }
        reason.isHidden = settledState
        reason.isEnabled = !locked
        reason.setAccessibilityLabel("Reason for \(v.title)")
        if reason.text != text { reason.text = text }
        let armedChoice = v.choices.first { $0.value == armed }
        let h = WorkflowInboxLogic.hint(pending: pending, error: error, armed: armedChoice, reason: text, reasonFocused: reasonFocused,
                                        canAnswer: canAnswer, keysHere: keysHere)
        hint.isHidden = settledState
        hint.text = h.text
        hint.color = h.tone == .failed ? Themed.color(\.destructive) : h.tone == .working ? Themed.color(\.foreground) : Themed.color(\.mutedForeground)
        hintKey.isHidden = settledState || h.key == nil
        hintKey.keys = h.key ?? ""
        cancel.isHidden = settledState || armedChoice == nil || pending != nil || error != nil
        cancelKey.isHidden = cancel.isHidden
        openRun.setAccessibilityValue(runOpen ? "pressed" : nil)
        needsLayout = true
    }

    /// Where the run covers the question: the header and the body, above the decision.
    var coverFrame: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: footer.frame.minY) }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        // The footer `border-t bg-card px-4 py-3`.
        let fx: CGFloat = 16, fw = max(0, w - 32)
        var fy: CGFloat = 13
        if settledState {
            let iconW: CGFloat = settledCheck.isHidden ? 0 : 24
            settledCheck.frame = NSRect(x: fx, y: fy + 2, width: 16, height: 16)
            let sh = settled.height(forWidth: fw - iconW)
            settled.frame = NSRect(x: fx + iconW, y: fy, width: fw - iconW, height: sh)
            fy += sh
        } else {
            // `grid gap-2 sm:grid-cols-[repeat(auto-fit,minmax(11rem,1fr))]`.
            let cols = max(1, min(choices.count, Int((fw + 8) / (176 + 8))))
            let cw = (fw - CGFloat(cols - 1) * 8) / CGFloat(cols)
            // Choices in one row share its height, as grid items stretch.
            for first in stride(from: 0, to: choices.count, by: cols) {
                let row = choices[first..<min(first + cols, choices.count)]
                let rowH = row.map { $0.height(forWidth: cw) }.max() ?? 0
                if first > 0 { fy += 8 }
                for (i, t) in row.enumerated() { t.frame = NSRect(x: fx + CGFloat(i) * (cw + 8), y: fy, width: cw, height: rowH) }
                fy += rowH
            }
            fy += 8
            // `<Textarea size="sm" rows={2}>`: 48pt, growing with its text (WorkflowInbox.tsx).
            // Redesign keeps its fixed 56pt box.
            let reasonH = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 56 : reason.height(forWidth: fw)
            reason.frame = NSRect(x: fx, y: fy, width: fw, height: reasonH)
            fy += reasonH + 8
            // `min-h-5 gap-2 text-xs`.
            var hx = fx
            let hw = ceil(hint.textWidth) + 1
            hint.frame = NSRect(x: hx, y: fy + 2, width: min(hw, fw), height: 16)
            hx += min(hw, fw) + 8
            if !hintKey.isHidden {
                let k = hintKey.intrinsicContentSize
                hintKey.frame = NSRect(x: hx, y: fy + (20 - k.height) / 2, width: k.width, height: k.height)
                hx += k.width + 8
            }
            if !cancel.isHidden {
                cancel.frame = NSRect(x: hx, y: fy - 2, width: ceil(cancel.intrinsicContentSize.width), height: 24)
            }
            fy += 20
        }
        let footerH = fy + 13
        footer.frame = NSRect(x: 0, y: h - footerH, width: w, height: footerH)

        // The header `items-start gap-2 border-b px-4 py-2.5`.
        var hx: CGFloat = 16
        if !back.isHidden {
            back.frame = NSRect(x: hx, y: 10, width: 32, height: 32)
            hx += 32 + 8
        }
        let buttonW = ceil(openRun.intrinsicContentSize.width)
        openRun.frame = NSRect(x: w - 16 - buttonW, y: 10, width: buttonW, height: 28)
        let tw = max(0, w - hx - 16 - buttonW - 8)
        let th = heading.height(forWidth: tw)
        heading.frame = NSRect(x: hx, y: 10, width: tw, height: th)
        var y = 10 + th + 2
        meta.frame = NSRect(x: hx, y: y, width: tw, height: 16)
        y += 16
        if !linkViews.isEmpty {
            y += 6
            // `mt-1.5 flex flex-wrap items-center gap-1.5`: 22pt lines with a chip, 20 with only web links.
            let lineH: CGFloat = linkViews.contains { $0 is WorkflowReferenceChipView } ? 22 : 20
            var lx = hx
            for v in linkViews {
                let s = (v as? KbdView)?.intrinsicContentSize
                    ?? (v as? WorkflowReferenceChipView).map { NSSize(width: min($0.preferredWidth, tw), height: $0.height) }
                    ?? NSSize(width: v.fittingSize.width, height: 20)
                if lx > hx, lx + s.width > hx + tw { lx = hx; y += lineH + 6 }
                v.frame = NSRect(x: lx, y: y + (lineH - s.height) / 2, width: s.width, height: s.height)
                lx += s.width + 6
            }
            y += lineH
        }
        let headerH = max(y + 10, 48)
        headerBottom = headerH
        scroll.frame = NSRect(x: 0, y: headerH + 1, width: w, height: max(0, footer.frame.minY - headerH - 1))
        // `max-w-[72ch] px-4 py-3`.
        let bw = min(max(0, scroll.bounds.width - 32), 560)
        var by: CGFloat = 12
        let qh = questionTitle.height(forWidth: bw)
        questionTitle.frame = NSRect(x: 16, y: by, width: bw, height: qh)
        by += qh
        if !body.isHidden {
            by += 6
            let bh = body.height(forWidth: bw)
            body.frame = NSRect(x: 16, y: by, width: bw, height: bh)
            by += bh
        }
        if !evidenceTitle.isHidden {
            by += 16 + 12
            evidenceRule = by - 12
            evidenceTitle.frame = NSRect(x: 16, y: by, width: bw, height: 16)
            by += 16 + 6
            for (n, l) in evidence {
                n.frame = NSRect(x: 16, y: by, width: 96, height: 16)
                l.frame = NSRect(x: 16 + 96 + 8, y: by, width: max(0, bw - 104), height: 16)
                by += 16 + 4
            }
        } else { evidenceRule = nil }
        bodyDocument.frame = NSRect(x: 0, y: 0, width: scroll.bounds.width, height: max(scroll.bounds.height, by + 12))
        bodyDocument.rule = evidenceRule.map { NSRect(x: 16, y: $0, width: bw, height: 1) }
        needsDisplay = true
    }

    private var headerBottom: CGFloat = 0
    private var evidenceRule: CGFloat?

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        if !runOpen {
            (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
            NSRect(x: 0, y: headerBottom, width: bounds.width, height: 1).fill()
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; needsLayout = true }
}

/// The decision's ground: `border-t bg-card`, Redesign's card fill and rim.
final class WorkflowDecisionFooter: DSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        (redesign ? RedesignTokens.Card.fill : Themed.color(\.card)).setFill()
        bounds.fill()
        (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// One choice (WorkflowInbox.tsx:1766-1794): its number key, its value, and what it does in two lines at most.
final class WorkflowChoiceTile: ControlView {
    let choice: WorkflowQuestionChoice
    private let key: KbdView
    private let value = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let note = TextBlockView()
    private let spinner = SpinnerView(size: .sm)
    var armed = false { didSet { if armed != oldValue { needsDisplay = true; setAccessibilityValue(armed ? "pressed" : nil) } } }
    var pending = false { didSet { spinner.isHidden = !pending } }

    init(number: Int, choice: WorkflowQuestionChoice) {
        self.choice = choice
        key = KbdView("\(number)")
        key.outline = true
        super.init(frame: .zero)
        value.text = choice.value
        value.lineHeight = 20
        note.font = DSFont.ui(12)
        note.lineHeight = 16
        note.maxLines = 2
        note.color = Themed.color(\.mutedForeground)
        note.text = choice.description ?? ""
        note.isHidden = choice.description == nil
        spinner.isHidden = true
        for v in [key, value, note, spinner] as [NSView] { addSubview(v) }
        setAccessibilityRole(.button)
        setAccessibilityLabel(choice.value)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func height(forWidth w: CGFloat) -> CGFloat {
        // `px-2.5 py-2 gap-0.5`, inside the 1pt border.
        9 + 20 + (note.isHidden ? 0 : 2 + note.height(forWidth: w - 22)) + 9
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let k = key.intrinsicContentSize
        key.frame = NSRect(x: 11, y: 9 + (20 - k.height) / 2, width: k.width, height: k.height)
        let vx = 11 + k.width + 8
        spinner.frame = NSRect(x: w - 11 - 14, y: 12, width: 14, height: 14)
        value.frame = NSRect(x: vx, y: 9, width: max(0, w - vx - 11 - (pending ? 22 : 0)), height: 20)
        if !note.isHidden { note.frame = NSRect(x: 11, y: 31, width: w - 22, height: note.height(forWidth: w - 22)) }
    }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        let redesign = ThemeRuntime.isDither(dark: dark)
        let r = redesign ? RedesignTokens.Radius.control : DesignGeometry.radius(8, in: self)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
        let hovered = state.hovered && isEnabled && !armed
        if redesign {
            (armed ? RedesignTokens.State.fill(RedesignTokens.State.selected, dark: dark)
                : hovered ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark) : RedesignTokens.Card.fill).setFill()
            path.fill()
            (armed ? RedesignTokens.Surface.keyRim(dark: dark) : RedesignTokens.Card.border).setStroke()
            path.lineWidth = armed ? 1.5 : 1
            path.stroke()
        } else {
            if armed { Themed.color(\.primary, 0.08).setFill(); path.fill() } else if hovered { Themed.color(\.accent, 0.5).setFill(); path.fill() }
            (armed ? Themed.color(\.primary) : hovered ? Themed.color(\.foreground, 0.25) : Themed.color(\.border)).setStroke()
            // `ring-1 ring-primary` on the border reads as a 2pt edge.
            path.lineWidth = armed ? 2 : 1
            path.stroke()
        }
        alphaValue = isEnabled ? 1 : 0.6
    }
}
