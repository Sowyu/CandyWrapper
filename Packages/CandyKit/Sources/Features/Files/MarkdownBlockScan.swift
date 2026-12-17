import Foundation

/// What markdownChunks.ts (6360) asks remark's flow parse: where paragraphs, code, HTML blocks, link definitions and
/// footnote definitions sit, and which containers hold them. A CommonMark block pass over lines (quotes, list items,
/// GFM footnote definitions, fences, indented code, HTML blocks, headings, tables, `$$` math) without inline parsing
/// beyond code spans. It never recurses, and containers past `maxDepth` stay text, so 100,000 nested quotes on one
/// line cost one pass over it.
// ponytail: no entity table past Notebook.decodeEntities' names and no setext-over-definitions corner cases; add them
// when a chunked file's shared definitions differ from the whole render.
struct MarkdownBlockScan {
    enum Kind: Equatable { case paragraph, fenced, indented, html, heading, thematic, math, table }

    struct Leaf {
        var kind: Kind
        var first: Int
        var last: Int
        /// Inside a quote or list item.
        var inQuoteOrList: Bool
        var inFootnote: Bool
        var topLevel: Bool
        /// The leaf's first line starts with a space or tab (an indented fence or indented code).
        var indentedStart: Bool
        /// The last line holding more than whitespace.
        var lastNonBlank: Int
    }

    struct Definition {
        var first: Int
        var last: Int
        /// The source from `[` through the destination or title.
        var text: String
        /// mdast's identifier: the normalized label, lowercased.
        var identifier: String
        var url: String
        var title: String?
        /// Inside a quote, list item or footnote definition.
        var contained: Bool
    }

    struct Footnote {
        var first: Int
        /// The last line of its last child, or `first`.
        var end: Int
        /// Inside a quote or list item.
        var inQuoteOrList: Bool
    }

    var leaves: [Leaf] = []
    var definitions: [Definition] = []
    var footnotes: [Footnote] = []
    /// Lines that start inside a code span opened on an earlier line of the same paragraph.
    var inlineCodeLines: [Int] = []

    static let maxDepth = 64
    /// A title that never closes stops being looked for here, so a paragraph of open titles stays linear.
    static let titleMaxChars = 8 * 1024

    private enum Box {
        case quote
        case item(content: Int, empty: Bool, line: Int)
        case footnote(content: Int, index: Int)
    }
    private enum Tip {
        case paragraph, table
        case fenced(marker: UInt16, length: Int)
        case indented
        case html(MD.Span?)
        case math(length: Int)
    }

    /// Tabs to spaces at four-column stops, so columns and offsets agree.
    private static func expand(_ s: U16) -> [UInt16] {
        guard s.contains(C.tab) else { return Array(s) }
        var out: [UInt16] = []
        out.reserveCapacity(s.count + 8)
        for c in s {
            if c == C.tab { repeat { out.append(C.sp) } while out.count % 4 != 0 } else { out.append(c) }
        }
        return out
    }

    /// `$$` opening display math (remark-math): its info cannot hold a `$`.
    private static func mathOpen(_ s: U16) -> Int? {
        guard let k = MD.indent3(s), s.at(k) == C.dollar else { return nil }
        let n = MD.run(s, k, C.dollar)
        guard n >= 2, !s.from(k + n).contains(C.dollar) else { return nil }
        return n
    }

    private static func interruptsParagraph(_ s: U16, math: Bool) -> Bool {
        MD.atx(s) || MD.thematic(s) || MD.fenceOpen(s) != nil || MD.blockQuote(s) || MD.htmlBlockTag(s)
            || MD.Span.text.contains { $0.open(s) != nil } || (math && mathOpen(s) != nil)
            || {
                guard let item = MD.listItem(s), !MD.isBlank(s.from(item.markerEnd)) else { return false }
                let k = MD.indent3(s)!
                return !MD.isDigit(s.at(k)) || (s.at(k) == 49 && !MD.isDigit(s.at(k + 1)))
            }()
    }

    static func scan(_ lines: [U16], math: Bool = false, codeSpans: Bool = false) -> MarkdownBlockScan {
        var out = MarkdownBlockScan()
        var stack: [Box] = []
        var tip: Tip?
        var leaf = Leaf(kind: .paragraph, first: 0, last: 0, inQuoteOrList: false, inFootnote: false, topLevel: true, indentedStart: false, lastNonBlank: 0)
        var para: [(line: Int, text: U16)] = []
        var expanded: [[UInt16]] = []
        expanded.reserveCapacity(lines.count)
        // remark drops a leading byte order mark.
        for (n, line) in lines.enumerated() { expanded.append(expand(n == 0 && line.first == C.bom ? line.dropFirst() : line)) }

        func context() -> (quoteOrList: Bool, footnote: Bool) {
            var q = false, f = false
            for b in stack { if case .footnote = b { f = true } else { q = true } }
            return (q, f)
        }
        func open(_ kind: Kind, _ n: Int, _ tipValue: Tip, indented: Bool) {
            let c = context()
            leaf = Leaf(kind: kind, first: n, last: n, inQuoteOrList: c.quoteOrList, inFootnote: c.footnote, topLevel: stack.isEmpty,
                        indentedStart: indented, lastNonBlank: n)
            tip = tipValue
        }
        func reach(_ n: Int) {
            for b in stack { if case .footnote(_, let index) = b { out.footnotes[index].end = max(out.footnotes[index].end, n) } }
        }
        func closeTip() {
            guard let t = tip else { return }
            tip = nil
            if case .paragraph = t {
                closeParagraph()
                return
            }
            out.leaves.append(leaf)
            reach(leaf.kind == .fenced || leaf.kind == .math || leaf.kind == .html ? leaf.last : leaf.lastNonBlank)
        }
        func closeParagraph() {
            let c = context()
            var text: [UInt16] = [], starts: [Int] = []
            for (_, line) in para { starts.append(text.count); text += line; text.append(C.lf) }
            if !text.isEmpty { text.removeLast() }
            var p = 0, used = 0
            while used < para.count, let d = parseDefinition(text, p) {
                let lastIndex = (starts.lastIndex { $0 <= max(p, d.contentEnd - 1) }) ?? used
                out.definitions.append(Definition(first: para[used].line, last: para[lastIndex].line,
                                                  text: text[p..<d.contentEnd].string, identifier: d.identifier, url: d.url, title: d.title,
                                                  contained: c.quoteOrList || c.footnote))
                reach(para[lastIndex].line)
                used = lastIndex + 1
                guard used < para.count else { break }
                p = starts[used]
            }
            if used < para.count {
                leaf.first = para[used].line
                leaf.kind = .paragraph
                leaf.lastNonBlank = leaf.last
                out.leaves.append(leaf)
                reach(leaf.last)
                if codeSpans, para.count - used > 1 { out.markCodeSpans(Array(para[used...])) }
            }
            para = []
        }
        func closeBoxes(above count: Int) {
            closeTip()
            if stack.count > count { stack.removeSubrange(count...) }
        }

        for (n, line) in expanded.enumerated() {
            let s = line[...]
            var i = 0, matched = 0
            for (index, box) in stack.enumerated() {
                let rest = s.from(i)
                var ok = false
                switch box {
                case .quote:
                    if let k = MD.indent3(rest), rest.at(k) == C.gt {
                        i += k + 1
                        if s.at(i) == C.sp { i += 1 }
                        ok = true
                    }
                case .item(let content, let empty, let start):
                    if MD.isBlank(rest) {
                        // An item can open with at most one blank line.
                        ok = !(empty && start == n - 1)
                    } else if i + MD.leadingWS(rest) >= content {
                        i = content
                        ok = true
                        if empty { stack[index] = .item(content: content, empty: false, line: start) }
                    }
                case .footnote(let content, _):
                    if MD.isBlank(rest) { ok = true } else if i + MD.leadingWS(rest) >= content { i = content; ok = true }
                }
                guard ok else { break }
                matched += 1
            }
            var rest = s.from(i)
            let allMatched = matched == stack.count

            if allMatched, let t = tip {
                switch t {
                case .fenced(let marker, let length):
                    leaf.last = n
                    if !MD.isBlank(rest) { leaf.lastNonBlank = n }
                    if let f = MD.fenceOpen(rest), f.marker == marker, f.length >= length, MD.isBlank(rest.from(f.end)) { closeTip() }
                    continue
                case .math(let length):
                    leaf.last = n
                    if !MD.isBlank(rest) { leaf.lastNonBlank = n }
                    if let k = MD.indent3(rest), MD.run(rest, k, C.dollar) >= length, MD.isBlank(rest.from(k + MD.run(rest, k, C.dollar))) { closeTip() }
                    continue
                case .html(let span):
                    if let span {
                        leaf.last = n
                        if !MD.isBlank(rest) { leaf.lastNonBlank = n }
                        if span.closes(rest) { closeTip() }
                        continue
                    }
                    if MD.isBlank(rest) { closeTip(); continue }
                    leaf.last = n; leaf.lastNonBlank = n
                    continue
                case .indented:
                    if MD.isBlank(rest) { continue }
                    if MD.leadingWS(rest) >= 4 { leaf.last = n; leaf.lastNonBlank = n; continue }
                    closeTip()
                default: break
                }
            }

            var opened = false
            let paragraphTip: Bool = { if case .paragraph = tip { return true }; return false }()
            while stack.count < maxDepth {
                let r = s.from(i)
                guard let k = MD.indent3(r) else { break }
                if r.at(k) == C.gt {
                    if !opened { closeBoxes(above: matched) }
                    closeTip()
                    stack.append(.quote)
                    i += k + 1
                    if s.at(i) == C.sp { i += 1 }
                    opened = true
                    continue
                }
                if let f = MD.footnoteStart(r) {
                    if !opened { closeBoxes(above: matched) }
                    closeTip()
                    let c = context()
                    out.footnotes.append(Footnote(first: n, end: n, inQuoteOrList: c.quoteOrList))
                    stack.append(.footnote(content: i + 4, index: out.footnotes.count - 1))
                    i = MD.skipWS(s, i + f.end)
                    opened = true
                    continue
                }
                if let item = MD.listItem(r), !MD.thematic(r) {
                    let markerEnd = i + item.markerEnd
                    let empty = MD.isBlank(r.from(item.markerEnd))
                    if allMatched, !opened, paragraphTip {
                        let ordered = MD.isDigit(r.at(k))
                        if empty || (ordered && !(r.at(k) == 49 && item.markerEnd - k == 2)) { break }
                    }
                    if !opened { closeBoxes(above: matched) }
                    closeTip()
                    let pad = item.end - item.markerEnd
                    let content = empty || pad >= 5 ? markerEnd + 1 : i + item.end
                    stack.append(.item(content: content, empty: empty, line: n))
                    i = empty ? s.count : content
                    opened = true
                    continue
                }
                break
            }
            rest = s.from(i)
            let blank = MD.isBlank(rest)
            if !opened, !allMatched {
                if paragraphTip, !blank, !interruptsParagraph(rest, math: math) {
                    para.append((n, rest))
                    leaf.last = n
                    continue
                }
                closeBoxes(above: matched)
            }
            if blank {
                switch tip {
                case .paragraph?, .table?: closeTip()
                default: break
                }
                continue
            }
            let k = MD.leadingWS(rest)
            if case .paragraph? = tip {
                if k <= 3, MD.setext(rest) {
                    // A paragraph's leading definitions stay definitions; the rest becomes the heading.
                    leaf.last = n
                    tip = nil
                    let before = out.leaves.count
                    closeParagraph()
                    if out.leaves.count > before { out.leaves[out.leaves.count - 1].kind = .heading; out.leaves[out.leaves.count - 1].last = n }
                    continue
                }
                if para.count == 1, MD.tableDelimiter(rest), cellCount(para[0].text) == cellCount(rest) {
                    tip = .table
                    leaf.kind = .table
                    leaf.first = para[0].line
                    leaf.last = n; leaf.lastNonBlank = n
                    para = []
                    continue
                }
                if !interruptsParagraph(rest, math: math) {
                    para.append((n, rest))
                    leaf.last = n
                    continue
                }
                closeTip()
            } else if case .table? = tip {
                if !interruptsParagraph(rest, math: math) { leaf.last = n; leaf.lastNonBlank = n; continue }
                closeTip()
            }
            let indented = s.at(0) == C.sp
            if k >= 4 {
                open(.indented, n, .indented, indented: true)
            } else if MD.atx(rest) {
                open(.heading, n, .paragraph, indented: indented); tip = nil
                out.leaves.append(leaf); reach(n)
            } else if MD.thematic(rest) {
                open(.thematic, n, .paragraph, indented: indented); tip = nil
                out.leaves.append(leaf); reach(n)
            } else if let f = MD.fenceOpen(rest) {
                open(.fenced, n, .fenced(marker: f.marker, length: f.length), indented: indented)
            } else if math, let length = mathOpen(rest) {
                open(.math, n, .math(length: length), indented: indented)
            } else if let (span, opener) = MD.spanOpen(rest, math: false) {
                open(.html, n, .html(span), indented: indented)
                if span.closes(rest.from(opener)) { closeTip() }
            } else if MD.htmlBlockTag(rest) || MD.htmlStandalone(rest) {
                open(.html, n, .html(nil), indented: indented)
            } else {
                open(.paragraph, n, .paragraph, indented: indented)
                para = [(n, rest)]
            }
        }
        closeBoxes(above: 0)
        return out
    }

    private static func cellCount(_ s: U16) -> Int {
        var t = s
        while let c = t.first, MD.isWS(c) { t = t.dropFirst() }
        while let c = t.last, MD.isWS(c) || c == C.cr { t = t.dropLast() }
        if t.first == C.pipe { t = t.dropFirst() }
        if t.last == C.pipe, t.dropLast().last != C.bs { t = t.dropLast() }
        var cells = 1, i = t.startIndex
        while i < t.endIndex {
            if t[i] == C.bs { i += 2; continue }
            if t[i] == C.pipe { cells += 1 }
            i += 1
        }
        return cells
    }

    /// Marks the lines a multi-line code span covers after its first.
    private mutating func markCodeSpans(_ lines: [(line: Int, text: U16)]) {
        var text: [UInt16] = [], lineOf: [Int] = []
        for (n, line) in lines {
            text += line; text.append(C.lf)
            lineOf += Array(repeating: n, count: line.count + 1)
        }
        // Closing runs by length, in order, so each opener finds its closer without rescanning.
        var runs: [(start: Int, length: Int)] = []
        var i = 0
        while i < text.count {
            if text[i] == C.tick {
                var n = 1
                while i + n < text.count, text[i + n] == C.tick { n += 1 }
                runs.append((i, n)); i += n
            } else {
                i += 1
            }
        }
        var next: [Int: Int] = [:]
        var byLength: [Int: [Int]] = [:]
        for (index, r) in runs.enumerated() { byLength[r.length, default: []].append(index) }
        var r = 0
        while r < runs.count {
            let open = runs[r]
            var backslashes = 0
            while open.start - 1 - backslashes >= 0, text[open.start - 1 - backslashes] == C.bs { backslashes += 1 }
            let list = byLength[open.length]!
            var cursor = next[open.length] ?? 0
            while cursor < list.count, list[cursor] <= r { cursor += 1 }
            next[open.length] = cursor
            guard backslashes % 2 == 0, cursor < list.count else { r += 1; continue }
            let close = runs[list[cursor]]
            let first = lineOf[open.start], last = lineOf[close.start]
            if last > first {
                var line = first + 1
                while line <= last { inlineCodeLines.append(line); line += 1 }
            }
            r = list[cursor] + 1
        }
    }

    // MARK: Link reference definitions

    struct ParsedDefinition { var contentEnd: Int; var next: Int; var identifier: String; var url: String; var title: String? }

    @inline(__always) static func isPunct(_ c: UInt16?) -> Bool {
        guard let c else { return false }
        return (33...47).contains(c) || (58...64).contains(c) || (91...96).contains(c) || (123...126).contains(c)
    }

    /// A CommonMark link reference definition at `p`, the start of a line in `t`.
    static func parseDefinition(_ t: [UInt16], _ p: Int) -> ParsedDefinition? {
        let s = t[...]
        func blankLineAt(_ j: Int) -> Bool {
            var k = j
            while MD.isWS(s.at(k)) || s.at(k) == C.cr { k += 1 }
            return k >= t.count || t[k] == C.lf
        }
        var i = p
        var spaces = 0
        while s.at(i) == C.sp { i += 1; spaces += 1 }
        guard spaces <= 3, s.at(i) == C.lbr else { return nil }
        i += 1
        let labelStart = i
        var chars = 0, content = false
        while true {
            guard let c = s.at(i) else { return nil }
            if c == C.rbr { break }
            if c == C.lbr { return nil }
            if c == C.bs, isPunct(s.at(i + 1)) { i += 2; chars += 2; content = true; continue }
            if c == C.lf, blankLineAt(i + 1) { return nil }
            if !(c == C.sp || c == C.tab || c == C.lf || c == C.cr) { content = true }
            i += 1; chars += 1
            if chars > 999 { return nil }
        }
        guard content else { return nil }
        let label = t[labelStart..<i].string
        i += 1
        guard s.at(i) == C.colon else { return nil }
        i += 1
        i = MD.skipWS(s, i)
        if s.at(i) == C.cr { i += 1 }
        if s.at(i) == C.lf { i = MD.skipWS(s, i + 1) }
        let url: U16
        if s.at(i) == C.lt {
            var j = i + 1
            while let c = s.at(j), c != C.gt {
                if c == C.lf || c == C.lt { return nil }
                j += c == C.bs && isPunct(s.at(j + 1)) ? 2 : 1
            }
            guard s.at(j) == C.gt else { return nil }
            url = t[(i + 1)..<j]
            i = j + 1
        } else {
            var j = i, depth = 0
            while let c = s.at(j) {
                if c == C.bs, isPunct(s.at(j + 1)) { j += 2; continue }
                if c == C.lparen { depth += 1 } else if c == C.rparen { if depth == 0 { break }; depth -= 1 } else if c <= 0x20 || c == 0x7F { break }
                j += 1
            }
            guard j > i, depth == 0 else { return nil }
            url = t[i..<j]
            i = j
        }
        let destinationEnd = i
        let identifier = MD.labelKey(label).lowercased()
        var k = MD.skipWS(s, i)
        if s.at(k) == C.cr, s.at(k + 1) == C.lf { k += 1 }
        if s.at(k) == C.lf { k = MD.skipWS(s, k + 1) }
        if k > destinationEnd, let q = s.at(k), q == C.quote || q == C.apos || q == C.lparen {
            let close = q == C.lparen ? C.rparen : q
            var m = k + 1
            var failed = false
            while let c = s.at(m), c != close {
                if m - k > titleMaxChars { failed = true; break }
                if c == C.bs, s.at(m + 1) != nil { m += 2; continue }
                if close == C.rparen, c == C.lparen { failed = true; break }
                if c == C.lf, blankLineAt(m + 1) { failed = true; break }
                m += 1
            }
            if !failed, s.at(m) == close {
                var e = MD.skipWS(s, m + 1)
                if s.at(e) == C.cr { e += 1 }
                if e >= t.count || t[e] == C.lf {
                    return ParsedDefinition(contentEnd: m + 1, next: min(t.count, e + 1), identifier: identifier,
                                            url: decode(url), title: decode(t[(k + 1)..<m]))
                }
            }
        }
        var e = MD.skipWS(s, destinationEnd)
        if s.at(e) == C.cr { e += 1 }
        guard e >= t.count || t[e] == C.lf else { return nil }
        return ParsedDefinition(contentEnd: destinationEnd, next: min(t.count, e + 1), identifier: identifier, url: decode(url), title: nil)
    }

    /// Backslash escapes, then character references.
    private static func decode(_ s: U16) -> String {
        var out: [UInt16] = []
        out.reserveCapacity(s.count)
        var i = 0
        while let c = s.at(i) {
            if c == C.bs, isPunct(s.at(i + 1)) { out.append(s.at(i + 1)!); i += 2; continue }
            out.append(c); i += 1
        }
        return Notebook.decodeEntities(String(decoding: out, as: UTF16.self))
    }
}
