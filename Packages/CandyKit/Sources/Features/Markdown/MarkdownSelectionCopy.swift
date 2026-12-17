import Foundation

/// A selection in a reply copies as Markdown, as 6316's `chatMarkdownClipboardPayload` serializes the rendered
/// fragment (markdown-clipboard.ts:1320-1372): inline markers, links, headings, quotes, list markers and footnotes,
/// with blank lines between blocks, and code as shown.
// ponytail: no text/html flavor outside tables and no details inside a selection; port those from
// markdown-clipboard.ts when a paste needs them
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
        // Every cell keeps its column, so a selection that starts mid-row leaves the cells before it empty (#45500).
        let first = cells.map(\.cell.column).min() ?? 0
        let width = (cells.map(\.cell.column).max() ?? 0) - first + 1
        var rows: [[[InlineRun]]] = []
        var lastRow = -1
        let all = [table.header] + table.rows
        for (cell, text, whole) in cells {
            let runs = whole && cell.row < all.count && cell.column < all[cell.row].count
                ? all[cell.row][cell.column] : [InlineRun(text: text)]
            if cell.row != lastRow { rows.append(Array(repeating: [], count: width)); lastRow = cell.row }
            rows[rows.count - 1][cell.column - first] = runs
        }
        let alignments = (0..<width).map { first + $0 < table.alignments.count ? table.alignments[first + $0] : .none }
        return MarkdownTable(alignments: alignments, header: rows[0], rows: Array(rows.dropFirst()))
    }

    static func style(_ run: InlineRun) -> Int {
        (run.bold ? bold : 0) | (run.italic ? italic : 0) | (run.strikethrough ? strike : 0) | (run.code ? code : 0)
    }

    /// Serializes runs, keeping a bare address bare only where GFM links the same address again with the text after
    /// it (`autolinksBare`, 6360 markdown-clipboard.ts, #55623, #57108, #46780); elsewhere it gets a destination.
    static func serialize(_ segments: [(text: String, style: Int, link: URL?)]) -> String {
        let parts = segments.map { wrap($0.text, style: $0.style, link: $0.link) }
        var out = ""
        for (i, part) in parts.enumerated() {
            // Text ending in an unescaped `!` would turn a following link into an image (#48642, #53285).
            if part.hasPrefix("["), out.hasSuffix("!"), out.reversed().dropFirst().prefix(while: { $0 == "\\" }).count % 2 == 0 {
                out.insert("\\", at: out.index(before: out.endIndex))
            }
            guard let link = segments[i].link, link.absoluteString.hasPrefix("http"), part == link.absoluteString else {
                out += part
                continue
            }
            // A character reference in the address would decode on paste.
            // The label is the escaped prose the bare form unescaped.
            if part.contains(#/&#?[A-Za-z0-9]+;/#) { out += anchor(segments[i].text, href: part); continue }
            // Only as much of the following text as the check reads, so a paragraph of many links stays linear.
            var next = ""
            for part in parts[(i + 1)...] {
                next += part.prefix(256)
                if next.count >= 256 { break }
            }
            let after = next.prefix { !$0.isWhitespace && $0 != "<" }.prefix(256)
            let runs = MarkdownDocument(parsing: part + after).blocks.first.flatMap { block -> [InlineRun]? in
                if case .paragraph(let r) = block { r } else { nil }
            }
            let relinks = runs?.first.map { $0.link?.absoluteString == part && $0.text == part } ?? false
            out += relinks ? part : anchor(segments[i].text, href: part)
        }
        return out
    }

    /// An inline image as `![alt](destination)`, its alt escaped as prose so it reads back literally (ChatMarkdownMedia.tsx
    /// `markdownCopy`, #52502, #52639, #52666, #52721, #53230, #53258, #53346).
    // ponytail: the image's title is not kept, since InlineRun holds none; carry it if a paste needs the caption
    static func image(_ alt: String, _ url: URL) -> String {
        var label = ""
        var escaped = false
        for c in escapeProse(alt.replacingOccurrences(of: "\n", with: " ")) {
            if c == "]", !escaped { label += "\\" }
            label.append(c)
            escaped = c == "\\" && !escaped
        }
        let source = url.relativeString
        let destination: String
        if source.isEmpty {
            destination = "<>"
        } else if source.contains(where: { $0 == " " || $0 == "<" || $0 == ">" || $0 == "(" || $0 == ")" || $0 == "\\" }) {
            destination = "<" + source.replacingOccurrences(of: "<", with: "\\<").replacingOccurrences(of: ">", with: "\\>") + ">"
        } else {
            destination = source.replacingOccurrences(of: "&", with: "&amp;")
        }
        return "![\(label)](\(destination))"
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
        // A bare address goes out as shown, since GFM links it again; `serialize` checks that against what follows.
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
        // Prose leaves `]` bare, but inside a label it would end it. A drive path reads backslashes literally, so a
        // `]` there goes out as a character reference (#50458).
        var shown = ""
        let chars = Array(t)
        var i = 0
        while i < chars.count {
            if chars[i].isWhitespace { shown.append(chars[i]); i += 1; continue }
            var end = i
            while end < chars.count, !chars[end].isWhitespace { end += 1 }
            let driveStart = driveStartOf(chars[i..<end])
            var escaped = false
            for k in i..<end {
                let c = chars[k]
                if c == "]", !escaped {
                    let offset = k - i
                    let bareDrive = k >= i + 2 && chars[k - 1] == ":" && isASCIILetter(chars[k - 2]) && (k - 2 == i || !isWordCharacter(chars[k - 3]))
                    let inDrive = offset >= driveStart || bareDrive
                    shown += inDrive ? "&#93;" : "\\]"
                } else {
                    shown.append(c)
                }
                escaped = c == "\\" && !escaped
            }
            i = end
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
        // Dollars that could pair into a formula when math rendering is on are escaped; a lone `$` stays bare (#53279).
        // ponytail: any second `$` escapes them all, where T3 asks its math scanner; ask MarkdownMathScanner if the extra escapes show up
        let dollars = chars.lazy.filter { $0 == "$" }.count > 1
        // Word by word, as T3's `text.replace(/\S+/g, …)`: a drive path in a word (`C:\x`, `C:/x`) reads its
        // backslashes literally once pasted, so escapes after its colon would show (#50160). The word then keeps
        // its drive part as written, unless an escape there is needed anyway (`bypass`); either way an escaped
        // colon (`C\:`) before the path tells the parser to read its escapes.
        while i < chars.count {
            if chars[i].isWhitespace { out.append(chars[i]); i += 1; continue }
            var end = i
            while end < chars.count, !chars[end].isWhitespace { end += 1 }
            let word = chars[i..<end]
            let driveStart = driveStartOf(word)
            var escaped = "", prefix = ""
            var prefixCursor = i
            var bypass = false, changed = false
            var k = i
            while k < end {
                let c = chars[k]
                let before: Character? = k > 0 ? chars[k - 1] : nil
                var length = 1
                var replacement: String?
                switch c {
                case "\\":
                    let after: Character? = k + 1 < chars.count ? chars[k + 1] : nil
                    if after.map({ isPunct($0) || $0 == "\n" }) ?? true { replacement = "\\\\" }
                case "`", "[":
                    replacement = "\\" + String(c)
                case "$" where dollars:
                    replacement = "\\$"
                case "<":
                    let after: Character? = k + 1 < chars.count ? chars[k + 1] : nil
                    if after.map({ ($0.isASCII && $0.isLetter) || "/!?".contains($0) }) ?? false { replacement = "\\<" }
                case "&":
                    var j = k + 1
                    if j < chars.count, chars[j] == "#" { j += 1 }
                    let start = j
                    while j < chars.count, chars[j].isASCII, chars[j].isLetter || chars[j].isNumber { j += 1 }
                    if j > start && j < chars.count && chars[j] == ";" { replacement = "\\&" }
                case "*", "_", "~":
                    var j = k
                    while j < chars.count, chars[j] == c { j += 1 }
                    length = j - k
                    let after: Character? = j < chars.count ? chars[j] : nil
                    let bare = (c == "~" && length < 2)
                        || (before.map(\.isWhitespace) == true && after.map(\.isWhitespace) == true)
                        || (c == "_" && before.map { $0.isLetter || $0.isNumber } == true && after.map { $0.isLetter || $0.isNumber } == true)
                    if !bare { replacement = String(repeating: "\\" + String(c), count: length) }
                default:
                    break
                }
                guard let replacement else {
                    escaped += String(chars[k..<(k + length)])
                    k += length
                    continue
                }
                changed = true
                escaped += replacement
                if k - i < driveStart {
                    prefix += String(chars[prefixCursor..<k]) + replacement
                    prefixCursor = k + length
                } else if !bypass {
                    if c == "\\" {
                        let after: Character? = k + 1 < chars.count ? chars[k + 1] : nil
                        bypass = after == nil || after == "\n"
                    } else {
                        // A lone marker right after an odd run of backslashes was escaped by them already.
                        var slashes = 0
                        while k - slashes - 1 >= i, chars[k - slashes - 1] == "\\" { slashes += 1 }
                        bypass = !(length == 1 && slashes % 2 == 1)
                    }
                }
                k += length
            }
            if !changed {
                out += String(word)
            } else if driveStart == Int.max || bypass {
                out += escapingDriveColons(escaped)
            } else {
                prefix += String(chars[prefixCursor..<(i + driveStart)])
                out += escapingDriveColons(prefix) + String(chars[(i + driveStart)..<end])
            }
            i = end
        }
        return out
    }

    /// Where a word's unfinished drive path starts, just after its colon, after which backslashes and brackets read
    /// literally (`driveStartOf`, `UNFINISHED_DRIVE_PATH` /(?:^|\W)[A-Za-z]:(?:[\\/]\S*)?$/); Int.max without one.
    static func driveStartOf(_ word: ArraySlice<Character>) -> Int {
        var p = word.startIndex
        while p + 1 < word.endIndex {
            if isASCIILetter(word[p]), word[p + 1] == ":", p == word.startIndex || !isWordCharacter(word[p - 1]),
               p + 2 == word.endIndex || word[p + 2] == "\\" || word[p + 2] == "/" { return p - word.startIndex + 2 }
            p += 1
        }
        return Int.max
    }

    /// `DRIVE_COLON`, /(^|\W)([A-Za-z]):(?=[\\/])/g replaced with `$1$2\:`.
    static func escapingDriveColons(_ text: String) -> String {
        let chars = Array(text)
        guard chars.count > 2 else { return text }
        var out = ""
        for (p, c) in chars.enumerated() {
            out.append(c)
            if c == ":", p >= 1, p + 1 < chars.count, chars[p + 1] == "\\" || chars[p + 1] == "/", isASCIILetter(chars[p - 1]),
               p == 1 || !isWordCharacter(chars[p - 2]) {
                out.insert("\\", at: out.index(before: out.endIndex))
            }
        }
        return out
    }

    private static func isASCIILetter(_ c: Character) -> Bool { c.isASCII && c.isLetter }
    private static func isWordCharacter(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_") }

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
