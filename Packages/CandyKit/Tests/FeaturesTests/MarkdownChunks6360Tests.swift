import Foundation
import Testing
@testable import Features

/// markdownChunks.test.ts at 6360, case for case. Where T3 renders with remark to compare, the expected values it
/// asserts stand in for the render.
struct MarkdownChunks6360Tests {
    func chunks(_ text: String, _ target: Int = MarkdownChunks.targetChars) -> [MarkdownChunks.Chunk] {
        MarkdownChunks.split(text, targetChars: target).chunks
    }
    func starts(_ text: String) -> [String] {
        chunks(text, 1).map { $0.text.components(separatedBy: "\n")[0] }
    }
    func firstLines(_ text: String, crlf: Bool = false) -> [String] {
        chunks(text).map { crlf ? $0.text.components(separatedBy: "\r\n")[0] : $0.text.components(separatedBy: "\n")[0] }
    }
    func lines(_ l: [String]) -> String { l.joined(separator: "\n") }

    @Test func cutsOnlyAtNewTopLevelBlocksAndKeepsEveryByte() {
        let text = lines(["# Title", "Intro paragraph", "", "- item one", "", "  continued item", "- item two", "", "2. ordered", "", "```md",
                          "# not a heading", "", "Not a paragraph", "```", "", "> quote", "", "Closing paragraph", "## Next", "---", "", "| a | b |"])
        let pieces = chunks(text, 1)
        #expect(pieces.map(\.text).joined(separator: "\n") == text)
        #expect(pieces.reduce(0) { $0 + $1.lines } == text.components(separatedBy: "\n").count)
        #expect(starts(text) == ["# Title", "```md", "> quote", "Closing paragraph", "## Next", "| a | b |"])
    }

    @Test func keepsAFenceOpenUntilAMatchingCloser() {
        #expect(starts(lines(["````", "```", "", "# inside", "````", "", "after"])) == ["````", "after"])
    }

    @Test func closesBlocksAndFindsBlankLinesWithSpacesTabsAndCRLF() {
        let x = String(repeating: "x", count: 4100)
        #expect(firstLines(["```md", x, "``` \t", "# heading"].joined(separator: "\r\n"), crlf: true) == ["```md", "# heading"])
        let a = String(repeating: "a", count: 4100)
        #expect(firstLines([a, " \t", "next paragraph"].joined(separator: "\r\n"), crlf: true) == [a, "next paragraph"])
        #expect(firstLines(["<div>", x, " \t", "# heading"].joined(separator: "\r\n"), crlf: true) == ["<div>", "# heading"])
    }

    @Test func keepsRawHTMLAfterQuotedDisplayMathWithMathHTMLBlocks() {
        let text = lines(["Intro", "> $$", "> x", "> $$", "<span>", "# literal", "</span>"])
        func split(_ on: Bool) -> [String] { MarkdownChunks.split(text, targetChars: 1, mathHtmlBlocks: on).chunks.map(\.text) }
        #expect(split(true) == [text])
        #expect(split(false) == ["Intro\n> $$\n> x\n> $$\n<span>", "# literal\n</span>"])
    }

    @Test func bracketMathIsNoDefinitionDestinationWithWebMath() {
        let text = "[label]:\n\\[\nx = 1\n\\]\n\n[label] here"
        #expect(MarkdownChunks.split(text, targetChars: 1, math: true, mathHtmlBlocks: true).definitions == "")
        #expect(MarkdownChunks.split(text, targetChars: 1).definitions == "[label]:\n\\[")
    }

    @Test func keepsHTMLBlocksAndDisplayMathOpenAcrossBlankLines() {
        let text = lines(["<!--", "", "# hidden", "-->", "", "$$", "", "Inside math", "$$", "", "\\[", "", "\\] stays open", "", "Inside bracket math",
                          "y = 2 \\]", "", "<pre>", "", "Preformatted", "</pre>", "", "<!-- one line -->", "", "<div>", "# literal", "</div>", "",
                          "<p class=\"lead\">text", "# literal", "</p>", "", "<span class=\"box\">", "# literal", "</span>", "", "<details>",
                          "<summary>Answer</summary>", "", "Inside details", "", "</details>", "", "<table><tr><td>", "", "```ts", "inside a cell", "```",
                          "", "</td></tr></table>", "", "<ol start=\"10\">", "", "<li>one</li>", "", "<li>two</li>", "", "</ol>", "", "```html",
                          "<details>", "```", "", "after"])
        #expect(starts(text) == ["<!--", "```html", "after"])
        #expect(starts(lines(["<details", "  class=\"faq\"><!-- </details> -->", "", "Inside details", "", "</details>", "", "after"])) == ["<details", "after"])
        #expect(starts(lines(["<details>", "", String(repeating: "x", count: 32 * 1024), "", "after"])) == ["<details>", "after"])
        let head = lines(["<details>", "", String(repeating: "a", count: 8 * 1024), "", ""])
        let longLine = String(repeating: "x", count: MarkdownChunks.largeChunkMaxChars - head.utf16.count)
        #expect(starts(head + longLine) == ["<details>"])
        #expect(starts(head + longLine + "x") == ["<details>", longLine + "x"])
        #expect(starts(head + "```json\n" + longLine + "\n```\n\n</details>") == ["<details>", "```json"])
    }

    @Test func waitsForTheTargetSizeBeforeCutting() {
        #expect(chunks(lines(["# a", "", "b", "", "# c", "", "d"]), 6).map(\.text) == ["# a\n\nb\n", "# c\n\nd"])
    }

    @Test func keepsLeadingFrontmatterInTheFirstPiece() {
        #expect(starts(lines(["---", "title: x", "", "# not a heading", "---", "", "# Heading"])) == ["---", "# Heading"])
    }

    @Test func cutsAfterALeadingRuleWithNoFrontmatterCloser() {
        let md = "---\n\n" + (0..<300).map { "## Part \($0)\n" + String(repeating: "a", count: 450) }.joined(separator: "\n\n")
        let pieces = chunks(md)
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.text.utf16.count <= MarkdownChunks.largeChunkMaxChars })
        #expect(pieces.map(\.text).joined(separator: "\n") == md)
    }

    @Test func collectsLinkDefinitionsOutsideCode() {
        let text = lines(["[![badge][b]][site]", "", "```md", "[fake]: /not-a-definition", "```", "", "Paragraph", "[inline]: /continues-the-paragraph", "",
            "[site]: https://example.com", "[b]: https://example.com/badge.svg 'Badge'", "[^note]: a footnote", "", "[x]: /url \"title\" is paragraph text", "",
            "# Heading", "[h]: /after-heading", "", "---", "[t]: /after-break", "", "> # Note", "[qh]: /after-a-quoted-heading", "", "> ```sh", "> npm i",
            "> ```", "[qf]: /after-a-quoted-fence", "", "> ```", "> $$", "> ```", "[qfm]: /after-a-quoted-fence-with-dollars", "", "> ***",
            "[qt]: /after-a-quoted-break", "", "> Quoted heading", "with a lazy line", "> ===", "[qs]: /after-a-quoted-setext-heading", "",
            "> - quoted item", "with a lazy line", "> continued", "> ===", "[ql]: /continues-the-quoted-list-item", "", "> [qd]: /a-quoted-definition",
            "> ===", "[qx]: /continues-the-quoted-paragraph", "", "> Quoted text", "[qp]: /continues-the-quoted-paragraph", "", "> Quoted text",
            ">\t  # not a heading", "[qtab]: /continues-the-quoted-paragraph", "", "$$", "> # $$ trailing", "[qmath]: /continues-the-math-paragraph", "",
            "> $$", "> > # Note", "[qdollar]: /continues-the-quoted-math-paragraph", "", "===", "[p]: /paragraph-text", "", "```sh", "npm install", "```",
            "[fence]: /after-fence", "~~~", "~~~", "Text after a fence", "[q]: /continues-the-paragraph", "", "$$", "x", "$$ trailing", "[math]: /inside-math",
            "", "<!-->", "```", "-->", "```", "[comment]: /after-a-closed-comment", "```", "[code]: /inside-a-fence-after-a-comment", "```", "",
            "<!-- Links", "[hidden]: /inside-a-comment", "-->", "[html]: /after-an-html-block", "", "<!-- Links -->", "[one-line]: /after-a-one-line-comment",
            "", "<pre></pre>", "[pre]: /after-a-one-line-html-block", "", "- ```md", "  ~~~", "  ~~~", "  [list]: /inside-a-list-fence", "  ```"])
        #expect(MarkdownChunks.split(text).definitions == "[site]: https://example.com\n[b]: https://example.com/badge.svg 'Badge'\n[h]: /after-heading\n[t]: /after-break\n[qh]: /after-a-quoted-heading\n[qf]: /after-a-quoted-fence\n[qfm]: /after-a-quoted-fence-with-dollars\n[qt]: /after-a-quoted-break\n[qs]: /after-a-quoted-setext-heading\n[qd]: </a-quoted-definition>\n[fence]: /after-fence\n[comment]: /after-a-closed-comment\n[html]: /after-an-html-block\n[one-line]: /after-a-one-line-comment\n[pre]: /after-a-one-line-html-block")
        #expect(MarkdownChunks.split(lines(["---", "title: x", "...", "[fm]: /after-frontmatter", "", "# A"])).definitions == "[fm]: /after-frontmatter")
        #expect(MarkdownChunks.split(lines(["---"] + Array(repeating: "text", count: 1000) + ["[u]: /paragraph-text"])).definitions == "")
        #expect(MarkdownChunks.split("---\n[rule]: /after-leading-rule\n\n# A").definitions == "[rule]: /after-leading-rule")
        let unbalanced = lines(["[x]: /docs/example)", "[after]: /continues-paragraph", "", "[open]: /docs/example(", "", "[bs]: /docs/example\\\\)", "",
                                "[balanced]: /docs/example(a(b))", "[escaped]: /docs/example\\)", "[angle]: </docs/example)>"])
        #expect(MarkdownChunks.split(unbalanced).definitions == "[balanced]: /docs/example(a(b))\n[escaped]: /docs/example\\)\n[angle]: </docs/example)>")
    }

    // MARK: withMarkdownDefinitions

    @Test func firstDocumentDefinitionStaysAheadOfLaterPieceDefinitions() {
        let text = "[id]: /first\n\n" + String(repeating: "x", count: 4100) + "\n\n# Next\n[id]: /later\n\n[id]"
        let split = MarkdownChunks.split(text)
        #expect(split.chunks.count == 2)
        let doc = MarkdownDocument(parsing: MarkdownChunks.withDefinitions(split.chunks[1].text, split.definitions))
        let links = doc.blocks.flatMap { block -> [URL] in
            if case .paragraph(let runs) = block { return runs.compactMap(\.link) }
            return []
        }
        #expect(links.map(\.relativeString) == ["/first"])
        #expect(split.chunks.map(\.text).joined(separator: "\n") == text)
    }

    @Test func keepsFrontmatterHiddenAndTaskOffsetsShiftedByThePrefix() {
        let text = "\u{FEFF}---\r\ntitle: hidden\r\n---\r\n\r\n[ref]: /x\r\n\r\n- [ ] task"
        let definitions = MarkdownChunks.split(text).definitions
        let rendered = MarkdownChunks.withDefinitions(text, definitions)
        #expect(!rendered.contains("hidden"))
        let marker = (rendered as NSString).range(of: "[ ]").location
        #expect(marker - (definitions.utf16.count + 2) == (text as NSString).range(of: "[ ]").location)
    }

    // MARK: Footnotes

    @Test(arguments: [("> [^1]: Footnote one\n> $$x = 1$$ continues the note.", false), ("> [^1]: Footnote one\n> $$x = 1$$ continues the note.", true),
                      ("> [^1]: Footnote one\n$$x = 1$$ continues the note.", false), ("> [^1]: Footnote one\n$$x = 1$$ continues the note.", true)])
    func keepsAQuotedFootnoteLineStartingWithInlineMath(note: String, math: Bool) throws {
        let filler = String(repeating: "Filler words here. ", count: 300)
        let split = MarkdownChunks.split("Body ref[^1].\n\n\(filler)\n\n\(note)\n", math: math)
        #expect(split.chunks.count > 1)
        let footnotes = try #require(split.footnotes)
        #expect(footnotes.definitions == note)
        #expect(MarkdownChunks.footnotesSection(split.definitions, footnotes)?.text.contains("$$x = 1$$ continues the note.") == true)
    }

    @Test func collectsFootnoteDefinitionsAndReferencesAcrossPieces() throws {
        let paragraphs = (0..<60).map { "Paragraph \($0). " + String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 2) }
        let text = lines(["A footnote reference.[^1] Escaped \\[^1], code `[^1]`, [link](https://example.com/[^1]), HTML <?x [^1] ?><![CDATA[ [^1] ]]><!X [^1]>.",
                          "[a](/u \"See [^1]\") [b](/u 'See [^1]') [c](/u (See [^1])) [d](<a b> \"[^1]\") [e]( /u#[^1] )",
                          "[f](https://en.wikipedia.org/wiki/Markdown_(markup)#[^1])", ""]
            + paragraphs.prefix(35).flatMap { [$0, ""] } + ["Second [ref[^note]](/u \"[^1]\") and repeat[^1].", ""]
            + paragraphs.dropFirst(35).flatMap { [$0, ""] }
            + ["```md", "[^fake]: inside code fence", "```", "", "[^1]: The footnote text.", "    Second paragraph of footnote 1.", "",
               "[^note]: First note definition.", "", "[^note]: Duplicate ignored."])
        let split = MarkdownChunks.split(text)
        #expect(split.chunks.count > 1)
        #expect(split.chunks.map(\.text).joined(separator: "\n") == text)
        let footnotes = try #require(split.footnotes)
        #expect(footnotes.stubs == "[^1]: .\n[^note]: .")
        #expect(footnotes.definitions == "[^1]: The footnote text.\n    Second paragraph of footnote 1.\n\n[^note]: First note definition.")
        #expect(footnotes.chunkRefs.flatMap { $0 } == ["1", "note", "1"])
        let firstRef = try #require(footnotes.chunkRefs.firstIndex { !$0.isEmpty })
        let secondRef = try #require(footnotes.chunkRefs.indices.first { $0 > firstRef && !footnotes.chunkRefs[$0].isEmpty })
        #expect(firstRef == 0)
        #expect(secondRef > 0)
        #expect(MarkdownChunks.prepare(split.chunks[firstRef].text, firstRef, split.definitions, footnotes).footnotesMode == .omit)
        let second = MarkdownChunks.prepare(split.chunks[secondRef].text, secondRef, split.definitions, footnotes)
        #expect(second.footnotesMode == .omitSeeded)
        #expect(second.text.contains("[^1]\n\n"))
        let section = try #require(MarkdownChunks.footnotesSection(split.definitions, footnotes)?.text)
        #expect(section.contains("[^1] [^note] [^1]"))
        #expect(section.contains("Second paragraph of footnote 1."))
        #expect(!section.contains("Duplicate ignored."))
        #expect(MarkdownChunks.footnoteRefChunk(footnotes, number: 1, occurrence: 1) == firstRef)
        #expect(MarkdownChunks.footnoteRefChunk(footnotes, number: 2, occurrence: 1) == secondRef)
        #expect(MarkdownChunks.footnoteRefChunk(footnotes, number: 1, occurrence: 2) == secondRef)
        #expect(MarkdownChunks.footnoteRefChunk(footnotes, number: 1, occurrence: 3) == nil)
    }

    @Test func keepsAFootnoteLineStartingWithInlineMathInItsDefinition() throws {
        let filler = String(repeating: "Filler words here. ", count: 300)
        let split = MarkdownChunks.split("Body ref[^1].\n\n\(filler)\n\n[^1]: Footnote one\n$$x = 1$$ continues the note.\n")
        #expect(split.chunks.count > 1)
        #expect(try #require(split.footnotes).definitions == "[^1]: Footnote one\n$$x = 1$$ continues the note.")
        #expect(MarkdownChunks.footnotesSection(split.definitions, split.footnotes)?.text.contains("$$x = 1$$ continues the note.") == true)
    }

    @Test(arguments: ["[^1]: # Heading", "[^1]: Footnote one\n    # Heading"])
    func leavesInlineMathAfterAFootnoteEndingInAHeadingInTheBody(definition: String) throws {
        let filler = String(repeating: "Filler words. ", count: 500)
        let split = MarkdownChunks.split("Body ref[^1].\n\n\(filler)\n\n\(definition)\n$$x = 1$$ body reference[^2].\n\n[^2]: Second note.\n")
        let footnotes = try #require(split.footnotes)
        #expect(footnotes.chunkRefs == [["1"], ["2"]])
        #expect(footnotes.definitions == "\(definition)\n\n[^2]: Second note.")
    }

    @Test func keepsTaskOffsetsExactWithAFootnoteSeedPrefix() throws {
        let filler = (0..<40).map { "Section \($0) " + String(repeating: "x", count: 120) }.joined(separator: "\n\n")
        let text = lines(["[site]: https://example.com", "", "Lead[^1] with [site].", "", filler, "", "- [ ] task in chunk with seeded ref[^1]", "",
                          "[^1]: Footnote body."])
        let split = MarkdownChunks.split(text)
        let index = try #require(split.chunks.firstIndex { $0.text.contains("- [ ] task") })
        #expect(index > 0)
        let prepared = MarkdownChunks.prepare(split.chunks[index].text, index, split.definitions, split.footnotes)
        let marker = (prepared.text as NSString).range(of: "- [ ] task").location + 2
        let chunkStart = split.chunks.prefix(index).reduce(0) { $0 + $1.text.utf16.count + 1 }
        #expect(chunkStart + marker - prepared.offsetShift == (text as NSString).range(of: "[ ]").location)
    }

    static let inlineMathCases: [(String, String, [String])] = [
        ("a price range in a table", "| Price |\n| --- |\n| $5[^1]-$10 |", ["1"]),
        ("a price range before inline math", "Tickets cost $5[^1]-$10 and $x[^2]$.", ["1"]),
        ("a price range before double-dollar math", "$5[^1]-$10 and $$x[^2]$$.", ["1"]),
        ("a dollar before a code span", "Run echo $HOME[^1] and see `$PATH`", ["1"]),
        ("double dollars around a code span", "a $$ `x` [^1] $$", ["1"]),
        ("a comma closer at a line end", "$x[^1],$\nmore", []),
        ("a comma closer at a CRLF line end", "$x[^1],$\r\nmore", []),
        ("multiline double-dollar math before a footnote", "a $$x[^1]\ny$$ z[^2] $$", ["2"]),
        ("double dollars followed by a line ending", "a $$\n[^1]\ny$$ z", ["1"]),
        ("double dollars across a quoted blank line", "> a $$x[^1]\n>\n> y$$ z", ["1"]),
        ("multiline TeX math in prose", "See \\( x\n[^1] \\) and \\[\ny[^1]\n\\] plus[^2].", ["2"]),
        ("escaped backslash before TeX paren", "See \\\\( x[^1] \\) and real[^2].", ["1", "2"]),
        ("inline math pipes in body", "| a | b |\n| --- | --- |\n| $|x|$ | [^1] |", ["1"]),
        ("escaped pipe in body", "| a | b |\n| --- | --- |\n| x \\| y | [^1] |", ["1"]),
        ("math after a short HTML comment", "| a | b |\n| --- | --- |\n| <!--> $x|y$ --> | [^1] |", ["1"]),
        ("footnote text inside TeX parens", "| a | b |\n| --- | --- |\n| `open | \\(x[^1]\\) | ` |", []),
        ("footnote after TeX brackets", "| a | b |\n| --- | --- |\n| `open | \\[x[^1]\\] [^1] | ` |", ["1"]),
        ("double-dollar math pipes in body", "| a | b |\n| --- | --- |\n| $$|x|$$ | [^1] |", ["1"]),
        ("unclosed dollar before pipes", "| a | b |\n| --- | --- |\n| $|x | [^1] |", []),
        ("math pipes inside code span", "| `$|$` | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("math pipes inside link destination", "| [a](https://example.com/$|$) | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("footnote after an unclosed angle link destination", "| a | b |\n| --- | --- |\n| [a](<x[^1]) | y |", ["1"]),
        ("footnote after an empty angle destination with trailing characters", "| a | b |\n| --- | --- |\n| [a](<>[^1]) [b](<>x \"[^1]\") [c](<> \"[^1]\") | y |", ["1", "1"]),
        ("math pipes inside autolink", "| <https://example.com/$|$> | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("math pipes inside HTML text", "| <span data-x=\"$|$\">a</span> | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("numeric closer after single dollar", "| $x|y$2 | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("URL in single-dollar math", "| $https://x|y$ | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("comma before single-dollar closer followed by text", "| $x|y,$z | b |\n| --- | --- |\n| y | z | [^1] |", ["1"]),
        ("comma before closer followed by allowed punctuation", "| a | b |\n| --- | --- |\n| $x|y,$. | [^1] |", ["1"]),
        ("math consuming HTML tag start before second math span", "| a | b |\n| --- | --- |\n| $<span title=\"$ $x|y$\"> | [^1] |", ["1"]),
        ("triple-dollar math pipes in body", "| a | b |\n| --- | --- |\n| $$$x|y$$$ | [^1] |", ["1"]),
        ("triple-dollar math with matching spaces", "| a | b |\n| --- | --- |\n| $$$ x|y $$$ | [^1] |", ["1"]),
        ("triple-dollar math with mismatched spaces", "| a | b |\n| --- | --- |\n| $$$ x|y$$$ | [^1] |", []),
    ]

    @Test(arguments: inlineMathCases)
    func matchesInlineMathFootnoteBoundaries(_ c: (String, String, [String])) {
        let filler = String(repeating: "filler paragraph text.\n\n", count: 10)
        let text = "\(filler)\(c.1)\n\n\(filler)[^1]: note\n[^2]: hidden\n"
        #expect((MarkdownChunks.split(text, targetChars: 100).footnotes?.chunkRefs.flatMap { $0 } ?? []) == c.2, "\(c.0)")
    }

    @Test func findsFootnotesAfterADoubleDollarOpenerWhoseClosingLineCarriesText() {
        let filler = String(repeating: "filler paragraph text.\n\n", count: 10)
        let notes = "[^1]: note\n[^2]: hidden\n"
        #expect(MarkdownChunks.split("\(filler)$$x[^2]\ny$$ z[^1]\n\n\(filler)\(notes)", targetChars: 100).footnotes?.chunkRefs.flatMap { $0 } == ["1"])
        #expect(MarkdownChunks.split("\(filler)$$x\n\n    [^2]\n\n$$ z\n\nSee[^1].\n\n\(filler)\(notes)", targetChars: 100).footnotes?.chunkRefs.flatMap { $0 } == ["1"])
    }

    static let mathOffCases: [(String, String, [String])] = [
        ("dollar math", "Tickets cost $5[^1]-$10 and $x[^2]+y$.", ["1", "2"]),
        ("TeX math in prose", "See \\( x[^1] \\) and \\[ y[^2] \\].", ["1", "2"]),
        ("TeX math in a table", "| a | b |\n| --- | --- |\n| \\([^1]\\) | $[^2]$ |", ["1", "2"]),
        ("a table pipe inside dollars", "| a | b |\n| --- | --- |\n| $x|y|[^2]z$ |\n\nSee[^1].", ["1"]),
        ("a self-closed double-dollar line", "$$ x[^1] $$\nthen[^2].", ["1", "2"]),
        ("prose after an unclosed double-dollar line", "$$ x\n\nthen[^1] and[^2].", ["1", "2"]),
    ]

    @Test(arguments: mathOffCases)
    func matchesFootnotesWithMathOff(_ c: (String, String, [String])) {
        let filler = String(repeating: "filler paragraph text.\n\n", count: 10)
        let text = "\(filler)\(c.1)\n\n\(filler)[^1]: note\n[^2]: other\n"
        #expect(MarkdownChunks.split(text, targetChars: 100, math: false).footnotes?.chunkRefs.flatMap { $0 } == c.2, "\(c.0)")
    }

    // MARK: Limits

    #if DEBUG
    /// Files are parsed on background threads with 512 KB of stack; nothing may recurse with the input's nesting.
    @Test func deepNestingOnASmallStack() async {
        let n = 100_000
        let inputs = [String(repeating: "> ", count: n) + "x\n\n[^1]: a\n\nb[^1]",
                      String(repeating: "- ", count: n) + "x\n",
                      String(repeating: "[", count: n) + "x" + String(repeating: "]", count: n) + "[^1]\n\n[^1]: a\n",
                      String(repeating: "> - [^1]: ", count: n / 10) + "x\n" + String(repeating: "(", count: n)]
        let done = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let thread = Thread {
                for text in inputs {
                    _ = MarkdownChunks.split(text, targetChars: 1)
                    _ = MarkdownChunks.flowLineLookup(text)(1)
                }
                continuation.resume(returning: true)
            }
            thread.stackSize = 512 * 1024
            thread.start()
        }
        #expect(done)
    }
    #endif

    @Test func splitsFiveMegabytesQuickly() {
        var parts: [String] = []
        var size = 0
        var i = 0
        let shapes = ["# Heading \(0)\n", "Some prose with a [link](https://example.com) and `code` and a note[^n].\n",
                      "- item one\n- item two\n  - nested\n", "> quoted text\n", "| a | b |\n| --- | --- |\n| $x$ | y |\n", "```swift\nlet x = 1\n```\n",
                      "[ref]: https://example.com/ref\n", "<div>\nhtml\n</div>\n"]
        while size < 5 * 1024 * 1024 {
            let part = shapes[i % shapes.count] + "\n"
            parts.append(part); size += part.utf16.count; i += 1
        }
        parts.append("[^n]: The note.\n")
        let text = parts.joined()
        // Thread CPU time, since wall time on a build machine running several agents swings by 5x.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var split = MarkdownChunks.split(text)
        for _ in 0..<8 { split = MarkdownChunks.split(text) }
        let elapsed = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 9e9
        #expect(split.chunks.count > 100)
        #expect(MarkdownChunks.join(split.chunks) == text)
        // The app ships optimized, where the bound is 2 s. Unoptimized generic slice code runs about 3x slower, so
        // Debug gets 6 s; a quadratic scan would still take minutes here.
        #if DEBUG
        let bound = 6.0
        #else
        let bound = 2.0
        #endif
        #expect(elapsed < bound, "split took \(elapsed) s")
    }
}
