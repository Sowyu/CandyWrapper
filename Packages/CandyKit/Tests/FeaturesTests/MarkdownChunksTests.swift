import AppKit
import Testing
@testable import Features

/// markdownChunks.test.ts at 5258.
struct MarkdownChunksTests {
    func starts(_ text: String) -> [String] {
        MarkdownChunks.split(text, targetChars: 1).chunks.map { $0.text.components(separatedBy: "\n")[0] }
    }

    @Test func cutsOnlyAtNewTopLevelBlocksAndKeepsEveryByte() {
        let text = ["# Title", "Intro paragraph", "", "- item one", "", "  continued item", "- item two", "", "2. ordered", "",
                    "```md", "# not a heading", "", "Not a paragraph", "```", "", "> quote", "", "Closing paragraph", "## Next", "---", "",
                    "| a | b |"].joined(separator: "\n")
        let chunks = MarkdownChunks.split(text, targetChars: 1).chunks
        #expect(chunks.map(\.text).joined(separator: "\n") == text)
        #expect(chunks.reduce(0) { $0 + $1.lines } == text.components(separatedBy: "\n").count)
        #expect(starts(text) == ["# Title", "```md", "> quote", "Closing paragraph", "## Next", "| a | b |"])
    }

    @Test func blocksStayOpenUntilTheirCloser() {
        #expect(starts(["````", "```", "", "# inside", "````", "", "after"].joined(separator: "\n")) == ["````", "after"])
        #expect(starts(["<https://example.com>", "```md", "", "# literal", "```", "", "after"].joined(separator: "\n")) == ["<https://example.com>", "after"])
        // #43725: an inline tag line is prose, so the fence after it opens; a type 6 or lone tag holds its block.
        #expect(starts(["<https://example.com>", "```md", "", "# literal", "```", "", "<b>bold</b> text", "```md", "", "# literal", "```", "", "after"]
            .joined(separator: "\n")) == ["<https://example.com>", "after"])
        #expect(starts(["<p class=\"lead\">text", "# literal", "</p>", "", "<span class=\"box\">", "# literal", "</span>", "", "after"]
            .joined(separator: "\n")) == ["<p class=\"lead\">text", "after"])
        #expect(starts(["---", "title: x", "", "# not a heading", "---", "", "# Heading"].joined(separator: "\n")) == ["---", "# Heading"])
        #expect(starts(["$$", "", "# math", "$$", "", "after"].joined(separator: "\n")) == ["$$", "after"])
        #expect(starts(["<details>", "", "# hidden", "", "</details>", "", "after"].joined(separator: "\n")) == ["<details>", "after"])
    }

    @Test func waitsForTheTargetSize() {
        #expect(MarkdownChunks.split(["# a", "", "b", "", "# c", "", "d"].joined(separator: "\n"), targetChars: 6).chunks.map(\.text)
            == ["# a\n\nb\n", "# c\n\nd"])
    }

    @Test func crlfLinesSplitLikeJavaScript() {
        #expect(starts("# a\r\n\r\nb\r\n\r\n# c") == ["# a\r", "b\r", "# c"])
    }

    @Test func collectsLinkDefinitionsOutsideCode() {
        let text = ["[![badge][b]][site]", "", "```md", "[fake]: /not-a-definition", "```", "", "Paragraph", "[inline]: /continues-the-paragraph", "",
                    "[site]: https://example.com", "[b]: https://example.com/badge.svg 'Badge'", "[^note]: a footnote", "",
                    "[x]: /url \"title\" is paragraph text", "", "# Heading", "[h]: /after-heading", "", "---", "[t]: /after-break", "",
                    "===", "[p]: /paragraph-text", "", "```sh", "npm install", "```", "[fence]: /after-fence", "~~~", "~~~",
                    "Text after a fence", "[q]: /continues-the-paragraph", "", "$$", "x", "$$ trailing", "[math]: /inside-math", "",
                    "<!-->", "```", "-->", "```", "[comment]: /after-a-closed-comment", "```", "[code]: /inside-a-fence-after-a-comment", "```", "",
                    "- ```md", "  ~~~", "  ~~~", "  [list]: /inside-a-list-fence", "  ```"].joined(separator: "\n")
        #expect(MarkdownChunks.split(text).definitions
            == "[site]: https://example.com\n[b]: https://example.com/badge.svg 'Badge'\n[h]: /after-heading\n[t]: /after-break\n[fence]: /after-fence\n[comment]: /after-a-closed-comment")
    }

    /// markdownChunks.test.ts at 6347: definitions after quoted blocks, HTML one-liners and fences in
    /// lists. A quoted definition comes back with its destination in angle brackets, as T3 writes it.
    @Test func collectsDefinitionsAroundQuotesListsAndHTML() {
        for indent in ["", " "] {
            let text = ["Intro", "", "> # Note", "[qh]: /after-a-quoted-heading", "", "> ```sh", "> npm i", "> ```",
                        "[qf]: /after-a-quoted-fence", "", "> ```", "> $$", "> ```", "[qfm]: /after-a-quoted-fence-with-dollars", "",
                        "> ***", "[qt]: /after-a-quoted-break", "", "> Quoted heading", "with a lazy line", "> ===",
                        "[qs]: /after-a-quoted-setext-heading", "", "> - quoted item", "with a lazy line", "> continued", "> ===",
                        "[ql]: /continues-the-quoted-list-item", "", "> [qd]: /a-quoted-definition", "> ===",
                        "[qx]: /continues-the-quoted-paragraph", "", "> Quoted text", "[qp]: /continues-the-quoted-paragraph", "",
                        "> Quoted text", ">\t  # not a heading", "[qtab]: /continues-the-quoted-paragraph", "",
                        "> $$", "> > # Note", "[qdollar]: /continues-the-quoted-math-paragraph", "",
                        "\(indent)```sh", "npm install", "\(indent)```", "[fence]: /after-fence", "",
                        "\(indent)<!-- Links", "\(indent)[hidden]: /inside-a-comment", "\(indent)-->", "[html]: /after-an-html-block", "",
                        "\(indent)<!-- Links -->", "[one-line]: /after-a-one-line-comment", "",
                        "\(indent)<pre></pre>", "[pre]: /after-a-one-line-html-block", "",
                        "- ```md", "  ~~~", "  ~~~", "  [list]: /inside-a-list-fence", "  ```"].joined(separator: "\n")
            #expect(MarkdownChunks.split(text).definitions == """
                [qh]: /after-a-quoted-heading
                [qf]: /after-a-quoted-fence
                [qfm]: /after-a-quoted-fence-with-dollars
                [qt]: /after-a-quoted-break
                [qs]: /after-a-quoted-setext-heading
                [qd]: </a-quoted-definition>
                [fence]: /after-fence
                [html]: /after-an-html-block
                [one-line]: /after-a-one-line-comment
                [pre]: /after-a-one-line-html-block
                """, "indent \(indent.debugDescription)")
        }
        #expect(MarkdownChunks.split("---\ntitle: x\n...\n[fm]: /after-frontmatter\n\n# A").definitions == "[fm]: /after-frontmatter")
        let unclosed = (["---"] + Array(repeating: "text", count: 1000) + ["[u]: /paragraph-text"]).joined(separator: "\n")
        #expect(MarkdownChunks.split(unclosed).definitions == "")
        #expect(MarkdownChunks.split("---\n[rule]: /after-leading-rule\n\n# A").definitions == "[rule]: /after-leading-rule")
        #expect(MarkdownChunks.split("    [release notes]: /example\n[release notes]: /first").definitions == "[release notes]: /first")
        #expect(MarkdownChunks.split("[a]: /u\n    bar\n[b]: /v").definitions == "[a]: /u")
        #expect(MarkdownChunks.split("-\n[release notes]: /first").definitions == "[release notes]: /first")
    }

    /// "collects definitions after Setext underlines only when they end a paragraph" (#43673).
    @Test func definitionsAfterSetextHeadings() {
        let cases = ["Notes\n=\n[s1]: /single-eq", "Line 1\nLine 2\n   ===   \n[s2]: /multiline-eq", "Subheading\n--\n[s3]: /double-dash",
                     "Heading\n--- | ---\n===\n[s4]: /mismatched-table-header", "- item\n\n Notes\n===\n[s5]: /after-list-blank",
                     "Notes\n===\n===\n[n1]: /second-eq-is-paragraph", "Notes\n    ===\n[n2]: /indented-underline",
                     "> quote\nlazy\n===\n[n3]: /in-blockquote", "- item\n===\n[n4]: /in-list", "- item\n\n  sub\n===\n[n5]: /in-loose-list",
                     "    code\n===\n[n6]: /after-indented-code", "a | b\n--- | ---\n===\n[n7]: /in-table",
                     "<!-- comment -->\n===\n[n8]: /after-html-comment"].joined(separator: "\n\n")
        #expect(MarkdownChunks.split(cases).definitions
            == "[s1]: /single-eq\n[s2]: /multiline-eq\n[s3]: /double-dash\n[s4]: /mismatched-table-header\n[s5]: /after-list-blank")
    }

    @Test func firstDocumentDefinitionWinsAndLineEndingsHold() {
        let text = "[id]: /first\n\n" + String(repeating: "x", count: 4100) + "\n\n# Next\n[id]: /later\n\n[id]"
        let split = MarkdownChunks.split(text)
        let (chunks, definitions) = (split.chunks, split.definitions)
        #expect(chunks.count == 2)
        #expect(MarkdownChunks.withDefinitions(chunks[1].text, definitions).hasPrefix("[id]: /first\n\n# Next"))
        #expect(MarkdownChunks.withDefinitions("\u{FEFF}# A", "[a]: /b") == "\u{FEFF}[a]: /b\n\n# A")
        // CR-only files split like LF (#43822); a nonbreaking space is content, not a blank line or fence suffix (#43702).
        let cr = "first\r\r# " + String(repeating: "x\r\r# ", count: 3000) + "end"
        let crChunks = MarkdownChunks.split(cr).chunks
        #expect(crChunks.count == MarkdownChunks.split(cr.replacingOccurrences(of: "\r", with: "\n")).chunks.count && crChunks.count > 1)
        #expect(crChunks.map(\.text).joined(separator: "\r") == cr)
        #expect(MarkdownChunks.split(["```md", String(repeating: "x", count: 4100), "```\u{a0}", "# literal", "```"].joined(separator: "\n")).chunks.count == 1)
        #expect(MarkdownChunks.split(["<div>", String(repeating: "x", count: 4100), "\u{a0}", "# literal", "</div>"].joined(separator: "\n")).chunks.count == 1)
    }
}

/// Markdown past the 1 MB read renders only the pieces near the viewport (ChunkedMarkdown.tsx at 5258).
@MainActor
struct ChunkedMarkdownFileViewTests {
    @Test func largeMarkdownHoldsOnlyNearbyPieces() async throws {
        let parts = (0..<10000).map { "## Section \($0)\n\nSome *text* with `code` and a [link][site]. More words to fill the paragraph out.\n\n- item one\n- item two\n" }
        let text = "[site]: https://example.com\n\n" + parts.joined(separator: "\n")
        #expect(text.utf8.count > 1_000_000)
        let view = ChunkedMarkdownFileView(markdown: text, cwd: "/repo")
        let ready = AsyncStream<Void> { continuation in view.onReady = { continuation.yield(); continuation.finish() } }
        for await _ in ready { break }
        #expect(view.chunks.count > 100)
        let start = Date()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.layoutSubtreeIfNeeded()
        #expect(Date().timeIntervalSince(start) < 1, "first screen took \(Date().timeIntervalSince(start)) s")
        #expect(!view.live.isEmpty && view.live.count < 12)
        let clip = view.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 200_000))
        view.tile()
        #expect(view.live.count < 12)
        #expect(view.live.keys.allSatisfy { $0 > 10 })
    }
}
