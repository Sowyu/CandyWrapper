import Foundation
import T3Protocol

/// Thread links in pasted text become thread chips: `replaceThreadLinks` (packages/shared/src/threadLinks.ts:621-678
/// at 6347) and `threadLinkContextReferences` (composerContextReferences.ts:113-154). Links inside code fences and
/// code spans, HTML tag attributes and other Markdown links' destinations stay as written. Offsets are UTF-16 units,
/// as in JS, so every pattern runs on `NSString`.
public enum ComposerThreadLinks {
    // MARK: Patterns (threadLinks.ts:14-90)

    /// JS `\s`, which ICU's `\s` does not match exactly.
    static let space = #"\t\n\x{0B}\f\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"#
    static let hostedSegment = #"[A-Za-z0-9_%-]+(?:\.+[A-Za-z0-9_%-]+)*"#
    static let hostedLink = #"https://app\.t3\.codes/threads/"# + hostedSegment + "/" + hostedSegment
    static let threadHref = #"t3-thread://v[12]/"#
    static let label = #"(?:\\[^\n]|[^\\\[\]\n<`])*"#
    static let listMarkers = #"(?:(?:[-*+]|[0-9]{1,9}[.)])[ \t]+)*"#
    static let quotePrefix = try! NSRegularExpression(pattern: #"^([ \t]*"# + listMarkers + #")(>(?:[ \t]*>)+)"#, options: .anchorsMatchLines)
    static let afterQuote = #"(?:(?<=>)[ \t]*)?"#
    static let openerListMarkers = #"(?:(?:[-*+]|[0-9]{1,9}[.)])[ \t]{1,4}(?![ \t]))*"#
    static func fencedCode(_ char: String, _ name: String) -> String {
        let bq = "\(name)Bq"
        let info = char == "`" ? #"[^`\r\n]*"# : #"[^\r\n]*"#
        let closer = #"[ \t]*\k<\#(bq)>\#(afterQuote)\k<\#(name)>\#(char)*(?!\#(char))[ \t]*\r?$"#
        return #"^[ \t]*\#(openerListMarkers)(?<\#(bq)>(?:>(?:[ \t]*>)*)?)(?:(?<=>)[ \t]{0,4}(?![ \t])\#(openerListMarkers))?(?<\#(name)>\#(char){3,}(?!\#(char)))\#(info)(?=\r?$)(?:(?:\r\n?|\n)(?!\#(closer))[ \t]*\k<\#(bq)>[^\r\n]*)*(?:(?:\r\n?|\n)\#(closer))?"#
    }
    static let spanBreakLine = try! NSRegularExpression(
        pattern: #"[ \t>]*(?:\r?$|#{1,6}(?:[ \t]|\r?$)|(?:[-*+]|[0-9]{1,9}[.)])[ \t]|`{3,}[^`\r\n]*\r?$|~{3,})"#,
        options: [.anchorsMatchLines])
    static let linePrefix = try! NSRegularExpression(pattern: #"([ \t]*)(>|(?:[-*+]|[0-9]{1,9}[.)])[ \t]+)?"#)
    static let thematicBreak = try! NSRegularExpression(pattern: #"^(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})\r?$"#)
    static let setextUnderline = try! NSRegularExpression(pattern: #"^(?:-+|=+)[ \t]*\r?$"#)
    static let endsParagraph = try! NSRegularExpression(pattern: #"^(?:[ \t\r]*$|[ \t]*#{1,6}(?:[ \t]|$)|[ \t]*`{3,}[^`]*$|[ \t]*~{3,})"#)
    static let escapedCharacter = #"\\[!-/:-@\[-`{-~]"#
    static let destinationPadding = #"[ \t]*(?:(?:\r\n?|\n)[ \t]*)?"#
    static let destinationEnd = destinationPadding + #"\)"#
    /// Run `anchored` at an offset, where `^` would not match: JS runs it on `markdown.slice(i)`.
    static let paddedDestinationEnd = try! NSRegularExpression(pattern: destinationEnd)
    static let threadDestination = #"(?:(?:<(?<angleHref>\#(threadHref)[^\#(space)<>]+|\#(hostedLink))>|(?<href>\#(hostedLink)))\#(destinationEnd)|(?<customHref>\#(threadHref)))"#
    static let titleBreak = #"(?:\r\n?|\n)(?![ \t]*(?:\r|\n))"#
    static func titleChars(_ forbidden: String) -> String { #"(?:\\(?:[^\r\n]|(?=\r|\n))|[^\#(forbidden)\\\r\n]|\#(titleBreak))*"# }
    static let linkTitle = #"(?:"\#(titleChars("\""))"|'\#(titleChars("'"))'|\(\#(titleChars("()"))\))"#
    static let titleSeparator = #"(?=[ \t\r\n])"# + destinationPadding
    static let linkTitleEnd = try! NSRegularExpression(pattern: titleSeparator + linkTitle + destinationEnd)
    static let trailingPunctuation = #"?!.,:;*_~'")"#
    static let linkPatterns = [
        #"\[(?<label>\#(label))\]\(\#(destinationPadding)\#(threadDestination)"#,
        #"\[\#(label)\]\((?:\#(destinationPadding)(?:<[^<>\r\n]*>(?:\#(titleSeparator)\#(linkTitle))?\#(destinationEnd)|\#(linkTitle)\#(destinationEnd)|(?<siteHref>(?=[^\#(space))])))|\#(destinationEnd))"#,
        #"<(?<autolink>\#(threadHref)[^\#(space)<>]+|\#(hostedLink))>"#,
        #"(?<![A-Za-z0-9%/?#=&@+-])(?<bare>\#(hostedLink))(?!(?:[\#(trailingPunctuation)]|&[A-Za-z]+;)*(?:[A-Za-z0-9_%/#+=@$-]|&(?![A-Za-z]+;)))"#,
    ].joined(separator: "|")
    static let threadLinkOutsideCode = try! NSRegularExpression(
        pattern: [escapedCharacter, fencedCode("`", "bt"), fencedCode("~", "tl"), "(?<spanTicks>`+)", linkPatterns].joined(separator: "|"),
        options: .anchorsMatchLines)
    static let htmlTagScan = try! NSRegularExpression(
        pattern: [escapedCharacter, fencedCode("`", "bt"), fencedCode("~", "tl"), "(?<ticks>`+)",
                  #"<[A-Za-z][A-Za-z0-9-]*(?:[\#(space)]+[A-Za-z_:][A-Za-z0-9_.:-]*(?:[\#(space)]*=[\#(space)]*(?:[^\#(space)"'=<>`]+|'[^']*'|"[^"]*"))?)*[\#(space)]*/?>"#,
                 ].joined(separator: "|"),
        options: .anchorsMatchLines)
    static let htmlTagStart = try! NSRegularExpression(pattern: #"<[A-Za-z][A-Za-z0-9-]*[\#(space)]"#)
    /// `INDENTED_CODE_LINE`, narrowed to lines with text after the indent: a blank line holds no code.
    static let indentedCodeLine = try! NSRegularExpression(pattern: #"^[ \t>*+\-0-9.)]*(?: {4}|\t)[ \t]*[^ \t\r\n]"#, options: .anchorsMatchLines)
    static let fenceLikeLine = try! NSRegularExpression(pattern: #"^[ \t>*+\-0-9.)]*(?:`{3}|~{3})"#, options: .anchorsMatchLines)
    static let listItemLine = try! NSRegularExpression(pattern: #"^[ \t>]*(?:[-*+]|[0-9]{1,9}[.)])(?:[ \t]|\r?$)"#, options: .anchorsMatchLines)
    static let unescape = try! NSRegularExpression(pattern: #"\\([!-/:-@\[-`{-~])"#)

    /// `lastIndex` semantics: lookbehinds see text before `from`, and `^` doesn't match there unless a line starts.
    static func match(_ re: NSRegularExpression, _ s: NSString, from: Int, anchored: Bool = false) -> NSTextCheckingResult? {
        guard from <= s.length else { return nil }
        var options: NSRegularExpression.MatchingOptions = [.withTransparentBounds, .withoutAnchoringBounds]
        if anchored { options.insert(.anchored) }
        return re.firstMatch(in: s as String, options: options, range: NSRange(location: from, length: s.length - from))
    }
    static func test(_ re: NSRegularExpression, _ s: NSString) -> Bool { match(re, s, from: 0) != nil }
    static func group(_ m: NSTextCheckingResult, _ name: String, in s: NSString) -> String? {
        let r = m.range(withName: name)
        return r.location == NSNotFound ? nil : s.substring(with: r)
    }

    public static func hasThreadLinks(_ markdown: String) -> Bool {
        markdown.contains("t3-thread://v") || markdown.contains(ThreadLink.hostedPrefix)
    }

    // MARK: Code spans (threadLinks.ts:92-174)

    struct Line { var start: Int; var depth: Int; var breaksSpan: Bool }

    static func codeSpanLines(_ markdown: NSString) -> [Line] {
        var lines: [Line] = []
        var listIndents: [Int] = []
        var paragraphDepth: Int?
        var start = 0
        while start < markdown.length || (start == 0 && lines.isEmpty) {
            // Lines keep their own break: `\n`, a lone `\r`, or `\r\n`.
            var end = start
            while end < markdown.length, markdown.character(at: end) != 10, markdown.character(at: end) != 13 { end += 1 }
            var rawEnd = end
            if rawEnd < markdown.length {
                rawEnd += markdown.character(at: rawEnd) == 13 && rawEnd + 1 < markdown.length && markdown.character(at: rawEnd + 1) == 10 ? 2 : 1
            }
            let line = markdown.substring(with: NSRange(location: start, length: end - start)) as NSString
            var offset = 0, depth = 0, hasList = false, listOffset = 0
            while offset < line.length {
                guard let prefix = match(linePrefix, line, from: offset, anchored: true) else { break }
                let indent = line.substring(with: prefix.range(at: 1)).replacingOccurrences(of: "\t", with: "    ").utf16.count
                if listOffset == 0, paragraphDepth == nil, indent < (depth < listIndents.count ? listIndents[depth] : 0),
                   !(line as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    listIndents.removeSubrange(min(depth, listIndents.count)...)
                }
                let containerIndent = depth < listIndents.count ? listIndents[depth] : 0
                let continuedIndent = indent >= containerIndent ? containerIndent : 0
                let marker = prefix.range(at: 2)
                if marker.location == NSNotFound || indent - continuedIndent > 3 { break }
                offset = NSMaxRange(prefix.range)
                let markerText = line.substring(with: marker)
                if markerText == ">" {
                    depth += 1
                    listOffset = 0
                    if offset < line.length, [32, 9].contains(line.character(at: offset)) { offset += 1 }
                } else {
                    listOffset += indent + markerText.replacingOccurrences(of: "\t", with: "    ").utf16.count
                    while listIndents.count <= depth { listIndents.append(0) }
                    listIndents[depth] = listOffset
                    hasList = true
                }
            }
            let content = line.substring(from: offset) as NSString
            let text = (content as String).drop { $0.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) } }
            let leading = content.substring(to: content.length - String(text).utf16.count)
            let indent = leading.replacingOccurrences(of: "\t", with: "    ").utf16.count
            let containerIndent = hasList ? 0 : (depth < listIndents.count ? listIndents[depth] : 0)
            let lazy = indent < containerIndent || depth < (paragraphDepth ?? 0)
            let textNS = String(text) as NSString
            let breaksSpan = !hasList && (lazy ? indent : indent - containerIndent) <= 3
                && (test(thematicBreak, textNS) || (paragraphDepth != nil && !lazy && test(setextUnderline, textNS)))
            let ends = breaksSpan || test(endsParagraph, content)
            let effectiveDepth = ends || hasList ? depth : max(depth, paragraphDepth ?? 0)
            lines.append(Line(start: start, depth: effectiveDepth, breaksSpan: breaksSpan))
            paragraphDepth = ends ? nil : effectiveDepth
            if rawEnd == start { break }
            start = rawEnd
        }
        return lines
    }

    static func findCodeSpanEnd(_ markdown: NSString, _ openIndex: Int, _ tickCount: Int, _ lines: [Line], _ lineIndex: Int) -> Int {
        var lineIndex = lineIndex
        let openDepth = lines[lineIndex].depth
        var i = openIndex + tickCount
        while i < markdown.length {
            if markdown.character(at: i) == 96 {
                var runEnd = i + 1
                while runEnd < markdown.length, markdown.character(at: runEnd) == 96 { runEnd += 1 }
                if runEnd - i == tickCount { return runEnd }
                i = runEnd - 1
            } else if lineIndex + 1 < lines.count, i + 1 == lines[lineIndex + 1].start {
                lineIndex += 1
                let line = lines[lineIndex]
                if match(spanBreakLine, markdown, from: i + 1, anchored: true) != nil || line.breaksSpan || line.depth > openDepth { return -1 }
            }
            i += 1
        }
        return -1
    }

    // MARK: Masking and parse fallback (threadLinks.ts:478-587)

    /// `maskHtmlTags`: a tag holding a backtick or a thread URL becomes `<;;;`, keeping offsets and line breaks.
    static func maskHtmlTags(_ markdown: NSString) -> NSString {
        guard test(htmlTagStart, markdown) else { return markdown }
        var units = Array((markdown as String).utf16)
        var lines: [Line]?
        var lineIndex = 0
        var from = 0
        while let m = match(htmlTagScan, markdown, from: from) {
            from = NSMaxRange(m.range) > m.range.location ? NSMaxRange(m.range) : m.range.location + 1
            if let ticks = group(m, "ticks", in: markdown) {
                let all = lines ?? codeSpanLines(markdown)
                lines = all
                while lineIndex + 1 < all.count, all[lineIndex + 1].start <= m.range.location { lineIndex += 1 }
                let end = findCodeSpanEnd(markdown, m.range.location, ticks.utf16.count, all, lineIndex)
                if end != -1 { from = end }
            } else {
                let tag = markdown.substring(with: m.range)
                guard tag.hasPrefix("<"), tag.contains("`") || hasThreadLinks(tag) else { continue }
                for i in (m.range.location + 1)..<NSMaxRange(m.range) where units[i] != 10 && units[i] != 13 { units[i] = 59 }
            }
        }
        return String(utf16CodeUnits: units, count: units.count) as NSString
    }

    /// `threadLinkSource`: spacing between nested quote markers moves before them, so fence depth matches.
    static func threadLinkSource(_ text: NSString) -> NSString {
        let out = NSMutableString(string: text as String)
        for m in quotePrefix.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
            let quote = text.substring(with: m.range(at: 2))
            let markers = quote.filter { $0 != " " && $0 != "\t" }
            let spaced = String(repeating: " ", count: quote.utf16.count - markers.utf16.count) + markers
            out.replaceCharacters(in: m.range(at: 2), with: spaced)
        }
        return out
    }

    // MARK: Destinations (threadLinks.ts:589-610)

    static func readDestination(_ markdown: NSString, _ m: NSTextCheckingResult, customHref: String?) -> (href: String?, end: Int) {
        let start = NSMaxRange(m.range) - (customHref?.utf16.count ?? 0)
        let unescaped = { (end: Int) in
            let raw = markdown.substring(with: NSRange(location: start, length: end - start))
            return unescape.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: (raw as NSString).length), withTemplate: "$1")
        }
        var i = start, depth = 0
        while i < markdown.length {
            let ch = markdown.character(at: i)
            if ch == 92, i + 1 < markdown.length, isASCIIPunctuation(markdown.character(at: i + 1)) {
                i += 1
            } else if ch == 40 {
                depth += 1
                // micromark rejects deeper nesting; the cap also bounds rescans of repeated `[x](` openers.
                if depth > 32 { break }
            } else if ch == 41 {
                if depth == 0 { return (unescaped(i), i + 1) }
                depth -= 1
            } else if isSpaceOrControl(ch) {
                if depth == 0, let padding = match(paddedDestinationEnd, markdown, from: i, anchored: true) {
                    return (unescaped(i), NSMaxRange(padding.range))
                }
                let skip = depth == 0 ? match(linkTitleEnd, markdown, from: i, anchored: true) : nil
                return (nil, skip.map { NSMaxRange($0.range) } ?? m.range.location + 1)
            }
            i += 1
        }
        return (nil, m.range.location + 1)
    }

    static func isASCIIPunctuation(_ c: unichar) -> Bool {
        (33...47).contains(c) || (58...64).contains(c) || (91...96).contains(c) || (123...126).contains(c)
    }
    /// JS `/[\s\p{Cc}]/u` on one UTF-16 unit.
    static func isSpaceOrControl(_ c: unichar) -> Bool {
        c < 0x20 || (0x7F...0x9F).contains(c) || c == 0x20 || c == 0xA0 || c == 0x1680 || (0x2000...0x200A).contains(c)
            || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF
    }

    // MARK: Replacing

    /// `replaceThreadLinks`: rewrites each link outside code that `replace` answers for. `label` is a Markdown
    /// link's own text.
    public static func replace(_ markdown: String, _ replace: (ThreadLink, String?) -> String?) -> String {
        guard hasThreadLinks(markdown) else { return markdown }
        if markdown.hasPrefix("\u{FEFF}") { return "\u{FEFF}" + self.replace(String(markdown.dropFirst()), replace) }
        let original = markdown as NSString
        let text = maskHtmlTags(original)
        // ponytail: T3 parses with remark when an indented line could be code, a list could end a fence or a
        // reference definition may appear (`parsedLinkSource`); links then stay as written here. A label that
        // nests (`mayHaveComplexLabel`) reads flat, as T3 does when its parse fails. Port the parse pass if
        // pasted links in such text should become chips too.
        if markdown.contains("]:") || test(indentedCodeLine, original)
            || (text != original && test(fenceLikeLine, original))
            || (test(listItemLine, original) && test(fenceLikeLine, original)) { return markdown }
        let source = threadLinkSource(text)
        var result = ""
        var cursor = 0
        var lines: [Line]?
        var lineIndex = 0
        var from = 0
        while let m = match(threadLinkOutsideCode, source, from: from) {
            from = NSMaxRange(m.range)
            if let ticks = group(m, "spanTicks", in: source) {
                let all = lines ?? codeSpanLines(text)
                lines = all
                while lineIndex + 1 < all.count, all[lineIndex + 1].start <= m.range.location { lineIndex += 1 }
                let end = findCodeSpanEnd(text, m.range.location, ticks.utf16.count, all, lineIndex)
                if end != -1 { from = end }
                continue
            }
            var href = group(m, "angleHref", in: original) ?? group(m, "href", in: original)
                ?? group(m, "autolink", in: original) ?? group(m, "bare", in: original)
            if let custom = group(m, "customHref", in: original) {
                (href, from) = readDestination(original, m, customHref: custom)
            } else if m.range(withName: "siteHref").location != NSNotFound {
                from = readDestination(original, m, customHref: nil).end
            }
            guard let href, let link = ThreadLink(href: href) else { continue }
            let labelRange = m.range(withName: "label")
            let label = labelRange.location == NSNotFound || labelRange.length == 0 ? nil : original.substring(with: labelRange)
            guard let rewritten = replace(link, label) else { continue }
            result += original.substring(with: NSRange(location: cursor, length: m.range.location - cursor)) + rewritten
            cursor = from
        }
        return cursor == 0 ? markdown : result + original.substring(from: cursor)
    }

    // MARK: Chips (composerContextReferences.ts:113-154)

    /// `threadLinkLabelText` for the common case: Markdown escapes resolved.
    /// ponytail: T3 renders the label with remark, so emphasis and entities resolve too; port if chips show them.
    static func labelText(_ label: String) -> String {
        unescape.stringByReplacingMatches(in: label, range: NSRange(location: 0, length: (label as NSString).length), withTemplate: "$1")
    }

    /// Pasted thread links as thread chip references. A record the copy carried names the chip, else the thread's
    /// title here, else the link's own label. `accept` gives the chip's id, or nil to keep the link. A v1 link
    /// names no machine, so it stays a link.
    public static func contextReferences(_ text: String, copied: [JSONValue], title: (String, String) -> String?,
                                         accept: (JSONValue) -> String? = { $0["contextId"]?.stringValue }) -> (text: String, records: [JSONValue]) {
        var records: [String: JSONValue] = [:]
        var order: [String] = []
        let rewritten = replace(text) { link, label in
            guard let environmentId = link.environmentId else { return nil }
            let candidates = [link] + (link.percentDecoded.map { [$0] } ?? [])
            let found = copied.first { record in
                record["kind"]?.stringValue == "thread" && candidates.contains {
                    record["environmentId"]?.stringValue == environmentId && record["threadId"]?.stringValue == $0.threadId
                }
            } ?? candidates.compactMap { c in title(environmentId, c.threadId).map { ComposerContext.threadRecord(threadId: c.threadId, title: $0, environmentId: environmentId) } }.first
                ?? ComposerContext.threadRecord(threadId: link.threadId, title: label.map { labelText($0).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Thread",
                                                environmentId: environmentId)
            let env = found["environmentId"]?.stringValue ?? "", threadId = found["threadId"]?.stringValue ?? ""
            // Threads on two machines can share an id, as an imported provider session does.
            let owner = "\(env)/\(threadId)"
            let foundId = found["contextId"]?.stringValue ?? ""
            var chipId = foundId
            var attempt = 0
            while let taken = records[chipId], "\(taken["environmentId"]?.stringValue ?? "")/\(taken["threadId"]?.stringValue ?? "")" != owner {
                chipId = ComposerContext.kindScopedId("thread", "\(owner)/\(attempt)")
                attempt += 1
            }
            var record = found
            if chipId != foundId, case .object(var fields) = record { fields["contextId"] = .string(chipId); record = .object(fields) }
            guard let contextId = accept(record) else { return nil }
            if records[chipId] == nil { order.append(chipId) }
            records[chipId] = record
            return ComposerContext.reference(.init(kind: "thread", contextId: contextId, label: record["label"]?.stringValue ?? "thread"))
        }
        return (rewritten, order.compactMap { records[$0] })
    }
}
