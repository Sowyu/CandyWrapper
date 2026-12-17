import AppKit
import Testing
@testable import Features

/// Copy as Markdown, checked against the cases of the T3 fixes the 6347 triage left as `nofeature`
/// (6360 markdown-clipboard.test.ts and ChatMarkdownMedia.test.tsx).
@MainActor
struct MarkdownCopyRows6360Tests {
    /// Copies from the start of `from` to the end of `to`, or everything.
    static func copy(_ markdown: String, _ from: String? = nil, _ to: String? = nil) -> String {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.setMarkdown(markdown)
        let text = view.selectionText as NSString
        guard let from else { return view.copiedMarkdown(NSRange(location: 0, length: text.length)) }
        let start = text.range(of: from).location
        let tail = text.range(of: to ?? from, range: NSRange(location: start, length: text.length - start))
        return view.copiedMarkdown(NSRange(location: start, length: NSMaxRange(tail) - start))
    }

    static func shown(_ markdown: String) -> String {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.setMarkdown(markdown)
        return view.selectionText
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let hash: String, source: String, from: String?, to: String?, copy: String
        init(_ hash: String, _ source: String, _ from: String?, _ to: String?, _ copy: String) {
            (self.hash, self.source, self.from, self.to, self.copy) = (hash, source, from, to, copy)
        }
        init(_ hash: String, _ source: String, _ copy: String) { self.init(hash, source, nil, nil, copy) }
        var testDescription: String { "\(hash) \(source.debugDescription)" }
    }

    nonisolated static let cases: [Case] = [
        // 918ee368a9 (#45500): part of a table keeps every selected cell.
        Case("918ee368a9", "| Name | Role | Score |\n| --- | :---: | ---: |\n| Alice | Engineer | 10 |\n| Bob | Designer | 20 |", "Engineer", "20",
             "|  | Engineer | 10 |\n| --- | :---: | ---: |\n| Bob | Designer | 20 |"),
        Case("918ee368a9", "| Key | Pair | Note |\n| --- | --- | --- |\n| A1 | B1 | C1 |\n| A2 | B2 | C2 |\n\nAfter", "B1", "After",
             "|  | B1 | C1 |\n| --- | --- | --- |\n| A2 | B2 | C2 |\n\nAfter"),
        // a7acbf5746 (#44731): footer rows copy last, where the table draws them.
        Case("a7acbf5746", "<table><thead><tr><th>Item</th><th>Cost</th></tr></thead><tfoot><tr><td>Total</td><td>3</td></tr></tfoot><tbody><tr><td>a</td><td>1</td></tr><tr><td>b</td><td>2</td></tr></tbody></table>",
             "| Item | Cost |\n| --- | --- |\n| a | 1 |\n| b | 2 |\n| Total | 3 |"),
        // fca0b98622 (#52427): merged cells keep the values under their headers.
        Case("fca0b98622", "<table><thead><tr><th colspan=\"2\">AB</th><th>C</th></tr></thead><tbody><tr><td colspan=\"2\">wide</td><td>c1</td></tr><tr><td rowspan=\"2\"><strong>tall</strong></td><td>b2</td><td>c2</td></tr><tr><td>b3</td><td>c3</td></tr></tbody></table>",
             "| AB |  | C |\n| --- | --- | --- |\n| wide |  | c1 |\n| **tall** | b2 | c2 |\n|  | b3 | c3 |"),
        // 7739dae9ae (#57108): markup right after a bare URL stays outside it.
        Case("7739dae9ae", "https://example.com/<a href=\"https://example.com/docs\">docs</a>",
             "[https://example.com/](https://example.com/)[docs](https://example.com/docs)"),
        // T3 leaves this address bare; ours links it, which pastes back the same.
        Case("7739dae9ae", "https://example.com/<strong>(beta)</strong>", "[https://example.com/](https://example.com/)**(beta)**"),
        // 4c852816ea (#55623): prose after a link stays outside its destination.
        Case("4c852816ea", "See <a href=\"https://example.com/api/\">https://example.com/api/</a>?view=full",
             "See [https://example.com/api/](https://example.com/api/)?view=full"),
        // d99ee43f0f (#56413), 395d70fba5 (#56595), b2bb65cac2 (#56794): a selection inside a quote keeps it.
        Case("d99ee43f0f", "> first quoted line\n>\n> second quoted line", "first", "second quoted line",
             "> first quoted line\n>\n> second quoted line"),
        Case("d99ee43f0f", "> - quoted item a\n> - quoted item b", "item a", "quoted item b", "> - item a\n> - quoted item b"),
        Case("d99ee43f0f", "> outer\n>\n> > inner one\n> >\n> > inner two", "inner one", "inner two",
             "> > inner one\n> >\n> > inner two"),
        Case("d99ee43f0f", "> first quoted line\n>\n> second quoted line", "quoted", "quoted", "quoted"),
        Case("395d70fba5", "> - outer\n>   - child a\n>   - child b", "child a", "child b", "> - child a\n> - child b"),
        Case("395d70fba5", "> 1. outer\n>    1. child a\n>    2. child b\n>    3. child c", "child b", "child c",
             "> 2. child b\n> 3. child c"),
        // T3's range starts inside the outer item's text and drops its marker; ours keeps it. Both keep the quote.
        Case("b2bb65cac2", "> - outer\n>   - child a\n>   - child b", "outer", "child b", "> - outer\n>   - child a\n>   - child b"),
        // 7ba1693701 (#56477): a callout keeps its marker.
        Case("7ba1693701", "> [!NOTE]\n> - item a\n> - item b", "item a", "item b", "> [!NOTE]\n> - item a\n> - item b"),
        Case("7ba1693701", "> [!NOTE]\n> first para\n>\n> second para", "first", "second para",
             "> [!NOTE]\n> first para\n>\n> second para"),
        Case("7ba1693701", "> [!TIP]\n> > inner one\n> >\n> > inner two", "inner one", "two",
             "> [!TIP]\n> > inner one\n> >\n> > inner two"),
        // c663f4cff2 (#56683): rows of a quoted table.
        Case("c663f4cff2", "> | k | v |\n> | - | - |\n> | r1a | r1b |\n> | r2a | r2b |", "r1a", "r2b",
             "> | r1a | r1b |\n> | --- | --- |\n> | r2a | r2b |"),
        Case("c663f4cff2", "> [!NOTE]\n> | k | v |\n> | - | - |\n> | r1a | r1b |\n> | r2a | r2b |", "r1a", "r2b",
             "> [!NOTE]\n> | r1a | r1b |\n> | --- | --- |\n> | r2a | r2b |"),
        Case("c663f4cff2", "> - item\n>\n>   | k | v |\n>   | - | - |\n>   | r1a | r1b |\n>   | r2a | r2b |", "r1a", "r2b",
             "> | r1a | r1b |\n> | --- | --- |\n> | r2a | r2b |"),
        Case("c663f4cff2", "> | k | v |\n> | - | - |\n> | **bold** tail | x |", "bold", "tail", "**bold** tail"),
        // db52ad54d4 (#56567): a checkbox cell the selection ends at.
        Case("db52ad54d4", "| Task | Done |\n| --- | --- |\n| Alpha | <input type=\"checkbox\"> |\n| Beta | <input type=\"checkbox\" checked> |",
             "Task", "\u{2610}", "| Task | Done |\n| --- | --- |\n| Alpha | [ ] |"),
        // 04497843fb (#54831), 69332bfe51 (#54745), 807abdda6b (#54559), cbe7f43003 (#54147), 13e8bab99a (#54109):
        // compact raw HTML blocks after text copy on their own lines.
        Case("04497843fb", "<ul><li>Intro<div>Block</div></li></ul>", "- Intro\n  Block"),
        Case("04497843fb", "<blockquote>Intro<div>Block</div></blockquote>", "> Intro\n>\n> Block"),
        Case("04497843fb", "<div>Intro<section>Block</section></div>", "Intro\n\nBlock"),
        Case("69332bfe51", "<ul><li>Sizes<table><tr><th>Name</th></tr><tr><td>a</td></tr></table></li></ul>",
             "- Sizes\n  | Name |\n  | --- |\n  | a |"),
        Case("69332bfe51", "<blockquote>Sizes<table><tr><th>Name</th></tr><tr><td>a</td></tr></table></blockquote>",
             "> Sizes\n>\n> | Name |\n> | --- |\n> | a |"),
        Case("69332bfe51", "<ul><li>Run<pre><code class=\"language-ts\">const x = 1;</code></pre></li></ul>", "- Run\n  const x = 1;"),
        Case("807abdda6b", "<dl><dt>Term</dt><dd>Meaning</dd><dt>Other</dt><dd>Second</dd></dl>", "Term\n\nMeaning\n\nOther\n\nSecond"),
        Case("cbe7f43003", "<blockquote>Lead<ul><li>Item</li></ul></blockquote>", "> Lead\n>\n> - Item"),
        Case("cbe7f43003", "<blockquote>Lead<p>Details</p></blockquote>", "> Lead\n>\n> Details"),
        Case("cbe7f43003", "<blockquote>Lead<h3>Title</h3></blockquote>", "> Lead\n>\n> ### Title"),
        Case("13e8bab99a", "<ul><li>Parent<ul><li>Child</li></ul></li></ul>", "- Parent\n  - Child"),
        // T3 puts a blank line before a `<p>`; ours joins every later block of an item with one line break.
        Case("13e8bab99a", "<ul><li>Intro<p>Details</p></li></ul>", "- Intro\n  Details"),
        Case("13e8bab99a", "<ul><li>Note<blockquote>Quoted</blockquote></li></ul>", "- Note\n  > Quoted"),
        Case("13e8bab99a", "<ul><li>Intro<h3>Title</h3></li></ul>", "- Intro\n  ### Title"),
        // 77f3fe8131 (#53316): centre and right survive; an explicit left copies as `---`, which the parse can't tell apart.
        Case("77f3fe8131", "| Name | Role | Score |\n| :--- | :---: | ---: |\n| Alice | Engineer | 10 |", "Alice", "Engineer",
             "| Alice | Engineer |\n| --- | :---: |"),
        // 4964fb9fff (#52926): a link to a heading keeps its fragment.
        Case("4964fb9fff", "## Setup\n\nSee [Setup](#setup) now", "See", "now", "See [Setup](#setup) now"),
        // 3f6371bcea (#49263), db6121815f (#47998): a heading stays one line and its trailing hashes escape.
        Case("3f6371bcea", "## a<br>b\n\nnext", "## a b\n\nnext"),
        Case("db6121815f", "## Use \\#\n\nScore: 5 #", "## Use \\#\n\nScore: 5 #"),
        Case("db6121815f", "## Comments start with \\###\n\nScore: 5 #", "## Comments start with \\###\n\nScore: 5 #"),
        // 5a84b93f39 (#48642): a link after `!` stays a link.
        Case("5a84b93f39", "Wow\\![the docs](https://x.com/docs)", "Wow\\![the docs](https://x.com/docs)"),
        // 3693a811fe (#48634): prose next to unselected inline code copies no backticks.
        Case("3693a811fe", "before `middle` after", "before", "before", "before"),
        Case("3693a811fe", "before `middle` after", "after", "after", "after"),
        // 505b494b09 (#47843): spaces at a link's edges stay inside it.
        Case("505b494b09", "abc<a href=\"https://example.com/\"> there </a>friend", "abc[ there ](https://example.com/)friend"),
        Case("505b494b09", "[ label ](https://example.com/)!", "[ label ](https://example.com/)!"),
        // 61f0c1898d (#53279): literal dollar signs that would read back as math are escaped.
        Case("61f0c1898d", "Café 🙂 costs \\$a\\$ or \\$b\\$", "Café 🙂 costs \\$a\\$ or \\$b\\$"),
        // f3dc040bd5 (#50458): a bracket in a link label stays in the label.
        Case("f3dc040bd5", "[array\\[index\\]](https://example.com)", "[array\\[index\\]](https://example.com)"),
        // 3d7512a30b (#44058): a hard break copies as one line break.
        Case("3d7512a30b", "first line  \nsecond line", "first line\nsecond line"),
        Case("3d7512a30b", "first line\\\nsecond line", "first line\nsecond line"),
    ]

    @Test(arguments: cases) func copiesAsT3Does(_ c: Case) {
        #expect(Self.copy(c.source, c.from, c.to) == c.copy)
    }

    /// Copied images paste back as they showed (1f9b035f96, f8635bb887, e73c0efe2e, 174479c1b4, a9c0721128, cab0882d79).
    @Test(arguments: [
        "See ![a\\*b\\*c](missing.png) now.",
        "See ![the \\`config\\` file](missing.png) now.",
        "See ![x \\~\\~old\\~\\~ y](missing.png) now.",
        "See ![\\_draft\\_ shot](missing.png) now.",
        "See ![Q&amp;amp;A](missing.png \"Use &amp;copy; here\") now.",
        "See ![costs \\$a\\$ or \\$b\\$](missing.png) now.",
        #"See ![C:\Users\alice\shot_1.png](missing.png) now."#,
        "See ![\\<https://example.com\\> and \\<dev@example.com\\>](missing.png) now.",
        "See ![Shot](<> \"my caption\") now.",
        // 27d725cf24, 3ff55a4e30, cb97e2dc08, f03c315a3e, f340c517ad, 89df751cbf, 3d1c1778aa, 3d7512a30b:
        // literal text, link destinations and line breaks read back as shown.
        "See <https://example.com/end.>",
        "See [Guide](https://example.com/?q=&amp;copy;) now",
        "See [https://example.com/?q=&amp;copy;](https://example.com/?q=&amp;copy;) now",
        "Type \\&copy; for the sign",
        "Use \\&#35; or \\&amp; here",
        "Tags [WIP] and [done]",
        "<details><summary>Literal &lt;em&gt;example&lt;/em&gt; &amp; more</summary>\n\nbody\n\n</details>",
        "999999999. first\n1. second",
        "1000000000\\. second",
        "\\- item\n\\+ item\n\\* item",
        "\\# heading\n\\> quote",
        "first\n\\---\n\\===",
        "a \\| b\n\\---\\|---",
        "\\~~~\nfirst",
    ]) func copiedTextPastesBackAsItShowed(_ source: String) {
        let copied = Self.copy(source)
        #expect(Self.shown(copied) == Self.shown(source), "copied \(copied)")
        #expect(MarkdownRows6360Tests.links(copied) == MarkdownRows6360Tests.links(source), "copied \(copied)")
    }

    /// 1e2b50fcae (#43471), 31ccd5b5bc (#46155), d6b3593030 (#43456), 536a33ccb5 (#47967): follow-ups copy as the chat shows them.
    @Test(arguments: [
        ("Before :codex-followup{prompt=\"Look at [foo]\"} after", "Before :codex-followup{prompt=\"Look at [foo]\"} after"),
        ("Before :codex-followup[<!-- x -->]{prompt=\"go\"} after", "Before :codex-followup[<!-- x -->]{prompt=\"go\"} after"),
        (":codex-followup[try :codex-followup[inner]{prompt=\"i\"} then]{prompt=\"o\"} end", "try inner then end"),
        (":codex-followup[read :codex-file-citation[a]{path=\"a.ts\"}]{prompt=\"   \"} end",
         ":codex-followup[read :codex-file-citation[a]{path=\"a.ts\"}]{prompt=\"   \"} end"),
    ]) func followUpsCopyAsShown(_ c: (String, String)) {
        #expect(CodexDirectives.forCopy(c.0) == c.1)
    }
}
