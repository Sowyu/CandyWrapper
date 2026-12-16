import AppKit
import DesignSystem

/// `TimelineSystemDivider` at 6316 (TimelineSystemDivider.tsx:8-74, #53247 80eaf356b2): a work row instead of the
/// centered pill between two rules. `py-1` around a `WorkLogRow` (`px-0.5 py-0.5`, `min-h-6`, `text-sm
/// leading-relaxed`), a 24pt icon slot with a 16pt `text-icon-muted` glyph that stays empty without an icon, `gap-1.5`,
/// the label in `text-secondary-label` and the detail after it at `opacity-70`. Danger colors the label and the icon
/// `text-destructive`; with an action the label turns `text-foreground` on hover. "Run interrupted" uses the same row
/// inside a work log block instead of the `py-1` wrapper (V2LifecycleRow.tsx:101-124).
///
/// The default themes only: Redesign keeps its centered dividers.
@MainActor
final class SystemRowView: DSView {
    /// `py-1`, or nothing in a work log block.
    var inset: CGFloat = 4 { didSet { if inset != oldValue { needsLayout = true } } }
    private var icon: IconView?
    private var iconName: IconName?
    let text = TextBlockView("", font: TL.font(14), lineHeight: TL.relaxed, color: TL.c(\.secondaryLabel))
    /// A detail drawn by the host (the handoff's models), after the label, `items-center`.
    private(set) var accessory: NSView?
    private var accessoryWidth: CGFloat = 0
    private var danger = false
    var actionable = false { didSet { updateColors() } }
    var hovered = false { didSet { if hovered != oldValue { updateColors() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A control after the label (`trailing` in WorkLog.tsx:59-87), like the interrupt line's Retry.
    var trailing: NSView? {
        didSet {
            guard trailing !== oldValue else { return }
            oldValue?.removeFromSuperview()
            trailing.map(addSubview)
            needsLayout = true
        }
    }
    private var trailingWidth: CGFloat {
        guard let trailing, !trailing.isHidden else { return 0 }
        return ceil(trailing.intrinsicContentSize.width) + 6
    }

    /// The host row takes the clicks and the hover, except on the trailing control.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let trailing, !trailing.isHidden else { return nil }
        return trailing.hitTest(convert(point, from: superview))
    }

    /// One row. A string detail wraps with the label at 70%.
    func configure(icon name: IconName?, label: String, detail: String? = nil, danger: Bool = false) {
        if name != iconName {
            icon?.removeFromSuperview()
            icon = name.map { IconView(name: $0, size: 16) }
            icon.map(addSubview)
            iconName = name
        }
        self.danger = danger
        let detail = detail.flatMap { $0.isEmpty ? nil : $0 }
        text.text = label + (detail.map { " " + $0 } ?? "")
        text.dimmedFrom = detail == nil ? nil : (label as NSString).length + 1
        updateColors()
        needsLayout = true
    }

    /// Puts `view`, `width` wide and 24 tall, after the label instead of a string detail.
    func setAccessory(_ view: NSView?, width: CGFloat) {
        if accessory !== view {
            accessory?.removeFromSuperview()
            view.map(addSubview)
            accessory = view
        }
        accessoryWidth = width
        needsLayout = true
    }

    private func updateColors() {
        let color = danger ? TL.c(\.destructive) : actionable && hovered ? TL.c(\.foreground) : TL.c(\.secondaryLabel)
        text.color = color
        icon?.strokeColor = danger ? TL.c(\.destructive) : TL.c(\.iconMuted)
    }

    private var textX: CGFloat { 2 + 24 + 6 }

    private func textHeight(_ width: CGFloat) -> CGFloat {
        guard accessory == nil else { return 24 }
        return max(24, text.height(forWidth: max(1, width - textX - 2 - trailingWidth)))
    }

    func height(forWidth width: CGFloat) -> CGFloat { inset + 2 + textHeight(width) + 2 + inset }

    override func layout() {
        super.layout()
        let top = inset + 2
        icon?.frame = NSRect(x: 2 + 4, y: top + 4, width: 16, height: 16)
        let tw = trailingWidth
        let room = max(0, bounds.width - textX - 2 - tw)
        if let trailing, tw > 0 {
            trailing.frame = NSRect(x: bounds.width - 2 - (tw - 6), y: top, width: tw - 6, height: 24)
        }
        if let accessory {
            let lw = min(room, ceil(text.layout(forWidth: 100_000).widths.max() ?? 0) + 1)
            text.frame = NSRect(x: textX, y: top + (24 - TL.relaxed) / 2, width: lw, height: TL.relaxed)
            accessory.frame = NSRect(x: textX + lw + 6, y: top, width: max(0, min(accessoryWidth, room - lw - 6)), height: 24)
        } else {
            let h = textHeight(bounds.width)
            text.frame = NSRect(x: textX, y: top + (h > 24 ? 0 : (24 - TL.relaxed) / 2), width: room, height: max(TL.relaxed, h > 24 ? h : TL.relaxed))
        }
    }
}
