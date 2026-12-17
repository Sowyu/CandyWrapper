import Testing
@testable import Features

/// timelineMinimapItems.test.ts at 6347: the minimap tooltip reads a reply as the chat shows it.
@MainActor
struct ThreadMinimapPreviewTests {
    @Test("the tooltip reads a reply as plain text", arguments: [
        // #53204
        ("Done.\n\n> [!warning]\n> The cache is cold.\n\n> [!TIP] Keep this.", "Done. The cache is cold. [!TIP] Keep this."),
        // #43681
        ("Done:\n\n- **Cache**: warm on start.\n- Run `vp test`, then [ship](https://example.com/ship).", "Done: Cache: warm on start. Run vp test, then ship."),
        ("- **One**\n  - two\n\n  three\n- ```\n  four\n  ```", "One two three four"),
        // f2a85d09d2 (#44457), 52c69fa110 (#53314), 107a69e1c2 (#53641) at 6360.
        ("Checked the cache first[^1] and it was stale.\n\n[^1]: Redis TTL is 60s.", "Checked the cache first and it was stale."),
        ("Press <kbd><kbd>Ctrl</kbd>+<kbd>C</kbd></kbd>, then <b>`vp test`.</b>", "Press Ctrl+C, then vp test."),
        ("<mark>**Note**: run</mark> <u>`vp test`.</u> <small>See *docs*.</small>", "Note: run vp test. See docs."),
    ])
    func reply(_ markdown: String, _ expected: String) {
        let item = ThreadMinimapItem(id: "turn-1", rowIndex: 0, userText: "", assistantText: markdown)
        #expect(item.resolvedPreview.assistant == expected)
    }

    @Test("the tooltip leaves out a prompt's alert marker (#53204)")
    func promptAlert() {
        let item = ThreadMinimapItem(id: "turn-1", rowIndex: 0, userText: "> [!NOTE]\n> Run the tests first.")
        #expect(item.resolvedPreview.user == "Run the tests first.")
    }

    @Test("a short rail groups neighbouring turns onto one strip (#44000)")
    func marks() {
        #expect(ThreadMinimapView.markCount(10, railHeight: 0) == 10)
        #expect(ThreadMinimapView.markCount(10, railHeight: 400) == 10)
        #expect(ThreadMinimapView.markCount(500, railHeight: 400) == 81)
        #expect(ThreadMinimapView.markCount(500, railHeight: 1) == 2)
        #expect(ThreadMinimapView.markIndex(250, 500, 81) == 40)
        #expect(ThreadMinimapView.markIndex(499, 500, 81) == 80)
        #expect(ThreadMinimapView.markIndex(3, 10, 10) == 3)
    }

    @Test("a file chip keeps its underscores (#52498)")
    func chipLiteral() {
        let item = ThreadMinimapItem(id: "turn-1", rowIndex: 0,
                                     userText: "Where do [__init__.py](t3-context://v1/file/file_init) and [math.ts](src/math.ts) cover this **now**?")
        #expect(item.resolvedPreview.user == "Where do __init__.py and math.ts cover this now?")
    }
}
