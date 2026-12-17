import Foundation
import Testing
@testable import Features

/// Raw HTML in assistant replies, as 6316's Words pipeline parses it and `sanitizeChatHast` keeps it
/// (markdown/wordsHast.ts:1563-1625, shared/src/markdownHast.ts:225-266). The cases are those of the T3 fixes they name.
struct MarkdownHTML6316Tests {
    /// A compact picture of the blocks: `p(…)`, `anon(…)` for inline content outside a paragraph, and inline styles
    /// as the HTML tags that made them.
    static func describe(_ blocks: [MarkdownBlock]) -> String { blocks.map(describe).joined(separator: " ") }
    static func describe(_ block: MarkdownBlock) -> String {
        switch block {
        case .paragraph(let r): return "p(\(describe(r)))"
        case .heading(let level, let r): return "h\(level)(\(describe(r)))"
        case .list(let l):
            return (l.ordered ? "ol" : "ul") + "[" + l.items.map { "li(" + describe($0.blocks) + ")" }.joined(separator: " ") + "]"
        case .blockquote(let b): return "quote{\(describe(b))}"
        case .alert(let kind, let b): return "\(kind){\(describe(b))}"
        case .code(let language, _, let code): return "code[\(language)](\(code))"
        case .table(let t):
            return "table[" + ([t.header] + t.rows).map { $0.map(describe).joined(separator: "|") }.joined(separator: ";") + "]"
        case .rule: return "hr"
        case .image(let alt, let url): return "img(\(alt),\(url.absoluteString))"
        case .math(let m): return "math(\(m.tex))"
        case .container(let c):
            let inner = describe(c.blocks)
            switch c.kind {
            case .plain: return "anon(\(inner.hasPrefix("p(") ? String(inner.dropFirst(2).dropLast()) : inner))"
            case .align(let a): return "\(a){\(inner)}"
            case .details(let summary, let open): return "details\(open ? "+" : "")(\(describe(summary))){\(inner)}"
            case .footnotes: return "footnotes{\(inner)}"
            case .image(let w, let h, let dark, let light):
                return "sized[\(w.map { "\(Int($0))" } ?? "-")x\(h.map { "\(Int($0))" } ?? "-")\(dark.map { " dark=\($0.absoluteString)" } ?? "")\(light.map { " light=\($0.absoluteString)" } ?? "")]{\(inner)}"
            }
        }
    }
    static func describe(_ runs: [InlineRun]) -> String {
        runs.map { run -> String in
            if run.isBreak { return run.text == "\n" ? "⏎" : " " }
            var t = run.text
            if let e = run.extras {
                if let anchor = e.anchor { t = "#\(anchor)#" + t }
                if e.sub { t = "<sub>\(t)</sub>" }
                if e.sup { t = "<sup>\(t)</sup>" }
                if e.kbd { t = "<kbd>\(t)</kbd>" }
                if e.underline { t = "<ins>\(t)</ins>" }
            }
            if run.code { t = "`\(t)`" }
            if run.bold { t = "**\(t)**" }
            if run.italic { t = "_\(t)_" }
            if run.strikethrough { t = "~~\(t)~~" }
            if let image = run.image { t = "img(\(t),\(image.absoluteString))" }
            if let link = run.link { t = "[\(t)](\(link.absoluteString))" }
            return t
        }.joined()
    }
    static func html(_ markdown: String) -> String { describe(MarkdownDocument(parsing: markdown).blocks) }

    @Test func detailsHoldTheMarkdownAfterThem() {
        #expect(Self.html("<details>\n<summary>Hi **x**</summary>\n\nSome **md** here\n\n</details>\n\nafter")
                == "details(Hi **x**){p(Some **md** here)} p(after)")
        #expect(Self.html("<details open><summary>Open</summary>\n\n- a\n- b\n\n</details>") == "details+(Open){ul[li(p(a)) li(p(b))]}")
        // No summary: T3's fallback title.
        #expect(Self.html("<details>\n\nbody\n\n</details>") == "details(Details){p(body)}")
    }

    /// 618ec8a30f (#54718): a streamed reply's open `details` still holds the text written so far, and inline code
    /// around the tags stays code.
    @Test func anUnclosedDetailsKeepsItsText() {
        #expect(Self.html("<details>\n<summary>More</summary>\n\nHidden body") == "details(More){p(Hidden body)}")
        #expect(Self.html("Look at `foo\nbar` <details><summary>More</summary> `baz`\n\nHidden body</details>")
                == "p(Look at `foo bar`) details(More){anon(`baz`) p(Hidden body)}")
        // CommonMark pairs the first two backticks, so this `<details>` is a tag, and it holds what follows.
        #expect(Self.html("a ` b\nUse `<details>` x\n\nbody</details>") == "p(a `b Use`) details(Details){anon(` x) p(body)}")
    }

    @Test func inlineTagsStyleTheirText() {
        #expect(Self.html("H<sub>2</sub>O and x<sup>2</sup>, press <kbd>Cmd</kbd>+<kbd>K</kbd>")
                == "p(H<sub>2</sub>O and x<sup>2</sup>, press <kbd>Cmd</kbd>+<kbd>K</kbd>)")
        #expect(Self.html("<ins>new</ins> <del>old</del> <s>gone</s> <b>bold</b> <em>it</em> <code>x</code>")
                == "p(<ins>new</ins> ~~old~~ ~~gone~~ **bold** _it_ `x`)")
        #expect(Self.html("one<br>two<br/>three") == "p(one⏎two⏎three)")
        // `mark` isn't in the schema: its text stays, unmarked.
        #expect(Self.html("a <mark>hit</mark> b") == "p(a hit b)")
        #expect(Self.html("a <q>said</q> b") == "p(a \u{201C}said\u{201D} b)")
    }

    @Test func blockHTMLBecomesBlocks() {
        #expect(Self.html("<div align=\"center\">\n  <img src=\"https://x.dev/a.png\" width=\"100\">\n</div>")
                == "center{anon(sized[100x-]{img(,https://x.dev/a.png)})}")
        #expect(Self.html("<p align=\"right\">Right side</p>") == "right{p(Right side)}")
        #expect(Self.html("<h2 id=\"setup\">Setup</h2>") == "h2(#user-content-setup#Setup)")
        #expect(Self.html("<ul><li>one<li>two</ul>") == "ul[li(p(one)) li(p(two))]")
        #expect(Self.html("<ol start=\"3\"><li>c</li><li>d</li></ol>") == "ol[li(p(c)) li(p(d))]")
        #expect(Self.html("<blockquote>quoted</blockquote>") == "quote{anon(quoted)}")
        #expect(Self.html("<pre><code class=\"language-swift\">let a = 1\n</code></pre>") == "code[swift](let a = 1)")
        #expect(Self.html("<hr>") == "hr")
    }

    /// 353132a5ec (#53005): `dt` and `dd` close at the next one.
    @Test func definitionListsCloseTheirItems() {
        #expect(Self.html("<dl><dt>T1<dd>D1<dt>T2<dd>D2</dl>") == "anon(T1) anon(D1) anon(T2) anon(D2)")
        #expect(Self.html("<dl><dt>Outer<dd><dl><dt>Inner<dd>InnerDef</dl><dt>Next<dd>NextDef</dl>")
                == "anon(Outer) anon(Inner) anon(InnerDef) anon(Next) anon(NextDef)")
    }

    /// cb8156a4af (#53042), e4996e4cb9 (#53115), 61b81cd22f (#56983), 3a131f958a (#57247): cells, rows and sections
    /// close at the next one; a caption or column group left open doesn't swallow the rows.
    @Test func tablePartsCloseAtTheNextOne() {
        #expect(Self.html("<table><tr><td>a<td>b<tr><td>c<td>d</table>") == "table[a|b;c|d]")
        #expect(Self.html("<table><thead><tr><th>a<th>b<tbody><tr><td>1<td>2<tfoot><tr><td>3<td>4</table>") == "table[a|b;1|2;3|4]")
        #expect(Self.html("<table><tr><th>a<th>b<tbody><tr><td>1<td>2</table>") == "table[a|b;1|2]")
        #expect(Self.html("<table><caption><b>Title<tr><td>1<td>2</table>") == "anon(**Title**) table[1|2]")
        #expect(Self.html("<table><colgroup><col span=2><tr><td>1<td>2</table>") == "table[1|2]")
        #expect(Self.html("<table><tr><th>Name<th>Role<tr><td><table><tr><td>x<td>y</table><td>Lead</table>")
                == "table[Name|Role;x, y|Lead]")
    }

    /// ef79c29c7a (#55148): a table tag outside any table is dropped, as the HTML parser drops it.
    @Test func strayTableTagsVanish() {
        #expect(Self.html("Wrap each cell in a <td> element.\n\nThen add **rows**.\n\n- one\n- two")
                == "p(Wrap each cell in a element.) p(Then add **rows**.) ul[li(p(one)) li(p(two))]")
    }

    /// 379fa81b0e (#53146), 030e6abc33 (#53109): a heading closes at the next heading's start tag and at any heading end tag.
    @Test func headingsCloseAsTheParserClosesThem() {
        #expect(Self.html("<h1>Project<h2>Install</h2>\n\nRun the script.") == "h1(Project) h2(Install) p(Run the script.)")
        #expect(Self.html("<h2>Install</h3>\n\nRun the script.") == "h2(Install) p(Run the script.)")
        #expect(Self.html("<div><h2 align=\"center\">Notes<h3>Fast</h3></div>\n\nBody.") == "center{h2(Notes)} h3(Fast) p(Body.)")
    }

    /// d3f6c9d48c (#53131): ruby readings and brackets close at the next one.
    @Test func rubyReadingsClose() {
        #expect(Self.html("<ruby>漢<rp>(<rt>kan<rp>)</ruby>") == "p(漢(kan))")
        #expect(Self.html("<ruby>東<rt>とう<rb>京<rt>きょう</ruby>") == "p(東(とう)京(きょう))")
    }

    /// 150095ec5d (#53084), 104633f6d2 (#53058), 82d0ef70f0 (#53069): attributes and tag names as an HTML parser reads them.
    @Test func attributesReadAsTheParserReadsThem() {
        let spaced = Self.html("<p align=\"center\"><img src=\"https://x.dev/logo.png\" width=\"120\"></p>")
        #expect(spaced == "center{sized[120x-]{img(,https://x.dev/logo.png)}}")
        #expect(Self.html("<p align=\"center\">\n<img src=\"https://x.dev/logo.png\" width=\"120\" / >\n</p>") == spaced)
        #expect(Self.html("<p align=\"center\"><img src=\"https://x.dev/logo.png\"width=\"120\"></p>") == spaced)
        #expect(Self.html("<p align=center><img src=https://img.shields.io/badge/ci-passing-green?style=flat alt=CI></p>")
                == "center{img(CI,https://img.shields.io/badge/ci-passing-green?style=flat)}")
        #expect(Self.html("<div><a href=https://example.com/runs?status=failed>Failed runs</a></div>")
                == "anon([Failed runs](https://example.com/runs?status=failed))")
        let svg = "<SVG width=\"16\"><circle r=\"4\"/></SVG> Status\n\n- [x] done\n- [ ] open\n\n<ul><li>one<li>two</ul>"
        #expect(Self.html(svg) == Self.html(svg.replacingOccurrences(of: "SVG", with: "svg")))
        #expect(Self.html("<img src=\"https://x.dev/a.png\" alt=\"Tom &amp; Jerry &#x263A;\">") == "anon(img(Tom & Jerry ☺,https://x.dev/a.png))")
    }

    /// `<picture>` takes its color scheme sources onto its `img` (markdownHast.ts:122-145).
    @Test func pictureSourcesFollowTheTheme() {
        let markdown = """
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="https://x.dev/dark.png">
          <source media="(prefers-color-scheme: light)" srcset="https://x.dev/light.png 2x">
          <img alt="Logo" src="https://x.dev/plain.png">
        </picture>
        """
        #expect(Self.html(markdown) == "anon(sized[-x- dark=https://x.dev/dark.png light=https://x.dev/light.png]{img(Logo,https://x.dev/plain.png)})")
    }

    /// The sanitizer: no script, no style, no handlers, safe schemes only, comments dropped, ids prefixed.
    /// Numbers and sizes past what a layout can hold are clamped, and repeated `[^` stays linear.
    @MainActor @Test func hostileSizesAreBounded() throws {
        let list = MarkdownDocument(parsing: "<ol start=\"9223372036854775807\"><li>a<li>b</ol>").blocks
        guard case .list(let l)? = list.first else { Issue.record("Expected a list: \(Self.describe(list))"); return }
        #expect(l.items.map(\.number) == [Int(Int32.max), Int(Int32.max) + 1])
        let huge = String(repeating: "9", count: 400)
        let image = MarkdownDocument(parsing: "<img src=\"https://x.dev/a.png\" width=\"\(huge)\" height=\"\(huge)\">")
        let layout = MarkdownLayout(document: image, width: 500)
        #expect(layout.height.isFinite && layout.height <= 10_100)
        let wide = "<table><tr>" + String(repeating: "<td>x</td>", count: 13_000) + "</tr>" + String(repeating: "<tr><td>y</td></tr>", count: 2_000) + "</table>"
        guard case .table(let t)? = MarkdownDocument(parsing: wide).blocks.first else { Issue.record("Expected a table"); return }
        #expect(t.alignments.count == 100 && t.rows.allSatisfy { $0.count == 100 })
        // The footnote pass adds little to Foundation's own parse of the same text.
        let calls = String(repeating: "[^", count: 50_000)
        var clock = ContinuousClock.now
        _ = MarkdownDocument(parsing: calls)
        let bare = ContinuousClock.now - clock
        clock = ContinuousClock.now
        _ = MarkdownDocument(parsing: calls + "\n\n[^a]: x")
        #expect(ContinuousClock.now - clock < bare * 3 + .seconds(1))
    }

    /// A `picture` follows the view's appearance, not the system's.
    @MainActor @Test func pictureFollowsTheLayoutsAppearance() {
        let doc = MarkdownDocument(parsing: "<picture>\n  <source media=\"(prefers-color-scheme: dark)\" srcset=\"https://x.dev/d.png\">\n  <img src=\"https://x.dev/l.png\" width=\"40\">\n</picture>")
        #expect(MarkdownLayout.hasThemedImage(doc.blocks))
        func shown(_ dark: Bool) -> [String] {
            MarkdownLayout(document: doc, width: 500, isDark: dark).items.compactMap { if case .remoteImage(let url, _, _) = $0 { url.lastPathComponent } else { nil } }
        }
        #expect(shown(true) == ["d.png"])
        #expect(shown(false) == ["l.png"])
    }

    @Test func hostileHTMLIsSanitized() {
        #expect(Self.html("a<script>alert(1)</script>b") == "p(ab)")
        #expect(Self.html("<script>\nalert(1)\n</script>\n\nafter") == "p(after)")
        #expect(Self.html("<a href=\"javascript:alert(1)\" onclick=\"x()\">click</a>") == "p(click)")
        #expect(Self.html("<a href=\"JaVaScRiPt:alert(1)\">x</a> <a href=\"data:text/html,x\">y</a>") == "p(x y)")
        #expect(Self.html("<img src=\"javascript:alert(1)\" alt=\"pic\" onerror=\"x()\">") == "anon(pic)")
        #expect(Self.html("<a href=\"https://ok.dev\" style=\"color:red\">ok</a>") == "p([ok](https://ok.dev))")
        #expect(Self.html("x <!-- secret --> y") == "p(x y)")
        #expect(Self.html("<a name=\"top\"></a>Top") == "p(#user-content-top#Top)")
        #expect(Self.html("<iframe src=\"https://evil.dev\"></iframe>\n\nafter") == "p(after)")
        // `style` and `textarea` lose their tags; their text shows as text, as in T3.
        #expect(Self.html("<style>p{color:red}</style>") == "anon(p{color:red})")
        // An HTML checkbox is a disabled box, never a task (fe80ae4e53, #57182).
        #expect(Self.html("- [ ] task <input type=checkbox checked> QA") == "ul[li(p(task ☑ QA))]")
    }

    /// Bounded nesting: thousands of open tags neither overflow the stack nor hang.
    @Test func deepNestingIsBounded() {
        let deep = String(repeating: "<div>", count: 20_000) + "x" + String(repeating: "</div>", count: 20_000)
        let start = Date()
        #expect(Self.html(deep) == "anon(x)")
        let nested = String(repeating: "<details open><summary>s</summary>", count: 5_000) + "core"
        #expect(!Self.html(nested).isEmpty)
        // Laid out on this test's thread, whose stack is 512 KB like a background layout's.
        let quotes = String(repeating: "<blockquote><ul><li>", count: 2_000) + "deep"
        for markdown in [nested, quotes, deep] {
            #expect(MarkdownLayout(document: MarkdownDocument(parsing: markdown), width: 600).height > 0)
        }
        let inline = String(repeating: "<b><i>", count: 10_000) + "y"
        #expect(Self.html(inline).contains("y"))
        #expect(Date().timeIntervalSince(start) < 10)
    }

    /// Apple's parser nests plain Markdown without a limit, and 10,000 quotes overflowed a background layout's stack.
    @Test func deepQuotesAndListsAreBounded() {
        for marker in ["> ", "- ", "> - ", "1. "] {
            let deep = String(repeating: marker, count: 10_000) + "deep"
            for sent in [false, true] {
                let document = MarkdownDocument(parsing: deep, preservesLineBreaks: sent)
                #expect(MarkdownLayout(document: document, width: 600).height > 0)
                #expect(Self.describe(document.blocks).contains("deep"))
            }
        }
        // Depth people write stays as it was.
        #expect(Self.html("> > > - - a") == "quote{quote{quote{ul[li(ul[li(p(a))])]}}}")
    }

    /// Sent messages keep their tags as text (`parseRawHtml={false}`, TimelineUserMessageRow.tsx:1503).
    @Test func userMessagesShowTheirTags() {
        let doc = MarkdownDocument(parsing: "Use <b>bold</b> here", preservesLineBreaks: true, escapesHTML: true)
        guard case .paragraph(let runs) = doc.blocks.first else { Issue.record("paragraph"); return }
        #expect(runs.map(\.text).joined() == "Use <b>bold</b> here")
    }

    /// Pull request text, questions and work details keep their line breaks and still draw their tags
    /// (PullRequestMarkdown.tsx:170 at 6360 sets `lineBreaks` and leaves `parseRawHtml` on).
    @Test func keptLineBreaksStillDrawTags() {
        let text = "Use <b>bold</b> here\nnext\n\n| a | b |\n|---|---|\n| x | <img width=\"80\" alt=\"Before\" src=\"https://e.com/a.png\" /> |"
        let blocks = MarkdownDocument(parsing: text, preservesLineBreaks: true).blocks
        guard case .paragraph(let runs)? = blocks.first, case .table(let table)? = blocks.last else { Issue.record("\(blocks)"); return }
        #expect(runs.map(\.text).joined() == "Use bold here\nnext")
        #expect(table.rows.last?.last?.contains { $0.image != nil } == true)
    }

    /// Markdown inside and around raw tags keeps its structure: lists, quotes, code and tables.
    @Test func markdownKeepsItsStructureAroundHTML() {
        #expect(Self.html("- item <b>bold</b>\n- [x] done") == "ul[li(p(item **bold**)) li(p(done))]")
        #expect(Self.html("> [!NOTE]\n> a<br>b") == "note{p(a⏎b)}")
        #expect(Self.html("| a | b |\n|---|---|\n| 1<br>2 | <kbd>x</kbd> |") == "table[a|b;1⏎2|<kbd>x</kbd>]")
        #expect(Self.html("<div>\n\n```swift\nlet a = 1\n```\n\n</div>") == "code[swift](let a = 1)")
        // A raw `div` left open in a list item closes with the item.
        #expect(Self.html("- <div>open\n- next") == "ul[li(anon(open)) li(p(next))]")
    }
}
