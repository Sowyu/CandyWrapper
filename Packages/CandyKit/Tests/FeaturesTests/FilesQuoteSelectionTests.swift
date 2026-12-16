import AppKit
import Testing
import T3Protocol
@testable import Features

/// 6316 FileSelectionToolbar.tsx (#52099): selected lines quote into the composer as a comment with no words, and
/// the sent message reads it as a file excerpt.
@MainActor
struct FilesQuoteSelectionTests {
    @Test func aSelectionCoversTheLinesT3Counts() {
        // "a\nbb\nccc\n": lines start at 0, 2 and 5.
        let starts = [0, 2, 5]
        #expect(CodeFileView.selectedLines(NSRange(location: 0, length: 1), lineStarts: starts) == 1...1)
        #expect(CodeFileView.selectedLines(NSRange(location: 1, length: 5), lineStarts: starts) == 1...3)
        // Ending at column 0 of line 3 stops at line 2.
        #expect(CodeFileView.selectedLines(NSRange(location: 0, length: 5), lineStarts: starts) == 1...2)
        #expect(CodeFileView.selectedLines(NSRange(location: 3, length: 0), lineStarts: starts) == nil)
    }

    @Test func quoteSendsTheLinesAndClearsTheSelection() throws {
        let view = CodeFileView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.setText("let a = 1\nlet b = 2\nlet c = 3\n", path: "a.swift")
        var quoted: ClosedRange<Int>?
        view.onQuoteLines = { quoted = $0 }
        view.textView.setSelectedRange(NSRange(location: 4, length: 12))
        let bar = try #require(view.selectionToolbar)
        #expect(bar.comment == nil)
        bar.quote.action?()
        #expect(quoted == 1...2)
        #expect(view.selectionToolbar == nil)
        #expect(view.textView.selectedRange().length == 0)
    }

    @Test func aQuoteReadsAsAFileExcerpt() {
        let quote = FileCommentContext.record(path: "src/a.swift", contents: "x\ny```z\n", startLine: 1, endLine: 2, text: "")
        let comment = FileCommentContext.record(path: "src/a.swift", contents: "x\ny\n", startLine: 1, endLine: 1, text: "why")
        #expect(ReviewCommentDetailsView.isFileQuote(quote) && !ReviewCommentDetailsView.isFileQuote(comment))
        #expect(ReviewCommentDetailsView.sectionTitle(quote) == "File excerpt")
        #expect(ReviewCommentDetailsView.sectionTitle(comment) == "File comment")
        #expect(ReviewCommentDetailsView.fence("swift", "x\ny```z\n") == "````swift\nx\ny```z\n````")
    }
}
