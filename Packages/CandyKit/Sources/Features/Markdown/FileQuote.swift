import AppKit
import DesignSystem
import T3Protocol

/// Quoted file lines in a sent message (6316 packages/client-runtime/src/userMessage.ts:68-110, #52099): the
/// message's file quotes leave its text and draw after it as `FileQuoteCard`s
/// (components/chat/UserMessageContextChips.tsx:81-134, TimelineUserMessageRow.tsx:1450-1454).
enum FileQuote {
    struct Quote: Equatable {
        var contextId: String
        /// The reference's Markdown, which copying the card gives back.
        var source: String
        var label: String
    }

    /// `splitUserMessageFileQuotes` (userMessage.ts:83-110): each reference to a file quote record leaves the text,
    /// with one space after it when the text before already ends in one.
    static func split(_ source: String, records: [String: JSONValue]) -> (text: String, quotes: [Quote]) {
        guard records.values.contains(where: { $0["kind"]?.stringValue == "review-comment" }), source.contains("t3-context:") else {
            return (source, [])
        }
        let ns = source as NSString
        var text = "", cursor = 0, quotes: [Quote] = []
        for token in ComposerInlineTokens.collect(source) {
            guard case .context(let kind, let contextId, let label) = token.kind, kind == "review-comment",
                  token.range.location >= cursor, let record = records[contextId], isFileQuote(record) else { continue }
            quotes.append(Quote(contextId: contextId, source: token.source, label: label))
            text += ns.substring(with: NSRange(location: cursor, length: token.range.location - cursor))
            cursor = NSMaxRange(token.range)
            if cursor < ns.length, ns.character(at: cursor) == 0x20, text.isEmpty || text.hasSuffix(" ") { cursor += 1 }
        }
        return (text + ns.substring(from: cursor), quotes)
    }

    /// A message context's records by context id.
    static func records(_ context: JSONValue?) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for record in context?["records"]?.arrayValue ?? [] {
            if let id = record["contextId"]?.stringValue { out[id] = record }
        }
        return out
    }

    /// A file quote record: a review comment on a file section, without words and not about a pull request.
    static func isFileQuote(_ record: JSONValue) -> Bool {
        guard record["kind"]?.stringValue == "review-comment", record["sectionId"] != nil else { return false }
        if let pr = record["pullRequest"], pr != .null { return false }
        return ReviewCommentDetailsView.isFileQuote(record)
    }

    /// `fileQuotePreview` (userMessage.ts:68-81): the first two lines, numbered from the range's `L<n>` or from
    /// `startIndex + 1`, and no code to color when a line passes 1,000 characters.
    static func preview(_ record: JSONValue) -> (lines: [(number: Int, text: String)], code: String?) {
        let range = record["rangeLabel"]?.stringValue ?? ""
        var first = 0
        if range.hasPrefix("L") { first = Int(range.dropFirst().prefix(while: \.isASCII).prefix(while: \.isNumber)) ?? 0 }
        if first == 0 { first = (record["startIndex"]?.intValue ?? 0) + 1 }
        // `diff.split(/\r?\n/, 2)`.
        // "\r\n" is one Character, so it becomes "\n" first; a lone "\r" stays text, as in T3.
        let diff = (record["diff"]?.stringValue ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let pieces = diff.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false).prefix(2).map(String.init)
        let lines = pieces.enumerated().map { (number: first + $0.offset, text: $0.element) }
        let code = lines.contains { $0.text.utf16.count > 1_000 } ? nil : lines.map(\.text).joined(separator: "\n")
        return (lines, code)
    }

    /// `reviewCommentContextLabel` (lib/composerContextRecords.ts:119-134) for a file quote: the file's name and its
    /// range. A diff range ("+12 to +14") keeps the record's label.
    static func label(_ record: JSONValue, fallback: String) -> String {
        let path = record["filePath"]?.stringValue ?? ""
        let range = record["rangeLabel"]?.stringValue ?? ""
        guard !path.isEmpty, range.range(of: #"^[+-]?\d+(?: to [+-]?\d+)?$"#, options: .regularExpression) == nil else { return fallback }
        return "\((path as NSString).lastPathComponent) \(range)"
    }

    /// CSS `saturate(amount)` on an sRGB color (Filter Effects 1, the `feColorMatrix` saturate matrix), as Chromium
    /// applies the shorthand.
    static func saturate(_ color: NSColor, _ s: CGFloat, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = color
            appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
            let r = resolved.redComponent, g = resolved.greenComponent, b = resolved.blueComponent
            func clamp(_ v: CGFloat) -> CGFloat { min(1, max(0, v)) }
            return NSColor(srgbRed: clamp((0.213 + 0.787 * s) * r + (0.715 - 0.715 * s) * g + (0.072 - 0.072 * s) * b),
                           green: clamp((0.213 - 0.213 * s) * r + (0.715 + 0.285 * s) * g + (0.072 - 0.072 * s) * b),
                           blue: clamp((0.213 - 0.213 * s) * r + (0.715 - 0.715 * s) * g + (0.072 + 0.928 * s) * b),
                           alpha: resolved.alphaComponent * alpha)
        }
    }

    /// `truncate`: the line cut to fit `width` with an ellipsis in the cut text's attributes.
    static func truncated(_ string: NSAttributedString, width: CGFloat) -> NSAttributedString {
        guard string.length > 0, TextLine(string).width > width else { return string }
        let ns = string.string as NSString
        func cut(_ length: Int) -> NSAttributedString {
            let end = length == 0 ? 0 : NSMaxRange(ns.rangeOfComposedCharacterSequence(at: length - 1))
            let out = NSMutableAttributedString(attributedString: string.attributedSubstring(from: NSRange(location: 0, length: end)))
            out.append(NSAttributedString(string: "…", attributes: string.attributes(at: max(0, end - 1), effectiveRange: nil)))
            return out
        }
        var lo = 0, hi = string.length - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if TextLine(cut(mid)).width <= width { lo = mid } else { hi = mid - 1 }
        }
        return cut(lo)
    }
}
