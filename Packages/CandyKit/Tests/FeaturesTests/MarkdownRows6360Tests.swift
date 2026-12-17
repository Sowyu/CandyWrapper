import AppKit
import Testing
@testable import Features

/// The last Markdown rows of the 6360 catch-up, checked against T3's own cases.
@MainActor
struct MarkdownRows6360Tests {
    static func links(_ markdown: String) -> [String] {
        func runs(_ blocks: [MarkdownBlock]) -> [InlineRun] {
            blocks.flatMap { block -> [InlineRun] in
                switch block {
                case .paragraph(let r), .heading(_, let r): r
                default: []
                }
            }
        }
        return runs(MarkdownDocument(parsing: markdown).blocks).compactMap { $0.link?.absoluteString }
    }

    /// a103941880 (#53852, markdownPipeline.test.ts): a raw `<a>` left open ends at a Markdown link, so the text after
    /// it is not inside an anchor and a bare path there still links.
    @Test func anOpenRawAnchorEndsAtAMarkdownLink() {
        let found = Self.links(#"<a href="x">outer [inner](https://other.com) /Users/me/app.ts:42"#)
        #expect(found.contains("https://other.com"), "\(found)")
        #expect(found.contains("/Users/me/app.ts:42"), "\(found)")
    }

    /// 0d9e6b73fe (#49190, threadFindHighlights.browser.test.tsx): a CRLF is one space to Find and two characters in
    /// the text, so the highlight after it lands on the match.
    @Test func findHighlightsTheRightTextAfterACRLF() {
        let box = MarkdownTextBox(NSAttributedString(string: "first\r\nneedle", attributes: [.font: NSFont.systemFont(ofSize: 13)]),
                                  width: 400, lineHeight: 20, strut: NSFont.systemFont(ofSize: 13))
        let text = box.text as NSString
        #expect(box.findRanges("needle").map { text.substring(with: $0) } == ["needle"])
        #expect(box.findRanges("first needle").map { text.substring(with: $0) } == ["first\r\nneedle"])
    }
}
