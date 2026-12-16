import AppKit
import DesignSystem
import T3Store

/// A file read's returned lines (`FileReadResult`, 6316 components/chat/FileReadResult.tsx and FileToolResult.tsx,
/// #49341 #50424): `rounded-md border border-border/70 bg-muted/45`, a header with the path and `L10-20`, a hairline,
/// then at most 256pt of line numbers and colored code that scrolls, and a footer note under a hairline. Redesign
/// draws it as its card on the ground.
final class FileReadResultView: DSView {
    static let bodyMaxHeight: CGFloat = 256
    static let padX: CGFloat = 10, padY: CGFloat = 6, gutterGap: CGFloat = 12
    static var font: NSFont { WorkDetailView.font }
    static var lineHeight: CGFloat { WorkDetailView.lineHeight }

    var excerpt: FileReadExcerpt? { didSet { if excerpt != oldValue { body.excerpt = excerpt; needsLayout = true; needsDisplay = true } } }
    /// The path as the header shows it, relative to the workspace (`formatWorkspaceRelativePath`).
    var shownPath = "" { didSet { if shownPath != oldValue { needsDisplay = true } } }
    private let scroll = NSScrollView()
    private let body = Body()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.drawsBackground = false
        scroll.useT3Scrollbars(.native)
        scroll.documentView = body
        addSubview(scroll)
        restyle()
    }

    static func headerHeight() -> CGFloat { padY * 2 + lineHeight }

    static func noteLayout(_ excerpt: FileReadExcerpt, width: CGFloat) -> TextBlockLayout? {
        guard let note = excerpt.note, !note.isEmpty else { return nil }
        return TextBlockLayout(NSAttributedString(string: note, attributes: [.font: font, .foregroundColor: TL.c(\.mutedForeground)]),
                               width: max(1, width - 2 * padX), lineHeight: lineHeight)
    }

    static func height(_ excerpt: FileReadExcerpt, width: CGFloat) -> CGFloat {
        let inner = width - 2
        let note = noteLayout(excerpt, width: inner).map { 1 + 2 * padY + $0.height } ?? 0
        return headerHeight() + 1 + min(bodyMaxHeight, Body.height(excerpt, width: inner)) + note + 2
    }

    override func layout() {
        super.layout()
        guard let excerpt else { return }
        let inner = bounds.width - 2
        let full = Body.height(excerpt, width: inner)
        let shown = min(Self.bodyMaxHeight, full)
        scroll.frame = NSRect(x: 1, y: 1 + Self.headerHeight() + 1, width: inner, height: shown)
        let lane = full > shown + 0.5 ? ScrollAreaScroller.laneWidth : 0
        body.frame = NSRect(x: 0, y: 0, width: inner - lane, height: Body.height(excerpt, width: inner - lane))
        restyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); restyle(); body.invalidate(); needsDisplay = true
    }

    private var redesign: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    private var rule: NSColor { redesign ? RedesignTokens.Card.border : TL.c(\.border, 0.6) }

    private func restyle() {
        layer?.cornerRadius = redesign ? RedesignTokens.Card.radius : 6 // `rounded-md`
        layer?.borderWidth = 1
        layer?.borderColor = (redesign ? RedesignTokens.Card.border : TL.c(\.border, 0.7)).cgColor(in: self)
        layer?.backgroundColor = (redesign ? RedesignTokens.Card.fill : TL.c(\.muted, 0.45)).cgColor(in: self)
        layer?.masksToBounds = true
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let excerpt, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setShouldSmoothFonts(FontRuntime.smoothing)
        let width = bounds.width, header = Self.headerHeight()
        ctx.setFillColor(rule.cgColor(in: self))
        ctx.fill(CGRect(x: 1, y: 1 + header, width: width - 2, height: 1))
        drawHeader(excerpt, ctx: ctx, y: 1 + Self.padY, width: width)
        if let note = Self.noteLayout(excerpt, width: width - 2) {
            let top = scroll.frame.maxY
            ctx.setFillColor(rule.cgColor(in: self))
            ctx.fill(CGRect(x: 1, y: top, width: width - 2, height: 1))
            note.draw(in: ctx, origin: CGPoint(x: 1 + Self.padX, y: top + 1 + Self.padY), width: width - 2 - 2 * Self.padX, alignment: .left)
        }
    }

    /// `FileToolResultPath keepFileName`: the folder at `muted-foreground/70`, the name at `foreground/90`; then the
    /// range at `muted-foreground`, `tabular-nums`, `gap-2`.
    private func drawHeader(_ excerpt: FileReadExcerpt, ctx: CGContext, y: CGFloat, width: CGFloat) {
        let font = Self.font
        let shown = shownPath.isEmpty ? excerpt.path : shownPath
        let slash = shown.lastIndex(of: "/")
        let path = NSMutableAttributedString()
        if let slash { path.append(NSAttributedString(string: String(shown[...slash]), attributes: [.font: font, .foregroundColor: TL.c(\.mutedForeground, 0.7)])) }
        path.append(NSAttributedString(string: String(slash.map { shown[shown.index(after: $0)...] } ?? shown[...]),
                                       attributes: [.font: font, .foregroundColor: TL.c(\.foreground, 0.9)]))
        let range = Self.rangeLabel(excerpt).map {
            NSAttributedString(string: $0, attributes: [.font: font, .foregroundColor: TL.c(\.mutedForeground)])
        }
        let rangeW = range.map { ceil(TextLine($0).width) } ?? 0
        let room = max(1, width - 2 - 2 * Self.padX - (range == nil ? 0 : rangeW + 8))
        TextBlockLayout(path, width: room, lineHeight: Self.lineHeight, maxLines: 1)
            .draw(in: ctx, origin: CGPoint(x: 1 + Self.padX, y: y), width: room, alignment: .left)
        if let range {
            TextBlockLayout(range, width: rangeW + 1, lineHeight: Self.lineHeight)
                .draw(in: ctx, origin: CGPoint(x: width - 1 - Self.padX - rangeW, y: y), width: rangeW, alignment: .left)
        }
    }

    /// `L10` for one line, `L10-20` for more, nothing for a whole file.
    static func rangeLabel(_ excerpt: FileReadExcerpt) -> String? {
        guard let start = excerpt.startLine else { return nil }
        let end = start + excerpt.lines.count - 1
        return end <= start ? "L\(start)" : "L\(start)-\(end)"
    }

    /// The lines: `px-2.5 py-1.5`, `grid-cols-[auto_minmax(0,1fr)] gap-x-3`, numbers right aligned at
    /// `muted-foreground/80`, code wrapping anywhere at `foreground/90` with token colors.
    final class Body: DSView {
        var excerpt: FileReadExcerpt? { didSet { if excerpt != oldValue { invalidate() } } }
        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { false }
        private var cache: (width: CGFloat, rows: [(number: TextBlockLayout?, code: TextBlockLayout, y: CGFloat)])?

        func invalidate() { cache = nil; needsDisplay = true }

        private static func numberWidth(_ excerpt: FileReadExcerpt) -> CGFloat {
            guard let start = excerpt.startLine else { return 0 }
            let widest = String(start + max(0, excerpt.lines.count - 1))
            return ceil(TextLine(NSAttributedString(string: widest, attributes: [.font: font])).width)
        }

        static func codeWidth(_ excerpt: FileReadExcerpt, width: CGFloat) -> CGFloat {
            let gutter = excerpt.startLine == nil ? 0 : numberWidth(excerpt) + gutterGap
            return max(1, width - 2 * padX - gutter)
        }

        /// The colored code, one attributed string per line, highlighted as one text so a block comment spans lines.
        static func coloredLines(_ excerpt: FileReadExcerpt) -> [NSAttributedString] {
            let text = excerpt.lines.joined(separator: "\n")
            let s = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: TL.c(\.foreground, 0.9)])
            for token in CodeHighlighter.tokens(text, language: UnifiedDiff.language(forPath: excerpt.path)) {
                s.addAttribute(.foregroundColor, value: token.kind.color, range: token.range)
            }
            var out: [NSAttributedString] = [], location = 0
            for line in excerpt.lines {
                let length = (line as NSString).length
                out.append(s.attributedSubstring(from: NSRange(location: location, length: length)))
                location += length + 1
            }
            return out
        }

        static func height(_ excerpt: FileReadExcerpt, width: CGFloat) -> CGFloat {
            let w = codeWidth(excerpt, width: width)
            let plain = excerpt.lines.reduce(CGFloat(0)) { sum, line in
                sum + (line.isEmpty ? lineHeight : TextBlockLayout(NSAttributedString(string: line, attributes: [.font: font]), width: w, lineHeight: lineHeight).height)
            }
            return 2 * padY + max(lineHeight, plain)
        }

        private func rows(width: CGFloat) -> [(number: TextBlockLayout?, code: TextBlockLayout, y: CGFloat)] {
            if let cache, cache.width == width { return cache.rows }
            guard let excerpt else { return [] }
            let codeW = Self.codeWidth(excerpt, width: width)
            var y = padY, rows: [(TextBlockLayout?, TextBlockLayout, CGFloat)] = []
            for (i, line) in Self.coloredLines(excerpt).enumerated() {
                let code = TextBlockLayout(line, width: codeW, lineHeight: lineHeight)
                let number = excerpt.startLine.map {
                    TextBlockLayout(NSAttributedString(string: "\($0 + i)", attributes: [.font: font, .foregroundColor: TL.c(\.mutedForeground, 0.8)]),
                                    width: Self.numberWidth(excerpt) + 1, lineHeight: lineHeight)
                }
                rows.append((number, code, y))
                y += max(lineHeight, code.height)
            }
            cache = (width, rows)
            return rows
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let excerpt, let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.setShouldSmoothFonts(FontRuntime.smoothing)
            let numberW = Self.numberWidth(excerpt)
            let codeX = padX + (excerpt.startLine == nil ? 0 : numberW + gutterGap), codeW = Self.codeWidth(excerpt, width: bounds.width)
            for row in rows(width: bounds.width) {
                let h = max(lineHeight, row.code.height)
                guard row.y < dirtyRect.maxY, row.y + h > dirtyRect.minY else { continue }
                row.number?.draw(in: ctx, origin: CGPoint(x: padX, y: row.y), width: numberW, alignment: .right)
                row.code.draw(in: ctx, origin: CGPoint(x: codeX, y: row.y), width: codeW, alignment: .left)
            }
        }
    }
}
