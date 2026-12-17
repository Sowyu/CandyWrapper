import Foundation

/// assistantTextSelection.ts:57-88. Positions and context use normalized UTF-16; the quote keeps whitespace.
public struct AssistantSelectionText: Equatable, Sendable {
    public let text: String
    public let start: Int
    public let end: Int
    public let prefix: String
    public let suffix: String

    public static func capture(_ text: String, range: NSRange) -> Self? {
        let source = text as NSString
        guard range.location >= 0, range.length > 0, range.upperBound <= source.length,
              Range(range, in: text) != nil else { return nil }
        func splitsSourcePair(_ offset: Int) -> Bool {
            offset > 0 && offset < source.length && (0xD800...0xDBFF).contains(source.character(at: offset - 1)) && (0xDC00...0xDFFF).contains(source.character(at: offset))
        }
        guard !splitsSourcePair(range.location), !splitsSourcePair(range.upperBound) else { return nil }
        let quote = source.substring(with: range)
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        func normalize(_ value: String) -> String { value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) }
        let normalized = normalize(text) as NSString
        var start = (normalize(source.substring(to: range.location)) as NSString).length
        if range.location > 0,
           normalize(source.substring(with: NSRange(location: range.location - 1, length: 1))) == " ",
           normalize(source.substring(with: NSRange(location: range.location, length: 1))) == " " { start -= 1 }
        let end = (normalize(source.substring(to: range.upperBound)) as NSString).length
        var prefixStart = max(0, start - 32), suffixEnd = min(normalized.length, end + 32)
        func splitsPair(_ offset: Int) -> Bool {
            offset > 0 && offset < normalized.length && (0xD800...0xDBFF).contains(normalized.character(at: offset - 1)) && (0xDC00...0xDFFF).contains(normalized.character(at: offset))
        }
        if splitsPair(prefixStart) { prefixStart += 1 }
        if splitsPair(suffixEnd) { suffixEnd -= 1 }
        return Self(text: quote, start: start, end: end,
                    prefix: normalized.substring(with: NSRange(location: prefixStart, length: start - prefixStart)),
                    suffix: normalized.substring(with: NSRange(location: end, length: suffixEnd - end)))
    }
}

extension ThreadAssistantCitation {
    public static func selection(environmentId: String, threadId: String, messageId: String, selection: AssistantSelectionText) -> Self {
        Self(environmentId: environmentId, threadId: threadId, messageId: messageId, text: selection.text,
             start: selection.start, end: selection.end, prefix: selection.prefix, suffix: selection.suffix)
    }
}

extension AssistantSelectionText {
    private static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)
    private static let words = try! NSRegularExpression(pattern: #"\s+|\S+"#)

    /// `findAssistantCitationText` (shared/assistantCitations.ts:252-292 at 6360) and `rawTextOffset`
    /// (assistantTextSelection.ts:192-206): where a saved quote sits in `text`, as a range of `text` itself.
    /// The saved offsets win only when the quote and its context are still there; otherwise the one place whose
    /// context matches, or the only place the quote appears at all. Saved offsets may drift, so they never break a tie.
    public static func locate(_ citation: ThreadAssistantCitation, in text: String) -> NSRange? {
        func normalize(_ s: String) -> NSString {
            whitespace.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: " ") as NSString
        }
        let normalized = normalize(text), quote = normalize(citation.text) as String
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let prefix = normalize(citation.prefix), suffix = normalize(citation.suffix)
        let q = (quote as NSString).length, n = normalized.length
        func matchesContext(_ start: Int, _ end: Int) -> Bool {
            let from = max(0, start - prefix.length)
            guard normalized.substring(with: NSRange(location: from, length: start - from)) == prefix as String else { return false }
            return normalized.substring(with: NSRange(location: end, length: min(suffix.length, n - end))) == suffix as String
        }
        var match: Int?
        if citation.start >= 0, citation.end - citation.start == q, citation.end <= n,
           normalized.substring(with: NSRange(location: citation.start, length: q)) == quote, matchesContext(citation.start, citation.end) {
            match = citation.start
        }
        var only: Int?, count = 0, from = 0
        while from <= n - q {
            let found = normalized.range(of: quote, options: .literal, range: NSRange(location: from, length: n - from))
            guard found.location != NSNotFound else { break }
            count += 1
            only = found.location
            from = found.location + 1
            guard matchesContext(found.location, found.location + q) else { continue }
            if let m = match, m != found.location { return nil }
            match = found.location
        }
        guard let start = match ?? (count == 1 ? only : nil) else { return nil }
        let raw = rawOffset(text, start), rawEnd = rawOffset(text, start + q)
        return rawEnd > raw ? NSRange(location: raw, length: rawEnd - raw) : nil
    }

    /// `rawTextOffset`: a whitespace run counts as one unit in the normalized text.
    private static func rawOffset(_ text: String, _ normalizedOffset: Int) -> Int {
        let ns = text as NSString
        var offset = 0
        for m in words.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let isSpace = whitespace.firstMatch(in: text, options: .anchored, range: m.range) != nil
            let length = isSpace ? 1 : m.range.length
            if normalizedOffset <= offset + length {
                return m.range.location + (isSpace && normalizedOffset > offset ? m.range.length : normalizedOffset - offset)
            }
            offset += length
        }
        return ns.length
    }
}
