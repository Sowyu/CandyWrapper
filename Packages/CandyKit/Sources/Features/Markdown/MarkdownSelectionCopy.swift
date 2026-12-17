import Foundation

/// A selection in a reply copies as Markdown, as 6316's `chatMarkdownClipboardPayload` serializes the rendered
/// fragment (markdown-clipboard.ts:1320-1372): inline markers, links, headings, quotes, list markers and footnotes,
/// with blank lines between blocks, and code as shown.
// ponytail: no text/html flavor outside tables, no alerts or details inside a selection, and no drive-path or `$` escapes; port
// those from markdown-clipboard.ts when a paste needs them
enum MarkdownSelectionCopy {
    static let bold = 1, italic = 2, strike = 4, code = 8

    // MARK: Tables (markdown-clipboard.ts `cloneWithListMarkers` and `serializeNode` at 6360, #44900, #57463)

    /// The table a rendered cell belongs to; one per laid-out table, shared by its cells.
    final class TableSource {
        let table: MarkdownTable
        init(_ table: MarkdownTable) { self.table = table }
    }

    struct Cell {
        let source: TableSource
        /// Row 0 is the header.
        let row: Int
        let column: Int
    }

    /// Inline code in a table cell. GFM takes one backslash before a pipe in code, so a pipe after an odd run of
    /// literal backslashes would end the cell: that pipe goes between two code spans as `\|`, and every other pipe
    /// in the code is escaped.
    static func tableCode(_ content: String) -> String {
        guard !content.isEmpty else { return "" }
        guard content.contains("|") else { return inlineCode(content) }
        var spans: [String] = [], current = "", slashes = 0
        for c in content {
            if c == "|", slashes % 2 == 1 { spans.append(current); current = ""; slashes = 0; continue }
            current.append(c)
            slashes = c == "\\" ? slashes + 1 : 0
        }
        spans.append(current)
        return spans.map { $0.isEmpty ? "" : inlineCode($0.replacingOccurrences(of: "|", with: "\\|")) }.joined(separator: "\\|")
    }

    /// The cells a selection covers in one table, as a table of their own: the first row selected is its header,
    /// rows keep their order and short rows get empty cells. A cell only partly selected keeps just that text.
    /// Nil for one cell, which copies as plain text.
    static func table(_ cells: [(cell: Cell, text: String, whole: Bool)]) -> MarkdownTable? {
        guard cells.count > 1, let source = cells.first?.cell.source else { return nil }
        let table = source.table
        var rows: [(first: Int, cells: [[InlineRun]])] = []
        var lastRow = -1
        for (cell, text, whole) in cells {
            let all = [table.header] + table.rows
            let runs = whole && cell.row < all.count && cell.column < all[cell.row].count
                ? all[cell.row][cell.column] : [InlineRun(text: text)]
            if cell.row != lastRow { rows.append((cell.column, [])); lastRow = cell.row }
            rows[rows.count - 1].cells.append(runs)
        }
        let width = rows.map(\.cells.count).max() ?? 0
        let first = rows.first { $0.cells.count == width }?.first ?? 0
        let alignments = (0..<width).map { first + $0 < table.alignments.count ? table.alignments[first + $0] : .none }
        let padded = rows.map { $0.cells + Array(repeating: [], count: width - $0.cells.count) }
        return MarkdownTable(alignments: alignments, header: padded[0], rows: Array(padded.dropFirst()))
    }

    static func style(_ run: InlineRun) -> Int {
        (run.bold ? bold : 0) | (run.italic ? italic : 0) | (run.strikethrough ? strike : 0) | (run.code ? code : 0)
    }

    /// One run of the same style and link, with its markers (`wrapInlineMarker`, `wrapInlineCode`, `serializeAnchor`).
    static func wrap(_ text: String, style: Int, link: URL?) -> String {
        guard !text.isEmpty else { return "" }
        var t = text
        if style & code != 0 {
            t = inlineCode(t)
        } else {
            if style & strike != 0 { t = marker(t, "~~") }
            if style & italic != 0 { t = marker(t, "*") }
            if style & bold != 0 { t = marker(t, "**") }
        }
        guard let link else { return t }
        let href = link.absoluteString
        if href.hasPrefix("#user-content-fn-") {
            let label = href.dropFirst("#user-content-fn-".count)
            return "[^\(label.removingPercentEncoding ?? String(label))]"
        }
        let fragment = href.hasPrefix("#")
        guard fragment || ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") else { return t }
        let label = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return t }
        // A bare address goes out as shown, since GFM links it again.
        if !fragment, label == t, unescaped(label) == href, href.hasPrefix("http") { return unescaped(label) }
        return anchor(t, href: href)
    }

    /// `markdownAnchor`: `[label](destination)` with the destination's spaces, controls, brackets and `&` escaped
    /// and any unescaped `]` in the label escaped.
    static func anchor(_ t: String, href: String) -> String {
        var destination = ""
        for scalar in href.unicodeScalars {
            switch scalar {
            case " ": destination += "%20"
            case "\\", "(", ")": destination += "\\" + String(scalar)
            case "&": destination += "&amp;"
            default:
                if scalar.properties.generalCategory == .control { destination += String(format: "%%%02X", scalar.value) } else { destination.unicodeScalars.append(scalar) }
            }
        }
        // Prose leaves `]` bare, but inside a label it would end it.
        var shown = ""
        var escaped = false
        for c in t {
            if c == "]", !escaped { shown += "\\" }
            shown.append(c)
            escaped = c == "\\" && !escaped
        }
        return "[\(shown)](\(destination))"
    }

    /// Escapes prose so it parses back to the same text, leaving runs that cannot open or close (`escapeProse`).
    static func escapeProse(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var i = 0
        func isPunct(_ c: Character) -> Bool { c.isASCII && (c.isPunctuation || c.isSymbol) }
        while i < chars.count {
            let c = chars[i]
            let before: Character? = i > 0 ? chars[i - 1] : nil
            switch c {
            case "\\":
                let after: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                out += after.map { isPunct($0) || $0 == "\n" } ?? true ? "\\\\" : "\\"
                i += 1
            case "`", "[":
                out += "\\" + String(c)
                i += 1
            case "<":
                let after: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                out += after.map { ($0.isASCII && $0.isLetter) || "/!?".contains($0) } ?? false ? "\\<" : "<"
                i += 1
            case "&":
                var j = i + 1
                if j < chars.count, chars[j] == "#" { j += 1 }
                let start = j
                while j < chars.count, chars[j].isASCII, chars[j].isLetter || chars[j].isNumber { j += 1 }
                out += j > start && j < chars.count && chars[j] == ";" ? "\\&" : "&"
                i += 1
            case "*", "_", "~":
                var j = i
                while j < chars.count, chars[j] == c { j += 1 }
                let run = String(chars[i..<j])
                let after: Character? = j < chars.count ? chars[j] : nil
                let bare = (c == "~" && run.count < 2)
                    || (before.map(\.isWhitespace) == true && after.map(\.isWhitespace) == true)
                    || (c == "_" && before.map { $0.isLetter || $0.isNumber } == true && after.map { $0.isLetter || $0.isNumber } == true)
                out += bare ? run : run.map { "\\\($0)" }.joined()
                i = j
            default:
                out.append(c)
                i += 1
            }
        }
        return out
    }

    /// Markers inside the run's edge whitespace (`wrapInlineMarker`).
    static func marker(_ text: String, _ marker: String) -> String {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty, let range = text.range(of: core) else { return text }
        return String(text[..<range.lowerBound]) + marker + core + marker + String(text[range.upperBound...])
    }

    /// A fence one backtick longer than the longest run inside, padded where CommonMark would strip or merge (`wrapInlineCode`).
    static func inlineCode(_ code: String) -> String {
        let longest = code.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(1, longest + (longest > 0 ? 1 : 0)))
        let spaceEdges = code.hasPrefix(" ") && code.hasSuffix(" ") && code.contains { $0 != " " }
        let pad = spaceEdges || code.hasPrefix("`") || code.hasSuffix("`") ? " " : ""
        return fence + pad + code + pad + fence
    }

    /// A backslash on each prose line that would start a heading, quote or list (`escapeBlockStarts`, markdown-clipboard.ts:95-101).
    static func escapeBlockStarts(_ text: String) -> String {
        guard text.contains(where: { "#>-+*0123456789".contains($0) }) else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let indent = line.prefix { $0 == " " }
            guard indent.count <= 3 else { return String(line) }
            let rest = line.dropFirst(indent.count)
            let after = { (n: Int) -> Bool in rest.dropFirst(n).first.map { $0 == " " || $0 == "\t" } ?? true }
            let hashes = rest.prefix { $0 == "#" }.count
            if (1...6).contains(hashes) && after(hashes) || rest.hasPrefix(">") || (rest.first.map { "-+*".contains($0) } == true && after(1)) {
                return indent + "\\" + rest
            }
            let digits = rest.prefix { $0.isASCII && $0.isNumber }.count
            if (1...9).contains(digits), let mark = rest.dropFirst(digits).first, mark == "." || mark == ")", after(digits + 1) {
                return indent + rest.prefix(digits) + "\\" + rest.dropFirst(digits)
            }
            return String(line)
        }.joined(separator: "\n")
    }

    private static func unescaped(_ text: String) -> String { text.replacing(#/\\([!-\/:-@\[-`{-~])/#) { String($0.1) } }
}
