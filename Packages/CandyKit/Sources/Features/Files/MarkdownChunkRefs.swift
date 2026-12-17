import Foundation

/// The inline half of markdownChunks.ts (6360): which footnote references a piece's prose holds, skipping escapes,
/// code spans, inline math, raw HTML, link destinations and autolinks, and how a table row splits into cells.
/// Every scan moves forward; failed openers are remembered so a row of unclosed `$` or `` ` `` stays linear.
extension MarkdownChunks {
    struct TexState { var parenFailedUntil = 0; var bracketFailedUntil = 0 }

    static func isDollarMathCloser(_ before: UInt16?, _ after: UInt16?, _ openWhitespace: Bool) -> Bool {
        if before == C.cr || before == C.lf { return false }
        if MD.isDigit(after) { return false }
        if before == C.comma, !openWhitespace, let after, !MD.u(" \t\r\n.,;:)]}").contains(after) { return false }
        let closeWhitespace = before == C.sp || before == C.tab || (before == C.comma && openWhitespace)
        return openWhitespace == closeWhitespace
    }

    static func matchTexMathEnd(_ text: U16, _ start: Int, _ next: UInt16, _ state: inout TexState) -> Int? {
        if next == C.lparen ? start < state.parenFailedUntil : start < state.bracketFailedUntil { return nil }
        let closeChar = next == C.lparen ? C.rparen : C.rbr
        var j = start + 2
        while j < text.count {
            let c = text.at(j)
            if c == C.tick { break }
            if c == C.bs {
                if text.at(j + 1) == closeChar { return j + 1 }
                if text.at(j + 1) == C.bs { j += 1 }
            }
            j += 1
        }
        if next == C.lparen { state.parenFailedUntil = j } else { state.bracketFailedUntil = j }
        return nil
    }

    static func matchTableDollarMathEnd(_ text: U16, _ start: Int, _ run: Int, _ unclosed: inout Set<Int>) -> Int? {
        if unclosed.contains(run) { return nil }
        guard let next = text.at(start + run) else { return nil }
        let openWhitespace = next == C.sp || next == C.tab || next == C.comma
        if run == 1, openWhitespace { return nil }
        var j = start + run
        while j < text.count {
            let c = text.at(j)
            if c == C.tick || MD.hasPrefix(text, j, [C.colon, C.slash, C.slash]) { return nil }
            if c == C.bs, text.at(j + 1) == C.bs || text.at(j + 1) == C.dollar { j += 2; continue }
            if c == C.dollar {
                let endRun = MD.run(text, j, C.dollar)
                if endRun == run { return isDollarMathCloser(text.at(j - 1), text.at(j + endRun), openWhitespace) ? j + endRun - 1 : nil }
                j += endRun - 1
            }
            j += 1
        }
        unclosed.insert(run)
        return nil
    }

    static func tableLinkResourceEnd(_ text: U16, _ parenStart: Int, _ lastCloseParen: Int) -> Int? {
        var j = parenStart + 1
        while MD.isWS(text.at(j)) { j += 1 }
        if text.at(j) == C.rparen { return j }
        if j > lastCloseParen { return nil }
        if text.at(j) == C.lt {
            j += 1
            while j < text.count, text.at(j) != C.gt {
                if text.at(j) == C.lt { return nil }
                if text.at(j) == C.bs { j += 1 }
                j += 1
            }
            guard text.at(j) == C.gt else { return nil }
            j += 1
        } else {
            var parens = 0
            while j < text.count {
                let c = text.at(j)!
                if c == C.bs { j += 2; continue }
                if c == C.lparen { parens += 1; if parens > 32 { return nil }; j += 1; continue }
                if c == C.rparen { if parens == 0 { break }; parens -= 1; j += 1; continue }
                if c == C.sp || c == C.tab { break }
                if c < C.sp { return nil }
                j += 1
            }
            if parens != 0 { return nil }
        }
        let spaceStart = j
        while MD.isWS(text.at(j)) { j += 1 }
        if text.at(j) == C.rparen { return j }
        if j == spaceStart { return nil }
        guard let quote = text.at(j), quote == C.quote || quote == C.apos || quote == C.lparen else { return nil }
        let closeQuote = quote == C.lparen ? C.rparen : quote
        j += 1
        while j < text.count, text.at(j) != closeQuote {
            if text.at(j) == C.bs { j += 1 } else if quote == C.lparen, text.at(j) == C.lparen { return nil }
            j += 1
        }
        guard text.at(j) == closeQuote else { return nil }
        j += 1
        while MD.isWS(text.at(j)) { j += 1 }
        return text.at(j) == C.rparen ? j : nil
    }

    /// Ranges on a table row where inline parsing (code, link resources, autolinks, raw HTML) suppresses math.
    static func tableRowLiteralRanges(_ text: U16) -> [(Int, Int)] {
        var ranges: [(Int, Int)] = []
        var unclosedBackticks = Set<Int>()
        var unclosedDollars = Set<Int>()
        var tex = TexState()
        let lastCloseParen = MD.lastIndex(text, C.rparen)
        let lastCloseAngle = MD.lastIndex(text, C.gt)
        var nextGT = -1
        var openBrackets = 0
        var unclosedComment = false, unclosedPi = false, unclosedCdata = false
        // The next run of each width after a failed search, so later runs of that width skip the rescan.
        var i = 0
        while i < text.count {
            let ch = text.at(i)!
            if ch == C.bs {
                if let next = text.at(i + 1), next == C.lparen || next == C.lbr, let closed = matchTexMathEnd(text, i, next, &tex) {
                    i = closed + 1; continue
                }
                i += 2; continue
            }
            if ch == C.dollar {
                let run = MD.run(text, i, C.dollar)
                if let closed = matchTableDollarMathEnd(text, i, run, &unclosedDollars) { i = closed + 1 } else { i += run }
                continue
            }
            if ch == C.tick {
                let ticks = MD.run(text, i, C.tick)
                if !unclosedBackticks.contains(ticks) {
                    var j = i + ticks
                    var closed: Int?
                    while j < text.count {
                        if text.at(j) == C.tick {
                            let run = MD.run(text, j, C.tick)
                            if run == ticks { closed = j + run; break }
                            j += run
                            continue
                        }
                        j += 1
                    }
                    if let closed { ranges.append((i, closed)); i = closed; continue }
                    unclosedBackticks.insert(ticks)
                }
                i += ticks; continue
            }
            if ch == C.lt {
                var end: Int?
                if MD.hasPrefix(text, i, MD.u("<!--")) {
                    if !unclosedComment {
                        if let close = MD.indexOf(text, MD.u("-->"), from: i + 2) { end = close + 3 } else { unclosedComment = true }
                    }
                } else if MD.hasPrefix(text, i, MD.u("<?")) {
                    if !unclosedPi {
                        if let close = MD.indexOf(text, MD.u("?>"), from: i + 2) { end = close + 2 } else { unclosedPi = true }
                    }
                } else if MD.hasPrefix(text, i, MD.u("<![CDATA[")) {
                    if !unclosedCdata {
                        if let close = MD.indexOf(text, MD.u("]]>"), from: i + 9) { end = close + 3 } else { unclosedCdata = true }
                    }
                } else {
                    end = MD.uriAutolinkEnd(text, i) ?? MD.emailAutolinkEnd(text, i) ?? MD.htmlTagEnd(text, i, newlines: false)
                    if end == nil, i < lastCloseAngle { end = MD.declarationEnd(text, i, nextGT: &nextGT) }
                }
                if let end { ranges.append((i, end)); i = end; continue }
            }
            if ch == C.lbr {
                openBrackets += 1
            } else if ch == C.rbr, openBrackets > 0 {
                openBrackets -= 1
                if text.at(i + 1) == C.lparen, let end = tableLinkResourceEnd(text, i + 1, lastCloseParen) {
                    ranges.append((i + 1, end + 1))
                    i = end + 1
                    continue
                }
            }
            i += 1
        }
        return ranges
    }

    /// `splitTableCells`: a row's cells, with pipes inside math or escaped left alone.
    static func splitTableCells(_ line: U16, _ math: Bool) -> [U16] {
        var a = 0, b = line.count
        while MD.isWS(line.at(a)) { a += 1 }
        while b > a, let c = line.at(b - 1), c == C.sp || c == C.tab || c == C.cr { b -= 1 }
        let trimmed = line[(line.startIndex + a)..<(line.startIndex + b)]
        var cells: [U16]
        if trimmed.contains(C.bs) || (math && trimmed.contains(C.dollar)) {
            cells = scanTableCells(trimmed, math)
        } else {
            cells = trimmed.split(separator: C.pipe, omittingEmptySubsequences: false)
        }
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if cells.last?.isEmpty == true { cells.removeLast() }
        return cells
    }

    static func scanTableCells(_ trimmed: U16, _ math: Bool) -> [U16] {
        var cells: [U16] = []
        var cellStart = 0
        var unclosed = Set<Int>()
        var tex = TexState()
        var literal: [(Int, Int)]?
        var cursor = 0
        func inLiteral(_ pos: Int) -> Bool {
            if literal == nil { literal = tableRowLiteralRanges(trimmed) }
            while cursor < literal!.count, literal![cursor].1 <= pos { cursor += 1 }
            return cursor < literal!.count && literal![cursor].0 <= pos
        }
        var i = 0
        while i < trimmed.count {
            let ch = trimmed.at(i)!
            if ch == C.bs {
                if math, let next = trimmed.at(i + 1), next == C.lparen || next == C.lbr, !inLiteral(i),
                   let closed = matchTexMathEnd(trimmed, i, next, &tex) {
                    i = closed + 1; continue
                }
                i += 2; continue
            }
            if math, ch == C.dollar {
                let run = MD.run(trimmed, i, C.dollar)
                if !inLiteral(i), let closed = matchTableDollarMathEnd(trimmed, i, run, &unclosed) { i = closed + 1; continue }
                i += run; continue
            }
            if ch == C.pipe {
                cells.append(trimmed[(trimmed.startIndex + cellStart)..<(trimmed.startIndex + i)])
                cellStart = i + 1
            }
            i += 1
        }
        cells.append(trimmed.from(cellStart))
        return cells
    }

    /// The next `$` run of each width after each run, before a barrier: a failed closer can still open math.
    static func dollarMathClosers(_ text: U16, singleLine: Bool) -> [Int: Int] {
        var closers: [Int: Int] = [:], previous: [Int: Int] = [:]
        var i = 0
        while i < text.count {
            let c = text.at(i)!
            if c == C.dollar {
                let n = MD.run(text, i, C.dollar)
                if let p = previous[n] { closers[p] = i }
                previous[n] = i
                i += n
            } else if c == C.cr || c == C.lf {
                if singleLine { previous = [:] } else { previous[1] = nil }
                i += c == C.cr && text.at(i + 1) == C.lf ? 2 : 1
            } else if c == C.tick {
                previous = [:]; i += 1
            } else if c == C.colon, text.at(i + 1) == C.slash, text.at(i + 2) == C.slash {
                previous = [:]; i += 3
            } else if c == C.bs, let n = text.at(i + 1), n != C.cr, n != C.lf, n != C.tick, n != C.colon {
                i += 2
            } else {
                i += 1
            }
        }
        return closers
    }

    /// `extractFootnoteRefs`: references to `definedKeys` in body prose.
    static func extractFootnoteRefs(_ text: U16, _ definedKeys: Set<String>, _ math: Bool, tableCell: Bool = false) -> [String] {
        guard MD.contains(text, [C.lbr, C.caret]) else { return [] }
        var refs: [String] = []
        var closers: [Int: Int]?
        var tex = TexState()
        var unclosedHtml = Set<Int>()
        var lastCloseAngle: Int?
        var nextGT = -1
        var openBrackets = 0
        var scanLink: LinkDestinationScanner?
        let spans: [([UInt16], [UInt16])] = [(MD.u("<!--"), MD.u("-->")), (MD.u("<?"), MD.u("?>")), (MD.u("<![CDATA["), MD.u("]]>"))]
        var i = 0
        while i < text.count {
            let ch = text.at(i)!
            if ch == C.bs {
                if math, let next = text.at(i + 1), next == C.lparen || next == C.lbr, let end = matchTexMathEnd(text, i, next, &tex) {
                    i = end + 1; continue
                }
                i += 2; continue
            }
            if ch == C.tick {
                let ticks = MD.run(text, i, C.tick)
                var j = i + ticks
                var closed: Int?
                while j < text.count {
                    if text.at(j) == C.tick {
                        let run = MD.run(text, j, C.tick)
                        if run == ticks { closed = j + run - 1; break }
                        j += run
                        continue
                    }
                    j += 1
                }
                i = (closed ?? (i + ticks - 1)) + 1
                continue
            }
            if math, ch == C.dollar {
                let run = MD.run(text, i, C.dollar)
                let next = text.at(i + run)
                let openWhitespace = next == C.sp || next == C.tab || next == C.comma
                if next != C.cr, next != C.lf, run > 1 || !openWhitespace {
                    if closers == nil { closers = dollarMathClosers(text, singleLine: tableCell) }
                    if let closer = closers![i], isDollarMathCloser(text.at(closer - 1), text.at(closer + run), openWhitespace) {
                        i = closer
                    }
                }
                i += run
                continue
            }
            if ch == C.lt {
                if let end = MD.uriAutolinkEnd(text, i) ?? MD.htmlTagEnd(text, i) { i = end; continue }
                let spanIndex = spans.firstIndex { MD.hasPrefix(text, i, $0.0) }
                if let spanIndex, !unclosedHtml.contains(spanIndex) {
                    if let close = MD.indexOf(text, spans[spanIndex].1, from: i + 2) { i = close + spans[spanIndex].1.count; continue }
                    unclosedHtml.insert(spanIndex)
                }
                if spanIndex == nil {
                    if lastCloseAngle == nil { lastCloseAngle = MD.lastIndex(text, C.gt) }
                    if i < lastCloseAngle!, let end = MD.declarationEnd(text, i, nextGT: &nextGT) { i = end; continue }
                }
            }
            if ch == C.lbr, text.at(i + 1) != C.caret { openBrackets += 1 }
            if ch == C.rbr, openBrackets > 0 {
                openBrackets -= 1
                if text.at(i + 1) == C.lparen {
                    if scanLink == nil { scanLink = LinkDestinationScanner(text) }
                    if let dst = scanLink!.scan(i + 1),
                       text.at(dst.hrefStart) != C.lt || (dst.hrefEnd - dst.hrefStart == 2 && text.at(dst.hrefStart + 1) == C.gt) {
                        i = dst.end; continue
                    }
                }
            }
            if ch == C.lbr, text.at(i + 1) == C.caret {
                var j = i + 2
                while j < text.count {
                    let c = text.at(j)!
                    if c == C.bs {
                        guard let next = text.at(j + 1), next != C.lf, next != C.cr else { break }
                        j += 2; continue
                    }
                    if c == C.rbr || c == C.lbr || c == C.sp || c == C.tab || c == C.lf || c == C.cr { break }
                    j += 1
                }
                if j > i + 2, text.at(j) == C.rbr {
                    let label = text[(text.startIndex + i + 2)..<(text.startIndex + j)].string
                    if definedKeys.contains(footnoteLabelKey(label)) { refs.append(label) }
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return refs
    }

    /// `markdownLinkDestinationScanner` (markdownLinks.ts at 6360): the destination and title after a `](`, with
    /// cached runs so scanning every link in a paragraph stays linear.
    final class LinkDestinationScanner {
        enum Delimiter { case whitespace, angle, doubleQuote, singleQuote, paren }
        final class RunEnd {
            let text: U16
            let kind: Delimiter
            var runStart = -1, runEnd = -1
            init(_ text: U16, _ kind: Delimiter) { self.text = text; self.kind = kind }

            private func blankLineAt(_ i: Int) -> Bool {
                guard text.at(i) == C.lf else { return false }
                var j = i + 1
                while let c = text.at(j), c == C.sp || c == C.tab || c == C.cr { j += 1 }
                return text.at(j) == C.lf
            }
            /// 0 no match, 1 a delimiter, 2 an escape pair to skip.
            private func test(_ i: Int) -> Int {
                let c = text.at(i)!
                switch kind {
                case .whitespace:
                    if !(c == C.sp || c == C.tab || c == C.cr || c == C.lf || c == 12 || c == 11) { return 1 }
                    return blankLineAt(i) ? 1 : 0
                case .angle:
                    if c == C.bs, let n = text.at(i + 1), n == C.bs || n == C.lt || n == C.gt { return 2 }
                    return c == C.lt || c == C.gt || c == C.cr || c == C.lf ? 1 : 0
                case .doubleQuote, .singleQuote:
                    let q = kind == .doubleQuote ? C.quote : C.apos
                    if c == C.bs, let n = text.at(i + 1), n == C.bs || n == q { return 2 }
                    return c == q || blankLineAt(i) ? 1 : 0
                case .paren:
                    if c == C.bs, let n = text.at(i + 1), n == C.bs || n == C.lparen || n == C.rparen { return 2 }
                    return c == C.lparen || c == C.rparen || blankLineAt(i) ? 1 : 0
                }
            }
            func callAsFunction(_ start: Int) -> Int {
                if start >= runStart, start <= runEnd { return runEnd }
                runStart = start
                var i = start
                while i < text.count {
                    let r = test(i)
                    if r == 1 { break }
                    i += r == 2 ? 2 : 1
                }
                runEnd = min(i, text.count)
                return runEnd
            }
        }
        final class Tail {
            let text: U16
            let whitespace, doubleQuote, singleQuote, paren, titleWhitespace: RunEnd
            init(_ text: U16) {
                self.text = text
                whitespace = RunEnd(text, .whitespace); doubleQuote = RunEnd(text, .doubleQuote)
                singleQuote = RunEnd(text, .singleQuote); paren = RunEnd(text, .paren); titleWhitespace = RunEnd(text, .whitespace)
            }
            func callAsFunction(_ start: Int) -> Int? {
                let end = whitespace(start)
                let quote = text.at(end)
                if quote == C.rparen { return end + 1 }
                guard end != start, let quote, quote == C.quote || quote == C.apos || quote == C.lparen else { return nil }
                let titleEnd = quote == C.quote ? doubleQuote : quote == C.apos ? singleQuote : paren
                let quoteEnd = titleEnd(end + 1)
                guard text.at(quoteEnd) == (quote == C.lparen ? C.rparen : quote) else { return nil }
                let close = titleWhitespace(quoteEnd + 1)
                return text.at(close) == C.rparen ? close + 1 : nil
            }
        }

        let text: U16
        let whitespace: RunEnd, angle: RunEnd
        let angleTail: Tail, bareTail: Tail
        init(_ text: U16) {
            self.text = text
            whitespace = RunEnd(text, .whitespace); angle = RunEnd(text, .angle)
            angleTail = Tail(text); bareTail = Tail(text)
        }

        /// micromark's own nesting limit, which also keeps the scan linear.
        static let maxParenDepth = 32

        func bareEnd(_ start: Int) -> Int? {
            var i = start, depth = 0
            while true {
                while let c = text.at(i), !((c >= 1 && c <= 0x20) || c == 0x7F || c == C.lparen || c == C.rparen || c == C.bs) { i += 1 }
                let c = text.at(i)
                if c == C.bs {
                    if let n = text.at(i + 1), n == C.lparen || n == C.rparen || n == C.bs { i += 2 } else { i += 1 }
                } else if c == C.lparen {
                    if depth == Self.maxParenDepth { return nil }
                    depth += 1; i += 1
                } else if c == C.rparen, depth > 0 {
                    depth -= 1; i += 1
                } else {
                    return depth == 0 ? i : nil
                }
            }
        }

        func scan(_ start: Int) -> (hrefStart: Int, hrefEnd: Int, end: Int)? {
            guard text.at(start) == C.lparen else { return nil }
            let hrefStart = whitespace(start + 1)
            if text.at(hrefStart) == C.lt {
                let hrefEnd = angle(hrefStart + 1)
                if hrefEnd > hrefStart + 1, text.at(hrefEnd) == C.gt, let end = angleTail(hrefEnd + 1) {
                    return (hrefStart + 1, hrefEnd, end)
                }
            }
            guard let hrefEnd = bareEnd(hrefStart), let end = bareTail(hrefEnd) else { return nil }
            return (hrefStart, hrefEnd, end)
        }
    }

    // MARK: Flow lines

    /// `markdownFlowLineLookup`: classifies candidate lines in ascending, 1-based order, with one parse budget per
    /// document, as indented code, paragraph text, a line inside a code span opened earlier, or the last line of a
    /// code block nested in a list item or quote.
    static func flowLineLookup(_ source: String) -> (Int) -> FlowLineKind? {
        let u = Array(source.utf16)
        var known: [Int: FlowLineKind]? = [:]
        let chunks: [(text: [UInt16], lines: Int)]
        if u.count <= htmlParseBudgetChars {
            chunks = [(u, Int.max)]
        } else {
            let split = splitBlocks(u, 0, &known, math: true)
            chunks = split.chunks.map { (Array($0.text.utf16), $0.lines) }
        }
        let knownLines = known ?? [:]
        var remaining = htmlParseBudgetChars
        var preceding = 0, index = 0
        var kinds: [Int: FlowLineKind]?
        return { line in
            if let k = knownLines[line] { return k }
            while index < chunks.count, line > preceding + chunks[index].lines {
                preceding += chunks[index].lines
                index += 1
                kinds = nil
            }
            guard index < chunks.count else { return nil }
            if kinds == nil {
                let cost = max(chunks[index].text.count, minFlowParseCost)
                if cost > remaining { return nil }
                remaining -= cost
                kinds = classifyFlowLines(chunks[index].text)
            }
            return kinds![line - preceding]
        }
    }

    static func classifyFlowLines(_ u: [UInt16]) -> [Int: FlowLineKind] {
        var kinds: [Int: FlowLineKind] = [:]
        let lines = MD.lines(u).lines
        let scan = MarkdownBlockScan.scan(lines, math: false, codeSpans: true)
        for leaf in scan.leaves {
            switch leaf.kind {
            case .paragraph:
                for line in leaf.first...leaf.last { kinds[line + 1] = .paragraph }
            case .fenced, .indented:
                if leaf.topLevel {
                    // From the line start, so a fence indented one to three spaces counts too.
                    let line = leaf.first == 0 && lines[0].first == C.bom ? lines[0].dropFirst() : lines[leaf.first]
                    guard line.first == C.sp || line.first == C.tab else { continue }
                    for line in leaf.first...leaf.last { kinds[line + 1] = .indentedCode }
                } else {
                    // Nested code ends on its last non-blank line, closer or not. A fence's first line opens it;
                    // an indented block's first line is already code.
                    let last = leaf.lastNonBlank
                    let first = leaf.first + (leaf.kind == .indented ? 0 : 1)
                    if first < last { for line in first..<last { kinds[line + 1] = .indentedCode } }
                    kinds[last + 1] = .codeEnd
                }
            default: break
            }
        }
        for line in scan.inlineCodeLines { kinds[line + 1] = .inlineCode }
        return kinds
    }
}
