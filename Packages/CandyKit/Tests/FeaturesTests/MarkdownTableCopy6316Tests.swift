import AppKit
import Testing
@testable import Features

/// "Copy for chat apps" and "Copy as PNG" (6316 markdown-clipboard.ts:828-862, MarkdownTable.tsx:97-115).
@MainActor struct MarkdownTableCopy6316Tests {
    private func runs(_ text: String) -> [InlineRun] { [InlineRun(text: text)] }

    @Test func chatTextAlignsColumnsWithWideCharacters() {
        let table = MarkdownTable(alignments: [.none, .right, .center],
                                  header: [runs("Name"), runs("Qty"), runs("Note")],
                                  rows: [[runs("東京"), runs("3"), runs("ok")], [runs("Rome"), runs("12"), runs("")]])
        let chat = MarkdownLayout.tableForChat(table)
        #expect(chat.text == """
        ```
        Name  Qty  Note
        ----  ---  ----
        東京    3   ok
        Rome   12
        ```
        """)
        #expect(chat.html == "<meta charset=\"utf-8\"><pre>Name  Qty  Note\n----  ---  ----\n東京    3   ok\nRome   12</pre>")
    }

    @Test func chatFenceOutrunsBackticksInCells() {
        let table = MarkdownTable(alignments: [.none], header: [runs("a ```b``` <c>")], rows: [])
        let chat = MarkdownLayout.tableForChat(table)
        #expect(chat.text.hasPrefix("````\n") && chat.text.hasSuffix("\n````"))
        #expect(chat.html.contains("&lt;c&gt;"))
    }

    @Test func monospaceWidthCountsWideGraphemesTwice() {
        #expect(MarkdownLayout.monospaceWidth("abc") == 3)
        #expect(MarkdownLayout.monospaceWidth("東京") == 4)
        #expect(MarkdownLayout.monospaceWidth("a👍🏽b") == 4)
        #expect(MarkdownLayout.monospaceWidth("é") == 1)
    }

    @Test func pngIsTwiceTheLaidOutSize() throws {
        let table = MarkdownTable(alignments: [.none, .none], header: [runs("A"), runs("B")], rows: [[runs("1"), runs("2")]])
        let data = try #require(MarkdownView.tablePNG(table, width: 300, appearance: NSAppearance(named: .aqua)!))
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == 2 * (300 + 24))
        #expect(rep.pixelsHigh > 40)
    }

    /// tablePng.ts:214-219: the whole table box, so a table that scrolls in a narrow view copies every column.
    @Test func pngOfAWideTableKeepsEveryColumn() throws {
        let words = (1...8).map { runs("Column\($0)LongHeaderName") }
        let table = MarkdownTable(alignments: Array(repeating: .none, count: 8), header: words, rows: [words])
        let data = try #require(MarkdownView.tablePNG(table, width: 300, appearance: NSAppearance(named: .aqua)!))
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide > 2 * (900 + 24))
    }
}
