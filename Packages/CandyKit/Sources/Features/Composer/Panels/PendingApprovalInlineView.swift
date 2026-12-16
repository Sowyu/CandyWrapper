import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// A pending approval as one card: what is asked, the request itself, then the answers
/// (TimelinePendingApprovalRow.tsx:30-121, ApprovalText.tsx and ComposerPendingApprovalActions.tsx:49-180 at 6316,
/// #53224 and #43049). The default timeline draws it; Redesign keeps ApprovalPanelView.
final class PendingApprovalInlineView: DSView {
    var onRespond: ((JSONValue) -> Void)?
    private let card = ApprovalCardBox(radius: 12, fill: \.card, borderAlpha: 0.6)
    private let box = ApprovalCardBox(radius: 8, fill: \.background, borderAlpha: 1)
    private let shield = IconView(name: .shield, size: 16, strokeColor: Themed.color(\.warning))
    /// `text-sm font-medium wrap-anywhere`.
    private let title = TextBlockView()
    private let app = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let why = ThreadStatusLineAction()
    private let head = ApprovalTextBox()
    private let tail = ApprovalTextBox()
    private let cutNote = TextBlockView()
    private let clipNote = LabelView("", font: DSFont.ui(12), color: Themed.color(\.warningForeground))
    private let question = TextBlockView()
    private let hooks = PushHooksApprovalDetailsView()
    private let reason = TextBlockView()
    private let gone = TextBlockView()
    private let more = ButtonView(nil, icon: .ellipsis, variant: .outline, size: .iconSm)
    private var buttons: [ButtonView] = []
    private var approval: PendingApproval?
    private var threadId: ThreadId = ""
    private var enabled = false
    private var canRemember = false

    /// `p-3` inside the card's 1px border.
    private static let pad: CGFloat = 13, gap: CGFloat = 10, boxPadX: CGFloat = 10, boxPadY: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = DSFont.ui(14, weight: .medium)
        title.lineHeight = 20
        title.color = Themed.color(\.foreground)
        app.lineHeight = 20
        clipNote.lineHeight = 16
        for (block, color) in [(cutNote, \Palette.warningForeground), (question, \.foreground), (reason, \.mutedForeground),
                               (gone, \.warningForeground)] as [(TextBlockView, KeyPath<Palette, TokenColor>)] {
            block.font = DSFont.ui(12)
            block.lineHeight = 16
            block.color = Themed.color(color)
        }
        why.label.text = PendingApproval.fullAccessOverrideQuestion
        let tip = TooltipController.attach(to: why, text: "", delay: 0.3)
        tip.content = { [weak self] in
            NoticeDetailsPopupView(text: self?.approval?.fullAccessOverrideExplanation ?? "", maxWidth: 352,
                                   label: PendingApproval.fullAccessOverrideQuestion)
        }
        why.action = { [weak tip] in tip?.show(instant: true) }
        more.setAccessibilityLabel("More approval options")
        more.action = { [weak self] in self?.openMenu() }
        tail.fromEnd = true
        addSubview(card)
        [shield, title, app, why, box, reason, gone, more].forEach(card.addSubview)
        [head, cutNote, tail, clipNote, question, hooks].forEach(box.addSubview)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
    }

    /// The request box's accessibility label (`APPROVAL_PRESENTATION.detailLabel`, TimelinePendingApprovalRow.tsx:18-27).
    static func detailLabel(_ kind: RuntimeRequestKind) -> String {
        switch kind {
        case .command: "Command"
        case .fileRead: "File to read"
        case .permission: "Permission request"
        case .mcpElicitation: "App access request"
        default: "File change"
        }
    }

    func configure(_ approval: PendingApproval, threadId: ThreadId, enabled: Bool, canRemember: Bool = false) {
        self.approval = approval
        self.threadId = threadId
        self.enabled = enabled && approval.canRespond
        self.canRemember = canRemember
        card.setAccessibilityLabel(approval.label)
        title.text = approval.label
        app.text = approval.appName ?? ""
        app.isHidden = app.text.isEmpty
        why.isHidden = approval.fullAccessOverrideExplanation == nil

        let pushHooks = approval.pushHooks != nil
        question.text = pushHooks ? PendingApproval.pushHooksQuestion : ""
        question.isHidden = !pushHooks
        hooks.rows = approval.pushHooks?.rows ?? []
        hooks.isHidden = !pushHooks
        let text = approval.detail.flatMap { $0.isEmpty ? nil : $0 } ?? approval.label
        let scan = pushHooks ? ApprovalText.Scan(parts: [], tail: [], shownLength: 0, hiddenLength: 0, length: 0) : ApprovalText.parts(text)
        let command = approval.requestKind == .command
        head.configure(scan.parts, command: command, label: Self.detailLabel(approval.requestKind))
        head.isHidden = pushHooks
        tail.configure(scan.tail, command: command, label: nil)
        tail.isHidden = scan.hiddenLength == 0
        cutNote.text = ApprovalText.cutNote(scan.hiddenLength)
        cutNote.isHidden = tail.isHidden

        reason.text = approval.reason ?? ""
        reason.isHidden = reason.text.isEmpty
        gone.text = "Provider process is gone. Interrupt or restart the run to respond."
        gone.isHidden = approval.canRespond
        buttons.forEach { $0.removeFromSuperview() }
        buttons = approval.canRespond ? approval.buttonOptions.map { option in
            let button = ButtonView(option.label, icon: option.warning == nil ? nil : .triangleAlert,
                                    variant: option.decision == .accept ? .default : .outline, size: .sm)
            if option.warning != nil { button.iconSize = 12 }
            if let warning = option.warning { TooltipController.attach(to: button, text: warning) }
            button.isEnabled = self.enabled
            button.action = { [weak self] in self?.respond(option.decision) }
            card.addSubview(button)
            return button
        } : []
        more.isHidden = !approval.canRespond || approval.menuOptions(canRemember: canRemember).isEmpty
        more.isEnabled = self.enabled
        needsLayout = true
    }

    private func respond(_ decision: ApprovalDecision) {
        guard enabled, let approval else { return }
        onRespond?(RuntimeRequestCommands.respond(threadId: threadId, requestId: approval.requestId, decision: decision))
    }

    private func openMenu() {
        guard let approval else { return }
        let items = approval.menuOptions(canRemember: canRemember).map { option in
            MenuItem(option.displayLabel, icon: option.warning == nil ? nil : .triangleAlert, disabled: !enabled) { [weak self] in self?.respond(option.decision) }
        }
        MenuPopupView.show(items, from: more, placement: PopupPlacement(side: .top, align: .end), fitsContent: true)
    }

    // MARK: Layout

    private func boxContentWidth(_ width: CGFloat) -> CGFloat { max(1, width - 2 * Self.pad - 2 - 2 * Self.boxPadX) }
    private func innerWidth(_ width: CGFloat) -> CGFloat { max(1, width - 2 * Self.pad) }

    /// The request box's parts top down, as (view, height) with `gap-2` between them.
    private func boxParts(_ width: CGFloat) -> [(NSView, CGFloat)] {
        let w = boxContentWidth(width)
        var parts: [(NSView, CGFloat)] = []
        if !question.isHidden { parts.append((question, question.height(forWidth: w))) }
        if !hooks.isHidden { parts.append((hooks, hooks.height(forWidth: w))) }
        if !head.isHidden { parts.append((head, head.height(forWidth: w))) }
        if !tail.isHidden {
            parts.append((cutNote, cutNote.height(forWidth: w)))
            parts.append((tail, tail.height(forWidth: w)))
        }
        if head.isClipped(w) && !head.isHidden || tail.isClipped(w) && !tail.isHidden {
            clipNote.text = tail.isHidden ? "Scroll to read all of it." : "Scroll each part to read all of it."
            parts.append((clipNote, 16))
        }
        return parts
    }

    private func boxHeight(_ width: CGFloat) -> CGFloat {
        let parts = boxParts(width)
        return parts.reduce(0) { $0 + $1.1 } + CGFloat(max(0, parts.count - 1)) * 8 + 2 * Self.boxPadY + 2
    }

    /// The header (TimelinePendingApprovalRow.tsx:50-80), in card coordinates. Two nested `flex-wrap` rows: the full
    /// access link (`ms-auto`, `gap-x-2 gap-y-1`) drops under the rest when it doesn't fit beside it, and the app name
    /// (`gap-x-2 gap-y-0.5`, `truncate`) drops under the title, which wraps anywhere.
    struct Header: Equatable {
        var title: NSRect, app: NSRect, why: NSRect, height: CGFloat
    }

    static func header(width inner: CGFloat, titleWidth: CGFloat, titleHeight: (CGFloat) -> CGFloat,
                       appWidth: CGFloat?, whyWidth: CGFloat?) -> Header {
        let lead: CGFloat = 16 + 8
        let names = titleWidth + (appWidth.map { 8 + $0 } ?? 0)
        let whyBelow = whyWidth.map { lead + names + 8 + $0 > inner } ?? false
        let room = max(1, inner - lead - (whyBelow ? 0 : whyWidth.map { $0 + 8 } ?? 0))
        let titleW = min(titleWidth, room)
        let th = titleWidth <= room ? 20 : titleHeight(room)
        var app = NSRect.zero, left = th
        if let appWidth {
            if titleWidth + 8 + appWidth <= room {
                // `items-baseline`: the 12pt name on the 14pt title's baseline.
                app = NSRect(x: lead + titleW + 8, y: 1, width: appWidth, height: 20)
            } else {
                // A 16pt `text-xs` line, drawn in the label's 20pt box.
                app = NSRect(x: lead, y: th + 2 - 2, width: min(appWidth, room), height: 20)
                left = th + 2 + 16
            }
        }
        var why = NSRect.zero, height = left
        if let whyWidth {
            why = whyBelow ? NSRect(x: inner - whyWidth, y: left + 4, width: whyWidth, height: 16)
                : NSRect(x: inner - whyWidth, y: 2, width: whyWidth, height: 16)
            if whyBelow { height = left + 4 + 16 }
        }
        return Header(title: NSRect(x: lead, y: 0, width: titleW, height: th), app: app, why: why, height: height)
    }

    /// The answers' rows (`flex-wrap justify-end gap-2`): each row right aligned, the widths in order, top down.
    static func buttonRows(_ widths: [CGFloat], width: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [], row: [Int] = [], used: CGFloat = 0
        for (i, w) in widths.enumerated() {
            if !row.isEmpty, used + 8 + w > width { rows.append(row); row = []; used = 0 }
            used += (row.isEmpty ? 0 : 8) + w
            row.append(i)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    private var answerViews: [NSView] { buttons + (more.isHidden ? [] : [more]) }
    private func answerWidths() -> [CGFloat] { buttons.map { $0.intrinsicContentSize.width } + (more.isHidden ? [] : [28]) }

    private func header(_ width: CGFloat) -> Header {
        let measured = ceil(title.layout(forWidth: 100_000).widths.max() ?? 0)
        return Self.header(width: innerWidth(width), titleWidth: measured, titleHeight: { [title] in title.height(forWidth: $0) },
                           appWidth: app.isHidden ? nil : ceil(app.textWidth), whyWidth: why.isHidden ? nil : ceil(why.label.textWidth))
    }

    private func cardHeight(_ width: CGFloat) -> CGFloat {
        var h = Self.pad + header(width).height + Self.gap + boxHeight(width)
        if !reason.isHidden { h += Self.gap + reason.height(forWidth: innerWidth(width)) }
        if !gone.isHidden { h += Self.gap + gone.height(forWidth: innerWidth(width)) }
        else if !answerViews.isEmpty {
            let rows = CGFloat(Self.buttonRows(answerWidths(), width: innerWidth(width)).count)
            h += Self.gap + rows * 28 + (rows - 1) * 8
        }
        return h + Self.pad
    }

    /// `my-1.5` around the card.
    func height(forWidth width: CGFloat) -> CGFloat { 6 + cardHeight(width) + 6 }

    override func layout() {
        super.layout()
        let width = bounds.width
        card.frame = NSRect(x: 0, y: 6, width: width, height: cardHeight(width))
        let pad = Self.pad, inner = innerWidth(width)
        shield.frame = NSRect(x: pad, y: pad + 2, width: 16, height: 16)
        let head = header(width)
        title.frame = head.title.offsetBy(dx: pad, dy: pad)
        app.frame = head.app.offsetBy(dx: pad, dy: pad)
        why.frame = head.why.offsetBy(dx: pad, dy: pad)

        var y = pad + head.height + Self.gap
        let bh = boxHeight(width)
        box.frame = NSRect(x: pad, y: y, width: inner, height: bh)
        var by = 1 + Self.boxPadY
        let bw = boxContentWidth(width)
        for (view, h) in boxParts(width) {
            view.frame = NSRect(x: 1 + Self.boxPadX, y: by, width: bw, height: h)
            by += h + 8
        }
        y += bh
        if !reason.isHidden {
            let h = reason.height(forWidth: inner)
            reason.frame = NSRect(x: pad, y: y + Self.gap, width: inner, height: h)
            y += Self.gap + h
        }
        if !gone.isHidden {
            gone.frame = NSRect(x: pad, y: y + Self.gap, width: inner, height: gone.height(forWidth: inner))
            return
        }
        let views = answerViews, widths = answerWidths()
        var ry = y + Self.gap
        for row in Self.buttonRows(widths, width: inner) {
            var x = width - pad - row.reduce(0) { $0 + widths[$1] } - CGFloat(row.count - 1) * 8
            for i in row {
                views[i].frame = NSRect(x: x, y: ry, width: min(widths[i], inner), height: 28)
                x += widths[i] + 8
            }
            ry += 28 + 8
        }
    }
}

/// A rounded box with a fill and a 1px `border`.
final class ApprovalCardBox: DSView {
    private let radius: CGFloat, fill: KeyPath<Palette, TokenColor>, borderAlpha: CGFloat
    init(radius: CGFloat, fill: KeyPath<Palette, TokenColor>, borderAlpha: CGFloat) {
        self.radius = radius; self.fill = fill; self.borderAlpha = borderAlpha
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.borderWidth = 1
        layer?.backgroundColor = Themed.color(fill).cgColor
        // `border/60` scales the token's own alpha.
        let border = Themed.color(\.border).cgColor
        layer?.borderColor = border.copy(alpha: border.alpha * borderAlpha)
    }
}

/// `ApprovalTextBox` (ApprovalText.tsx:72-121): the text as it will run, at most 160 tall, scrolling past it.
/// Named characters draw on `warning-surface` in `warning-foreground`.
final class ApprovalTextBox: DSView {
    private let scroll = NSScrollView()
    private let text = DetailTextView(usingTextLayoutManager: false)
    private let breaks = SpaceBreaks()
    /// Opens scrolled to its last line: the end of the text is what this box is for.
    var fromEnd = false
    private static let maxHeight: CGFloat = 160

    override init(frame: NSRect) {
        super.init(frame: frame)
        text.layoutManager?.delegate = breaks
        text.lineHeight = 20
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.documentView = text
        addSubview(scroll)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(_ parts: [ApprovalText.Part], command: Bool, label: String?) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 20
        paragraph.maximumLineHeight = 20
        paragraph.lineBreakMode = .byWordWrapping
        let font = command ? DSFont.mono(12) : DSFont.ui(12)
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph,
            // A fixed line height puts the slack above the glyphs; CSS centers them, as in CodeFileView.
            .baselineOffset: ((20 - (font.ascender - font.descender)) / 2).rounded() / 2,
            .foregroundColor: Themed.color(command ? \.foreground : \.mutedForeground)]
        let string = NSMutableAttributedString()
        for part in parts {
            var attributes = base
            if part.named {
                attributes[.foregroundColor] = Themed.color(\.warningForeground)
                attributes[.approvalChip] = true
            }
            string.append(NSAttributedString(string: part.named ? part.text : SpaceBreaks.marked(part.text), attributes: attributes))
        }
        text.textStorage?.setAttributedString(string)
        text.setAccessibilityLabel(label)
        needsLayout = true
    }

    /// The text's height at `width`, broken where `breaks` allows, as the text view lays it out.
    private func textHeight(_ width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: text.attributedString())
        let manager = NSLayoutManager()
        manager.delegate = breaks
        let container = NSTextContainer(size: NSSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }

    func height(forWidth width: CGFloat) -> CGFloat { min(Self.maxHeight, max(20, textHeight(width))) }
    func isClipped(_ width: CGFloat) -> Bool { textHeight(width) > Self.maxHeight + 1 }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let full = textHeight(bounds.width)
        text.setFrameSize(NSSize(width: bounds.width, height: max(bounds.height, full)))
        if fromEnd, full > bounds.height {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: full - bounds.height))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

/// `whitespace-pre-wrap wrap-anywhere`: a line breaks after a space, never after a `/` or `-` inside a path as
/// AppKit's word wrapping would; a run too long for the line still breaks between characters. Displayed text
/// comes from `marked`.
private final class SpaceBreaks: NSObject, NSLayoutManagerDelegate {
    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt charIndex: Int) -> Bool {
        guard charIndex > 0, let text = layoutManager.textStorage?.string as NSString?, charIndex <= text.length else { return true }
        let previous = text.character(at: charIndex - 1)
        return previous == 0x200B || CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(previous) ?? " ")
    }

    /// AppKit's line breaking never breaks before a `/` that follows a space (UAX 14 LB13), which Chrome does, so
    /// `cat /Users/...` would move `cat` down. A zero-width space after each space gives AppKit that break.
    static func marked(_ text: String) -> String { text.replacingOccurrences(of: " ", with: " \u{200B}") }
}

/// Copies the text without the zero-width spaces `SpaceBreaks.marked` adds, and draws with the font smoothing
/// setting as the app's labels do (Text.swift), which NSTextView would otherwise ignore.
private final class DetailTextView: ApprovalChipTextView {
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(FontRuntime.smoothing)
        super.draw(dirtyRect)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let text = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.joined(separator: "\n")
        pboard.clearContents()
        return pboard.setString(text.replacingOccurrences(of: "\u{200B}", with: ""), forType: .string)
    }
}
