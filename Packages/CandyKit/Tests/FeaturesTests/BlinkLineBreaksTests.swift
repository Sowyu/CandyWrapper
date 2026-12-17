import AppKit
import Testing
import DesignSystem
@testable import Features

/// Chromium kept "notes/a.txt" whole in the 6316 bubble where Core Text broke after the slash (live compare, 2026-12-17).
@MainActor
struct BlinkLineBreaksTests {
    private let font = NSFont.systemFont(ofSize: 14)
    private let text = "documentation notes/a.txt"

    private func width(_ s: String) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font])), nil, nil, nil))
    }

    @Test func noBreakBetweenASlashAndALetterOrDigit() {
        #expect(!BlinkLineBreaks.allowsBreak("notes/a.txt", at: 6))
        #expect(!BlinkLineBreaks.allowsBreak("1/2", at: 2))
        #expect(BlinkLineBreaks.allowsBreak("a/ b", at: 3))
        #expect(BlinkLineBreaks.allowsBreak("a b", at: 2))
        #expect(BlinkLineBreaks.allowsBreak("notes/", at: 6))
    }

    /// Room for "documentation notes/" but not the whole path: the path moves to the second line whole.
    @Test func plainTextKeepsThePathWhole() {
        let room = width("documentation notes/") + 1
        let layout = TextBlockLayout(NSAttributedString(string: text, attributes: [.font: font]), width: room, lineHeight: 20)
        #expect(layout.lines.count == 2)
        #expect(layout.widths[0] < width("documentation notes/") - 10)
    }

    @Test func markdownKeepsThePathWhole() {
        let room = width("documentation notes/") + 1
        let box = MarkdownTextBox(NSAttributedString(string: text, attributes: [.font: font]), width: room, lineHeight: 20, strut: font, lazy: false)
        #expect(box.lineCount == 2)
        #expect(box.usedWidth < width("documentation notes/") - 10)
    }
}
