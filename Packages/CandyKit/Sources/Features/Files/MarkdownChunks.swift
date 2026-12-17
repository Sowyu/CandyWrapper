import Foundation

/// `splitMarkdown` (packages/shared/src/markdownChunks.ts at 5258, fb4558d77d #40631): cuts Markdown into pieces of
/// about `targetChars`, only at column-0 headings or paragraphs that start a new top-level block. Leading frontmatter
/// stays in the first piece. One-line link definitions are collected so every piece resolves them; footnotes resolve
/// only inside their own piece. Lengths count UTF-16 units, as JavaScript's do.
enum MarkdownChunks {
    struct Chunk: Equatable, Sendable {
        var text: String
        var lines: Int
    }

    /// About one screen of rendered Markdown.
    static let targetChars = 4 * 1024
    /// A piece past this (one huge fence or HTML block) is too slow to parse at once, so it shows as source.
    static let largeChunkMaxChars = 128 * 1024
    /// An end tag that never comes, or back-to-back wrappers, must not make one huge piece.
    static let wrappedMaxChars = 32 * 1024
    static let definitionsMaxChars = 16 * 1024
    static let frontmatterMaxLines = 1000

    private static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }
    nonisolated(unsafe) private static let fenceOpen = re(#"^ {0,3}(`{3,}(?![^`\n]*`)|~{3,})"#)
    nonisolated(unsafe) private static let atxHeading = re(#"^#{1,6}(?:[ \t]|\r?$)"#)
    nonisolated(unsafe) private static let thematicBreak = re(#"^ {0,3}(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})\r?$"#)
    nonisolated(unsafe) private static let blockStart = re(#"^[\p{L}\p{N}`\[!|>]"#)
    nonisolated(unsafe) private static let orderedItem = re(#"^\d{1,9}[.)](?:[ \t]|\r?$)"#)
    nonisolated(unsafe) private static let spanning: [(NSRegularExpression, NSRegularExpression)] = [
        (re(#"^ {0,3}<(?:script|pre|style|textarea)(?=[ \t>]|\r?$)"#, .caseInsensitive), re(#"</(?:script|pre|style|textarea)>"#, .caseInsensitive)),
        // "<!-->" and "<!--->" close themselves, so the closer is searched from just after "<!".
        (re(#"^ {0,3}<!(?=--)"#), re(#"-->"#)),
        (re(#"^ {0,3}<\?"#), re(#"\?>"#)),
        (re(#"^ {0,3}<!\[CDATA\["#), re(#"\]\]>"#)),
        (re(#"^ {0,3}<![A-Za-z]"#), re(#">"#)),
        (re(#"^ {0,3}\$\$"#), re(#"\$\$"#)),
    ]
    // HTML_BLOCK_TAG (markdownChunks.ts at 6347): only CommonMark type 6 names hold a piece open, so an inline tag
    // line like `<b>bold</b> text` lets a fence after it open (#43725).
    nonisolated(unsafe) private static let htmlBlockStart = re(#"^ {0,3}</?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?=[ \t>]|/>|\r?$)"#, .caseInsensitive)
    // HTML_STANDALONE_TAG: a CommonMark type 7 block, one whole tag on its line, opens only where prose may start.
    nonisolated(unsafe) private static let htmlStandaloneTag = re(#"^ {0,3}(?:<[A-Za-z][A-Za-z0-9-]*(?:[ \t\r\n]+[A-Za-z_:][A-Za-z0-9_.:-]*(?:[ \t\r\n]*=[ \t\r\n]*(?:[^ \t\r\n"'=<>`]+|'[^']*'|"[^"]*"))?)*[ \t\r\n]*/?>|</[A-Za-z][A-Za-z0-9-]*[ \t\r\n]*>)[ \t]*\r?$"#)
    nonisolated(unsafe) private static let wrapperTag = re(#"<(/?)(?:details|table)(?=[\s/>]|$)"#, .caseInsensitive)
    nonisolated(unsafe) private static let frontmatterOpen = re(#"^\x{FEFF}?---[ \t]*\r?$"#)
    nonisolated(unsafe) private static let frontmatterClose = re(#"^(?:---|\.\.\.)[ \t]*\r?$"#)
    nonisolated(unsafe) private static let linkDefinition = re(
        #"^ {0,3}\[(?!\^)(?:[^\]\\]|\\.)+\]:[ \t]*(?:<[^<>\n]*>|[^\s<]\S*)(?:[ \t]+(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\((?:[^()\\]|\\.)*\)))?[ \t]*\r?$"#)

    // Block shapes the definition collector tracks (markdownChunks.ts at 6347).
    nonisolated(unsafe) private static let blank = re(#"^[ \t]*\r?$"#)
    nonisolated(unsafe) private static let fenceClose = re(#"^ {0,3}(`{3,}|~{3,})[ \t]*\r?$"#)
    nonisolated(unsafe) private static let setextUnderline = re(#"^ {0,3}(?:=+|-+)[ \t]*\r?$"#)
    nonisolated(unsafe) private static let tableDelimiter = re(#"^\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*(?:\|[ \t]*)?\r?$"#)
    nonisolated(unsafe) private static let listItem = re(#"^( {0,3}(?:[-*+]|\d{1,9}[.)]))([ \t]+|(?=\r?$))"#)
    nonisolated(unsafe) private static let listFence = re(#"^ {0,3}(?:[-*+]|\d{1,9}[.)])[ \t]+(`{3,}(?![^`\n]*`)|~{3,})"#)
    nonisolated(unsafe) private static let blockQuote = re(#"^ {0,3}>"#)
    nonisolated(unsafe) private static let quoteMarkers = re(#"^(?: {0,3}> ?)+"#)
    nonisolated(unsafe) private static let indentedCode = re(#"^(?: {4}| {0,3}\t)"#)
    nonisolated(unsafe) private static let displayMath = re(#"^ {0,3}\$\$"#)

    private static func range(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }
    private static func test(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: range(s)) != nil }

    /// How the block a line opens ends.
    private enum Closer {
        case fence(String)
        case pattern(NSRegularExpression)
        case blankLine
        case frontmatter

        func closes(_ next: String, seen: inout Int) -> Bool {
            switch self {
            case .fence(let fence): return MarkdownChunks.fenceCloses(fence, next)
            case .pattern(let close): return MarkdownChunks.test(close, next)
            // Only spaces and tabs make a blank line; a nonbreaking space is content (#43702).
            case .blankLine: return MarkdownChunks.test(MarkdownChunks.blank, next)
            case .frontmatter:
                seen += 1
                return MarkdownChunks.test(MarkdownChunks.frontmatterClose, next) || seen >= MarkdownChunks.frontmatterMaxLines
            }
        }
    }

    private static func blockCloser(_ line: String) -> Closer? {
        if let m = fenceOpen.firstMatch(in: line, range: range(line)), let r = Range(m.range(at: 1), in: line) {
            return .fence(String(line[r]))
        }
        for (open, close) in spanning {
            guard let m = open.firstMatch(in: line, range: range(line)) else { continue }
            let rest = (line as NSString).substring(from: m.range.length)
            return test(close, rest) ? nil : .pattern(close)
        }
        // Other HTML blocks (CommonMark types 6 and 7) run until a blank line.
        return test(htmlBlockStart, line) ? .blankLine : nil
    }

    private static func withoutComments(_ line: String) -> String {
        let s = line as NSString
        var kept = "", at = 0
        var open = s.range(of: "<!--").location
        while open != NSNotFound {
            let close = s.range(of: "-->", range: NSRange(location: open + 4, length: s.length - open - 4)).location
            if close == NSNotFound { break }
            kept += s.substring(with: NSRange(location: at, length: open - at))
            at = close + 3
            open = s.range(of: "<!--", range: NSRange(location: at, length: s.length - at)).location
        }
        return kept + s.substring(from: at)
    }

    private static func openedWrappers(_ line: String) -> Int {
        let text = withoutComments(line)
        return wrapperTag.matches(in: text, range: range(text)).reduce(0) { $0 + ($1.range(at: 1).length > 0 ? -1 : 1) }
    }

    private static func fenceCloses(_ fence: String, _ line: String) -> Bool {
        guard let m = fenceClose.firstMatch(in: line, range: range(line)), let r = Range(m.range(at: 1), in: line) else { return false }
        return line[r].first == fence.first && line[r].utf16.count >= fence.utf16.count
    }

    private static func fence(_ r: NSRegularExpression, _ line: String) -> String? {
        guard let m = r.firstMatch(in: line, range: range(line)), let s = Range(m.range(at: 1), in: line) else { return nil }
        return String(line[s])
    }

    /// Cells in a table row, for matching a delimiter row against its header.
    private static func cellCount(_ line: String) -> Int {
        var s = Substring(line.trimmingCharacters(in: .whitespaces))
        if s.hasPrefix("|") { s = s.dropFirst() }
        if s.hasSuffix("|") { s = s.dropLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false).count
    }

    private static func indentation(_ line: String) -> Int {
        var column = 0
        for c in line.unicodeScalars {
            if c == " " { column += 1 } else if c == "\t" { column += 4 - column % 4 } else { break }
        }
        return column
    }

    static func split(_ text: String, targetChars: Int = targetChars) -> (chunks: [Chunk], definitions: String) {
        var chunks: [Chunk] = []
        var definitions: [String] = []
        var lines: [String] = []
        var first = true, chars = 0
        var closer: Closer?
        var seen = 0
        var afterBlankLine = false
        var definitionChars = 0, openWrappers = 0, heldCut = 0
        // A CR-only file splits on CR like LF (#43822); Foundation splits by UTF-16 unit, so "\r\n",
        // one Character in Swift, still splits on "\n" as JavaScript does.
        let separator = !text.contains("\n") && text.contains("\r") ? "\r" : "\n"
        func flush() {
            chunks.append(Chunk(text: lines.joined(separator: separator), lines: lines.count))
            lines = []; chars = 0; heldCut = 0
        }
        // The first definition of a label wins, as in the whole document (#43692).
        var labels = Set<String>()
        func collect(_ line: String) {
            let length = line.utf16.count
            guard definitionChars + length < definitionsMaxChars else { return }
            let text = line.trimmingCharacters(in: .whitespaces)
            let label = text.dropFirst().prefix { $0 != "]" }.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard labels.insert(label).inserted else { return }
            definitions.append(text)
            definitionChars += length + 1
        }
        var afterDefinition = false
        // A definition cannot interrupt a paragraph, so it counts only where a new block may start
        // (#48795, #48876, #49044, #50867, #51468, #43673, #47037).
        var canStart = true, paragraphLine = false, previous = ""
        var inList = false, listIndent = 0, inTable = false, mathCloser = false
        var inQuote = false, quoteCanStart = true, quoteParagraph = false, quoteInList = false, quoteMath = false
        var quoteFence: String?
        func quoted(_ line: String) {
            let marks = quoteMarkers.firstMatch(in: line, range: range(line))?.range.length ?? 0
            let content = (line as NSString).substring(from: marks)
            let start = !inQuote || quoteCanStart
            inQuote = true
            if let f = quoteFence {
                if fenceCloses(f, content) { quoteFence = nil; quoteCanStart = true }
                quoteParagraph = false
            } else if quoteMath {
                if content.contains("$$") { quoteMath = false }
                quoteParagraph = true; quoteCanStart = false
            } else if test(blank, content) {
                quoteCanStart = true; quoteParagraph = false; quoteInList = false
            } else if let f = fence(fenceOpen, content) {
                quoteFence = f; quoteParagraph = false; quoteCanStart = false
            } else if test(atxHeading, content) || test(thematicBreak, content)
                        || (quoteParagraph && !quoteInList && test(setextUnderline, content)) {
                quoteCanStart = true; quoteParagraph = false; quoteInList = false
            } else if start, test(linkDefinition, content) {
                collect(content)
                quoteCanStart = true; quoteParagraph = false
            } else {
                if start, test(displayMath, content) { quoteMath = !content.dropFirst(content.prefix { $0 == " " }.count + 2).contains("$$") }
                if test(listItem, content) { quoteInList = true }
                quoteParagraph = true; quoteCanStart = false
            }
        }
        let all = text.components(separatedBy: separator)
        for line in all {
            let isBlank = test(blank, line)
            if let open = closer {
                if open.closes(line, seen: &seen) {
                    closer = nil
                    // Unclosed frontmatter cut off at its limit leaves paragraph text, as math does.
                    if case .frontmatter = open { canStart = test(frontmatterClose, line) } else { canStart = !mathCloser }
                    paragraphLine = false
                }
            } else if first, test(frontmatterOpen, line),
                      all.dropFirst().prefix(frontmatterMaxLines).contains(where: { test(frontmatterClose, $0) }) {
                // A leading rule with no closer is a rule (hasFrontmatterClose).
                seen = 0
                closer = .frontmatter
                mathCloser = false
            } else {
                if chars >= wrappedMaxChars { openWrappers = 0 }
                let cutPoint = chars >= targetChars
                    && (test(atxHeading, line) || (afterBlankLine && test(blockStart, line) && !test(orderedItem, line)))
                if cutPoint, openWrappers == 0 { flush() } else if cutPoint { heldCut = lines.count }
                let interrupts = test(atxHeading, line) || test(fenceOpen, line) || test(thematicBreak, line)
                    || (test(listItem, line) && !test(setextUnderline, line))
                if test(blockQuote, line) {
                    quoted(line)
                } else if inQuote, quoteParagraph, !isBlank, !interrupts {
                    // A lazy line continues the quoted paragraph.
                } else {
                    if inQuote { inQuote = false; quoteFence = nil; quoteMath = false; canStart = true; paragraphLine = false }
                    closer = blockCloser(line)
                    if closer == nil, let f = fence(listFence, line) { closer = .fence(f) }
                    if closer == nil, canStart, test(htmlStandaloneTag, line) { closer = .blankLine }
                    if case .pattern(let close)? = closer { mathCloser = close.pattern == #"\$\$"# } else { mathCloser = false }
                    if inList, afterBlankLine, !isBlank, indentation(line) < listIndent, !test(listItem, line) { inList = false }
                    let wasDefinition = afterDefinition
                    afterDefinition = false
                    if isBlank {
                        canStart = true; paragraphLine = false; inTable = false
                    } else if closer != nil {
                        canStart = false; paragraphLine = false
                    } else if canStart, test(linkDefinition, line) {
                        collect(line)
                        paragraphLine = false; afterDefinition = true
                    } else if wasDefinition, test(indentedCode, line) {
                        // Text right after a definition continues its paragraph (#47037).
                        canStart = false; paragraphLine = false
                    } else if test(atxHeading, line) || test(thematicBreak, line) || blockCloserClosesOnItsLine(line) {
                        canStart = true; paragraphLine = false; inList = false
                    } else if paragraphLine, test(setextUnderline, line) {
                        canStart = true; paragraphLine = false
                    } else if canStart, !inList, test(indentedCode, line) {
                        paragraphLine = false
                    } else if inTable {
                        canStart = false
                    } else if paragraphLine, test(tableDelimiter, line), cellCount(line) == cellCount(previous) {
                        inTable = true; canStart = false; paragraphLine = false
                    } else if let m = listItem.firstMatch(in: line, range: range(line)) {
                        let empty = test(blank, (line as NSString).substring(from: m.range.length))
                        inList = !empty
                        listIndent = m.range(at: 1).length + m.range(at: 2).length
                        canStart = empty; paragraphLine = false
                    } else {
                        paragraphLine = !inList; canStart = false
                    }
                }
            }
            if case .blankLine? = closer { openWrappers = max(0, openWrappers + openedWrappers(line)) }
            first = false
            lines.append(line)
            chars += line.utf16.count + 1
            // A piece too large to render goes back to the last cut a wrapper held.
            if heldCut > 0, chars - 1 > largeChunkMaxChars {
                let rest = Array(lines[heldCut...])
                lines.removeSubrange(heldCut...)
                flush()
                lines = rest
                chars = rest.reduce(0) { $0 + $1.utf16.count + 1 }
                openWrappers = 0
            }
            afterBlankLine = isBlank
            previous = line
        }
        flush()
        return (chunks, definitions.joined(separator: "\n"))
    }

    /// An HTML block that opens and closes on one line, like `<!-- note -->` or `<pre></pre>`.
    private static func blockCloserClosesOnItsLine(_ line: String) -> Bool {
        for (open, close) in spanning where close.pattern != #"\$\$"# {
            guard let m = open.firstMatch(in: line, range: range(line)) else { continue }
            return test(close, (line as NSString).substring(from: m.range.length))
        }
        return false
    }

    /// `withMarkdownDefinitions` (6347): the shared definitions go first, so the document's first
    /// definition of a label wins over a later one in this piece (#43692). Nothing edits a piece by offset.
    static func withDefinitions(_ text: String, _ definitions: String) -> String {
        guard !definitions.isEmpty else { return text }
        return text.hasPrefix("\u{FEFF}") ? "\u{FEFF}" + definitions + "\n\n" + text.dropFirst() : definitions + "\n\n" + text
    }
}
