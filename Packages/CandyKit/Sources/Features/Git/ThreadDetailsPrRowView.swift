import AppKit
import DesignSystem
import T3Protocol

/// A small text control on a detail row's second line (`THREAD_DETAILS_PANEL_META_ACTION_CLASS`):
/// `h-6 gap-1 rounded-md px-1.5 text-xs font-medium text-muted-foreground`, the panel hover fill. With
/// no text it is the `icon` part, a 24pt square (`THREAD_DETAILS_PANEL_ICON_ACTION_CLASS`).
public final class DetailsMetaControl: ControlView {
    public enum Tone: Sendable { case muted, primary, destructive }
    public var tone = Tone.muted { didSet { restyle() } }
    public var icon: IconDefinition? { didSet { rebuild() } }
    /// The icon on hover (the watch eye turns into eye-off).
    public var hoverIcon: IconDefinition? { didSet { rebuild() } }
    public var iconColor: NSColor? { didSet { restyle() } }
    /// An icon after the label (`ArrowUpRightIcon size-3` on Resolve and Fix).
    public var suffix: IconDefinition? { didSet { rebuild() } }
    public var text = "" { didSet { label.text = text; invalidateIntrinsicContentSize(); needsLayout = true } }
    /// The `icon` part: a 24pt square around the icon (the watch eye).
    public var isIconPart = false { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
    /// The `checks` part (ThreadDetailsControl.tsx at 6360, #53571): `h-5 ps-2 font-normal`, the label
    /// truncating in the width it gets.
    public var isChecksPart = false {
        didSet { label.font = TL.tabular(12, isChecksPart ? .regular : .medium); invalidateIntrinsicContentSize(); needsLayout = true }
    }
    /// `PullRequestCheckStatusIcon status="pending"`: a spinner in this color in place of the icon.
    public var spinnerColor: NSColor? {
        didSet {
            spinner?.removeFromSuperview(); spinner = nil
            if let spinnerColor {
                let s = SpinnerView(size: .sm)
                s.color = spinnerColor
                addSubview(s)
                spinner = s
            }
            iconView?.isHidden = spinner != nil
            needsLayout = true
        }
    }
    private var spinner: SpinnerView?
    private let label = LabelView("", font: TL.tabular(12, .medium))
    private var iconView: IconView?
    private var hoverIconView: IconView?
    private var suffixView: IconView?
    private let fill = BoxDecorationLayer()
    private var tooltip: TooltipController?
    public var tooltipText: String? {
        didSet {
            if tooltip == nil, let tooltipText { tooltip = TooltipController.attach(to: self, text: tooltipText) }
            tooltip?.text = tooltipText ?? ""
        }
    }

    public init() {
        super.init(frame: .zero)
        fill.host = self
        layer?.addSublayer(fill)
        label.lineHeight = 16
        addSubview(label)
        setAccessibilityRole(.button)
        restyle()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private let iconSize: CGFloat = 14

    private func rebuild() {
        for v in [iconView, hoverIconView, suffixView] { v?.removeFromSuperview() }
        iconView = icon.map { IconView(definition: $0, size: iconSize) }
        hoverIconView = hoverIcon.map { IconView(definition: $0, size: iconSize) }
        suffixView = suffix.map { IconView(definition: $0, size: 12) }
        for v in [iconView, hoverIconView, suffixView] { v.map(addSubview) }
        invalidateIntrinsicContentSize()
        restyle()
        needsLayout = true
    }

    public override var intrinsicContentSize: NSSize {
        if isIconPart { return NSSize(width: 24, height: 24) }
        var w: CGFloat = (isChecksPart ? 8 : 6) + (text.isEmpty ? 0 : ceil(label.textWidth)) + 6
        if isChecksPart { return NSSize(width: w + 14 + (text.isEmpty ? 0 : 4), height: 20) }
        if icon != nil { w += 14 + (text.isEmpty ? 0 : 4) }
        if suffix != nil { w += 4 + 12 }
        return NSSize(width: w, height: ThreadDesign.uses3814(dark: effectiveAppearance.isDark) && tone != .muted ? 20 : 24)
    }

    public override func layout() {
        super.layout()
        fill.layout(boxSize: bounds.size)
        if isIconPart {
            let r = NSRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14)
            iconView?.frame = r
            hoverIconView?.frame = r
            return
        }
        var x: CGFloat = isChecksPart ? 8 : 6
        if iconView != nil || spinner != nil {
            let r = NSRect(x: x, y: (bounds.height - 14) / 2, width: 14, height: 14)
            iconView?.frame = r
            hoverIconView?.frame = r
            spinner?.frame = r
            x += 14 + 4
        }
        let w = isChecksPart ? max(0, min(ceil(label.textWidth), bounds.width - 6 - x)) : ceil(label.textWidth)
        label.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: w, height: 16)
        x += w + 4
        suffixView?.frame = NSRect(x: x, y: (bounds.height - 12) / 2, width: 12, height: 12)
    }

    public override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        let modern = ThreadDesign.uses3814(dark: effectiveAppearance.isDark)
        let color: NSColor = switch tone {
        case .muted: Themed.color(\.mutedForeground)
        // 4928: `text-foreground/80`, `hover:text-foreground` (ThreadDetailsControl.tsx:62-66).
        case .primary: modern ? Themed.color(\.foreground, state.enabled && state.hoverOrPressed ? 1 : 0.8) : Themed.color(\.primary)
        case .destructive: Themed.color(\.destructive)
        }
        label.color = color
        let hovered = state.enabled && state.hoverOrPressed
        iconView?.strokeColor = iconColor ?? color
        hoverIconView?.strokeColor = iconColor ?? color
        suffixView?.strokeColor = color
        iconView?.isHidden = spinner != nil || (hoverIcon != nil && hovered)
        hoverIconView?.isHidden = !hovered
        var box = BoxStyle()
        box.radius = 6
        // A faint pill at 4928: `bg-black/[0.035]`, `hover:bg-black/[0.06]`, dark white at 8% and 12%.
        box.fill = modern && tone == .primary ? Themed.pick(light: Themed.black(hovered ? 0.06 : 0.035), dark: Themed.white(hovered ? 0.12 : 0.08))
            : modern && tone == .destructive ? Themed.color(\.destructive, hovered ? 0.16 : 0.1)
            : hovered ? detailsHoverFill() : nil
        fill.boxStyle = box
        alphaValue = state.enabled ? 1 : 0.64
    }
}

/// `ThreadDetailsPrRow` once the host answers (ThreadDetailsPrRow.tsx:434-476): the title gets the full
/// first row and a second line carries the number, the checks, the watch eye and one action, aligned
/// with the title text (`-mt-1 h-6 ps-9 pe-1 gap-0.5`); `pb-2` keeps stacked pull requests apart.
public final class ThreadDetailsPrRowView: DSView {
    public static var height: CGFloat { 32 - 4 + 24 + 8 }
    public func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        ThreadDesign.uses3814(dark: effectiveAppearance.isDark) ? modernLayout(width).height : Self.height
    }
    public let open = DetailsRowControl(kind: .row)
    private let number = LabelView("", font: TL.tabular(12))
    public let checks = DetailsMetaControl()
    public let watch = DetailsMetaControl()
    public let action = DetailsMetaControl()

    public init() {
        super.init(frame: .zero)
        open.wrapsText = !ThreadDesign.uses3814
        checks.isChecksPart = ThreadDesign.uses3814
        number.lineHeight = 16
        watch.isIconPart = true
        watch.icon = IconName.eye.definition
        watch.hoverIcon = IconName.eyeOff.definition
        watch.tooltipText = "Watching: the agent wakes when checks finish, someone comments, or the branch conflicts. Click to stop."
        [open, number, checks, watch, action].forEach(addSubview)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// `#n`: before the title in the 6360 heading, on the second line in Redesign.
    public var numberText = "" { didSet { number.text = numberText; applyTitle() } }
    public var title = "" { didSet { applyTitle() } }

    private func applyTitle() {
        let modern = ThreadDesign.uses3814(dark: effectiveAppearance.isDark)
        open.wrapsText = !modern
        checks.isChecksPart = modern
        open.text = modern ? "\(numberText) \(title)" : title
        needsLayout = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTitle()
    }

    /// The 6360 row (ThreadDetailsPrRow.tsx:589-620, #53571): `flex min-h-9 flex-wrap items-center justify-end
    /// gap-x-2 pe-1`. A `grow basis-36` column holds the 20pt heading and the 20pt checks summary at `ms-7`
    /// (the heading `min-h-8` alone); the watch eye and the action follow it, or wrap under it right-aligned.
    private struct Modern { var column: CGFloat; var columnY: CGFloat; var controlsY: CGFloat; var lineHeight: CGFloat; var height: CGFloat }
    private func modernLayout(_ width: CGFloat) -> Modern {
        let controls = [watch, action].filter { !$0.isHidden }
        let controlsWidth = controls.map(\.intrinsicContentSize.width).reduce(0, +) + CGFloat(max(0, controls.count - 1)) * 8
        let controlsHeight = controls.map(\.intrinsicContentSize.height).max() ?? 0
        let columnHeight: CGFloat = checks.isHidden ? 32 : 40
        let room = width - 4
        let wraps = !controls.isEmpty && 144 + 8 + controlsWidth > room
        if wraps {
            let height = max(36, columnHeight + controlsHeight)
            return Modern(column: room, columnY: 0, controlsY: columnHeight, lineHeight: controlsHeight, height: height)
        }
        let height = max(36, columnHeight, controlsHeight)
        let column = controls.isEmpty ? room : room - 8 - controlsWidth
        return Modern(column: column, columnY: (height - columnHeight) / 2, controlsY: 0, lineHeight: height, height: height)
    }

    public override func layout() {
        super.layout()
        let modern = ThreadDesign.uses3814(dark: effectiveAppearance.isDark)
        number.isHidden = modern
        if modern {
            let m = modernLayout(bounds.width)
            open.frame = NSRect(x: 0, y: m.columnY, width: m.column, height: checks.isHidden ? 32 : 20)
            // A flex column stretches the button, so its hover fill spans the column.
            checks.frame = NSRect(x: 28, y: m.columnY + 20, width: max(0, m.column - 28), height: 20)
            var x = bounds.width - 4
            for control in [action, watch] where !control.isHidden {
                let size = control.intrinsicContentSize
                x -= size.width
                control.frame = NSRect(x: x, y: m.controlsY + (m.lineHeight - size.height) / 2, width: size.width, height: size.height)
                x -= 8
            }
            return
        }
        let titleHeight = open.preferredHeight(forWidth: bounds.width)
        open.frame = NSRect(x: 0, y: 0, width: bounds.width, height: titleHeight)
        let y: CGFloat = modern ? titleHeight : 32 - 4
        let rowHeight: CGFloat = modern ? 20 : 24
        var x: CGFloat = 36
        let nw = ceil(number.textWidth)
        number.frame = NSRect(x: x, y: y + (rowHeight - 16) / 2, width: nw, height: 16)
        x += nw + 4 + 2
        for control in [checks, watch] where !control.isHidden {
            let w = control.intrinsicContentSize.width
            control.frame = NSRect(x: x, y: y, width: w, height: 24)
            control.frame.origin.y = y + (rowHeight - 24) / 2
            x += w + 2
        }
        if !action.isHidden {
            let w = action.intrinsicContentSize.width
            action.frame = NSRect(x: bounds.width - (modern ? 10 : 4) - w, y: y, width: w, height: modern ? 20 : 24)
        }
    }

    public override func updateLayer() {
        number.color = Themed.color(\.mutedForeground)
    }
}

/// A linked issue on the card, `LinkedIssueRow` compact (ThreadDetailsIssueRows.tsx:107-133 at 5258): the
/// state glyph and a two-line title in the `title` part, then `h-5 gap-1.5 ps-9 pe-2.5 text-xs` with the
/// key, the tracker's mark and the comment count, `pb-1.5` under it.
public final class ThreadDetailsIssueRowView: DSView {
    public func preferredHeight(forWidth width: CGFloat) -> CGFloat { open.preferredHeight(forWidth: width) + 20 + 6 }
    public let open = DetailsRowControl(kind: .row)
    private let key = LabelView("", font: TL.tabular(12))
    private var tracker = IconView(name: .ticket, size: 12)
    private let commentIcon = IconView(name: .messageSquare, size: 12)
    private let comments = LabelView("", font: TL.tabular(12))

    public init() {
        super.init(frame: .zero)
        open.wrapsText = true
        for l in [key, comments] { l.lineHeight = 16 }
        [open, key, tracker, commentIcon, comments].forEach(addSubview)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Up to three assignees' avatars overlapping by 4pt, then `+N`, before the comment count
    /// (ThreadDetailsIssueRows.tsx at 6347, #44564).
    private let assignees = AssigneeStack()

    /// `commentCount` of 0 or an unread detail hides the count (:65-77).
    public func set(displayKey: String, title: String, trackerIcon: IconName, trackerName: String,
                    stateIcon: IconName?, stateColor: NSColor?, stateName: String?, commentCount: Int,
                    assignees actors: [PullRequestActor] = []) {
        assignees.actors = actors
        if assignees.superview == nil { addSubview(assignees) }
        open.icons = [(stateIcon ?? .circleDot).definition]
        open.iconColor = stateColor
        open.text = title
        open.setAccessibilityLabel("Issue \(displayKey): \(title)")
        key.text = displayKey
        tracker.removeFromSuperview()
        tracker = IconView(name: trackerIcon, size: 12)
        tracker.setAccessibilityLabel(trackerName)
        addSubview(tracker)
        commentIcon.isHidden = commentCount <= 0
        comments.isHidden = commentCount <= 0
        comments.text = "\(commentCount)"
        comments.setAccessibilityLabel(commentCount == 1 ? "1 comment" : "\(commentCount) comments")
        needsLayout = true
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let titleHeight = open.preferredHeight(forWidth: bounds.width)
        open.frame = NSRect(x: 0, y: 0, width: bounds.width, height: titleHeight)
        let mid = titleHeight + 10
        var x: CGFloat = 36
        let kw = ceil(key.textWidth)
        key.frame = NSRect(x: x, y: mid - 8, width: min(kw, max(0, bounds.width - 10 - x)), height: 16)
        x += kw + 6
        tracker.frame = NSRect(x: x, y: mid - 6, width: 12, height: 12)
        x += 12 + 6
        if !assignees.actors.isEmpty {
            let w = assignees.intrinsicContentSize.width
            assignees.frame = NSRect(x: x, y: mid - 8, width: w, height: 16)
            x += w + 6
        }
        assignees.isHidden = assignees.actors.isEmpty
        commentIcon.frame = NSRect(x: x, y: mid - 6, width: 12, height: 12)
        comments.frame = NSRect(x: x + 14, y: mid - 8, width: ceil(comments.textWidth), height: 16)
    }

    /// `-space-x-1` avatars with `ring-1 ring-background`, `+N` past three, and "Assignees: names" as its tooltip.
    final class AssigneeStack: DSView {
        private var faces: [PullRequestAvatarView] = []
        private let more = LabelView("", font: DSFont.ui(12))
        private var tooltip: TooltipController?
        var actors: [PullRequestActor] = [] {
            didSet {
                guard actors != oldValue else { return }
                faces.forEach { $0.removeFromSuperview() }
                faces = actors.prefix(3).map { actor in
                    let face = PullRequestAvatarView()
                    face.actor = actor
                    face.layer?.borderWidth = 1
                    return face
                }
                faces.forEach(addSubview)
                more.text = actors.count > 3 ? "+\(actors.count - 3)" : ""
                more.lineHeight = 16
                if more.superview == nil { addSubview(more) }
                let names = ListFormatter.localizedString(byJoining: actors.map { $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.login })
                let label = actors.isEmpty ? "" : "Assignees: \(names)"
                setAccessibilityRole(.image)
                setAccessibilityLabel(label)
                if tooltip == nil, !actors.isEmpty { tooltip = TooltipController.attach(to: self, text: label) }
                tooltip?.text = label
                invalidateIntrinsicContentSize()
                needsLayout = true
            }
        }
        override var intrinsicContentSize: NSSize {
            let n = CGFloat(faces.count)
            let facesWidth = n > 0 ? 16 * n - 4 * (n - 1) : 0
            return NSSize(width: facesWidth + (more.text.isEmpty ? 0 : 4 + ceil(more.textWidth)), height: 16)
        }
        override func layout() {
            super.layout()
            for (i, face) in faces.enumerated() { face.frame = NSRect(x: CGFloat(i) * 12, y: 0, width: 16, height: 16) }
            let n = CGFloat(faces.count)
            more.frame = NSRect(x: 16 * n - 4 * (n - 1) + 4, y: 0, width: ceil(more.textWidth), height: 16)
        }
        override func updateLayer() {
            more.color = Themed.color(\.mutedForeground)
            for face in faces { face.layer?.borderColor = Themed.color(\.background).cgColor(in: self) }
        }
    }

    public override func updateLayer() {
        let muted = Themed.color(\.mutedForeground)
        key.color = muted
        comments.color = muted
        tracker.strokeColor = muted
        commentIcon.strokeColor = muted
    }
}
