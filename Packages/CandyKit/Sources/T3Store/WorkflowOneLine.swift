import Foundation

/// The one-line and opening-paragraph reads of an agent's reply, as T3 6347 client-runtime
/// workflows.ts:916-965 and :1042-1160 tell them.
extension WorkflowTimeline {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let lineBreak = rx(#"\r\n?|\n"#)
    private static let quotePrefix = rx(#"^(?: {0,3}>[ \t]?)+"#)
    private static let fenceLine = rx(#"^ {0,3}(`{3,}|~{3,})([^\n]*)$"#)
    private static let skipLine = rx(#"^\s*$|^ {0,3}#{1,6}(?:[ \t]|$)"#)
    private static let indentedLine = rx(#"^(?: {4}| {0,3}\t)"#)
    private static let leadQuotes = rx(#"^(?:>\s*)+"#)
    private static let leadMark = rx(#"^([-*]|\d+\.)\s+"#)
    private static let codeSpan = rx(#"(`+)(.+?)\1(?!`)"#)
    private static let underscores = rx(#"(?<![\p{L}\p{M}\p{N}_/])(__|_)(\S(?:.*?\S)?)\1(?![\p{L}\p{M}\p{N}_/])"#)
    // A glob star is not an emphasis delimiter, so `src/**/*.ts` and `*.ts,*.tsx` stay as written.
    private static let stars = rx(#"(?<![/\\*])(?!\*\.[\p{L}\p{N}_{*])(\*{1,3})(?![*/])(\S(?:.*?\S)??)(?<![/\\*])\1(?!\*)"#)
    private static let sentenceEnd = rx(#"(?<!(?:^|\s)["'“‘])[.!?]["'”’]?(?=\s|$)|[。！？]["'”’）」』]?"#)
    private static let placeholder = rx(#"\x00(\d+)\x00"#)
    private static let paragraphGap = rx(#"\n{2,}"#)

    private static func match(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
        let r = m.range(at: i)
        return r.location == NSNotFound ? nil : (s as NSString).substring(with: r)
    }

    private static func replace(_ r: NSRegularExpression, _ s: String, _ f: (NSTextCheckingResult) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var cursor = 0
        for m in r.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)) + f(m)
            cursor = m.range.location + m.range.length
        }
        return out + ns.substring(from: cursor)
    }

    private static func sub(_ r: NSRegularExpression, _ s: String, _ template: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    /// `workflowOneLine`: the first prose sentence of a reply as plain words. Headings, tables and
    /// fenced code are skipped and indented text is a fallback; code keeps its text, globs and
    /// snake_case keep their marks.
    public static func oneLine(_ text: String) -> String {
        var fence: String?
        var fenceQuoteDepth = 0
        var indented: String?
        var found: String?
        let ns = text as NSString
        var lines: [String] = []
        var cursor = 0
        for m in lineBreak.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            lines.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        lines.append(ns.substring(from: cursor))
        for candidate in lines {
            let quote = match(quotePrefix, candidate).map { (candidate as NSString).substring(with: $0.range) } ?? ""
            let quoteDepth = quote.filter { $0 == ">" }.count
            let content = (candidate as NSString).substring(from: (quote as NSString).length)
            let fm = match(fenceLine, content)
            let marker = fm.flatMap { group($0, 1, content) }
            let rest = fm.flatMap { group($0, 2, content) } ?? ""
            if quoteDepth < fenceQuoteDepth { fence = nil }
            if let open = fence {
                if quoteDepth == fenceQuoteDepth, marker?.hasPrefix(open) == true, rest.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    fence = nil
                }
                continue
            }
            if let marker, !(marker.hasPrefix("`") && rest.contains("`")) {
                fence = marker
                fenceQuoteDepth = quoteDepth
                continue
            }
            if match(skipLine, content) != nil || candidate.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("|") { continue }
            if match(indentedLine, content) == nil { found = candidate; break }
            if indented == nil { indented = candidate }
        }
        let line = (found ?? indented ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var code: [String] = []
        let marked = sub(leadMark, sub(leadQuotes, line, ""), "")
        let stripped = replace(codeSpan, marked) { m in
            code.append(group(m, 2, marked) ?? "")
            return "\u{0}\(code.count - 1)\u{0}"
        }
        let plain = sub(stars, sub(underscores, stripLinks(stripped), "$2"), "$2")
        var sentence = plain
        if let end = match(sentenceEnd, plain) {
            sentence = (plain as NSString).substring(to: end.range.location + end.range.length)
        }
        return replace(placeholder, sentence) { m in
            let whole = (sentence as NSString).substring(with: m.range)
            return Int(group(m, 1, sentence) ?? "").flatMap { code.indices.contains($0) ? code[$0] : nil } ?? whole
        }
    }

    /// `stripMarkdownLinks` over one line: a link or image reads as its label, and balanced or
    /// escaped brackets inside the label stay.
    static func stripLinks(_ text: String) -> String {
        let t = Array(text.utf16)
        let n = t.count
        // `\!`, `\\`, `\[`, `\]`, `![`, `[` or `]` at or after i.
        func token(_ from: Int) -> (at: Int, len: Int)? {
            var i = from
            while i < n {
                let c = t[i]
                if c == 92, i + 1 < n, [33, 92, 91, 93].contains(t[i + 1]) { return (i, 2) }
                if c == 33, i + 1 < n, t[i + 1] == 91 { return (i, 2) }
                if c == 91 || c == 93 { return (i, 1) }
                i += 1
            }
            return nil
        }
        func isSpace(_ c: UInt16) -> Bool { c == 32 || (c >= 9 && c <= 13) }
        func skipSpace(_ i: Int) -> Int { var i = i; while i < n, isSpace(t[i]) { i += 1 }; return i }
        func tail(_ start: Int) -> Int? {
            let end = skipSpace(start)
            guard end < n else { return nil }
            if t[end] == 41 { return end + 1 }
            let q = t[end]
            guard end != start, q == 34 || q == 39 || q == 40 else { return nil }
            let close: UInt16 = q == 40 ? 41 : q
            var j = end + 1
            while j < n {
                if t[j] == 92, j + 1 < n, t[j + 1] == 92 || t[j + 1] == q || (q == 40 && t[j + 1] == 41) { j += 2; continue }
                if t[j] == q || (q == 40 && t[j] == 41) { break }
                j += 1
            }
            guard j < n, t[j] == close else { return nil }
            let after = skipSpace(j + 1)
            return after < n && t[after] == 41 ? after + 1 : nil
        }
        func destination(_ start: Int) -> Int? {
            guard start < n, t[start] == 40 else { return nil }
            let href = skipSpace(start + 1)
            if href < n, t[href] == 60 {
                var j = href + 1
                while j < n {
                    if t[j] == 92, j + 1 < n, [92, 60, 62].contains(t[j + 1]) { j += 2; continue }
                    if [60, 62, 13, 10].contains(t[j]) { break }
                    j += 1
                }
                if j > href + 1, j < n, t[j] == 62, let end = tail(j + 1) { return end }
            }
            var j = href
            var depth = 0
            while true {
                guard j < n else { return depth == 0 ? tail(n) : nil }
                let c = t[j]
                if c == 92 {
                    j += j + 1 < n && [40, 41, 92].contains(t[j + 1]) ? 2 : 1
                    continue
                }
                if c == 40 {
                    if depth == 32 { return nil }
                    depth += 1
                } else if c == 41 && depth > 0 {
                    depth -= 1
                } else if c == 41 || (c >= 1 && c <= 32) || c == 0x7f {
                    return depth == 0 ? tail(j) : nil
                }
                j += 1
            }
        }
        var openers: [(index: Int, image: Bool, generation: Int)] = []
        var matched = Set<Int>()
        var ends: [Int: Int] = [:]
        var generation = 0
        var at = 0
        while let tok = token(at) {
            at = tok.at + tok.len
            let first = t[tok.at]
            if first != 92, t[tok.at + tok.len - 1] == 91 {
                openers.append((tok.at, tok.len == 2, generation))
                continue
            }
            guard tok.len == 1, first == 93, let opener = openers.popLast() else { continue }
            if !opener.image && opener.generation != generation { continue }
            guard let end = destination(tok.at + 1) else { continue }
            if !opener.image { generation += 1 }
            matched.insert(opener.index)
            ends[tok.at] = end
            at = end
        }
        if matched.isEmpty { return text }
        var out: [UInt16] = []
        var cursor = 0
        var depth = 0
        at = 0
        while let tok = token(at) {
            at = tok.at + tok.len
            if matched.contains(tok.at) {
                out += t[cursor..<tok.at]
                cursor = at
                depth += 1
            } else if let end = ends[tok.at] {
                out += t[cursor..<tok.at]
                cursor = end
                at = end
                depth -= 1
            } else if depth > 0, t[tok.at] == 92 {
                out += t[cursor..<tok.at]
                out.append(t[tok.at + 1])
                cursor = at
            }
        }
        out += t[cursor..<n]
        return String(utf16CodeUnits: out, count: out.count)
    }

    /// `workflowSaidStart`: the start of a long reply, cut where a paragraph ends outside fenced
    /// code; nil when all of it fits.
    public static func saidStart(_ said: String, limit: Int) -> String? {
        let normalized = sub(lineBreak, said, "\n")
        guard (normalized as NSString).length > limit else { return nil }
        let ns = normalized as NSString
        var paragraphs: [String] = []
        var fence: String?
        var cursor = 0
        var gaps = paragraphGap.matches(in: normalized, range: NSRange(location: 0, length: ns.length)).map(\.range)
        gaps.append(NSRange(location: ns.length, length: 0))
        var lastGap = ""
        for gap in gaps {
            let part = ns.substring(with: NSRange(location: cursor, length: gap.location - cursor))
            if fence == nil { paragraphs.append(part) } else { paragraphs[paragraphs.count - 1] += lastGap + part }
            for line in part.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
                guard let m = match(fenceLine, line), let marker = group(m, 1, line) else { continue }
                let rest = group(m, 2, line) ?? ""
                if let open = fence {
                    if marker.hasPrefix(open) && rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fence = nil }
                } else if !(marker.hasPrefix("`") && rest.contains("`")) {
                    fence = marker
                }
            }
            lastGap = ns.substring(with: gap)
            cursor = gap.location + gap.length
        }
        var kept = paragraphs[0]
        for p in paragraphs.dropFirst() {
            if kept.utf16.count + p.utf16.count + 2 > limit { break }
            kept += "\n\n" + p
        }
        if kept.utf16.count > limit * 2 {
            let k = Array(kept.utf16)
            if let space = k[..<min(k.count, limit + 1)].lastIndex(of: 0x20), space > 0 {
                kept = String(utf16CodeUnits: Array(k[..<space]), count: space) + "…"
            } else {
                // Cut at the limit, never inside a character such as a flag or a skin-toned emoji.
                var units = 0
                var head = ""
                for ch in kept {
                    let w = ch.utf16.count
                    if units + w > limit { break }
                    units += w
                    head.append(ch)
                }
                kept = head + "…"
            }
        }
        return kept == normalized ? nil : kept
    }
}
