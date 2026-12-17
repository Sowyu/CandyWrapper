import AppKit
import Testing
@testable import Features

/// 0d9e6b73fe (threadFindHighlights.browser.test.tsx at 6360): after a CRLF in a quoted response comment the
/// highlight covers the matched text. Find matches the drawn string's own UTF-16 units, so CRLF needs no mapping.
struct FindCRLF6360Tests {
    @Test func matchesAfterACRLFCoverTheMatchedText() {
        let text = "first\r\nneedle"
        let ns = text as NSString
        #expect(ThreadFindText.occurrences(text, "needle").map { ns.substring(with: $0) } == ["needle"])
        #expect(ThreadFindText.occurrences(text, "first needle").map { ns.substring(with: $0) } == ["first\r\nneedle"])
        let indexed = ThreadFindText.index(NSAttributedString(string: text))
        #expect(indexed.text == text && indexed.sources.count == ns.length)
    }
}
