import AppKit
import Testing
@testable import Features

/// ⌘C on a selection in a reply copies Markdown, as 6316's `chatMarkdownClipboardPayload` serializes the rendered
/// fragment (markdown-clipboard.ts). The cases follow markdown-clipboard.test.ts and the fixes they name.
@MainActor
struct MarkdownSelectionCopy6316Tests {
    static func copy(_ markdown: String, _ part: String? = nil) -> String {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.setMarkdown(markdown)
        let text = view.selectionText as NSString
        let range = part.map { text.range(of: $0) } ?? NSRange(location: 0, length: text.length)
        return view.copiedMarkdown(range)
    }

    @Test func inlineStylesKeepTheirMarkers() {
        #expect(Self.copy("Some **bold**, *em*, ~~gone~~ and `code` here.") == "Some **bold**, *em*, ~~gone~~ and `code` here.")
        #expect(Self.copy("A ***both*** word.") == "A ***both*** word.")
        #expect(Self.copy("Use `` a`b `` now.") == "Use ``a`b`` now.")
    }

    @Test func aPartialSelectionKeepsItsMarkers() {
        #expect(Self.copy("Some **bold words** here.", "old wo") == "**old wo**")
    }

    @Test func linksKeepTheirDestinations() {
        #expect(Self.copy("See [the docs](https://example.com/a_(b)) now.") == "See [the docs](https://example.com/a_\\(b\\)) now.")
        // A bare address copies as shown (#55623).
        #expect(Self.copy("Visit https://example.com today.") == "Visit https://example.com today.")
        // A fragment stays a link; a file link copies its text.
        #expect(Self.copy("[Jump](#setup)") == "[Jump](#setup)")
    }

    @Test func proseEscapesWhatWouldReadAsMarkdown() {
        #expect(Self.copy("Literal \\*stars\\* and \\[brackets] and a_b_c.") == "Literal \\*stars\\* and \\[brackets] and a_b_c.")
        #expect(Self.copy("2 * 3 and 4 * 5") == "2 * 3 and 4 * 5")
        #expect(Self.copy("A \\<div> tag") == "A \\<div> tag")
        #expect(Self.copy("1\\. not a list") == "1\\. not a list")
    }

    @Test func blocksKeepTheirMarkers() {
        #expect(Self.copy("## Setup\n\nRun it.\n\n> Quoted **line**\n\n- one\n- two") == "## Setup\n\nRun it.\n\n> Quoted **line**\n\n- one\n- two")
        #expect(Self.copy("> first\n>\n> second") == "> first\n>\n> second")
    }

    /// A heading is one ATX line; a trailing `#` is escaped (markdown-clipboard.test.ts:190-206).
    @Test func headingsStayOneLine() {
        #expect(Self.copy("### a \\#\n\nnext") == "### a \\#\n\nnext")
        #expect(Self.copy("# one\n\nnext") == "# one\n\nnext")
    }

    /// Code copies as shown, without fences (markdown-clipboard.test.ts:344-351).
    @Test func codeCopiesAsShown() {
        #expect(Self.copy("```sh\nprintf 'hello\\n'\n```\n\nT") == "printf 'hello\\n'\n\nT")
        #expect(Self.copy("```\na *b*\n```", "a *b*") == "a *b*")
    }

    /// Footnote calls copy as their labels and the notes as definitions (#52755).
    @Test func footnotesKeepTheirSyntax() {
        #expect(Self.copy("Text[^note] here.\n\n[^note]: The note.") == "Text[^note] here.\n\n[^note]: The note.")
    }

    @Test func listsKeepTheirMarkers() {
        #expect(Self.copy("3. first\n4. second\n   - [x] done\n") == "3. first\n4. second\n   - [x] done")
        #expect(Self.copy("- a **b**\n- c", "b\nc") == "- **b**\n- c")
    }
}
