import AppKit
import Testing
@testable import Features

/// The last Markdown rows of the 6360 catch-up (gaps-md4), checked against T3's own cases.
@MainActor
struct MarkdownMD4Rows6360Tests {
    static func html(_ markdown: String) -> String { MarkdownHTML6316Tests.html(markdown) }
    static func links(_ markdown: String) -> [String] { MarkdownRows6360Tests.links(markdown) }

    /// The runs of the first paragraph, as a sent message reads pasted text back.
    static func readBack(_ markdown: String) -> [InlineRun] {
        guard case .paragraph(let runs)? = MarkdownDocument(parsing: markdown, preservesLineBreaks: true, escapesHTML: true).blocks.first else { return [] }
        return runs
    }

    // MARK: Bare anchor placeholders (wordsHast.ts:205-410, markdownPipeline.ts `scanRawHtmlAnchors`)

    /// f37678d9ff (#50297, wordsHast.test.ts), 09f27413eb (#43741, markdownPipeline.test.ts): a bare `<a>` that never
    /// closes shows as text, and paths after it still link; text inside any other anchor doesn't link again.
    @Test(arguments: [
        ("From <A> to <A> keeps /tmp/a.ts", "p(From <A> to <A> keeps [/tmp/a.ts](/tmp/a.ts))", ["/tmp/a.ts"]),
        ("Use <a> for links.\n\nSee /Users/me/app.ts:42", "p(Use <a> for links.) p(See [/Users/me/app.ts:42](/Users/me/app.ts:42))", ["/Users/me/app.ts:42"]),
        ("Use <a> for /Users/me/a.ts and <a href=\"https://example.com\">/Users/me/b.ts</a> then /Users/me/c.ts",
         "p(Use <a> for [/Users/me/a.ts](/Users/me/a.ts) and [/Users/me/b.ts](https://example.com) then [/Users/me/c.ts](/Users/me/c.ts))",
         ["/Users/me/a.ts", "https://example.com", "/Users/me/c.ts"]),
        ("<a>/Users/me/closed.ts</a> <a/>/Users/me/also-closed.ts</a> /Users/me/after.ts",
         "p(/Users/me/closed.ts /Users/me/also-closed.ts [/Users/me/after.ts](/Users/me/after.ts))", ["/Users/me/after.ts"]),
        ("<a x>one<a y>two</a> /tmp/a.ts <a x><a></a> /tmp/b.ts", "p(onetwo [/tmp/a.ts](/tmp/a.ts) [/tmp/b.ts](/tmp/b.ts))", ["/tmp/a.ts", "/tmp/b.ts"]),
        ("<a x>see <a> /tmp/a.ts", "p(see <a> /tmp/a.ts)", []),
        ("Use <textarea><a></textarea> and /Users/me/app.ts:42", "p(Use <a> and [/Users/me/app.ts:42](/Users/me/app.ts:42))", ["/Users/me/app.ts:42"]),
    ]) func bareAnchorPlaceholders(_ c: (String, String, [String])) {
        #expect(Self.html(c.0) == c.1)
        #expect(Self.links(c.0) == c.2)
    }

    /// A long chain of bare anchors flattens in one pass and keeps every tag as text.
    @Test func longChainsOfBareAnchorsStayLinear() {
        let source = String(repeating: "<a>", count: 20_000) + " /tmp/a.ts"
        let shown = Self.html(source)
        #expect(shown.hasSuffix(" [/tmp/a.ts](/tmp/a.ts))"))
        #expect(shown.components(separatedBy: "<a>").count - 1 == 20_000)
    }

    @Test func deepBareAnchorsFitASmallStack() async {
        let source = String(repeating: "<a>x", count: 100_000)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                _ = MarkdownDocument(parsing: source)
                done.resume()
            }
            thread.stackSize = 512 * 1024
            thread.start()
        }
    }

    // MARK: Codex follow-ups (wordsHast.test.ts `renderCodexDirectivesForCopy`)

    /// 31ccd5b5bc (#46155), 1e2b50fcae (#43471), 536a33ccb5 (#47967).
    @Test(arguments: [
        ("Before :codex-followup[[Guide](https://example.com/a]b)]{prompt=go} after", "Before [Guide](https://example.com/a]b) after"),
        ("Before :codex-followup[**[Guide](https://example.com/a]b)**]{prompt=go} after", "Before **[Guide](https://example.com/a]b)** after"),
        ("Before :codex-followup[[Guide](<https://example.com/a]b> \"t]\")]{prompt=go} after", "Before [Guide](<https://example.com/a]b> \"t]\") after"),
        ("Before :codex-followup{prompt=\"Look at [foo]\"} after", "Before :codex-followup{prompt=\"Look at [foo]\"} after"),
        ("Before :codex-followup[<!-- x -->]{prompt=\"go\"} after", "Before :codex-followup[<!-- x -->]{prompt=\"go\"} after"),
        ("Before :codex-followup[:codex-file-citation{path=\"aaaaaaaaaaaaaaaaaaaaaaaa.ts\"}]{prompt=\"go\"} after",
         "Before :codex-followup[:codex-file-citation{path=\"aaaaaaaaaaaaaaaaaaaaaaaa.ts\"}]{prompt=\"go\"} after"),
        (":codex-followup[read :codex-file-citation[a]{path=\"a.ts\"}] end", ":codex-followup[read :codex-file-citation[a]{path=\"a.ts\"}] end"),
        (":codex-followup[read :codex-file-citation[a]{path=\"a.ts\"}]{prompt=\"   \"} end",
         ":codex-followup[read :codex-file-citation[a]{path=\"a.ts\"}]{prompt=\"   \"} end"),
    ]) func followUpsCopyAsShown(_ c: (String, String)) {
        #expect(CodexDirectives.forCopy(c.0) == c.1)
    }

    /// The chat shows the label's link whole.
    @Test func followUpLabelsKeepLinksWithBrackets() {
        #expect(Self.links("Before :codex-followup[[Guide](https://example.com/a]b)]{prompt=go} after") == ["https://example.com/a%5Db"]
                || Self.links("Before :codex-followup[[Guide](https://example.com/a]b)]{prompt=go} after") == ["https://example.com/a]b"])
    }

    // MARK: Thought previews (wordsHast.test.ts `preview`)

    /// b2387ca103 (#44337): a closed thought's line drops footnote calls and the footnote section.
    @Test(arguments: [
        ("Checked the cache first[^1] and it was stale.\n\n[^1]: Redis TTL is 60s.", "Checked the cache first and it was stale."),
        ("**Planning** the `fix`\n\n- one\n- two", "Planning the fix one two"),
        ("<b>tag</b> stays", "<b>tag</b> stays"),
        ("   ", "Thought"),
    ]) func thoughtPreviewLine(_ c: (String, String)) {
        #expect(MarkdownPreviewText.line(c.0, fallback: "Thought") == c.1)
    }

    /// 8d74e552e5 (#53022, threadFindText.test.ts): Find in a sent message never matches across one of its line breaks,
    /// in a paragraph, a list item or a heading.
    @Test(arguments: [
        "Fix <Button\nvariant=\"outline\"> and <Button\nvariant=\"ghost\">",
        "- Fix <Button\n  variant=\"outline\"> click",
        "Fix <Button\nvariant=\"outline\">\n===",
        "Fix Button\nvariant\n---",
    ]) func findStopsAtSentLineBreaks(_ text: String) {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.setMarkdown(text, preservesLineBreaks: true, escapesHTML: true)
        view.threadFindQuery = "Button variant"
        #expect(view.findMatchCount() == 0)
        view.threadFindQuery = "variant"
        #expect(view.findMatchCount() >= 1)
    }

    // MARK: Copy as Markdown (markdown-clipboard.ts)

    /// 77f3fe8131 (#53316): an explicit `:---` survives a copy; an unmarked column stays `---`.
    @Test func explicitLeftAlignmentSurvivesCopy() {
        let source = "| Name | Role | Score | Note |\n| :--- | :---: | ---: | --- |\n| Alice | Engineer | 10 | x |"
        #expect(MarkdownCopyRows6360Tests.copy(source).split(separator: "\n")[1] == "| :--- | :---: | ---: | --- |")
        #expect(MarkdownCopyRows6360Tests.copy("| a | b |\n| --- | --- |\n| 1 | 2 |").split(separator: "\n")[1] == "| --- | --- |")
        #expect(MarkdownCopyRows6360Tests.copy("> | a | b |\n> |:-- | - |\n> | 1 | 2 |").split(separator: "\n")[1] == "> | :--- | --- |")
    }

    /// e26ff10a3d (#50160): prose with drive paths pastes back as it showed.
    @Test(arguments: [
        #"see C:\me\.t3\shot.png"#,
        #"edit C:\proj\pkg\__init__.py and C:/temp/**bold**.txt"#,
        "a*word*b and a_word_b; ~~literal~~ and ~single~",
        #"C:\work\file$a$.txt"#,
    ]) func driveProsePastesBack(_ value: String) {
        let copied = MarkdownSelectionCopy.escapeProse(value)
        #expect(Self.readBack(copied).map(\.text).joined() == value, "copied \(copied)")
    }

    /// e26ff10a3d (markdownWindowsPaths.test.ts): an escaped drive colon reads the escapes after it.
    @Test func escapedDriveColonReadsItsEscapes() {
        #expect(Self.readBack(#"C\:\proj\\\_\_init\_\_.py and C:\me\.t3\shot.png"#).map(\.text).joined()
                == #"C:\proj\__init__.py and C:\me\.t3\shot.png"#)
    }

    /// f3dc040bd5 (#50458): a `]` in a drive-path link label keeps the link whole.
    @Test(arguments: ["array[index]", #"C:\work\[id]\page.tsx"#, "C:/work/a]b", "C:]"])
    func driveLabelsKeepTheirLink(_ label: String) {
        let copied = MarkdownSelectionCopy.anchor(MarkdownSelectionCopy.escapeProse(label), href: "https://example.com")
        let runs = Self.readBack(copied)
        #expect(runs.map(\.text).joined() == label, "copied \(copied)")
        #expect(runs.allSatisfy { $0.link?.absoluteString == "https://example.com" }, "copied \(copied)")
    }

    /// 35d6cb6146 (#53478, codexMarkdownDirectives.test.ts): a citation in a footnote's indented continuation becomes
    /// a link. The scanner never treats indented lines as code, so this holds; the footnote itself still drops its
    /// continuation paragraph, which MarkdownFootnotes doesn't read yet.
    @Test func footnoteContinuationCitationIsALink() {
        let cite = ":codex-file-citation{path=\"src/app.ts\" line_range_start=\"3\"}"
        #expect(CodexDirectives.rendering("[^1]: Summary\n\n    Updated \(cite).")
            == "[^1]: Summary\n\n    Updated [app.ts](<src/app.ts#L3>).")
    }
}
