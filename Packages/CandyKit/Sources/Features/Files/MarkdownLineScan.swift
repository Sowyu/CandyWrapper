import Foundation

/// The line patterns of markdownChunks.ts (6360) as hand-written matchers over UTF-16 units, so lengths and offsets
/// count as JavaScript's do and no pattern backtracks on a long line. Each one names the regex it stands for.
typealias U16 = ArraySlice<UInt16>

extension ArraySlice where Element == UInt16 {
    /// The unit at offset `i` from the start, or nil outside.
    @inline(__always) func at(_ i: Int) -> UInt16? { i >= 0 && i < count ? self[startIndex + i] : nil }
    /// The units from offset `i`.
    @inline(__always) func from(_ i: Int) -> ArraySlice<UInt16> { i >= count ? self[endIndex...] : self[(startIndex + Swift.max(0, i))...] }
    @inline(__always) func upTo(_ i: Int) -> ArraySlice<UInt16> { self[startIndex..<(startIndex + Swift.min(Swift.max(0, i), count))] }
    var string: String { String(decoding: self, as: UTF16.self) }
}

extension Array where Element == UInt16 {
    var slice: ArraySlice<UInt16> { self[...] }
}

enum C {
    static let tab: UInt16 = 9, lf: UInt16 = 10, cr: UInt16 = 13, sp: UInt16 = 32, bang: UInt16 = 33, quote: UInt16 = 34
    static let hash: UInt16 = 35, dollar: UInt16 = 36, amp: UInt16 = 38, apos: UInt16 = 39, lparen: UInt16 = 40, rparen: UInt16 = 41
    static let star: UInt16 = 42, plus: UInt16 = 43, comma: UInt16 = 44, dash: UInt16 = 45, dot: UInt16 = 46, slash: UInt16 = 47
    static let colon: UInt16 = 58, lt: UInt16 = 60, eq: UInt16 = 61, gt: UInt16 = 62, qmark: UInt16 = 63, at: UInt16 = 64
    static let lbr: UInt16 = 91, bs: UInt16 = 92, rbr: UInt16 = 93, caret: UInt16 = 94, under: UInt16 = 95, tick: UInt16 = 96
    static let pipe: UInt16 = 124, tilde: UInt16 = 126, bom: UInt16 = 0xFEFF
}

enum MD {
    static func u(_ s: String) -> [UInt16] { Array(s.utf16) }

    @inline(__always) static func isDigit(_ c: UInt16?) -> Bool { c.map { $0 >= 48 && $0 <= 57 } ?? false }
    @inline(__always) static func isAlpha(_ c: UInt16?) -> Bool { c.map { ($0 | 0x20) >= 97 && ($0 | 0x20) <= 122 } ?? false }
    @inline(__always) static func isAlnum(_ c: UInt16?) -> Bool { isDigit(c) || isAlpha(c) }
    @inline(__always) static func isWS(_ c: UInt16?) -> Bool { c == C.sp || c == C.tab }
    /// JavaScript's `\s`, which `trim` also uses.
    static func isJSSpace(_ c: UInt16) -> Bool {
        switch c {
        case 9...13, 32, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    /// `^ {0,3}`: the offset after up to three spaces, or nil when four or more lead.
    @inline(__always) static func indent3(_ s: U16) -> Int? {
        var k = 0
        while k < 4, s.at(k) == C.sp { k += 1 }
        return k <= 3 ? k : nil
    }
    /// `\r?$` at `i`.
    @inline(__always) static func eol(_ s: U16, _ i: Int) -> Bool { i == s.count || (i == s.count - 1 && s.at(i) == C.cr) }
    @inline(__always) static func skipWS(_ s: U16, _ i: Int) -> Int {
        var i = i
        while isWS(s.at(i)) { i += 1 }
        return i
    }
    @inline(__always) static func run(_ s: U16, _ i: Int, _ c: UInt16) -> Int {
        var n = 0
        while s.at(i + n) == c { n += 1 }
        return n
    }
    /// BLANK_LINE: `^[ \t]*\r?$`. Only spaces and tabs make a blank line; a nonbreaking space is content.
    static func isBlank(_ s: U16) -> Bool { eol(s, skipWS(s, 0)) }
    static func leadingWS(_ s: U16) -> Int { skipWS(s, 0) }
    /// `indentationColumn`: tabs advance to the next multiple of four.
    static func column(_ s: U16, upTo n: Int, from column: Int = 0) -> Int {
        var col = column
        for i in 0..<n { col += s.at(i) == C.tab ? 4 - col % 4 : 1 }
        return col
    }
    static func hasPrefix(_ s: U16, _ i: Int, _ p: [UInt16]) -> Bool {
        guard i >= 0, i + p.count <= s.count else { return false }
        for (k, c) in p.enumerated() where s[s.startIndex + i + k] != c { return false }
        return true
    }
    static func hasPrefixCI(_ s: U16, _ i: Int, _ p: [UInt16]) -> Bool {
        guard i >= 0, i + p.count <= s.count else { return false }
        for (k, c) in p.enumerated() {
            let x = s[s.startIndex + i + k]
            if x != c, !(isAlpha(x) && x | 0x20 == c | 0x20) { return false }
        }
        return true
    }
    static func indexOf(_ s: U16, _ p: [UInt16], from: Int = 0) -> Int? {
        guard let first = p.first, p.count <= s.count else { return nil }
        var i = max(0, from)
        while i + p.count <= s.count {
            if s[s.startIndex + i] == first, hasPrefix(s, i, p) { return i }
            i += 1
        }
        return nil
    }
    static func contains(_ s: U16, _ p: [UInt16]) -> Bool { indexOf(s, p) != nil }
    static func containsCI(_ s: U16, _ p: [UInt16]) -> Bool {
        guard p.count <= s.count else { return false }
        for i in 0...(s.count - p.count) where hasPrefixCI(s, i, p) { return true }
        return false
    }
    static func lastIndex(_ s: U16, _ c: UInt16) -> Int {
        var i = s.count - 1
        while i >= 0, s.at(i) != c { i -= 1 }
        return i
    }

    /// The first scalar is `\p{L}` or `\p{N}`.
    static func letterOrNumber(_ s: U16, _ i: Int) -> Bool {
        guard let a = s.at(i) else { return false }
        var value = UInt32(a)
        if a >= 0xD800, a < 0xDC00, let b = s.at(i + 1), b >= 0xDC00, b < 0xE000 {
            value = 0x10000 + ((UInt32(a) - 0xD800) << 10) + (UInt32(b) - 0xDC00)
        }
        guard let scalar = Unicode.Scalar(value) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    // MARK: Block openers

    /// FENCE_OPEN: `^ {0,3}(`{3,}(?![^`\n]*`)|~{3,})`. A backtick fence's info cannot hold a backtick.
    static func fenceOpen(_ s: U16) -> (marker: UInt16, length: Int, end: Int)? {
        guard let k = indent3(s), let c = s.at(k), c == C.tick || c == C.tilde else { return nil }
        let n = run(s, k, c)
        guard n >= 3 else { return nil }
        if c == C.tick {
            var i = k + n
            while let x = s.at(i) { if x == C.tick { return nil }; i += 1 }
        }
        return (c, n, k + n)
    }
    /// ATX_HEADING: `^ {0,3}#{1,6}(?:[ \t]|\r?$)`.
    static func atx(_ s: U16) -> Bool {
        guard let k = indent3(s), s.at(k) == C.hash else { return false }
        let n = run(s, k, C.hash)
        return n <= 6 && (isWS(s.at(k + n)) || eol(s, k + n))
    }
    /// THEMATIC_BREAK.
    static func thematic(_ s: U16) -> Bool {
        guard let k = indent3(s), let c = s.at(k), c == C.dash || c == C.star || c == C.under else { return false }
        var i = k, marks = 0
        while let x = s.at(i), x == c || isWS(x) { if x == c { marks += 1 }; i += 1 }
        return marks >= 3 && eol(s, i)
    }
    /// SETEXT_UNDERLINE `^ {0,3}(?:=+|-+)[ \t]*\r?$`, or SETEXT_EQUALS with `equalsOnly`.
    static func setext(_ s: U16, equalsOnly: Bool = false) -> Bool {
        guard let k = indent3(s), let c = s.at(k), c == C.eq || (!equalsOnly && c == C.dash) else { return false }
        return eol(s, skipWS(s, k + run(s, k, c)))
    }
    /// TABLE_DELIMITER.
    static func tableDelimiter(_ s: U16) -> Bool {
        var i = 0
        if s.at(i) == C.pipe { i += 1 }
        while true {
            i = skipWS(s, i)
            if s.at(i) == C.colon { i += 1 }
            let dashes = run(s, i, C.dash)
            guard dashes > 0 else { return false }
            i += dashes
            if s.at(i) == C.colon { i += 1 }
            i = skipWS(s, i)
            if eol(s, i) { return true }
            guard s.at(i) == C.pipe else { return false }
            i = skipWS(s, i + 1)
            if eol(s, i) { return true }
        }
    }
    /// BLOCK_START: `^[\p{L}\p{N}`[!|>]`.
    static func blockStart(_ s: U16) -> Bool {
        guard let c = s.at(0) else { return false }
        return c == C.tick || c == C.lbr || c == C.bang || c == C.pipe || c == C.gt || letterOrNumber(s, 0)
    }
    /// A bullet `[-*+]` or `\d{1,9}[.)]` at `i`: the offset after it.
    @inline(__always) static func marker(_ s: U16, _ i: Int) -> Int? {
        guard let c = s.at(i) else { return nil }
        if c == C.dash || c == C.star || c == C.plus { return i + 1 }
        var n = 0
        while isDigit(s.at(i + n)) { n += 1; if n > 9 { return nil } }
        guard n > 0, let d = s.at(i + n), d == C.dot || d == C.rparen else { return nil }
        return i + n + 1
    }
    /// LIST_ITEM: `^( {0,3}(?:[-*+]|\d{1,9}[.)]))([ \t]+|(?=\r?$))`, as (end of group 1, end of the padding).
    static func listItem(_ s: U16) -> (markerEnd: Int, end: Int)? {
        guard let k = indent3(s), let m = marker(s, k) else { return nil }
        let pad = skipWS(s, m)
        guard pad > m || eol(s, m) else { return nil }
        return (m, pad)
    }
    /// LIST_ITEM_START: `^ {0,3}(?:[-*+]|\d{1,9}[.)])(?:[ \t]|\r?$)`.
    static func listItemStart(_ s: U16) -> Bool { listItem(s) != nil }
    /// BLOCK_QUOTE: `^ {0,3}>`.
    static func blockQuote(_ s: U16) -> Bool { indent3(s).map { s.at($0) == C.gt } ?? false }
    /// DISPLAY_MATH_OPEN: `^ {0,3}\$\$`.
    static func displayMath(_ s: U16) -> Bool { indent3(s).map { s.at($0) == C.dollar && s.at($0 + 1) == C.dollar } ?? false }
    /// BRACKET_MATH_OPEN: `^ {0,3}\\\[[ \t]*\r?$`.
    static func bracketMath(_ s: U16) -> Bool {
        guard let k = indent3(s), s.at(k) == C.bs, s.at(k + 1) == C.lbr else { return false }
        return eol(s, skipWS(s, k + 2))
    }
    /// INLINE_MATH_LINE: `$$x$$ text` is a paragraph that starts with inline math, not display math.
    static func inlineMathLine(_ s: U16) -> Bool {
        guard let k = indent3(s), s.at(k) == C.dollar else { return false }
        let n = run(s, k, C.dollar)
        guard n >= 2, let first = s.at(k + n), first != C.cr, first != C.lf else { return false }
        var i = k + n + 1
        while let c = s.at(i), c != C.cr, c != C.lf, c != 0x2028, c != 0x2029 {
            if c == C.dollar {
                let m = run(s, i, C.dollar)
                if m == n {
                    let after = skipWS(s, i + m)
                    if let x = s.at(after), x != C.cr, x != C.lf { return true }
                }
                i += m
            } else {
                i += 1
            }
        }
        return false
    }
    /// INLINE_MATH_CLOSE: text after a closing `$$` makes the lines since `$$` a paragraph.
    static func inlineMathClose(_ s: U16) -> Bool {
        var i = 0
        while i < s.count {
            guard s.at(i) == C.dollar else { i += 1; continue }
            let n = run(s, i, C.dollar)
            defer { i += n }
            var backslashes = 0
            while s.at(i - 1 - backslashes) == C.bs { backslashes += 1 }
            // An escaped first `$` leaves the rest of the run; even backslashes need no `$` before them, unless escaped.
            let length = backslashes % 2 == 1 ? n - 1 : n
            if backslashes % 2 == 0, backslashes > 0, s.at(i - 1 - backslashes) == C.dollar, s.at(i - 2 - backslashes) != C.bs { continue }
            guard length >= 2 else { continue }
            let after = skipWS(s, i + n)
            if let x = s.at(after), x != C.cr, x != C.lf { return true }
        }
        return false
    }

    /// The HTML and math blocks that run past blank lines until their closer (SPANNING_BLOCKS).
    enum Span: CaseIterable {
        case raw, comment, pi, cdata, declaration, math, bracketMath

        static let rawNames = ["script", "pre", "style", "textarea"].map(MD.u)
        static let rawClosers = ["</script>", "</pre>", "</style>", "</textarea>"].map(MD.u)
        static let text: [Span] = [.raw, .comment, .pi, .cdata, .declaration]

        /// The opener's length, or nil.
        func open(_ s: U16) -> Int? {
            switch self {
            case .math: return MD.displayMath(s) ? MD.indent3(s)! + 2 : nil
            case .bracketMath: return MD.bracketMath(s) ? s.count : nil
            default: break
            }
            guard let k = MD.indent3(s), s.at(k) == C.lt else { return nil }
            switch self {
            case .raw:
                for name in Self.rawNames where MD.hasPrefixCI(s, k + 1, name) {
                    let e = k + 1 + name.count
                    if MD.isWS(s.at(e)) || s.at(e) == C.gt || MD.eol(s, e) { return e }
                }
                return nil
            case .comment: return s.at(k + 1) == C.bang && s.at(k + 2) == C.dash && s.at(k + 3) == C.dash ? k + 2 : nil
            case .pi: return s.at(k + 1) == C.qmark ? k + 2 : nil
            case .cdata: return MD.hasPrefix(s, k + 1, MD.u("![CDATA[")) ? k + 9 : nil
            case .declaration: return s.at(k + 1) == C.bang && MD.isAlpha(s.at(k + 2)) ? k + 3 : nil
            case .math, .bracketMath: return nil
            }
        }
        func closes(_ s: U16) -> Bool {
            switch self {
            case .raw: return Self.rawClosers.contains { MD.containsCI(s, $0) }
            case .comment: return MD.contains(s, MD.u("-->"))
            case .pi: return MD.contains(s, MD.u("?>"))
            case .cdata: return MD.contains(s, MD.u("]]>"))
            case .declaration: return s.contains(C.gt)
            case .math: return MD.contains(s, [C.dollar, C.dollar])
            case .bracketMath:
                var e = s.count
                if s.at(e - 1) == C.cr { e -= 1 }
                while MD.isWS(s.at(e - 1)) { e -= 1 }
                return e >= 2 && s.at(e - 2) == C.bs && s.at(e - 1) == C.rbr
            }
        }
    }
    static func spans(_ math: Bool) -> [Span] { math ? Span.allCases : Span.text }
    /// The spanning block `s` opens and the opener's length.
    static func spanOpen(_ s: U16, math: Bool) -> (Span, Int)? {
        for span in spans(math) { if let n = span.open(s) { return (span, n) } }
        return nil
    }

    static let blockTagNames: Set<String> = ["address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col",
        "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset",
        "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav",
        "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead",
        "title", "tr", "track", "ul"]
    /// HTML_BLOCK_TAG: CommonMark type 6 tags start an HTML block even with trailing text.
    static func htmlBlockTag(_ s: U16) -> Bool {
        guard let k = indent3(s), s.at(k) == C.lt else { return false }
        var i = k + 1
        if s.at(i) == C.slash { i += 1 }
        let start = i
        while isAlnum(s.at(i)) { i += 1; if i - start > 10 { return false } }
        guard i > start, blockTagNames.contains(s[(s.startIndex + start)..<(s.startIndex + i)].string.lowercased()) else { return false }
        return isWS(s.at(i)) || s.at(i) == C.gt || (s.at(i) == C.slash && s.at(i + 1) == C.gt) || eol(s, i)
    }
    @inline(__always) static func isTagSpace(_ c: UInt16?, _ newlines: Bool) -> Bool {
        c == C.sp || c == C.tab || (newlines && (c == C.lf || c == C.cr))
    }
    /// INLINE_HTML_TAG (with `newlines`) or TABLE_HTML_OPEN_TAG and TABLE_HTML_CLOSE_TAG, sticky at `i`: the end.
    static func htmlTagEnd(_ s: U16, _ i: Int, newlines: Bool = true, close: Bool = true, open: Bool = true) -> Int? {
        guard s.at(i) == C.lt else { return nil }
        if s.at(i + 1) == C.slash {
            guard close, isAlpha(s.at(i + 2)) else { return nil }
            var j = i + 3
            while isAlnum(s.at(j)) || s.at(j) == C.dash { j += 1 }
            while isTagSpace(s.at(j), newlines) { j += 1 }
            return s.at(j) == C.gt ? j + 1 : nil
        }
        guard open, isAlpha(s.at(i + 1)) else { return nil }
        var j = i + 2
        while isAlnum(s.at(j)) || s.at(j) == C.dash { j += 1 }
        while true {
            var w = j
            while isTagSpace(s.at(w), newlines) { w += 1 }
            guard w > j, let c = s.at(w), isAlpha(c) || c == C.under || c == C.colon else { j = w; break }
            var e = w + 1
            while let c = s.at(e), isAlnum(c) || c == C.under || c == C.dot || c == C.colon || c == C.dash { e += 1 }
            // An optional `= value`.
            var v = e
            while isTagSpace(s.at(v), newlines) { v += 1 }
            if s.at(v) == C.eq {
                v += 1
                while isTagSpace(s.at(v), newlines) { v += 1 }
                if let q = s.at(v), q == C.quote || q == C.apos {
                    var x = v + 1
                    while let c = s.at(x), c != q { x += 1 }
                    guard s.at(x) == q else { return nil }
                    e = x + 1
                } else {
                    var x = v
                    while let c = s.at(x), !isTagSpace(c, true), c != C.quote, c != C.apos, c != C.eq, c != C.lt, c != C.gt, c != C.tick { x += 1 }
                    guard x > v else { return nil }
                    e = x
                }
            }
            j = e
        }
        if s.at(j) == C.slash { j += 1 }
        return s.at(j) == C.gt ? j + 1 : nil
    }
    /// HTML_STANDALONE_TAG: a CommonMark type 7 block, one whole tag on its line.
    static func htmlStandalone(_ s: U16) -> Bool {
        guard let k = indent3(s), let e = htmlTagEnd(s, k) else { return false }
        return eol(s, skipWS(s, e))
    }
    /// URI_AUTOLINK, sticky.
    static func uriAutolinkEnd(_ s: U16, _ i: Int) -> Int? {
        guard s.at(i) == C.lt, isAlpha(s.at(i + 1)) else { return nil }
        var j = i + 2
        while let c = s.at(j), isAlnum(c) || c == C.plus || c == C.dot || c == C.dash { j += 1 }
        let scheme = j - i - 1
        guard scheme >= 2, scheme <= 32, s.at(j) == C.colon else { return nil }
        j += 1
        while let c = s.at(j), c > 0x20, c != 0x7F, c != C.lt, c != C.gt { j += 1 }
        return s.at(j) == C.gt ? j + 1 : nil
    }
    private static let emailLocal = Set(MD.u(".!#$%&'*+/=?^_`{|}~-"))
    /// TABLE_EMAIL_AUTOLINK, sticky.
    static func emailAutolinkEnd(_ s: U16, _ i: Int) -> Int? {
        guard s.at(i) == C.lt else { return nil }
        var j = i + 1
        while let c = s.at(j), isAlnum(c) || emailLocal.contains(c) { j += 1 }
        guard j > i + 1, s.at(j) == C.at else { return nil }
        j += 1
        while true {
            let start = j
            while let c = s.at(j), isAlnum(c) || c == C.dash { j += 1 }
            guard j > start, j - start <= 63, isAlnum(s.at(start)), isAlnum(s.at(j - 1)) else { return nil }
            if s.at(j) == C.dot { j += 1; continue }
            return s.at(j) == C.gt ? j + 1 : nil
        }
    }
    /// TABLE_HTML_DECLARATION `<![A-Za-z][^>]*>`, sticky; `nextGT` caches the next `>` so repeated tries stay linear.
    static func declarationEnd(_ s: U16, _ i: Int, nextGT: inout Int) -> Int? {
        guard s.at(i) == C.lt, s.at(i + 1) == C.bang, isAlpha(s.at(i + 2)) else { return nil }
        if nextGT < i + 3 {
            nextGT = i + 3
            while let c = s.at(nextGT), c != C.gt { nextGT += 1 }
        }
        return nextGT < s.count ? nextGT + 1 : nil
    }

    /// FOOTNOTE_DEFINITION_START: `^ {0,3}\[\^((?:[^ \t\n\r\\[\]]|\\[^\r\n])+)\]:`, as the label's range and the end.
    static func footnoteStart(_ s: U16) -> (label: Range<Int>, end: Int)? {
        guard let k = indent3(s), s.at(k) == C.lbr, s.at(k + 1) == C.caret else { return nil }
        var j = k + 2
        while let c = s.at(j) {
            if c == C.bs {
                guard let n = s.at(j + 1), n != C.cr, n != C.lf else { return nil }
                j += 2
            } else if c == C.sp || c == C.tab || c == C.lf || c == C.cr || c == C.lbr {
                return nil
            } else if c == C.rbr {
                break
            } else {
                j += 1
            }
        }
        guard j > k + 2, s.at(j) == C.rbr, s.at(j + 1) == C.colon else { return nil }
        return (k + 2..<j, j + 2)
    }
    /// FOOTNOTE_CONTINUATION_INDENT and INDENTED_CODE: `^(?: {4}| {0,3}\t)`.
    static func indentedCode(_ s: U16) -> Bool {
        var k = 0
        while k < 4, s.at(k) == C.sp { k += 1 }
        return k == 4 || s.at(k) == C.tab
    }
    /// BODY_CODE_INDENT: `^(?: {4}|\t)`.
    static func bodyCodeIndent(_ s: U16) -> Bool { s.at(0) == C.tab || (0..<4).allSatisfy { s.at($0) == C.sp } }
    /// CONTAINER_MARKERS: quote and list markers before a line's content, as their length.
    static func containerMarkers(_ s: U16) -> Int? {
        var i = 0, matched = 0
        while let k = indent3(s.from(i)) {
            let j = i + k
            if s.at(j) == C.gt {
                i = j + 1
                if isWS(s.at(i)) { i += 1 }
            } else if let m = marker(s, j), isWS(s.at(m)) {
                i = skipWS(s, m)
            } else {
                break
            }
            matched = i
        }
        return matched > 0 ? matched : nil
    }
    /// CONTAINED_PREFIX: quote, list and footnote openers before a line's content.
    static func containedPrefix(_ s: U16) -> Int {
        var i = 0
        while true {
            let j = skipWS(s, i)
            if s.at(j) == C.gt {
                i = j + 1
            } else if let m = marker(s, j), isWS(s.at(m)) {
                i = m
            } else if let f = footnoteStart(s.from(j)), s.at(j) == C.lbr {
                i = j + f.end
            } else {
                return j
            }
        }
    }
    /// FOOTNOTE_BLOCK_INTERRUPT.
    static func footnoteBlockInterrupt(_ s: U16) -> Bool {
        guard let k = indent3(s) else { return false }
        if s.at(k) == C.gt { return true }
        guard let m = marker(s, k) else { return false }
        return isWS(s.at(m)) || eol(s, m)
    }
    /// PLAIN_PROSE: `^ {0,3}[\p{L}\p{N}][^|\r]*\r?$`.
    static func plainProse(_ s: U16) -> Bool {
        guard let k = indent3(s), letterOrNumber(s, k) else { return false }
        var i = k + 1
        while let c = s.at(i), c != C.pipe, c != C.cr { i += 1 }
        return eol(s, i)
    }
    /// QUOTE_MARKERS: `^(?: {0,3}> ?)+`, as its length.
    static func quoteMarkers(_ s: U16) -> Int? {
        var i = 0, matched: Int?
        while let k = indent3(s.from(i)), s.at(i + k) == C.gt {
            i += k + 1
            if s.at(i) == C.sp { i += 1 }
            matched = i
        }
        return matched
    }
    /// QUOTED_FENCE_CLOSE: `^ {0,3}(`{3,}|~{3,})[ \t]*\r?$`.
    static func quotedFenceClose(_ s: U16) -> (UInt16, Int)? {
        guard let k = indent3(s), let c = s.at(k), c == C.tick || c == C.tilde else { return nil }
        let n = run(s, k, c)
        return n >= 3 && eol(s, skipWS(s, k + n)) ? (c, n) : nil
    }
    /// QUOTED_BLANK_LINE: `^(?: {0,3}>)+[ \t]*\r?$`.
    static func quotedBlank(_ s: U16) -> Bool {
        var i = 0, quotes = 0
        while let k = indent3(s.from(i)), s.at(i + k) == C.gt { i += k + 1; quotes += 1 }
        return quotes > 0 && eol(s, skipWS(s, i))
    }
    /// FRONTMATTER_OPEN: `^\uFEFF?---[ \t]*\r?$`.
    static func frontmatterOpen(_ s: U16) -> Bool {
        let i = s.at(0) == C.bom ? 1 : 0
        return run(s, i, C.dash) == 3 && eol(s, skipWS(s, i + 3))
    }
    /// FRONTMATTER_CLOSE: `^(?:---|\.\.\.)[ \t]*\r?$`.
    static func frontmatterClose(_ s: U16) -> Bool {
        guard let c = s.at(0), c == C.dash || c == C.dot, run(s, 0, c) >= 3 else { return false }
        return eol(s, skipWS(s, 3))
    }
    /// LINK_DEFINITION_START: `^ {0,3}\[(?!\^)`.
    static func linkDefinitionStart(_ s: U16) -> Bool {
        guard let k = indent3(s) else { return false }
        return s.at(k) == C.lbr && s.at(k + 1) != C.caret
    }
    /// LINK_TITLE_START: `^[ \t]*(["'(])`, as the quote.
    static func linkTitleStart(_ s: U16) -> UInt16? {
        let i = skipWS(s, 0)
        guard let c = s.at(i), c == C.quote || c == C.apos || c == C.lparen else { return nil }
        return c
    }
    /// WRAPPER_TAG: `<details>` and `<table>` opened minus closed on a line, outside comments.
    static func openedWrappers(_ s: U16) -> Int {
        var opened = 0, i = 0
        while let c = s.at(i) {
            if c == C.lt {
                if hasPrefix(s, i, u("<!--")), let close = indexOf(s, u("-->"), from: i + 4) { i = close + 3; continue }
                let slash = s.at(i + 1) == C.slash
                let n = slash ? i + 2 : i + 1
                for name in [u("details"), u("table")] where hasPrefixCI(s, n, name) {
                    let e = n + name.count
                    if let x = s.at(e), !(isJSSpace(x) || x == C.slash || x == C.gt) { continue }
                    opened += slash ? -1 : 1
                }
            }
            i += 1
        }
        return opened
    }
    /// `/^[^\s>]/`.
    static func startsAtMargin(_ s: U16) -> Bool { s.at(0).map { !isJSSpace($0) && $0 != C.gt } ?? false }
    /// JavaScript's `trimEnd`.
    static func trimEnd(_ s: U16) -> U16 {
        var e = s.count
        while e > 0, isJSSpace(s.at(e - 1)!) { e -= 1 }
        return s.upTo(e)
    }
    static func trimStartCount(_ s: U16) -> Int {
        var i = 0
        while let c = s.at(i), isJSSpace(c) { i += 1 }
        return i
    }

    /// micromark's normalizeIdentifier: runs of `[\t\n\r ]` become one space, then trim, lower and upper case.
    static func labelKey(_ label: String) -> String {
        var out = "", space = false
        for scalar in label.unicodeScalars {
            if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" { space = true; continue }
            if space, !out.isEmpty { out += " " }
            space = false
            out.unicodeScalars.append(scalar)
        }
        return out.lowercased().uppercased()
    }

    /// Splits at `\n`, `\r\n` and a bare `\r`; CRLF lines keep their `\r` (`nextLineBreak`).
    static func lines(_ u: [UInt16]) -> (lines: [U16], starts: [Int]) {
        var lines: [U16] = [], starts: [Int] = []
        var start = 0, i = 0
        let n = u.count
        while true {
            while i < n, u[i] != C.lf, !(u[i] == C.cr && (i + 1 >= n || u[i + 1] != C.lf)) { i += 1 }
            lines.append(u[start..<i])
            starts.append(start)
            if i >= n { break }
            i += 1
            start = i
        }
        return (lines, starts)
    }
}
