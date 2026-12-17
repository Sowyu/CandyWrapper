import AppKit
import QuartzCore

/// T3's `Empty` (`apps/web/src/components/ui/empty.tsx`): icon media with two fanned cards behind it,
/// title, description and optional content, centered. Spec: ui-components-b.md section 13.
/// Padding uses the `md:` value (window 768px and wider).
/// Title and description wrap with `text-wrap: balance` inside the header's `max-w-sm`.
///
/// Under Redesign the same view is CandyWrapper's state view (`EmptyViewRedesign.swift`): a calm icon, one title line,
/// an optional sentence, an optional action and the raw error behind a Details disclosure, in three sizes: `.default`
/// for a whole panel, `.compact` for a card and `.inline` for a row. `redesign` and `action` show only there, so the
/// default themes keep T3's pinned look.
public final class EmptyView: DSView {
    /// The last sentence of a detail with several: Redesign's copy states the cause first and the recovery last, and the
    /// inline row's title already names the cause.
    static func inlineDetail(_ text: String) -> String {
        let sentences = text.components(separatedBy: ". ").filter { !$0.isEmpty }
        guard sentences.count > 1, let last = sentences.last else { return text }
        return last
    }

    public enum Size: String, CaseIterable, Sendable {
        /// `inline` is CandyWrapper's: one row, the icon beside the text and the action at the right.
        case `default`, compact, hero, inline
        /// Padding, gap, media bottom margin, title font/line, description font/line, min height.
        var metrics: (padding: CGFloat, gap: CGFloat, mediaGap: CGFloat, title: CGFloat, titleLine: CGFloat,
                      body: CGFloat, bodyLine: CGFloat, minHeight: CGFloat) {
            switch self {
            case .default: (48, 24, 24, 20, 28, 14, 20, 0)
            case .compact: (40, 16, 0, 17, 24, 13, 18, 256)
            case .hero: (48, 24, 24, 30, 36, 14, 20, 0)
            case .inline: (8, 8, 0, 13, 18, 12, 17, 0)
            }
        }
    }

    public var size: Size = .default { didSet { restyle(); invalidateIntrinsicContentSize() } }
    /// A `min-h-*` class on the root, such as the Environments list's `min-h-52`. Nil keeps the size's.
    public var minimumHeight: CGFloat? { didSet { invalidateIntrinsicContentSize() } }
    /// The header's text width cap: `max-w-sm` (384), or unbounded for `EmptyHeader className="max-w-none"`.
    public var headerMaxWidth: CGFloat = 384 { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
    /// `EmptyContent` (buttons and so on), below the header with the size's gap.
    public var content: NSView? {
        didSet { oldValue?.removeFromSuperview(); content.map(addSubview); invalidateIntrinsicContentSize(); needsLayout = true }
    }

    /// A drawing in place of the icon media, as a plain child of the stack (`gap` below it), such as
    /// the Pull Requests page's branch mark. Sized by its intrinsic content size.
    public var illustration: NSView? {
        didSet { oldValue?.removeFromSuperview(); illustration.map(addSubview); invalidateIntrinsicContentSize(); needsLayout = true }
    }

    /// `EmptyMedia` as a sibling of `EmptyHeader` (IssuesPage.tsx:489-500): the root's gap joins the media's
    /// `mb-6`, where most pages nest the media inside the header.
    public var mediaOutsideHeader = false { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
    /// Media, title and description straight in `Empty` with no `EmptyHeader` (6316 PreviewEmptyState.tsx:37-51): the
    /// root's gap spaces all three, on top of `mb-6` and the description's `mt-1`, and no `max-w-sm` caps the text.
    public var headerless = false { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
    private var mediaSpacing: CGFloat { size.metrics.mediaGap + (mediaOutsideHeader || headerless ? size.metrics.gap : 0) }
    private var descriptionSpacing: CGFloat { 4 + (headerless ? size.metrics.gap : 0) }

    let titleLabel = TextBlockView()
    let descriptionLabel = TextBlockView()
    let media: MediaView?
    /// T3's copy, put back when Redesign leaves.
    var stock: (title: String, message: String)
    /// Redesign's parts, made the first time Redesign draws this view.
    var redesignParts: RedesignParts?

    /// Redesign's copy for this state, in place of the T3 title and message. Nil keeps T3's copy under Redesign too.
    public var redesign: StateCopy? { didSet { if redesign != oldValue { restyle(); invalidateIntrinsicContentSize() } } }
    /// One action under the text, Redesign only, such as Retry.
    public var action: StateAction? { didSet { redesignParts?.setAction(action, in: self); restyle(); invalidateIntrinsicContentSize() } }

    public init(title: String, message: String? = nil, icon: IconName? = nil, size: Size = .default) {
        media = icon.map(MediaView.init)
        stock = (title, message ?? "")
        super.init(frame: .zero)
        self.size = size
        titleLabel.text = title
        titleLabel.alignment = .center
        titleLabel.balanced = true
        descriptionLabel.balanced = true
        descriptionLabel.text = message ?? ""
        descriptionLabel.alignment = .center
        media.map(addSubview)
        addSubview(titleLabel)
        addSubview(descriptionLabel)
        restyle()
    }

    var hasMessage: Bool { !descriptionLabel.text.isEmpty }

    /// The title above the description.
    public var title: String {
        get { stock.title }
        set { stock.title = newValue; restyle(); invalidateIntrinsicContentSize() }
    }

    /// The description under the title.
    public var message: String? {
        get { stock.message.isEmpty ? nil : stock.message }
        set { stock.message = newValue ?? ""; restyle(); invalidateIntrinsicContentSize() }
    }

    /// Whether this view draws as Redesign's state view.
    var isRedesign: Bool { size != .hero && ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    /// Redesign's layout, which the inline row uses in every theme.
    var usesParts: Bool { size == .inline || isRedesign }

    /// Header text width: `max-w-sm` inside the padding. Before the first frame, unbounded.
    private func textWidth(_ width: CGFloat) -> CGFloat {
        width > 0 ? min(headerless ? .greatestFiniteMagnitude : headerMaxWidth, width - 2 * size.metrics.padding) : .greatestFiniteMagnitude
    }

    private func headerHeight(_ width: CGFloat) -> CGFloat {
        let m = size.metrics, w = textWidth(width)
        return (media == nil ? 0 : 36 + mediaSpacing) + (illustration.map { $0.intrinsicContentSize.height + m.gap } ?? 0)
            + titleLabel.height(forWidth: w)
            + (hasMessage ? descriptionSpacing + descriptionLabel.height(forWidth: w) : 0)
    }

    private func stackHeight(_ width: CGFloat) -> CGFloat {
        headerHeight(width) + (content.map { size.metrics.gap + $0.intrinsicContentSize.height } ?? 0)
    }

    public func height(forWidth width: CGFloat) -> CGFloat {
        if usesParts { return partsHeight(forWidth: width) }
        return max(minimumHeight ?? size.metrics.minHeight, stackHeight(width) + 2 * size.metrics.padding)
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width))
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }

    public override func layout() {
        super.layout()
        if usesParts { layoutParts(); return }
        let m = size.metrics
        let width = bounds.width
        var y = ((bounds.height - stackHeight(width)) / 2).rounded()
        if let media {
            media.frame = NSRect(x: ((width - 36) / 2).rounded(), y: y, width: 36, height: 36)
            y += 36 + mediaSpacing
        }
        if let illustration {
            let s = illustration.intrinsicContentSize
            illustration.frame = NSRect(x: ((width - s.width) / 2).rounded(), y: y, width: s.width, height: s.height)
            y += s.height + m.gap
        }
        let textWidth = self.textWidth(width)
        let textX = (width - textWidth) / 2
        let titleHeight = titleLabel.height(forWidth: textWidth)
        titleLabel.frame = NSRect(x: textX, y: y, width: textWidth, height: titleHeight)
        y += titleHeight
        if hasMessage {
            let h = descriptionLabel.height(forWidth: textWidth)
            descriptionLabel.frame = NSRect(x: textX, y: y + descriptionSpacing, width: textWidth, height: h)
            y += descriptionSpacing + h
        }
        if let content {
            let s = content.intrinsicContentSize
            let w = s.width == NSView.noIntrinsicMetric ? textWidth : min(s.width, 384)
            content.frame = NSRect(x: (width - w) / 2, y: y + m.gap, width: w, height: s.height)
        }
    }

    public override func updateLayer() { restyle() }

    func restyle() {
        let redesign = isRedesign
        let copy = redesign ? self.redesign : nil
        titleLabel.text = copy?.title ?? stock.title
        let full = copy.map { $0.detail ?? "" } ?? stock.message
        descriptionLabel.text = full
        // An inline row has room for one short clause: the recovery step, when the detail opens by restating the title.
        // The whole detail stays in its accessibility help, and the raw error behind the panel's Details.
        if copy != nil, size == .inline { descriptionLabel.text = Self.inlineDetail(full) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(titleLabel.text)
        setAccessibilityHelp(full.isEmpty ? nil : full)
        if usesParts { restyleParts(); return }
        redesignParts?.hide()
        media?.isHidden = false
        descriptionLabel.isHidden = false
        titleLabel.alignment = .center
        descriptionLabel.alignment = .center
        titleLabel.maxLines = 0
        descriptionLabel.maxLines = 0
        let m = size.metrics
        titleLabel.font = DSFont.ui(m.title, weight: .semibold)
        titleLabel.lineHeight = m.titleLine
        titleLabel.color = Themed.color(\.contrastForeground)
        descriptionLabel.font = DSFont.ui(m.body)
        descriptionLabel.lineHeight = m.bodyLine
        descriptionLabel.color = Themed.color(\.contrastMutedForeground)
        needsLayout = true
    }

    /// `EmptyMedia variant="icon"`: a 36px card with the icon, and two copies fanned out behind it
    /// (scale .84, rotate -10 and 10 degrees around their bottom corners, 2px apart, 1px up).
    public final class MediaView: DSView {
        private let cards = [BoxDecorationLayer(), BoxDecorationLayer(), BoxDecorationLayer()]
        private let holders = [CALayer(), CALayer()]
        private let iconView: IconView
        let icon: IconName

        public init(icon: IconName) {
            self.icon = icon
            iconView = IconView(name: icon, size: 18)
            super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
            layer?.masksToBounds = false
            for (i, holder) in holders.enumerated() {
                holder.actions = ["position": NSNull(), "bounds": NSNull(), "transform": NSNull(), "anchorPoint": NSNull()]
                holder.addSublayer(cards[i])
                layer?.addSublayer(holder)
            }
            layer?.addSublayer(cards[2])
            cards.forEach { $0.host = self }
            addSubview(iconView)
        }

        public override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (i, holder) in holders.enumerated() {
                let left = i == 0
                // `bottom-px` with `origin-bottom-left` / `origin-bottom-right`.
                holder.anchorPoint = CGPoint(x: left ? 0 : 1, y: 1)
                holder.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
                holder.position = CGPoint(x: left ? 0 : 36, y: 35)
                // CSS order: translate, then rotate, then scale. Rotation sign matches CSS in the flipped tree.
                var t = CATransform3DMakeTranslation(left ? -2 : 2, 0, 0)
                t = CATransform3DRotate(t, (left ? -10 : 10) * .pi / 180, 0, 0, 1)
                t = CATransform3DScale(t, 0.84, 0.84, 1)
                holder.transform = t
                cards[i].layout(boxSize: CGSize(width: 36, height: 36))
            }
            cards[2].layout(boxSize: bounds.size)
            CATransaction.commit()
            iconView.frame = NSRect(x: 9, y: 9, width: 18, height: 18)
        }

        public override func updateLayer() {
            for (i, card) in cards.enumerated() {
                var box = BoxStyle()
                box.radius = DesignGeometry.radius(8, in: self)
                box.border = Themed.color(\.contrastBorder)
                box.fill = Themed.color(\.card)
                box.backgroundClip = .paddingInLight
                if i == 2 {
                    box.shadows = [BoxShadow(y: 1, blur: 3, color: Themed.black(0.05)),
                                   BoxShadow(y: 1, blur: 2, spread: -1, color: Themed.black(0.05))]
                }
                box.beforeShadows = [BoxShadow(y: 1, color: Themed.pick(light: Themed.black(0.04), dark: .clear)),
                                     BoxShadow(y: -1, color: Themed.pick(light: .clear, dark: Themed.white(0.06)))]
                card.boxStyle = box
                card.setNeedsDisplay()
            }
            iconView.strokeColor = Themed.color(\.contrastForeground)
        }
    }
}
