import Foundation

/// A collapsed thought's one line (`thoughtPreviewMarkdown` and `flattenPreview`, 6360 TimelineWorkEntryRow.logic.ts:213-240
/// and wordsHast.ts:1403-1477): the Markdown parsed, then its text on one line, without footnote calls or the footnote
/// section (#44337), images as their alt text, cut at 2,048 UTF-16 units. Raw HTML stays text, as `parseRawHtml={false}`.
// ponytail: formulas show their TeX, where T3 draws them inline; draw them if previews of math-heavy thoughts need it
enum MarkdownPreviewText {
    static let sourceMaxLength = 8_192
    static let maxLength = 2_048

    /// NSCache is thread safe.
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSString>()

    static func line(_ markdown: String, fallback: String) -> String {
        let key = markdown as NSString
        if let hit = cache.object(forKey: key) { return hit.length == 0 ? fallback : hit as String }
        let units = markdown.utf16
        var source = markdown
        if units.count > sourceMaxLength {
            var end = units.index(units.startIndex, offsetBy: sourceMaxLength)
            if UTF16.isTrailSurrogate(units[end]) { end = units.index(before: end) }
            source = String(markdown[..<end])
        }
        var parts: [String] = []
        for block in MarkdownDocument(parsing: source, preservesLineBreaks: true, escapesHTML: true).blocks { collect(block, into: &parts) }
        var text = parts.joined(separator: " ").replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        let t16 = text.utf16
        if t16.count > maxLength {
            var end = t16.index(t16.startIndex, offsetBy: maxLength)
            if UTF16.isTrailSurrogate(t16[end]) { end = t16.index(before: end) }
            text = String(text[..<end]).trimmingCharacters(in: .whitespaces)
        }
        cache.setObject(text as NSString, forKey: key)
        return text.isEmpty ? fallback : text
    }

    private static func runs(_ runs: [InlineRun]) -> String {
        runs.filter { $0.extras?.footnote != true }.map(\.text).joined()
    }

    private static func collect(_ block: MarkdownBlock, into parts: inout [String]) {
        switch block {
        case .paragraph(let r), .heading(_, let r): parts.append(runs(r))
        case .list(let list): for item in list.items { for b in item.blocks { collect(b, into: &parts) } }
        case .blockquote(let blocks), .alert(_, let blocks): for b in blocks { collect(b, into: &parts) }
        case .code(_, _, let code): parts.append(code)
        case .table(let t): for row in [t.header] + t.rows { for cell in row { parts.append(runs(cell)) } }
        case .rule: break
        case .image(let alt, _): parts.append(alt)
        case .math(let math): parts.append(math.tex)
        case .container(let c):
            if case .footnotes = c.kind { return }
            if case .details(let summary, _) = c.kind { parts.append(runs(summary)) }
            for b in c.blocks { collect(b, into: &parts) }
        }
    }
}
