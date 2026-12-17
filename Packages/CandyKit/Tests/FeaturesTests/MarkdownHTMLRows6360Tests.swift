import AppKit
import Testing
@testable import Features

/// Raw HTML in Markdown, checked against the cases of the T3 fixes the 6347 triage left as `nofeature`
/// (6360 wordsHast.test.ts, markdownStreamBlocks.test.ts, markdownDetails.test.ts).
@MainActor
struct MarkdownHTMLRows6360Tests {
    static func html(_ markdown: String) -> String { MarkdownHTML6316Tests.html(markdown) }

    /// 7a81fa6822 (#52291), da1696bc83 (#51675): a streamed reply renders each prefix as the whole text would.
    @Test(arguments: [
        "Note: <details><summary>More</summary>\n\nBody</details>",
        "See <DIV\nclass=x>\n\ninside",
        "Hi <center>x\n\nb</center> c",
        "See \\\\`a` <details>x `b`\n\nbody</details>",
        "See \\``a` <details>x `b`\n\nbody</details>",
        "Use `<details>`\n\nb",
    ]) func streamedPrefixesParseAsTheWholeText(_ text: String) {
        var previous: MarkdownDocument.Incremental?
        for index in text.indices + [text.endIndex] {
            let prefix = String(text[..<index])
            let parse = MarkdownDocument.parse(prefix, extending: previous)
            #expect(parse.document == MarkdownDocument(parsing: prefix), "prefix \(prefix.debugDescription)")
            previous = parse
        }
    }

    /// 9844ee8c44 (#50445): the line ending right after `<pre>` goes, as an HTML parser drops it.
    @Test func preDropsItsFirstLineEnding() {
        #expect(Self.html("<pre>\n$ npm install\n</pre>") == "code[text]($ npm install)")
        #expect(Self.html("<pre>\r\n$ npm install\r\n</pre>") == "code[text]($ npm install)")
        #expect(Self.html("<pre>\n\nafter a blank line\n</pre>") == "code[text](\nafter a blank line)")
        #expect(Self.html("<pre>  kept indent\n</pre>") == "code[text](  kept indent)")
    }

    /// dfda51a8bd (#50165): a soft line break after `<br>` stays a soft break.
    @Test func softBreakAfterBreakTag() {
        #expect(Self.html("First<br>Second\nThird") == "p(First⏎Second Third)")
    }

    /// 0f995c7f71 (#48796), 4b6e4b425a (#48861): a path after a nested anchor is its own link, not part of the outer one.
    // ponytail: bare `<a>` placeholders drop where T3 shows them as text (f37678d9ff); port wordsHast.ts:205-410's anchor stack if replies use them
    @Test(arguments: [
        "<a href=\"https://example.com/outer\">outer <a><a href=\"https://example.com/inner\">inner</a> /tmp/a.ts",
        "<a href=\"https://example.com/outer\">outer <a><a><a href=\"https://example.com/inner\">inner</a> /tmp/a.ts",
        "<a href=\"https://example.com/outer\">outer <b><a><a href=\"https://example.com/inner\">inner</a></b> /tmp/a.ts",
        "<a>x <a href=\"https://example.com/outer\">outer <a><a href=\"https://example.com/inner\">inner</a> /tmp/a.ts",
        "<a x>one<a y>two</a> /tmp/a.ts",
    ]) func pathsAfterNestedAnchorsLinkThemselves(_ source: String) {
        #expect(MarkdownRows6360Tests.links(source).last == "/tmp/a.ts")
        #expect(MarkdownRows6360Tests.links(source).filter { $0 == "/tmp/a.ts" }.count == 1)
        #expect(Self.html(source).hasSuffix(" [/tmp/a.ts](/tmp/a.ts))"))
    }

    /// 6b3d37e80b (#47984): an explicit `tfoot` or `tbody` keeps its place between implicit row groups;
    /// a7acbf5746 (#44731): a `tfoot` written first still draws last.
    @Test func tableSectionsKeepTheirOrder() {
        for section in ["tfoot", "tbody"] {
            #expect(Self.html("<table><tr><td>One</td></tr><\(section)><tr><td>Total</td></tr></\(section)></table>") == "table[One;Total]")
            // The footer draws last.
            #expect(Self.html("<table><tr><td>One</td></tr>\n<tr><td>Two</td></tr><\(section)><tr><td>Total</td></tr></\(section)><tr><td>Two</td></tr></table>")
                    == (section == "tfoot" ? "table[One;Two;Two;Total]" : "table[One;Two;Total;Two]"))
        }
        #expect(Self.html("<table><thead><tr><th>Item</th><th>Cost</th></tr></thead><tfoot><tr><td>Total</td><td>3</td></tr></tfoot><tbody><tr><td>a</td><td>1</td></tr><tr><td>b</td><td>2</td></tr></tbody></table>")
                == "table[Item|Cost;a|1;b|2;Total|3]")
    }

    /// 492ca98923 (#47923): only a real `open` attribute opens a fold.
    @Test(arguments: [
        ("title=\"is open\"", false), ("open-on-load", false), ("title = open", false), ("data-label=hello\u{00A0}open", false),
        ("title=foo\"open\"", false), ("\"open\"", false), ("=open", false), ("open", true), ("title=preview\tOPEN=\"false\"", true),
    ]) func detailsOpenOnlyForTheAttribute(_ c: (String, Bool)) {
        #expect(Self.html("<details \(c.0)>\n<summary>Example</summary>\nHidden\n</details>").hasPrefix(c.1 ? "details+(" : "details("))
    }
}
