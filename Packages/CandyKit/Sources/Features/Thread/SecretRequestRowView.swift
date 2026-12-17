import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `SecretRequestCard` (6347 SecretRequestCard.tsx): while pending here, a card whose header has a key, what is asked
/// and the short privacy label ("Hidden from agent"), over one inner box with the reason, the fields, Save securely
/// and Decline, and any error (#53630). The reason names its page once, as an underlined host link in place
/// (`secretRequestReasonParts`, #53631), and keeps its line breaks (#53535). A single value asked by an environment
/// variable name shows that name before the value (#53632). Otherwise one work log line, "{label} · {outcome}" with a
/// lock, check or minus, that wraps (#53633). The typed value lives only in the field and the request, and the field
/// clears when the row is recycled or the answer is sent. 8pt under it (`pb-2`). Every masked input has the show/hide
/// eye. Redesign draws the card as its card on the ground (`RedesignTokens.Card`), with no shadow.
final class SecretRequestRowView: TimelineRowView {
    /// One input of the card. Text sits only in the AppKit field.
    @MainActor private final class Entry {
        let input: SecretRequests.Input
        let label: TextBlockView
        let view: NSView
        let secure: SecureInputView?
        private let plain: InputView?
        init(_ input: SecretRequests.Input) {
            self.input = input
            label = TextBlockView(input.label, font: TL.font(12, .medium), lineHeight: 16)
            if input.secret {
                let f = SecureInputView(placeholder: input.placeholder); secure = f; plain = nil; view = f
                f.revealLabel = "Show \(input.label)"
            } else {
                let f = InputView(placeholder: input.placeholder); plain = f; secure = nil; view = f
            }
        }
        var text: String {
            get { secure?.text ?? plain?.text ?? "" }
            set { secure?.text = newValue; plain?.text = newValue }
        }
        var isEnabled: Bool {
            get { secure?.isEnabled ?? plain?.isEnabled ?? false }
            set { secure?.isEnabled = newValue; plain?.isEnabled = newValue }
        }
        func wire(change: @escaping @MainActor () -> Void, submit: @escaping @MainActor () -> Void) {
            secure?.onChange = { _ in change() }; secure?.onSubmit = submit
            plain?.onChange = { _ in change() }; plain?.onSubmit = submit
        }
    }

    private let card = FillView()
    private let box = FillView()
    private let key = IconView(name: .keyRound, size: 16)
    private let title = LabelView("", font: TL.font(14, .medium))
    private let shield = IconView(name: .shieldCheck, size: 14)
    private let privacy = LabelView("", font: TL.font(12))
    private let reason = TextBlockView("", font: TL.font(14), lineHeight: 20, color: TL.c(\.mutedForeground))
    private let hostArrow = IconView(name: .arrowUpRight, size: 14)
    private var hostRange: NSRange?
    private var hostRects: [CGRect] = []
    private var pageHref: String?
    private var entries: [Entry] = []
    private var multiple = false
    private let prefix = LabelView("", font: DSFont.mono(14))
    private let prefixRule = FillView()
    private let save = ButtonView("Save securely", variant: .default, size: .default)
    private let decline = ButtonView("Decline", variant: .ghostMuted, size: .default)
    private let errorLabel = TextBlockView("", font: TL.font(12), lineHeight: 16, color: TL.c(\.destructive))
    /// The answered and pending-elsewhere line.
    private var lineIcon = IconView(name: .lock, size: 14)
    private var lineIconName = IconName.lock
    private let lineLabel = TextBlockView("", font: TL.font(14), lineHeight: 24)

    private var display = SecretRequests.Display.pending
    private var request: TurnItem?
    private var rowId = ""
    private var submitting = false { didSet { updateEnabled() } }
    private var error: String? { didSet { errorLabel.text = error ?? ""; errorLabel.isHidden = error == nil } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        card.radius = 12
        box.radius = 8
        addSubview(card)
        addSubview(box)
        title.lineHeight = 20
        privacy.lineHeight = 16
        prefix.lineHeight = 20
        for v in [key, title, shield, privacy, reason, hostArrow, save, decline, errorLabel, lineIcon, lineLabel] as [NSView] { addSubview(v) }
        errorLabel.isHidden = true
        save.action = { [weak self] in self?.send(save: true) }
        decline.action = { [weak self] in self?.send(save: false) }
        restyle()
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .event(let p, _, _) = item.row.kind else { return }
        let changedRequest = request?.id != p.item.id
        let wasSubmitting = submitting
        request = p.item
        rowId = item.id
        display = SecretRequests.display(status: p.item.string("secretStatus"), visibility: p.visibility)
        let label = p.item.string("label") ?? "Secret"
        title.text = label
        let parts = SecretRequests.reasonParts(url: p.item.secretRequestURL, reason: p.item.string("reason") ?? "")
        pageHref = parts.link?.href
        if let link = parts.link {
            let before = parts.before as NSString
            hostRange = NSRange(location: before.length, length: (link.host as NSString).length)
            // Room for the `gap-0.5` and the 14pt arrow after the host; the arrow is laid over it.
            reason.text = parts.before + link.host + "\u{2003}\u{2009}" + parts.after
        } else {
            hostRange = nil
            reason.text = parts.before
        }
        reason.linkRange = hostRange
        let fields = p.item.secretRequestFields
        multiple = fields != nil
        let inputs = SecretRequests.inputs(label: label, placeholder: p.item.string("placeholder"), fields: fields)
        if changedRequest || inputs != entries.map(\.input) { rebuildEntries(inputs) }
        let variable = multiple ? nil : SecretRequests.variablePrefix(label)
        prefix.text = variable ?? ""
        let delivery = p.item.string("delivery")
        privacy.text = SecretRequests.privacyLabel(delivery: delivery)
        // ponytail: a tooltip stands in for T3's hover popover with the label and note; build the popover if it reads short.
        let note = "\(label)\n\(SecretRequests.privacyNote(delivery: delivery, multiple: multiple))"
        privacy.setTooltip(note)
        shield.setTooltip(note)
        // The fields clear once the answer is accepted; the card turns into its answered line after.
        if wasSubmitting, !item.ui.secretSubmitting, item.ui.secretError == nil { clearEntries() }
        submitting = item.ui.secretSubmitting
        error = item.ui.secretError
        let pending = display == .pending
        for v in [card, box, key, title, shield, privacy, save, decline] as [NSView] { v.isHidden = !pending }
        for e in entries { e.view.isHidden = !pending; e.label.isHidden = !pending || !multiple }
        reason.isHidden = !pending || reason.text.isEmpty
        hostArrow.isHidden = reason.isHidden || hostRange == nil
        prefix.isHidden = !pending || variable == nil
        prefixRule.isHidden = prefix.isHidden
        entries.first?.secure?.inset = prefix.isHidden ? 12 : 12 + min(prefix.textWidth, 140) + 12 + 1 + 8
        if !pending { errorLabel.isHidden = true }
        lineIcon.isHidden = pending
        lineLabel.isHidden = pending
        let (icon, text): (IconName, String) = switch display {
        case .pendingElsewhere(let l): (.lock, l)
        case .answered(let outcome, let l): (outcome == .saved ? .check : .minus, l)
        case .pending: (.lock, "")
        }
        if icon != lineIconName {
            lineIcon.removeFromSuperview()
            lineIcon = IconView(name: icon, size: 14)
            lineIconName = icon
            addSubview(lineIcon)
            lineIcon.isHidden = pending
        }
        lineLabel.text = "\(label) · \(text)"
        restyle()
        needsLayout = true
    }

    /// Never carries a typed value into another request.
    override func prepareForReuse() {
        super.prepareForReuse()
        clearEntries()
        request = nil
    }

    private func rebuildEntries(_ inputs: [SecretRequests.Input]) {
        for e in entries { e.text = ""; e.view.removeFromSuperview(); e.label.removeFromSuperview() }
        prefix.removeFromSuperview(); prefixRule.removeFromSuperview()
        entries = inputs.map(Entry.init)
        for e in entries {
            e.wire(change: { [weak self] in self?.updateEnabled() }, submit: { [weak self] in self?.send(save: true) })
            addSubview(e.label)
            addSubview(e.view)
        }
        // The variable name sits inside the single field, before the value.
        if let field = entries.first?.view { field.addSubview(prefix); field.addSubview(prefixRule) }
        restyle()
        updateEnabled()
    }

    private func clearEntries() { for e in entries { e.text = "" } }

    private var typedValues: [String: String] { Dictionary(entries.map { ($0.input.key, $0.text) }, uniquingKeysWith: { a, _ in a }) }

    private func answer(_ isSave: Bool) -> JSONValue? {
        guard let request else { return nil }
        return SecretRequests.answerInput(threadId: request.threadId, itemId: request.id, fields: request.secretRequestFields,
                                          isSave ? .values(typedValues) : .decline)
    }

    private func updateEnabled() {
        save.isEnabled = !submitting && answer(true) != nil
        decline.isEnabled = !submitting
        for e in entries { e.isEnabled = !submitting }
    }

    private func send(save isSave: Bool) {
        guard !submitting, let input = answer(isSave) else { return }
        context.model?.answerSecretRequest(rowId, input)
    }

    /// The host link opens in the system browser (`<a target="_blank">`). A click anywhere else on the card targets
    /// its first empty field, so a paste that follows lands there.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let href = pageHref, hostRects.contains(where: { $0.contains(p) }), let url = URL(string: href) {
            NSWorkspace.shared.open(url)
            return
        }
        guard display == .pending, !entries.isEmpty else { return super.mouseDown(with: event) }
        let empty = entries.first { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? entries[0]
        window?.makeFirstResponder(empty.view)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for r in hostRects { addCursorRect(r, cursor: .pointingHand) }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        card.fill = redesign ? RedesignTokens.Card.fill : TL.c(\.card)
        card.border = redesign ? RedesignTokens.Card.border : TL.c(\.border, 0.6)
        box.fill = TL.c(\.background)
        box.border = TL.c(\.border)
        key.strokeColor = TL.c(\.warning)
        title.color = TL.c(\.foreground)
        shield.strokeColor = TL.c(\.mutedForeground)
        privacy.color = TL.c(\.mutedForeground)
        reason.linkColor = TL.c(\.foreground)
        hostArrow.strokeColor = TL.c(\.foreground)
        prefix.color = TL.c(\.mutedForeground)
        prefixRule.fill = TL.c(\.border)
        lineIcon.strokeColor = TL.c(\.iconMuted)
        lineLabel.color = TL.c(\.secondaryLabel)
        for e in entries { e.label.color = TL.c(\.mutedForeground) }
    }

    /// The control row (`flex flex-wrap gap-1.5`): the single field, then Save and Decline (`gap-1`) at the end. A
    /// field that can't keep its minimum beside the buttons takes its own line and the buttons wrap under it.
    private func controlRow(_ w: CGFloat) -> (field: CGFloat, wraps: Bool, height: CGFloat) {
        let buttons = save.intrinsicContentSize.width + 4 + decline.intrinsicContentSize.width
        guard !multiple else { return (0, false, 32) }
        let basis: CGFloat = prefix.isHidden ? 160 : 288
        if basis + 6 + buttons <= w { return (w - 6 - buttons, false, 32) }
        return (w, true, 32 + 6 + 32)
    }

    /// The inner box's rows, `gap-2.5` apart, at row width `w`.
    private func boxRows(_ w: CGFloat) -> [CGFloat] {
        var rows: [CGFloat] = []
        if !reason.isHidden { rows.append(reason.height(forWidth: max(0, w - 8))) }
        if multiple { rows.append(CGFloat(entries.count) * 52 + CGFloat(max(0, entries.count - 1)) * 8) }
        rows.append(controlRow(w).height)
        if error != nil { rows.append(errorLabel.height(forWidth: max(0, w - 8))) }
        return rows
    }

    private static func rowWidth(_ width: CGFloat) -> CGFloat { max(0, width - 10 - 2 - 20) }

    override func height(forWidth width: CGFloat) -> CGFloat {
        guard display == .pending else { return 2 + max(24, lineLabel.height(forWidth: max(0, width - 34))) + 2 + 8 }
        let rows = boxRows(Self.rowWidth(width))
        let inner = rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * 10
        return 5 + 36 + 1 + 8 + inner + 10 + 1 + 5 + 8
    }

    override func layout() {
        super.layout()
        guard display == .pending else {
            // `WorkLogRow`: `py-0.5 px-0.5`, a 24pt icon cell, `gap-1.5`, the label in `text-secondary-label`, wrapping.
            hostRects = []
            lineIcon.frame = NSRect(x: 2 + 5, y: 2 + 5, width: 14, height: 14)
            let w = max(0, bounds.width - 34)
            lineLabel.frame = NSRect(x: 2 + 24 + 6, y: 2, width: w, height: max(24, lineLabel.height(forWidth: w)))
            return
        }
        card.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 8)
        // Header: `min-h-9 px-2.5 py-1.5 gap-2` inside the card's border and `p-1`.
        let hx: CGFloat = 5 + 10, hw = max(0, bounds.width - 10 - 20)
        let pw = min(hw * 0.6, ceil(privacy.textWidth))
        privacy.frame = NSRect(x: hx + hw - pw, y: 5 + 6 + 4, width: pw, height: 16)
        shield.frame = NSRect(x: privacy.frame.minX - 6 - 14, y: 5 + 6 + 5, width: 14, height: 14)
        key.frame = NSRect(x: hx, y: 5 + 6 + 4, width: 16, height: 16)
        title.frame = NSRect(x: hx + 16 + 8, y: 5 + 6 + 2, width: max(0, shield.frame.minX - 8 - hx - 24), height: 20)
        // The box: `rounded-lg border bg-background px-2.5 pt-2 pb-2.5`.
        box.frame = NSRect(x: 5, y: 5 + 36, width: max(0, bounds.width - 10), height: max(0, bounds.height - 8 - 5 - 36 - 5))
        let x: CGFloat = 5 + 1 + 10, w = Self.rowWidth(bounds.width)
        var y: CGFloat = 5 + 36 + 1 + 8
        hostRects = []
        if !reason.isHidden {
            let h = reason.height(forWidth: max(0, w - 8))
            reason.frame = NSRect(x: x + 4, y: y, width: max(0, w - 8), height: h)
            if let hostRange {
                let origin = reason.frame.origin
                hostRects = reason.runRects(hostRange, width: reason.frame.width).map { $0.rect.offsetBy(dx: origin.x, dy: origin.y) }
                if let spacer = reason.runRects(NSRange(location: NSMaxRange(hostRange), length: 2), width: reason.frame.width).first {
                    hostArrow.frame = NSRect(x: origin.x + spacer.rect.minX + 2, y: origin.y + spacer.rect.midY - 7, width: 14, height: 14)
                    hostRects.append(hostArrow.frame)
                }
            }
            y += h + 10
        }
        if multiple {
            for (i, e) in entries.enumerated() {
                if i > 0 { y += 8 }
                e.label.frame = NSRect(x: x + 4, y: y, width: max(0, w - 8), height: 16)
                e.view.frame = NSRect(x: x, y: y + 20, width: w, height: 32)
                y += 52
            }
            y += 10
        }
        let row = controlRow(w)
        let sw = save.intrinsicContentSize.width, dw = decline.intrinsicContentSize.width
        if !multiple, let e = entries.first {
            e.view.frame = NSRect(x: x, y: y, width: row.field, height: 32)
            let pwidth = min(prefix.textWidth, 140)
            prefix.frame = NSRect(x: 12, y: 6, width: ceil(pwidth), height: 20)
            prefixRule.frame = NSRect(x: 12 + pwidth + 12, y: 0, width: 1, height: 32)
        }
        if row.wraps { y += 32 + 6 }
        decline.frame = NSRect(x: x + w - dw, y: y, width: dw, height: 32)
        save.frame = NSRect(x: decline.frame.minX - 4 - sw, y: y, width: sw, height: 32)
        y += 32
        if error != nil {
            errorLabel.frame = NSRect(x: x + 4, y: y + 10, width: max(0, w - 8), height: errorLabel.height(forWidth: max(0, w - 8)))
        }
        window?.invalidateCursorRects(for: self)
    }
}
