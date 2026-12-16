import AppKit
import DesignSystem

/// The list header of a subagent thread (MessagesTimeline.tsx:1409-1437): `TimelineSystemDivider` with an action,
/// "Subagent of · {parent title}" in a 26pt pill between two `border/70` rules, under the lane's `pt-2`.
/// A click opens the parent (TimelineSystemDivider.tsx:35-66).
///
/// At 6316 the default themes draw it as a system row (MessagesTimeline.tsx:1575-1600, `SystemRowView`): the lane's
/// `pt-2`, then `py-1` around the work row with the 16pt glyph, the label and the title at 70%; the whole row is the
/// button. Redesign keeps the pill.
public final class TimelineParentLinkView: DSView {
    /// Redesign's pill.
    public static let height: CGFloat = 8 + 8 + 26 + 8
    /// The default themes' system row.
    static let systemHeight: CGFloat = 8 + 4 + 2 + 24 + 2 + 4
    public var preferredHeight: CGFloat { system ? Self.systemHeight : Self.height }
    private var system: Bool { !ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }

    public var parentTitle = "" { didSet { updateKind() } }
    /// Nil makes the divider a plain `rounded-full px-2 py-1` label instead of the bordered button
    /// (TimelineSystemDivider.tsx:73-82), as in an embedded side chat.
    public var onOpen: (@MainActor () -> Void)? { didSet { pill.action = onOpen; if (onOpen == nil) != (oldValue == nil) { updateKind() } } }
    /// Redesign only: a delegated task (another agent started it and you can message it) reads "Task from", the
    /// provider's own subagents keep "Subagent of" and their status bar instead of a composer.
    public var delegated = false { didSet { if delegated != oldValue { updateKind() } } }
    /// A side chat's divider: "Context from" with the chat-bubbles glyph.
    public var sideChat = false { didSet { if sideChat != oldValue { updateKind() } } }
    /// What the thread is to the link's target in place of "Subagent of", and what opening it does: a workflow
    /// step's thread reads "Step of the workflow run" and opens the run (6316 ChatView.tsx:1179-1192,
    /// MessagesTimeline.tsx:1577-1598).
    public var relation: (label: String, actionLabel: String)? { didSet { updateKind() } }
    private var tooltip: TooltipController?

    private let leftRule = CALayer(), rightRule = CALayer()
    private let pill = TimelineParentLinkPill()
    private var icon = IconView(name: .bot, size: 12)
    private let label = LabelView("Subagent of", font: DSFont.ui(11, weight: .medium))
    private let detail = LabelView("", font: DSFont.ui(11))

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for r in [leftRule, rightRule] {
            r.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer?.addSublayer(r)
        }
        label.lineHeight = 16
        detail.lineHeight = 16
        detail.alphaValue = 0.7
        addSubview(pill)
        for v in [icon, label, detail] as [NSView] { pill.addSubview(v) }
        pill.setAccessibilityLabel("Open parent thread")
        tooltip = TooltipController.attach(to: pill, text: "Open parent thread", placement: PopupPlacement(side: .top, align: .center, sideOffset: 4))
    }

    private func updateKind() {
        let task = delegated && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        label.text = relation?.label ?? (sideChat ? "Context from" : task ? "Task from" : "Subagent of")
        let action = relation?.actionLabel ?? "Open parent thread"
        tooltip?.text = onOpen == nil ? "" : task && relation == nil ? "Another agent started this task. You can message it below to steer it. Click to open the parent."
            : action
        let size: CGFloat = system ? 16 : 12
        if icon.name != (sideChat ? .messagesSquare : .bot) || icon.frame.width != size {
            icon.removeFromSuperview()
            icon = IconView(name: sideChat ? .messagesSquare : .bot, size: size)
            icon.frame.size = NSSize(width: size, height: size)
            pill.addSubview(icon)
        }
        label.font = system ? DSFont.ui(14) : DSFont.ui(11, weight: .medium)
        detail.font = system ? DSFont.ui(14) : DSFont.ui(11)
        label.lineHeight = system ? 24 : 16
        detail.lineHeight = system ? 24 : 16
        detail.text = (system ? "" : "·\u{00a0}") + parentTitle
        pill.flat = system
        pill.onHover = { [weak self] _ in self?.needsDisplay = true }
        pill.isPlain = onOpen == nil
        pill.setAccessibilityLabel(onOpen == nil ? nil : action)
        needsLayout = true
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        if pill.flat {
            let top: CGFloat = 8 + 4
            pill.frame = NSRect(x: 0, y: top, width: bounds.width, height: 2 + 24 + 2)
            icon.frame = NSRect(x: 6, y: 2 + 4, width: 16, height: 16)
            let lw = min(ceil(label.textWidth) + 1, max(0, bounds.width - 34))
            label.frame = NSRect(x: 32, y: 2, width: lw, height: 24)
            detail.frame = NSRect(x: label.frame.maxX + 6, y: 2, width: max(0, bounds.width - 2 - label.frame.maxX - 6), height: 24)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            leftRule.frame = .zero
            rightRule.frame = .zero
            CATransaction.commit()
            return
        }
        let lw = ceil(label.textWidth), dw = min(320, ceil(detail.textWidth))
        // `px-2.5 py-1 gap-1.5`, a 1pt border: icon, label, then the detail capped at `max-w-80`.
        let pad: CGFloat = onOpen == nil ? 8 : 11
        let pw = min(bounds.width - 32, 2 * pad + 12 + 6 + lw + 6 + dw)
        let x = ((bounds.width - pw) / 2).rounded()
        let top: CGFloat = 8 + 8
        pill.frame = NSRect(x: x, y: top, width: pw, height: 26)
        icon.frame = NSRect(x: pad, y: 7, width: 12, height: 12)
        label.frame = NSRect(x: pad + 12 + 6, y: 5, width: lw, height: 16)
        detail.frame = NSRect(x: label.frame.maxX + 6, y: 5, width: max(0, pw - pad - label.frame.maxX - 6), height: 16)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        leftRule.frame = CGRect(x: 0, y: top + 13, width: max(0, x - 8), height: 1)
        rightRule.frame = CGRect(x: x + pw + 8, y: top + 13, width: max(0, bounds.width - x - pw - 8), height: 1)
        CATransaction.commit()
    }

    public override var wantsUpdateLayer: Bool { true }
    public override func updateLayer() {
        let rule = Themed.color(\.border, 0.7).cgColor(in: self)
        leftRule.backgroundColor = rule
        rightRule.backgroundColor = rule
        if pill.flat {
            // `text-secondary-label`, `group-hover/timeline-row:text-foreground` with an action, the glyph `text-icon-muted`.
            let text = Themed.color(onOpen != nil && pill.state.hovered ? \.foreground : \.secondaryLabel)
            icon.strokeColor = Themed.color(\.iconMuted)
            label.color = text
            detail.color = text
            return
        }
        let muted = Themed.color(\.mutedForeground)
        icon.strokeColor = muted
        label.color = muted
        detail.color = muted
    }

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateKind(); needsDisplay = true }
}

/// The divider's button: `rounded-full border border-border/70 bg-background`, `hover:bg-muted`.
final class TimelineParentLinkPill: ControlView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        transitions = .colors // transition-colors (TimelineSystemDivider.tsx:51)
        layer?.borderWidth = 1
    }
    /// No action: no border, no fill and no hover.
    var isPlain = false { didSet { isEnabled = !isPlain; updateBorder(); needsDisplay = true } }
    /// The system row: the whole row is the button, with no border or fill; hover recolors the host's text.
    var flat = false { didSet { if flat != oldValue { updateBorder(); needsLayout = true; needsDisplay = true } } }
    var onHover: ((Bool) -> Void)?
    private func updateBorder() { layer?.borderWidth = isPlain || flat ? 0 : 1 }
    override func layout() { super.layout(); layer?.cornerRadius = flat ? 6 : bounds.height / 2 }
    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        needsDisplay = true
        if old.hovered != state.hovered { onHover?(state.hovered) }
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.borderColor = Themed.color(\.border, 0.7).cgColor(in: self)
        Motion.setBackground(layer, isPlain || flat ? nil : (state.hovered ? Themed.color(\.muted) : Themed.color(\.background)).cgColor(in: self))
    }
}
