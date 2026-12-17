import Foundation

/// `splitMarkdown` (packages/shared/src/markdownChunks.ts at 6360): cuts Markdown into pieces of about `targetChars`,
/// only at column-0 headings or paragraphs that start a new top-level block. Leading frontmatter stays in the first
/// piece. Link definitions and footnote definitions are collected so references resolve across pieces, and footnotes
/// number and link back across the whole file. Lengths and offsets count UTF-16 units, as JavaScript's do. remark's
/// flow parse, which T3 runs on small windows, is `MarkdownBlockScan`.
enum MarkdownChunks {
    struct Chunk: Equatable, Sendable {
        var text: String
        var lines: Int
        /// The line break after the piece, `"\n"` or `"\r"`, when one follows.
        var separator: String?

        init(text: String, lines: Int, separator: String? = nil) {
            self.text = text
            self.lines = lines
            self.separator = separator
        }
    }

    struct Footnotes: Equatable, Sendable {
        /// One-line stub definitions (`[^id]: .`) so pieces resolve footnote references.
        var stubs: String
        /// Real footnote definitions in document order for the trailing footnotes section.
        var definitions: String
        /// Where each of `definitions` sits in the file (offset, length), so edits made in the section reach the file.
        var definitionSpans: [[Int]]
        /// Referenced footnote labels in document order for each piece.
        var chunkRefs: [[String]]
    }

    struct Split: Equatable, Sendable {
        var chunks: [Chunk]
        var definitions: String
        var footnotes: Footnotes?
    }

    enum FootnotesMode: Equatable, Sendable { case omit, omitSeeded }

    struct Prepared: Equatable, Sendable {
        var text: String
        var offsetShift: Int
        var footnotesMode: FootnotesMode?
    }

    enum FlowLineKind: Equatable, Sendable { case indentedCode, paragraph, inlineCode, codeEnd }

    /// About one screen of rendered Markdown; parsing costs up to ~40 ms per KB with tables and math.
    static let targetChars = 4 * 1024
    /// A piece past this (one huge fence or HTML block) is too slow to parse at once, so it shows as source.
    static let largeChunkMaxChars = 128 * 1024
    /// An end tag that never comes, or back-to-back wrappers, must not make one huge piece.
    static let wrappedMaxChars = 32 * 1024
    static let definitionsMaxChars = 16 * 1024
    static let footnotesMaxChars = 64 * 1024
    static let frontmatterMaxLines = 1000
    static let htmlFlowMaxChars = 8 * 1024
    /// Parsing is far slower than the line scan, so a whole document shares one budget.
    static let htmlParseBudgetChars = 16 * 1024
    /// Charge for parser startup even when a block is only a few characters long.
    static let minFlowParseCost = 512
    static let linkLabelMaxChars = 999

    // MARK: Closers

    indirect enum Closer {
        case fence(UInt16, Int)
        case span(MD.Span)
        case blank
        case never
        case frontmatter
        /// A block inside a list item, read from its content column.
        case list(Int, Closer)

        func closes(_ next: U16) -> Bool {
            switch self {
            case .fence(let marker, let length):
                guard let f = MD.fenceOpen(next) else { return false }
                return f.marker == marker && f.length >= length && MD.isBlank(next.from(f.end))
            case .span(let span): return span.closes(next)
            case .blank: return MD.isBlank(next)
            case .never: return false
            case .frontmatter: return MD.frontmatterClose(next)
            case .list(let indent, let inner): return inner.closes(next.from(indent))
            }
        }
        var isBlank: Bool { if case .blank = self { return true }; return false }
        var isNever: Bool { if case .never = self { return true }; return false }
    }

    enum Opened { case none, closesHere, open(Closer) }

    /// `blockCloser`: how the block `line` opens ends.
    static func blockCloser(_ line: U16, _ math: Bool) -> Opened {
        if let f = MD.fenceOpen(line) { return .open(.fence(f.marker, f.length)) }
        if let (span, n) = MD.spanOpen(line, math: math) { return span.closes(line.from(n)) ? .closesHere : .open(.span(span)) }
        return MD.htmlBlockTag(line) ? .open(.blank) : .none
    }

    /// Whether `text` opens a block that ends a paragraph and is not one itself.
    static func opensNonParagraph(_ text: U16, _ math: Bool) -> Bool {
        MD.atx(text) || MD.thematic(text) || MD.blockQuote(text) || MD.fenceOpen(text) != nil || MD.htmlBlockTag(text)
            || MD.spanOpen(text, math: math) != nil
    }

    static func isSpanningBlockOpen(_ line: U16, _ math: Bool) -> Bool {
        guard let first = line.at(MD.trimStartCount(line)), first == C.lt || first == C.dollar || first == C.bs else { return false }
        return MD.spanOpen(line, math: math) != nil
    }

    static func interruptsFootnoteDefinition(_ line: U16, _ math: Bool, _ paragraphOpen: Bool) -> Bool {
        MD.footnoteStart(line) != nil || MD.atx(line) || MD.thematic(line) || MD.fenceOpen(line) != nil
            || MD.footnoteBlockInterrupt(line) || MD.htmlBlockTag(line) || MD.htmlStandalone(line)
            // Inline `$$` math only continues a footnote lazily when a paragraph is open to take it.
            || (isSpanningBlockOpen(line, math) && !(paragraphOpen && MD.inlineMathLine(line)))
    }

    static func opensFootnoteParagraph(_ content: U16, _ math: Bool) -> Bool {
        let block = content.from(MD.trimStartCount(content))
        return !block.isEmpty && !interruptsFootnoteDefinition(block, math, true)
    }

    // MARK: Link definitions

    /// The raw label of a definition starting on `lines[start]`, read through `content` of each line.
    static func definitionLabel(_ lines: [U16], _ start: Int, _ content: (U16) -> U16 = { $0 }) -> String? {
        let first = content(lines[start])
        guard let k = MD.indent3(first), first.at(k) == C.lbr, first.at(k + 1) != C.caret else { return nil }
        var column = k + 1, labelChars = 0
        var label: [String] = []
        for index in start..<lines.count {
            let line = content(lines[index])
            if MD.isBlank(line) { return nil }
            let end = line.at(line.count - 1) == C.cr ? line.count - 1 : line.count
            let from = column
            while column < end, labelChars <= linkLabelMaxChars {
                let char = line.at(column)
                if char == C.rbr {
                    label.append(line[(line.startIndex + from)..<(line.startIndex + column)].string)
                    return line.at(column + 1) == C.colon ? label.joined(separator: "\n") : nil
                }
                if char == C.lbr { return nil }
                if char == C.bs, let next = line.at(column + 1), next == C.bs || next == C.lbr || next == C.rbr { column += 1; labelChars += 1 }
                column += 1; labelChars += 1
            }
            if labelChars > linkLabelMaxChars { return nil }
            label.append(line[(line.startIndex + min(from, end))..<(line.startIndex + end)].string)
            column = 0
        }
        return nil
    }

    static func endsDefinitionRun(_ line: U16, _ tex: Bool) -> Bool {
        // The preview treats display math as a block even when plain Remark would consume its opener.
        MD.isBlank(line) || MD.blockQuote(line) || MD.atx(line) || MD.thematic(line) || MD.fenceOpen(line) != nil
            || MD.displayMath(line) || (tex && MD.bracketMath(line))
    }

    static func findTitleEnd(_ lines: [U16], _ start: Int, _ quote: UInt16, _ tex: Bool) -> Int? {
        let closer = quote == C.lparen ? C.rparen : quote
        var column = MD.skipWS(lines[start], 0) + 1
        for index in start..<lines.count {
            let line = lines[index]
            if endsDefinitionRun(line, tex) { return nil }
            while column < line.count {
                let char = line.at(column)
                if char == closer { return MD.isBlank(line.from(column + 1)) ? index : nil }
                if char == C.bs, line.at(column + 1) == closer || line.at(column + 1) == C.bs { column += 1 }
                column += 1
            }
            column = 0
        }
        return nil
    }

    struct SharedDefinition { var text: String?; var end: Int; var identifier: String; var title = false }

    /// Consecutive definitions from `lines[start]`, as plain remark reads the run of lines.
    static func readLinkDefinitions(_ lines: [U16], _ start: Int, _ tex: Bool) -> [Int: SharedDefinition] {
        var definitions: [Int: SharedDefinition] = [:]
        var chars = lines[start].count
        if chars >= definitionsMaxChars { return definitions }
        var end = start + 1, capped = false
        while end < lines.count {
            let line = lines[end]
            if endsDefinitionRun(line, tex) { break }
            chars += line.count + 1
            if chars >= definitionsMaxChars { capped = true; break }
            end += 1
        }
        var text: [UInt16] = [], starts: [Int] = []
        for line in lines[start..<end] { starts.append(text.count); text += line; text.append(C.lf) }
        text.removeLast()
        var partialTitleStart: Int?
        var p = 0, used = 0
        while used < end - start, let d = MarkdownBlockScan.parseDefinition(text, p) {
            let firstLine = start + used
            guard MD.linkDefinitionStart(lines[firstLine]) else { break }
            let lastIndex = starts.lastIndex { $0 <= max(p, d.contentEnd - 1) } ?? used
            let lastLine = start + lastIndex
            let bracket = p + (MD.indent3(text[p...]) ?? 0)
            definitions[firstLine] = SharedDefinition(text: text[bracket..<d.contentEnd].string, end: lastLine, identifier: d.identifier)
            partialTitleStart = capped && d.title == nil && lastLine + 1 < lines.count && MD.linkTitleStart(lines[lastLine + 1]) != nil ? firstLine : nil
            used = lastIndex + 1
            guard used < end - start else { break }
            p = starts[used]
        }
        if let partial = partialTitleStart {
            // Retry at the candidate's label before looking beyond the batch limit.
            if partial != start {
                definitions[partial] = nil
            } else if let first = definitions[start] {
                let titleStart = first.end + 1
                if let quote = MD.linkTitleStart(lines[titleStart]), let titleEnd = findTitleEnd(lines, titleStart, quote, tex), titleEnd >= end {
                    var full: [UInt16] = []
                    for line in lines[start...titleEnd] { full += line; full.append(C.lf) }
                    full.removeLast()
                    if let d = MarkdownBlockScan.parseDefinition(full, 0), d.title != nil {
                        definitions[start] = SharedDefinition(text: nil, end: titleEnd, identifier: d.identifier)
                    }
                }
            }
        }
        return definitions
    }

    /// Quote, list and footnote openers before a line's content, so a nested definition label shows.
    static func containedContent(_ line: U16) -> U16 { line.from(MD.containedPrefix(line)) }

    /// Last lines of the footnote definitions inside quotes and lists, by first line.
    static func readContainedFootnotes(_ lines: [U16], _ start: Int) -> [Int: Int] {
        // Parse with math so quoted display math stays math, as in the preview. remark-math ends a note at
        // `$$x$$ text`, which the preview keeps in it, so that line's first `$` is masked.
        let parsed: [U16] = lines.map { line in
            let prefix = MD.containedPrefix(line)
            guard MD.inlineMathLine(line.from(prefix)), let dollar = line.from(prefix).firstIndex(of: C.dollar) else { return line }
            var copy = Array(line)
            copy[dollar - line.startIndex] = 120
            return copy[...]
        }
        var found: [Int: Int] = [:]
        for note in MarkdownBlockScan.scan(parsed, math: true).footnotes where note.inQuoteOrList {
            found[start + note.first] = start + note.end
        }
        return found
    }

    /// Link definitions nested in quotes, lists or footnotes, rebuilt without their container markers.
    static func readContainedLinks(_ lines: [U16], _ start: Int) -> [Int: SharedDefinition] {
        var found: [Int: SharedDefinition] = [:]
        for d in MarkdownBlockScan.scan(lines, math: true).definitions where d.contained {
            let title = d.title.map { " \"\(escapeDefinitionLiteral($0))\"" } ?? ""
            // The identifier keeps the label's escapes, so it reads back as the same label.
            found[start + d.first] = SharedDefinition(text: "[\(d.identifier)]: <\(escapeDefinitionLiteral(d.url))>\(title)",
                                                      end: start + d.last, identifier: d.identifier, title: d.title != nil)
        }
        return found
    }

    /// What could end or decode differently in an angle-bracket destination or a quoted title.
    static func escapeDefinitionLiteral(_ value: String) -> String {
        var out = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\", "<", ">", "\"", "&": out += "\\"; out.unicodeScalars.append(scalar)
            case "\n": out += "&#10;"
            case "\r": out += "&#13;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// An empty list item whose content column is `column`, nesting bullets past eleven columns.
    static func emptyListItemOpener(_ column: Int) -> String {
        var prefix = "", remaining = column
        while remaining > 11 { prefix += "- "; remaining -= 2 }
        // An empty item's content starts one column after its marker: `-` or `1.` through `100000000.`.
        return remaining <= 2 ? prefix + "-" : prefix + "1" + String(repeating: "0", count: max(0, remaining - 3)) + "."
    }

    /// Mirrors micromark's normalizeIdentifier so pieces match footnotes exactly as one render would.
    static func footnoteLabelKey(_ label: String) -> String { MD.labelKey(label) }

    // MARK: Splitting

    static func split(_ text: String, targetChars: Int = targetChars, math: Bool = true, mathHtmlBlocks: Bool = false) -> Split {
        var known: [Int: FlowLineKind]?
        return splitBlocks(Array(text.utf16), targetChars, &known, math: math, mathHtmlBlocks: mathHtmlBlocks)
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func splitBlocks(_ u: [UInt16], _ targetChars: Int, _ knownLines: inout [Int: FlowLineKind]?, math: Bool = true,
                            mathHtmlBlocks: Bool = false) -> Split {
        let all = u[...]
        let mayHaveFootnotes = MD.contains(all, [C.lbr, C.caret]) && MD.contains(all, [C.rbr, C.colon])
        let (sourceLines, lineStarts) = MD.lines(u)
        var chunks: [Chunk] = []
        var chunkLineRanges: [(Int, Int)] = []
        var definitions: [String] = []
        var omittedDefinitions = Set<String>()
        var capturedFootnoteKeys = Set<String>()
        var seenFootnoteKeys = Set<String>()
        var capturedFootnoteLabels: [String] = []
        var footnoteDefs: [String] = []
        var footnoteDefSpans: [[Int]] = []
        var activeFootnoteOffset = 0
        var chunkStartLine = 0
        var first = true
        var closes: Closer?
        var displayMathStart = -1
        var ambiguousHtml = false
        var blockIndent = 0
        var afterBlankLine = false
        var definitionEnd = -1
        var pendingDefinitions: [Int: SharedDefinition]?
        var afterHeading = false
        var inIndentedCode = false
        var inList = false
        var openedStandaloneBlock = false
        let infinity = Int.max
        var listContentIndent = infinity
        var nestedListIndents: [Int] = []
        var emptyListItem = false
        var paragraphOpen = false
        var inTable = false
        var previousIndent = 0
        var afterQuote = false
        var afterClosedQuoteLeaf = false
        var afterQuotedTextDepth = 0
        var afterQuotedList = false
        var afterQuotedDefinition = false
        var quotedFence: (marker: UInt16, length: Int, depth: Int)?
        var quotedMath = false
        var definitionChars = 0
        var footnoteChars = 0
        var footnoteCapExceeded = false
        var openWrappers = 0
        var heldCut = 0
        var inFootnoteDef = false
        var activeFootnoteLabel: String?
        var activeFootnoteLines: [[UInt16]]?
        var containedFootnoteEnd = -1
        var containedFootnotes: [Int: Int] = [:]
        var containedFootnotesParsedThrough = -1
        var containedFootnotesSkipped = false
        var containedLinks: [Int: SharedDefinition] = [:]
        var containedLinksParsedThrough = -1
        var containerBoundary = 0
        var closedListFenceIndent = 0
        var pendingFootnoteBlanks: [[UInt16]] = []
        var footnoteParagraphOpen = false

        func finishFootnoteDef() {
            if let label = activeFootnoteLabel, let lines = activeFootnoteLines {
                var joined: [UInt16] = []
                for (i, line) in lines.enumerated() { if i > 0 { joined.append(C.lf) }; joined += line }
                let block = MD.trimEnd(joined[...])
                if footnoteChars + block.count < footnotesMaxChars {
                    capturedFootnoteKeys.insert(footnoteLabelKey(label))
                    capturedFootnoteLabels.append(label)
                    footnoteDefs.append(block.string)
                    footnoteDefSpans.append([activeFootnoteOffset, block.count])
                    footnoteChars += block.count + 2
                } else {
                    footnoteCapExceeded = true
                }
            }
            inFootnoteDef = false
            activeFootnoteLabel = nil
            activeFootnoteLines = nil
            pendingFootnoteBlanks = []
        }

        var sharedIdentifiers = Set<String>()
        // Later copies of a label cannot change where its references go, so only the first is shared.
        func shareDefinition(_ definition: SharedDefinition) {
            if sharedIdentifiers.contains(definition.identifier) || omittedDefinitions.contains(definition.identifier) { return }
            if let text = definition.text, definitionChars + text.utf16.count < definitionsMaxChars {
                sharedIdentifiers.insert(definition.identifier)
                definitions.append(text)
                definitionChars += text.utf16.count + 1
            } else {
                omittedDefinitions.insert(definition.identifier)
            }
        }

        // Slices the source so each piece keeps its own line endings and the break after it.
        func flush(_ endLine: Int) {
            let from = lineStarts[chunkStartLine]
            let to = endLine < sourceLines.count ? lineStarts[endLine] - 1 : u.count
            let separator: String? = to < u.count ? (u[to] == C.lf ? "\n" : u[to] == C.cr ? "\r" : nil) : nil
            chunks.append(Chunk(text: u[from..<to].string, lines: endLine - chunkStartLine, separator: separator))
            if mayHaveFootnotes { chunkLineRanges.append((chunkStartLine, endLine)) }
            chunkStartLine = endLine
            heldCut = 0
        }

        // 0 not prose, 1 paragraph text, 2 heading or break, 3 list item or quote opener, 4 table row.
        var isBodyLine: [UInt8]? = mayHaveFootnotes ? Array(repeating: 0, count: sourceLines.count) : nil

        var flowStart = 0
        var parsedThrough = 0
        var htmlStarts: Set<Int>?
        var flowDefinitions: Set<Int>?
        var parseBudget = htmlParseBudgetChars
        var afterClosedBlock = false
        var afterPlainProse = false
        func resetFlow(_ start: Int, _ closesContainers: Bool = true) {
            if closesContainers {
                containerBoundary = start
                closedListFenceIndent = 0
            }
            flowStart = start
            parsedThrough = start
            htmlStarts = nil
            flowDefinitions = nil
        }
        func endOf(_ line: Int) -> Int { lineStarts[line] + sourceLines[line].count }
        // Ends a container's lines; past `capFrom` plus the cap, `capped` says a line was left out.
        func containerEnd(_ from: Int, _ capFrom: Int) -> (end: Int, capped: Bool) {
            var end = from + 1
            while end < sourceLines.count {
                var next = end
                while next < sourceLines.count, MD.isBlank(sourceLines[next]) { next += 1 }
                guard next < sourceLines.count else { break }
                let nextLine = sourceLines[next]
                if next == end {
                    if MD.containerMarkers(nextLine) == nil, !MD.inlineMathLine(nextLine), opensNonParagraph(nextLine, math) { break }
                } else if !(MD.containerMarkers(nextLine) != nil || MD.isWS(nextLine.at(0))) {
                    // After blank lines only indented or container lines can continue it.
                    break
                }
                if endOf(next) - lineStarts[capFrom] > footnotesMaxChars { return (end, next == end) }
                end = next + 1
            }
            return (end, false)
        }
        // Definitions nested in containers are found by parsing the container, as the line scan cannot.
        func shareContainedLinkAt(_ lineIndex: Int, _ mayParse: Bool) {
            let line = sourceLines[lineIndex]
            if mayParse, lineIndex > containedLinksParsedThrough, definitionChars < definitionsMaxChars, line.contains(C.lbr),
               !MD.linkDefinitionStart(line), MD.containedPrefix(line) > 0,
               let label = definitionLabel(sourceLines, lineIndex, containedContent) {
                containedLinksParsedThrough = lineIndex
                containedLinks = [:]
                let start = containerBoundary
                let (end, capped) = containerEnd(lineIndex, start)
                // Past the cap the container's start is unknown, so its definitions stay local.
                let found: [Int: SharedDefinition]? = lineStarts[lineIndex] - lineStarts[start] > footnotesMaxChars
                    ? nil : readContainedLinks(Array(sourceLines[start..<end]), start)
                for (firstLine, definition) in found ?? [:] {
                    // A cut window may have left out the title on the line after the definition.
                    let complete = !capped || definition.title || definition.end + 1 >= sourceLines.count
                        || MD.linkTitleStart(containedContent(sourceLines[definition.end + 1])) == nil
                    containedLinks[firstLine] = complete ? definition : SharedDefinition(text: nil, end: definition.end, identifier: definition.identifier)
                }
                if found != nil { containedLinksParsedThrough = max(lineIndex, capped ? end - 2 : end - 1) }
                if found?[lineIndex] == nil, capped || found == nil {
                    // Unknown here, so a later copy of the label must not be shared in its place.
                    containedLinks[lineIndex] = SharedDefinition(text: nil, end: lineIndex, identifier: footnoteLabelKey(label).lowercased())
                }
            }
            if let link = containedLinks[lineIndex] { shareDefinition(link) }
        }

        for lineIndex in sourceLines.indices {
            let sourceLine = sourceLines[lineIndex]
            let line: U16 = knownLines != nil && first && sourceLine.first == C.bom ? sourceLine.dropFirst() : sourceLine
            let chars = lineStarts[lineIndex] - lineStarts[chunkStartLine]
            let blank = MD.isBlank(line)
            let whitespace = MD.leadingWS(line)
            let indent = MD.column(line, upTo: whitespace)
            let afterEmptyListItem = emptyListItem && !blank && indent < (nestedListIndents.last ?? listContentIndent)
            if emptyListItem {
                let itemIndent = nestedListIndents.last ?? listContentIndent
                if blank || indent < itemIndent {
                    if !nestedListIndents.isEmpty { nestedListIndents.removeLast() } else { listContentIndent = infinity }
                }
                emptyListItem = false
            }
            let continued: U16 = line.upTo(whitespace).contains(C.tab)
                ? (Array(repeating: C.sp, count: indent) + Array(line.from(whitespace)))[...] : line
            if closes != nil, blockIndent > 0, !blank, indent < blockIndent {
                closes = nil
                displayMathStart = -1
                blockIndent = 0
                afterHeading = true
                resetFlow(lineIndex)
            }
            let dedented = indent < listContentIndent
            var handledAsFootnote = false
            var skippedContainedFootnote = false
            var interruptedFootnote = false
            var closedBlock = false
            var plainProse = false
            var closedQuoteLeaf = false
            var quotedTextDepth = 0
            var quotedList = false
            var quotedDefinition = false
            var setextHeading = false

            // A block at the margin after a blank line closes every quote and list.
            if lineIndex > 0, MD.isBlank(sourceLines[lineIndex - 1]), MD.startsAtMargin(line), MD.containerMarkers(line) == nil {
                containerBoundary = lineIndex
                closedListFenceIndent = 0
            } else if closedListFenceIndent > 0, !blank, indent < closedListFenceIndent {
                // An outdented block has left the item; a closed fence leaves no paragraph to continue lazily.
                containerBoundary = lineIndex
                closedListFenceIndent = 0
            }
            shareContainedLinkAt(lineIndex, closes == nil && lineIndex > definitionEnd)

            if let closer = closes {
                // After a blank line the lines are separate blocks (code, lists), not one paragraph.
                if blank { displayMathStart = -1 }
                var closed: Bool
                if case .frontmatter = closer {
                    openedStandaloneBlock = MD.frontmatterClose(continued)
                    closed = openedStandaloneBlock
                } else {
                    closed = closer.closes(continued)
                }
                if closed {
                    if displayMathStart >= 0, isBodyLine != nil, MD.inlineMathClose(continued) {
                        for i in displayMathStart...lineIndex where !MD.isBlank(sourceLines[i]) {
                            isBodyLine![i] = MD.atx(sourceLines[i]) ? 2 : 1
                        }
                    }
                    // A fence closed inside a list item leaves the item open.
                    let itemIndent = blockIndent
                    closes = nil
                    displayMathStart = -1
                    blockIndent = 0
                    closedBlock = true
                    resetFlow(lineIndex + 1, itemIndent == 0)
                    if itemIndent > 0 { closedListFenceIndent = itemIndent }
                } else if knownLines != nil, !ambiguousHtml, openWrappers == 0, closer.isNever, dedented, !blank {
                    knownLines![lineIndex + 1] = .indentedCode
                }
            } else if first, MD.frontmatterOpen(line),
                      sourceLines.dropFirst().prefix(frontmatterMaxLines).contains(where: MD.frontmatterClose) {
                closes = .frontmatter
            } else if lineIndex > definitionEnd {
                if inFootnoteDef, containedFootnoteEnd >= 0 {
                    if lineIndex <= containedFootnoteEnd {
                        activeFootnoteLines?.append(Array(line))
                        handledAsFootnote = true
                    } else {
                        finishFootnoteDef()
                        containedFootnoteEnd = -1
                    }
                } else if inFootnoteDef {
                    if blank {
                        pendingFootnoteBlanks.append(Array(line))
                        handledAsFootnote = true
                    } else if !pendingFootnoteBlanks.isEmpty {
                        if MD.indentedCode(line) {
                            activeFootnoteLines?.append(contentsOf: pendingFootnoteBlanks + [Array(line)])
                            pendingFootnoteBlanks = []
                            footnoteParagraphOpen = opensFootnoteParagraph(line, math)
                            handledAsFootnote = true
                        } else {
                            finishFootnoteDef()
                            afterBlankLine = true
                        }
                    } else if MD.indentedCode(line) {
                        activeFootnoteLines?.append(Array(line))
                        footnoteParagraphOpen = opensFootnoteParagraph(line, math)
                        handledAsFootnote = true
                    } else if !interruptsFootnoteDefinition(line, math, footnoteParagraphOpen) {
                        activeFootnoteLines?.append(Array(line))
                        handledAsFootnote = true
                    } else {
                        finishFootnoteDef()
                        interruptedFootnote = true
                    }
                }

                if !handledAsFootnote {
                    if chars >= wrappedMaxChars { openWrappers = 0 }
                    let startsDedentedBlock = dedented && !blank && (first || afterBlankLine || afterHeading || afterClosedBlock)
                    // Outside an open container, four columns at a block boundary start indented code.
                    if knownLines != nil, !ambiguousHtml, openWrappers == 0, indent >= 4, !blank,
                       startsDedentedBlock || knownLines![lineIndex] == .indentedCode {
                        knownLines![lineIndex + 1] = .indentedCode
                    }
                    let cutPoint = !ambiguousHtml && chars >= targetChars
                        && ((line.first == C.hash && MD.atx(line))
                            || (afterBlankLine && MD.blockStart(line) && !MD.listItemStart(line) && MD.listItem(line) == nil)
                            || (knownLines != nil && chars > 0 && startsDedentedBlock))
                    if cutPoint, openWrappers == 0 { flush(lineIndex) } else if cutPoint { heldCut = lineIndex }

                    if isBodyLine != nil, !blank {
                        if !(inList ? MD.bodyCodeIndent(line) : MD.indentedCode(line)) {
                            inIndentedCode = false
                            inList = MD.listItemStart(line) || (inList && !afterBlankLine)
                        } else if !inList, first || afterBlankLine || afterHeading {
                            inIndentedCode = true
                        }
                    }

                    let mayStartFootnote = mayHaveFootnotes && MD.contains(line, [C.lbr, C.caret])
                    let containerMarkers = mayStartFootnote ? MD.containerMarkers(line) : nil
                    var fnMatch: (label: Range<Int>, end: Int, base: Int)? = mayStartFootnote ? MD.footnoteStart(line).map { ($0.label, $0.end, 0) } : nil
                    // A definition indented past three spaces can still open at a wide list item's content column.
                    let listedFootnote = mayStartFootnote && fnMatch == nil && containerMarkers == nil && !dedented
                        && MD.footnoteStart(line.from(whitespace)) != nil
                    let containedStart = containerMarkers ?? (listedFootnote ? whitespace : -1)
                    var footnoteLine: [UInt16] = Array(line)
                    var footnoteOffset = lineStarts[lineIndex]
                    if containedStart >= 0, MD.footnoteStart(line.from(containedStart)) != nil {
                        if lineIndex > containedFootnotesParsedThrough {
                            // Parse this container's lines once; past the cap its definitions stay local.
                            let (end, capped) = containerEnd(lineIndex, lineIndex)
                            func charsFrom(_ from: Int) -> Int { endOf(end - 1) - lineStarts[from] }
                            // The container may continue lines above it, but a long paragraph above cannot be inside it.
                            var start = flowStart
                            if listedFootnote {
                                // The flow restarts after blank lines, so walk back to the item's own lines.
                                start = lineIndex
                                while start > 0, Self.itemLine(sourceLines[start - 1]), charsFrom(start - 1) <= footnotesMaxChars { start -= 1 }
                            } else if charsFrom(start) > footnotesMaxChars {
                                start = lineIndex
                                while start > flowStart, MD.containerMarkers(sourceLines[start - 1]) != nil { start -= 1 }
                            }
                            containedFootnotesSkipped = capped || charsFrom(start) > footnotesMaxChars
                            containedFootnotes = containedFootnotesSkipped ? [:] : readContainedFootnotes(Array(sourceLines[start..<end]), start)
                            containedFootnotesParsedThrough = end - 1
                        }
                        if let containedEnd = containedFootnotes[lineIndex], let match = MD.footnoteStart(line.from(containedStart)) {
                            fnMatch = (match.label, match.end, containedStart)
                            containedFootnoteEnd = containedEnd
                            // Rebuild the item around the definition so its later lines keep their meaning.
                            // The definition goes on the line after an empty item so its extra indent survives.
                            if listedFootnote {
                                let itemColumn = nestedListIndents.last { $0 <= indent }
                                let opener = Array((emptyListItemOpener(max(itemColumn ?? listContentIndent, indent - 3)) + "\n").utf16)
                                footnoteLine = opener + Array(repeating: C.sp, count: indent) + Array(line.from(whitespace))
                                // Shift the span so offsets past the rebuilt indent still map to the file.
                                footnoteOffset -= opener.count + indent - whitespace
                            }
                        }
                        skippedContainedFootnote = containedFootnotesSkipped
                    }
                    if let fn = fnMatch {
                        let labelRange = (line.startIndex + fn.base + fn.label.lowerBound)..<(line.startIndex + fn.base + fn.label.upperBound)
                        let label = line[labelRange].string
                        let key = footnoteLabelKey(label)
                        inFootnoteDef = true
                        footnoteParagraphOpen = opensFootnoteParagraph(line.from(fn.base + fn.end), math)
                        if seenFootnoteKeys.insert(key).inserted {
                            activeFootnoteLabel = label
                            activeFootnoteLines = [footnoteLine]
                            activeFootnoteOffset = footnoteOffset
                        } else {
                            activeFootnoteLabel = nil
                            activeFootnoteLines = nil
                        }
                        pendingFootnoteBlanks = []
                        if dedented {
                            listContentIndent = infinity
                            nestedListIndents = []
                        }
                        paragraphOpen = false
                        afterQuote = false
                        openedStandaloneBlock = false
                        handledAsFootnote = true
                    } else {
                        let afterStandaloneBlock = afterHeading && openedStandaloneBlock && dedented
                        let thematicBreak = MD.thematic(line)
                        // Find the item this line can continue without dropping deeper items on lazy prose.
                        var survivingItems = dedented ? 0 : nestedListIndents.count
                        var lo = 0
                        while lo < survivingItems {
                            let middle = (lo + survivingItems) / 2
                            if nestedListIndents[middle] <= indent { lo = middle + 1 } else { survivingItems = middle }
                        }
                        let contentColumn = dedented ? 0 : (survivingItems > 0 ? nestedListIndents[survivingItems - 1] : listContentIndent)
                        let canStartBlock = indent - contentColumn <= 3
                        let content: U16 = canStartBlock ? line.from(whitespace) : line.upTo(0)
                        let staysInContainer = listContentIndent == infinity || (!dedented && survivingItems == nestedListIndents.count)
                        let startsTable = !(inTable || afterQuote) && paragraphOpen && staysInContainer && previousIndent - contentColumn <= 3
                            && (content.contains(C.pipe) || content.contains(C.colon)) && MD.tableDelimiter(content)
                            && splitTableCells(sourceLines[lineIndex - 1], math).count == splitTableCells(content, math).count
                        let continuesTable = paragraphOpen && staysInContainer && (inTable || startsTable)
                        // An underline below a table row or a list item's lazy continuation is just text.
                        setextHeading = !ambiguousHtml && paragraphOpen && !continuesTable && !afterQuote && listContentIndent == infinity
                            && MD.setext(line)
                        let item = thematicBreak ? nil : MD.listItem(content)
                        var itemContent: U16 = item.map { content.from($0.end) } ?? content.upTo(0)
                        let itemIsEmpty = MD.isBlank(itemContent)
                        let markerIsOne: Bool = {
                            guard let item else { return false }
                            let k = MD.indent3(content) ?? 0
                            return item.markerEnd - k == 2 && content.at(k) == 49
                        }()
                        let markerIsDigit = item.map { _ in MD.isDigit(content.at(MD.indent3(content) ?? 0)) } ?? false
                        let opensItem = item != nil
                            && (!paragraphOpen || (dedented && listContentIndent != infinity) || survivingItems < nestedListIndents.count
                                || (afterQuote && !MD.blockQuote(line)) || (!itemIsEmpty && (!markerIsDigit || markerIsOne)))
                        if survivingItems < nestedListIndents.count, !blank,
                           opensItem || !paragraphOpen || afterBlankLine || opensNonParagraph(content, math) {
                            // Lazy paragraph continuation can be outdented without ending the nested item.
                            nestedListIndents.removeSubrange(survivingItems...)
                        }
                        var startsIndentedCode = false
                        var itemFenceIndent = 0
                        if let item, opensItem {
                            let interruptsProse = paragraphOpen && listContentIndent == infinity
                            let k = MD.indent3(content) ?? 0
                            let markerEnd = indent + (item.markerEnd - k) + k
                            let paddedColumn = MD.column(content.from(item.markerEnd), upTo: item.end - item.markerEnd, from: markerEnd)
                            emptyListItem = itemIsEmpty
                            // Empty items and items starting with indented code use one column of padding.
                            startsIndentedCode = paddedColumn - markerEnd > 4
                            let itemIndent = itemIsEmpty || startsIndentedCode ? markerEnd + 1 : paddedColumn
                            if dedented { listContentIndent = itemIndent } else { nestedListIndents.append(itemIndent) }
                            if !startsIndentedCode {
                                itemFenceIndent = paddedColumn
                                var nestedMarkerEnd = 0
                                var nestedMarkerColumn = 0
                                // Further markers on an item's first line open nested items that start on the same line.
                                while let m = MD.marker(itemContent, nestedMarkerEnd) {
                                    let pad = MD.skipWS(itemContent, m)
                                    guard pad > m || MD.eol(itemContent, m) else { break }
                                    // A trailing empty marker stays as paragraph text when the list interrupts prose.
                                    if interruptsProse, MD.isBlank(itemContent.from(pad)) { break }
                                    nestedMarkerColumn = itemFenceIndent + (m - nestedMarkerEnd)
                                    itemFenceIndent = MD.column(itemContent.from(m), upTo: pad - m, from: nestedMarkerColumn)
                                    nestedListIndents.append(itemFenceIndent)
                                    nestedMarkerEnd = pad
                                    if pad == m { break }
                                }
                                itemContent = itemContent.from(nestedMarkerEnd)
                                if nestedMarkerEnd > 0, MD.isBlank(itemContent) {
                                    emptyListItem = true
                                    nestedListIndents[nestedListIndents.count - 1] = nestedMarkerColumn + 1
                                }
                            }
                        } else if dedented, !blank, !paragraphOpen || afterBlankLine || afterStandaloneBlock || opensNonParagraph(line, math) {
                            // Dedented prose can still be a lazy continuation until a block boundary.
                            listContentIndent = infinity
                            nestedListIndents = []
                        }
                        let fenceIndent = itemFenceIndent > 0 ? itemFenceIndent : (contentColumn == infinity ? 0 : contentColumn)
                        let fenceContent: U16 = itemFenceIndent > 0 ? itemContent : indent >= fenceIndent ? continued.from(fenceIndent) : continued.upTo(0)
                        var listCloser: Closer?
                        if fenceIndent > 0, MD.fenceOpen(fenceContent) != nil || MD.Span.text.contains(where: { $0.open(fenceContent) != nil }),
                           case .open(let inner) = blockCloser(fenceContent, math) {
                            listCloser = inner
                        }
                        let indentedCode = !canStartBlock && !blank
                            && (continuesTable || (!paragraphOpen && (contentColumn > 0 || first || afterBlankLine || afterHeading || afterClosedBlock)))
                        // Indented code has no closing marker. Reprocess the first dedented line outside it.
                        blockIndent = indentedCode ? contentColumn + 4 : listCloser != nil ? fenceIndent : 0
                        let opened: Opened = indentedCode ? .open(.never)
                            : listCloser.map { .open(.list(fenceIndent, $0)) } ?? blockCloser(line, math)
                        openedStandaloneBlock = listCloser != nil || (MD.fenceOpen(line) != nil && (dedented || Self.nearFence(line)))
                            || MD.Span.text.contains { $0.open(line) != nil }
                        switch opened {
                        case .open(let c): closes = c
                        default: closes = nil
                        }
                        displayMathStart = !indentedCode && listCloser == nil && closes != nil && MD.displayMath(line) ? lineIndex : -1
                        if case .closesHere = opened { closedBlock = true } else { closedBlock = false }
                        let closerIsNull: Bool = { if case .closesHere = opened { return true }; return false }()
                        let closerIsUndefined: Bool = { if case .none = opened { return true }; return false }()
                        if closerIsNull || setextHeading || MD.atx(line) || MD.thematic(line) {
                            resetFlow(lineIndex + 1)
                        } else if closerIsUndefined, MD.htmlStandalone(line) {
                            // Type-7 HTML cannot interrupt prose. Keep ambiguous tags beyond the parse
                            // budget with their following lines, as a cut could expose literal HTML as Markdown.
                            if htmlStarts == nil, lineIndex > flowStart {
                                var end = flowStart
                                var flowChars = 0
                                let maxChars = min(htmlFlowMaxChars, parseBudget)
                                while end < sourceLines.count {
                                    let next = sourceLines[end]
                                    flowChars += next.count + 1
                                    if flowChars > maxChars || MD.isBlank(next) { break }
                                    // Include the boundary line, which can end a lazy container continuation.
                                    if MD.atx(next) || MD.thematic(next) {
                                        end += 1; break
                                    }
                                    if case .none = blockCloser(next, math) {} else { end += 1; break }
                                    end += 1
                                }
                                parsedThrough = end
                                htmlStarts = []
                                flowDefinitions = []
                                if lineIndex < end {
                                    let flowLines = Array(sourceLines[flowStart..<end])
                                    parseBudget -= flowLines.reduce(-1) { $0 + $1.count + 1 }
                                    // Quoted display math can end before a raw HTML line that plain Remark reads as lazy text.
                                    let flow = MarkdownBlockScan.scan(flowLines, math: mathHtmlBlocks && math)
                                    for leaf in flow.leaves where leaf.kind == .html && leaf.topLevel { htmlStarts!.insert(flowStart + leaf.first) }
                                    for d in flow.definitions { flowDefinitions!.insert(flowStart + d.first) }
                                }
                            }
                            if lineIndex == flowStart || htmlStarts?.contains(lineIndex) == true {
                                closes = .blank
                            } else if lineIndex >= parsedThrough {
                                ambiguousHtml = true
                            }
                        }
                        if knownLines != nil, !ambiguousHtml, openWrappers == 0, dedented, closes == nil {
                            // An ordered list can interrupt a paragraph only when it starts at 1.
                            if afterPlainProse, item != nil, !opensItem { knownLines![lineIndex + 1] = .paragraph }
                            if afterPlainProse, MD.setext(line, equalsOnly: true) { closedBlock = true }
                            plainProse = item == nil && (startsDedentedBlock || afterPlainProse) && MD.plainProse(line)
                        }
                        var isDefinition = false
                        // A definition cannot interrupt a paragraph, so it follows a blank line, a heading,
                        // a closing code fence or frontmatter, or another definition.
                        if !ambiguousHtml, first || afterEmptyListItem || flowDefinitions?.contains(lineIndex) == true || afterBlankLine
                            || lineIndex == definitionEnd + 1 || afterHeading || (afterClosedQuoteLeaf && !MD.blockQuote(line)) || interruptedFootnote {
                            var definition = pendingDefinitions?[lineIndex]
                            if definition == nil, definitionChars < definitionsMaxChars, definitionLabel(sourceLines, lineIndex) != nil {
                                pendingDefinitions = readLinkDefinitions(sourceLines, lineIndex, math && mathHtmlBlocks)
                                definition = pendingDefinitions?[lineIndex]
                            }
                            if let definition {
                                isDefinition = true
                                definitionEnd = definition.end
                                shareDefinition(definition)
                            }
                        }
                        let openedItem = item != nil && opensItem
                        paragraphOpen = !blank && !isDefinition && !setextHeading
                            && !(paragraphOpen && !dedented && MD.setext(content))
                            && closes == nil && (canStartBlock || paragraphOpen)
                            && (openedItem
                                ? !MD.isBlank(itemContent) && !startsIndentedCode && !opensNonParagraph(itemContent, math)
                                : !opensNonParagraph(line, math))
                        inTable = continuesTable && paragraphOpen && item == nil
                        // Later `>` lines continue the quote's paragraph; only the first one interrupts.
                        let opensQuote = MD.blockQuote(line) && !afterQuote
                        afterQuote = MD.blockQuote(line) || (afterQuote && paragraphOpen && !openedItem)
                        let quoted = MD.quoteMarkers(line)
                        let quotedContent: U16 = quoted.map { line.from($0) } ?? line.upTo(0)
                        let depth = quoted.map { q in line.upTo(q).reduce(1) { $1 == C.gt ? $0 + 1 : $0 } } ?? 0
                        let inQuotedFence = quotedFence?.depth == depth
                        if let fence = quotedFence, fence.depth == depth {
                            if let closer = MD.quotedFenceClose(quotedContent), closer.0 == fence.marker, closer.1 >= fence.length {
                                quotedFence = nil
                            }
                        } else if quoted == nil {
                            quotedFence = nil
                            quotedMath = false
                        } else {
                            quotedFence = MD.fenceOpen(quotedContent).map { ($0.marker, $0.length, depth) }
                            quotedMath = quotedMath || (math && MD.displayMath(quotedContent))
                        }
                        let quotedProse = quoted != nil && !inQuotedFence && !quotedMath && !MD.isBlank(quotedContent)
                        closedQuoteLeaf = quoted != nil && !quotedMath
                            && (MD.atx(quotedContent) || MD.thematic(quotedContent) || MD.fenceOpen(quotedContent) != nil
                                || (quotedProse && depth == afterQuotedTextDepth && MD.setext(quotedContent)))
                        let lazyQuoteLine = quoted == nil && afterQuote && !blank && MD.listItem(line) == nil && !opensNonParagraph(line, math)
                        quotedList = quoted == nil ? lazyQuoteLine && afterQuotedList : afterQuotedList || MD.listItem(quotedContent) != nil
                        let quotedParagraphLine = quotedProse && !closedQuoteLeaf && !quotedList
                            && (depth == afterQuotedTextDepth || !MD.indentedCode(quotedContent)) && !opensNonParagraph(quotedContent, math)
                        quotedDefinition = (quotedParagraphLine
                            && (afterQuotedDefinition || (depth != afterQuotedTextDepth && MD.linkDefinitionStart(quotedContent))))
                            || (lazyQuoteLine && afterQuotedDefinition)
                        if quotedParagraphLine, !quotedDefinition {
                            quotedTextDepth = depth
                        } else if lazyQuoteLine {
                            quotedTextDepth = afterQuotedTextDepth
                        }
                        let containedFootnote = listContentIndent != infinity && indent >= listContentIndent
                            && MD.footnoteStart(continued.from(listContentIndent)) != nil
                        if isBodyLine != nil, closes == nil, !inIndentedCode, !isDefinition, !containedFootnote, !skippedContainedFootnote,
                           !blank, !MD.quotedBlank(line), !isSpanningBlockOpen(line, math) || MD.inlineMathLine(line) {
                            isBodyLine![lineIndex] = MD.atx(line) || thematicBreak || setextHeading ? 2 : openedItem || opensQuote ? 3 : 1
                            if startsTable, isBodyLine![lineIndex - 1] == 1 { isBodyLine![lineIndex - 1] = 4 }
                            if inTable, lineIndex > 0, isBodyLine![lineIndex - 1] == 4 { isBodyLine![lineIndex] = 4 }
                        }
                    }
                }
            }

            if closes?.isBlank == true { openWrappers = max(0, openWrappers + MD.openedWrappers(line)) }
            first = false
            // A piece too large to render goes back to the last cut a wrapper held.
            if heldCut > chunkStartLine, lineStarts[lineIndex] + line.count - lineStarts[chunkStartLine] > largeChunkMaxChars {
                flush(heldCut)
                openWrappers = 0
            }
            afterBlankLine = blank
            afterClosedBlock = closedBlock
            afterPlainProse = plainProse
            previousIndent = indent
            if afterBlankLine {
                ambiguousHtml = false
                quotedFence = nil
                quotedMath = false
                resetFlow(lineIndex + 1, false)
            }
            afterClosedQuoteLeaf = closedQuoteLeaf
            afterQuotedTextDepth = quotedTextDepth
            afterQuotedList = quotedList
            afterQuotedDefinition = quotedDefinition
            afterHeading = !handledAsFootnote && closes == nil
                && (openedStandaloneBlock || setextHeading || MD.atx(line) || MD.thematic(line))
        }
        if inFootnoteDef { finishFootnoteDef() }
        flush(sourceLines.count)

        var footnotes: Footnotes?
        if let isBodyLine, !footnoteCapExceeded, chunks.count > 1, !capturedFootnoteKeys.isEmpty {
            var anyRef = false
            let chunkRefs: [[String]] = chunkLineRanges.enumerated().map { index, range in
                // Oversized pieces display as source, so their references have no anchors.
                if chunks[index].text.utf16.count > largeChunkMaxChars { return [] }
                var refs: [String] = []
                var block: [UInt16] = []
                var blockLines = 0
                func flushBlock() {
                    guard blockLines > 0 else { return }
                    refs += extractFootnoteRefs(block[...], capturedFootnoteKeys, math)
                    block = []; blockLines = 0
                }
                var tableColumns = 0
                for i in range.0..<range.1 {
                    if isBodyLine[i] == 4 {
                        flushBlock()
                        let cells = splitTableCells(sourceLines[i], math)
                        if i == range.0 || isBodyLine[i - 1] != 4 { tableColumns = cells.count }
                        for cell in cells.prefix(tableColumns) { refs += extractFootnoteRefs(cell, capturedFootnoteKeys, math, tableCell: true) }
                        continue
                    }
                    // Headings and breaks stand alone; a list item or quote ends the paragraph before it
                    // but its own text can run on, so code spans cannot pair across these boundaries.
                    if isBodyLine[i] == 2 || isBodyLine[i] == 3 { flushBlock() }
                    if isBodyLine[i] != 0 {
                        if blockLines > 0 { block.append(C.lf) }
                        block += sourceLines[i]; blockLines += 1
                    }
                    if isBodyLine[i] == 0 || isBodyLine[i] == 2 { flushBlock() }
                }
                flushBlock()
                if !refs.isEmpty { anyRef = true }
                return refs
            }
            if anyRef {
                footnotes = Footnotes(stubs: capturedFootnoteLabels.map { "[^\($0)]: ." }.joined(separator: "\n"),
                                      definitions: footnoteDefs.joined(separator: "\n\n"), definitionSpans: footnoteDefSpans, chunkRefs: chunkRefs)
            }
        }
        return Split(chunks: chunks, definitions: definitions.joined(separator: "\n"), footnotes: footnotes)
    }

    /// `/^(?:[ \t]|\r?$)|^ {0,3}(?:[-*+]|\d{1,9}[.)])[ \t]/`: a line a list item's own lines can hold.
    private static func itemLine(_ s: U16) -> Bool {
        if MD.isWS(s.at(0)) || MD.eol(s, 0) { return true }
        guard let k = MD.indent3(s), let m = MD.marker(s, k) else { return false }
        return MD.isWS(s.at(m))
    }
    /// `/^ ?[`~]/`.
    private static func nearFence(_ s: U16) -> Bool {
        let c = s.at(0) == C.sp ? s.at(1) : s.at(0)
        return c == C.tick || c == C.tilde
    }

    // MARK: Pieces

    static func join(_ chunks: [Chunk]) -> String {
        chunks.enumerated().map { $0.offset + 1 < chunks.count ? $0.element.text + ($0.element.separator ?? "\n") : $0.element.text }.joined()
    }

    /// `withMarkdownDefinitions`: the shared definitions go first, so the document's first definition of a label wins
    /// over a later one in this piece. Source offsets shift by the prefix length.
    static func withDefinitions(_ text: String, _ definitions: String) -> String {
        guard !definitions.isEmpty else { return text }
        let masked = MarkdownFrontmatter.mask(text)
        return masked.hasPrefix("\u{FEFF}") ? "\u{FEFF}" + definitions + "\n\n" + masked.dropFirst() : definitions + "\n\n" + masked
    }

    /// `prepareMarkdownChunk`: with stub definitions and prior references, so footnote numbers and back link ids match
    /// the whole document.
    static func prepare(_ chunkText: String, _ chunkIndex: Int, _ definitions: String, _ footnotes: Footnotes?) -> Prepared {
        let shift = definitions.isEmpty ? 0 : definitions.utf16.count + 2
        guard let footnotes else { return Prepared(text: withDefinitions(chunkText, definitions), offsetShift: shift) }
        guard chunkIndex < footnotes.chunkRefs.count, !footnotes.chunkRefs[chunkIndex].isEmpty else {
            return Prepared(text: withDefinitions(chunkText, definitions), offsetShift: shift, footnotesMode: .omit)
        }
        let priorRefs = footnotes.chunkRefs.prefix(chunkIndex).flatMap { $0 }
        var parts: [String] = []
        if !definitions.isEmpty { parts.append(definitions) }
        parts.append(footnotes.stubs)
        // An HTML comment closes the last stub footnote so a piece starting with indented code cannot continue it.
        parts.append(priorRefs.isEmpty ? "<!-- -->" : priorRefs.map { "[^\($0)]" }.joined(separator: " "))
        let prefix = parts.joined(separator: "\n\n")
        return Prepared(text: withDefinitions(chunkText, prefix), offsetShift: prefix.utf16.count + 2,
                        footnotesMode: priorRefs.isEmpty ? .omit : .omitSeeded)
    }

    /// `buildMarkdownFootnotesSection`: the source of the one trailing footnotes section of a split document, and a map
    /// from an offset in it to the file (nil outside the definitions).
    static func footnotesSection(_ definitions: String, _ footnotes: Footnotes?) -> (text: String, fileOffset: (Int) -> Int?)? {
        guard let footnotes, !footnotes.definitions.isEmpty else { return nil }
        let allRefs = footnotes.chunkRefs.flatMap { $0 }
        guard !allRefs.isEmpty else { return nil }
        var parts: [String] = []
        if !definitions.isEmpty { parts.append(definitions) }
        parts.append(allRefs.map { "[^\($0)]" }.joined(separator: " "))
        parts.append(footnotes.definitions)
        let text = parts.joined(separator: "\n\n")
        let base = text.utf16.count - footnotes.definitions.utf16.count
        let spans = footnotes.definitionSpans
        return (text, { offset in
            var start = base
            for span in spans {
                if offset < start { return nil }
                if offset < start + span[1] { return span[0] + offset - start }
                start += span[1] + 2
            }
            return nil
        })
    }

    /// `findFootnoteRefChunkIndex`: the piece of a back link (`fnref-<number>` or `fnref-<number>-<occurrence>`).
    static func footnoteRefChunk(_ footnotes: Footnotes, number: Int, occurrence: Int) -> Int? {
        guard number >= 1, occurrence >= 1 else { return nil }
        var numberByKey: [String: Int] = [:], countByNumber: [Int: Int] = [:]
        var next = 1
        for (index, refs) in footnotes.chunkRefs.enumerated() {
            for label in refs {
                let key = footnoteLabelKey(label)
                let num = numberByKey[key] ?? next
                if numberByKey[key] == nil { numberByKey[key] = num; next += 1 }
                let occ = (countByNumber[num] ?? 0) + 1
                countByNumber[num] = occ
                if num == number, occ == occurrence { return index }
            }
        }
        return nil
    }
}
