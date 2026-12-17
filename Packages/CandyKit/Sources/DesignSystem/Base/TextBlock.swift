import AppKit
import CoreText

/// Wrapped lines of single-style text at one width, laid out like a CSS block:
/// each line box is `lineHeight` tall and the glyph box sits centered in it (`TextLine.baseline`).
public struct TextBlockLayout {
    public let lines: [TextLine]
    /// Advance of each line without its trailing spaces, which hang past the edge as in CSS.
    public let widths: [CGFloat]
    public let lineHeight: CGFloat
    public var height: CGFloat { CGFloat(lines.count) * lineHeight }

    /// Breaks at Core Text's suggested opportunities (UAX 14, the same rules Chromium's ICU breaker
    /// uses for prose). `maxLines` > 0 clamps like `line-clamp`: the last line ends in an ellipsis.
    /// `balanced` copies `text-wrap: balance`: the narrowest width that keeps the line count.
    // ponytail: balance is a binary search on width, Chromium's balancer scores line lengths; revisit if a balanced heading wraps differently
    /// `pretty` copies the part of Chromium's `text-wrap: pretty` that shows in short text: greedy lines, except that a
    /// last line holding one word takes a second one from the line before.
    public init(_ string: NSAttributedString, width: CGFloat, lineHeight: CGFloat, maxLines: Int = 0, balanced: Bool = false, pretty: Bool = false) {
        self.lineHeight = lineHeight
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let length = string.length
        // Chromium compares widths in LayoutUnits (1/64 px); the epsilon keeps an exact fit on one line.
        let text = string.string as NSString
        func breaks(_ width: CGFloat) -> [CFRange] {
            var ranges: [CFRange] = [], start = 0
            while start < length {
                var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(max(width, 1)) + 1.0 / 64)
                if count <= 0 { count = length - start }
                // Blink keeps "notes/a.txt" whole: pull the line back to before the slash's word when Core Text broke after it.
                while start + count < length, !BlinkLineBreaks.allowsBreak(text, at: start + count) {
                    let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                    let slash = CTLineGetOffsetForStringIndex(line, start + count - 1, nil)
                    let shorter = slash > 1 ? CTTypesetterSuggestLineBreak(typesetter, start, Double(slash) - 0.5) : 0
                    guard shorter > 0, shorter < count else { break }
                    count = shorter
                }
                ranges.append(CFRange(location: start, length: count))
                start += count
            }
            return ranges
        }
        var ranges = breaks(width)
        if balanced, ranges.count > 1, ranges.count <= 6 {
            var lo: CGFloat = 0, hi = width
            while hi - lo > 0.5 {
                let mid = (lo + hi) / 2
                if breaks(mid).count > ranges.count { lo = mid } else { hi = mid }
            }
            ranges = breaks(hi)
        } else if pretty, ranges.count > 1 {
            let text = string.string as NSString
            func lastIsOneWord(_ r: [CFRange]) -> Bool {
                let last = text.substring(with: NSRange(location: r[r.count - 1].location, length: r[r.count - 1].length))
                return !last.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isWhitespace)
            }
            if lastIsOneWord(ranges) {
                let n = ranges.count
                var lo: CGFloat = 0, hi = width
                while hi - lo > 0.5 {
                    let mid = (lo + hi) / 2, r = breaks(mid)
                    if r.count == n && lastIsOneWord(r) { hi = mid } else { lo = mid }
                }
                let r = breaks(lo)
                if r.count == n { ranges = r }
            }
        }
        var lines = ranges.map { TextLine(line: CTTypesetterCreateLine(typesetter, $0)) }
        if maxLines > 0, lines.count > maxLines {
            // Blink's line-clamp keeps the last visible line as it wrapped and appends the ellipsis; only when that
            // doesn't fit does it cut the line's end to make room.
            let range = ranges[maxLines - 1]
            let attributes = string.attributes(at: range.location, effectiveRange: nil)
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
            let text = NSMutableAttributedString(attributedString: string.attributedSubstring(from: NSRange(location: range.location, length: range.length)))
            while let c = text.string.last, c.isWhitespace { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
            text.append(NSAttributedString(string: "\u{2026}", attributes: attributes))
            let whole = CTLineCreateWithAttributedString(text)
            // Truncate the line with its ellipsis: a line that fits on its own would come back from CoreText
            // unchanged, with no ellipsis, and read as a sentence cut off.
            let last = CTLineGetTypographicBounds(whole, nil, nil, nil) <= Double(width) ? whole
                : CTLineCreateTruncatedLine(whole, Double(width), .end, ellipsis) ?? whole
            lines = Array(lines.prefix(maxLines - 1)) + [TextLine(line: last)]
        }
        self.lines = lines
        widths = lines.map { $0.width - CGFloat(CTLineGetTrailingWhitespaceWidth($0.line)) }
    }

    /// Draws into a flipped (top-left origin) context with the block's top-left at `origin`.
    public func draw(in ctx: CGContext, origin: CGPoint, width: CGFloat, alignment: NSTextAlignment) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        for (i, line) in lines.enumerated() {
            let x: CGFloat
            switch alignment {
            case .center: x = (width - widths[i]) / 2
            case .right: x = width - widths[i]
            default: x = 0
            }
            let baseline = line.baseline(top: origin.y + CGFloat(i) * lineHeight, lineHeight: lineHeight,
                                         scale: max(1, abs(ctx.userSpaceToDeviceSpaceTransform.a)))
            ctx.saveGState()
            ctx.translateBy(x: origin.x + x, y: baseline)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(line.line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}

/// Multi-line, word-wrapping text with CSS line boxes. Height follows the width:
/// `height(forWidth:)` measures, and the layout is cached per width until the text or font changes.
public final class TextBlockView: DSView {
    /// Decoration: clicks go to the control or bar underneath.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public var text: String = "" { didSet { if text != oldValue { invalidate() } } }
    public var font: NSFont = DSFont.ui(14) { didSet { fontRecipe = FontRuntime.recipe(for: font); invalidate() } }

    // Static text for VoiceOver, except inside a control, which reads it as its name.
    public override func isAccessibilityElement() -> Bool { !text.isEmpty && !ControlView.isInsideControlElement(self) }
    public override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    public override func accessibilityValue() -> Any? { text }
    private var fontRecipe = FontRuntime.recipe(for: DSFont.ui(14))
    public override func fontRuntimeDidChange() {
        super.fontRuntimeDidChange()
        if let recipe = fontRecipe { font = recipe.resolve() }
    }
    public var color: NSColor = ThemeColors.main.color(\.foreground) { didSet { if dimmedFrom != nil, color != oldValue { invalidate() } else { needsDisplay = true } } }
    /// CSS line-height in points. Defaults to the font's natural height.
    public var lineHeight: CGFloat? { didSet { invalidate() } }
    public var alignment: NSTextAlignment = .left { didSet { needsDisplay = true } }
    /// CSS letter-spacing, in points, applied before wrapping.
    public var tracking: CGFloat = 0 { didSet { if tracking != oldValue { invalidate() } } }
    /// `line-clamp`; 0 means unlimited.
    public var maxLines = 0 { didSet { invalidate() } }
    /// `text-wrap: balance`.
    public var balanced = false { didSet { invalidate() } }
    /// `text-wrap: pretty` (see `TextBlockLayout`).
    public var pretty = false { didSet { if pretty != oldValue { invalidate() } } }
    /// See `LabelView.smoothsFont`.
    public var smoothsFont = true { didSet { if smoothsFont != oldValue { needsDisplay = true } } }
    /// A leading run drawn semibold in `boldColor` (`<span class="font-semibold text-foreground">`).
    public var boldPrefix: String? { didSet { if boldPrefix != oldValue { invalidate() } } }
    public var boldColor: NSColor? { didSet { if boldPrefix != nil { invalidate() } } }
    /// The text from this UTF-16 offset on draws in `color` at `dimmedAlpha` (an `opacity-70` detail span that wraps
    /// with its label).
    public var dimmedFrom: Int? { didSet { if dimmedFrom != oldValue { invalidate() } } }
    public var dimmedAlpha: CGFloat = 0.7
    /// A UTF-16 run drawn as an inline link: medium weight, underlined, in `linkColor`
    /// (`font-medium text-foreground underline`). The owner handles its clicks through `runRects`.
    public var linkRange: NSRange? { didSet { if linkRange != oldValue { invalidate() } } }
    public var linkColor: NSColor? { didSet { if linkRange != nil { invalidate() } } }

    public override var wantsUpdateLayer: Bool { false }

    public convenience init(_ text: String, font: NSFont = DSFont.ui(14), lineHeight: CGFloat? = nil, color: NSColor? = nil) {
        self.init(frame: .zero)
        self.text = text
        self.font = font
        self.lineHeight = lineHeight
        if let color { self.color = color }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.isOpaque = false
    }

    /// The cached layouts carry the font, and Redesign's chrome stops at 500 (`RedesignTokens.Weight`).
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if (fontRecipe?.weight.rawValue ?? 0) > RedesignTokens.Weight.heaviest.rawValue || boldPrefix != nil || dimmedFrom != nil || linkRange != nil { invalidate() }
    }

    private var cache: [CGFloat: TextBlockLayout] = [:]

    private func invalidate() {
        cache.removeAll()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    public var resolvedLineHeight: CGFloat { lineHeight ?? ceil(font.ascender - font.descender + font.leading) }

    public func layout(forWidth width: CGFloat) -> TextBlockLayout {
        if let hit = cache[width] { return hit }
        // ponytail: unbounded per-width cache, cleared on any text change; cap it if a resize drag measures hundreds of widths
        // Color comes from the context at draw time, so one cached layout serves both themes.
        let font = RedesignTokens.Weight.chrome(self.font, dark: effectiveAppearance.isDark)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        let string = NSMutableAttributedString(string: text, attributes: attributes)
        if tracking != 0 { string.addAttribute(.kern, value: tracking, range: NSRange(location: 0, length: string.length)) }
        if let boldPrefix, text.hasPrefix(boldPrefix), !boldPrefix.isEmpty {
            let range = NSRange(location: 0, length: (boldPrefix as NSString).length)
            let dark = effectiveAppearance.isDark
            let bold = ThemeRuntime.isDither(dark: dark) ? font : NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            let weight = RedesignTokens.Weight.chrome(.semibold, dark: dark)
            string.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor.addingAttributes(
                [.traits: [NSFontDescriptor.TraitKey.weight: weight]]), size: font.pointSize) ?? bold, range: range)
            if let boldColor {
                string.removeAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String), range: range)
                string.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: boldColor.cgColor(in: self), range: range)
            }
        }
        if let linkRange, NSMaxRange(linkRange) <= string.length, linkRange.length > 0 {
            let weight = RedesignTokens.Weight.chrome(.medium, dark: effectiveAppearance.isDark)
            string.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor.addingAttributes(
                [.traits: [NSFontDescriptor.TraitKey.weight: weight]]), size: font.pointSize) ?? font, range: linkRange)
            string.addAttribute(NSAttributedString.Key(kCTUnderlineStyleAttributeName as String), value: CTUnderlineStyle.single.rawValue, range: linkRange)
            if let linkColor {
                string.removeAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String), range: linkRange)
                string.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: linkColor.cgColor(in: self), range: linkRange)
            }
        }
        if let dimmedFrom, dimmedFrom < string.length {
            let range = NSRange(location: dimmedFrom, length: string.length - dimmedFrom)
            string.removeAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String), range: range)
            string.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                                value: color.withAlphaComponent(color.alphaComponent * dimmedAlpha).cgColor(in: self), range: range)
        }
        let made = TextBlockLayout(string, width: width, lineHeight: resolvedLineHeight, maxLines: maxLines, balanced: balanced, pretty: pretty)
        cache[width] = made
        return made
    }

    /// Height of the text wrapped at `width`; 0 for empty text.
    public func height(forWidth width: CGFloat) -> CGFloat {
        text.isEmpty ? 0 : layout(forWidth: width).height
    }

    /// The pieces of `range` on each wrapped line at `width`, top-left origin, each with its line's baseline y.
    public func runRects(_ range: NSRange, width: CGFloat) -> [(rect: CGRect, baseline: CGFloat)] {
        guard !text.isEmpty, width > 0 else { return [] }
        let made = layout(forWidth: width)
        let scale = window?.backingScaleFactor ?? 2
        return made.lines.enumerated().compactMap { i, line in
            let lr = CTLineGetStringRange(line.line)
            let start = max(range.location, lr.location), end = min(NSMaxRange(range), lr.location + lr.length)
            guard start < end else { return nil }
            let x0 = CTLineGetOffsetForStringIndex(line.line, start, nil), x1 = CTLineGetOffsetForStringIndex(line.line, end, nil)
            let top = CGFloat(i) * made.lineHeight
            return (CGRect(x: x0, y: top, width: x1 - x0, height: made.lineHeight),
                    line.baseline(top: top, lineHeight: made.lineHeight, scale: scale))
        }
    }

    /// Unwrapped advance of the whole text, for shrink-to-fit layouts.
    public var naturalWidth: CGFloat {
        TextLine(NSAttributedString(string: text, attributes: [.font: RedesignTokens.Weight.chrome(font, dark: effectiveAppearance.isDark)])).width
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: bounds.width > 0 ? height(forWidth: bounds.width) : resolvedLineHeight)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { needsDisplay = true }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !text.isEmpty, bounds.width > 0 else { return }
        // Same smoothing as LabelView (closer to Chromium's glyph weight).
        ctx.setShouldSmoothFonts(smoothsFont && FontRuntime.smoothing)
        ctx.setAllowsFontSmoothing(smoothsFont && FontRuntime.smoothing)
        ctx.setFillColor(color.cgColor(in: self))
        layout(forWidth: bounds.width).draw(in: ctx, origin: .zero, width: bounds.width, alignment: alignment)
    }
}
