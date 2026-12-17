import Testing
@testable import Features

/// 6347 markdown-clipboard.browser.test.ts "restoring pasted Markdown links" (#46513, #57278, #57709).
struct PastedMarkdownLinksTests {
    @Test(arguments: [
        ("Guide: Guide, Guide.",
         #"<p>Guide: <a href="https://example.com/start">Guide</a>, <a href="https://example.com/end">Guide</a>.</p>"#,
         "Guide: [Guide](https://example.com/start), [Guide](https://example.com/end)."),
        ("First line\n\nRead [the guide] & notes",
         #"<p>First line</p><p>Read <a href="https://example.com/guide(part)?a=1&amp;b=2"><strong>[the guide]</strong></a> &amp; notes</p>"#,
         #"First line\#n\#nRead [\[the guide\]](https://example.com/guide\(part\)?a=1&amp;b=2) & notes"#),
        ("pub fn new(v: Vec<u8>) -> Self",
         #"<pre><code>pub fn new(v: <a href="https://doc.rust-lang.org/std/vec/struct.Vec.html">Vec</a>&lt;<a href="https://doc.rust-lang.org/std/primitive.u8.html">u8</a>&gt;) -&gt; Self</code></pre>"#,
         "pub fn new(v: Vec<u8>) -> Self"),
        ("Email Jane today",
         #"<p><a href="mailto:Jane Doe &lt;jane@example.com&gt;">Email Jane</a> today</p>"#,
         "[Email Jane](mailto:Jane%20Doe%20<jane@example.com>) today"),
        ("See https://example.com/api/?view=full",
         #"<p>See <a href="https://example.com/api/">https://example.com/api/</a>?view=full</p>"#,
         "See [https://example.com/api/](https://example.com/api/)?view=full"),
        ("See https://t3.codes, https://de.wikipedia.org/wiki/Straße, https://T3.CODES/docs, https://t3.codes:443/docs, http://t3.codes:80/docs, https://t3.codes?q=1, and https://t3.codes#top.",
         #"<p>See <a href="https://t3.codes/">https://t3.codes</a>, <a href="https://de.wikipedia.org/wiki/Stra%C3%9Fe">https://de.wikipedia.org/wiki/Straße</a>, <a href="https://t3.codes/docs">https://T3.CODES/docs</a>, <a href="https://t3.codes/docs">https://t3.codes:443/docs</a>, <a href="http://t3.codes/docs">http://t3.codes:80/docs</a>, <a href="https://t3.codes/?q=1">https://t3.codes?q=1</a>, and <a href="https://t3.codes/#top">https://t3.codes#top</a>.</p>"#,
         "See https://t3.codes, https://de.wikipedia.org/wiki/Straße, https://T3.CODES/docs, https://t3.codes:443/docs, http://t3.codes:80/docs, https://t3.codes?q=1, and https://t3.codes#top."),
        ("1. Docs\n2. Site",
         #"<ol><li><a href="https://example.com/docs">Docs</a></li><li><a href="https://example.com/site">Site</a></li></ol>"#,
         "1. [Docs](https://example.com/docs)\n2. [Site](https://example.com/site)"),
        ("• Docs\n• Site",
         #"<ul><li><a href="https://example.com/docs">Docs</a></li><li><a href="https://example.com/site">Site</a></li></ul>"#,
         "• [Docs](https://example.com/docs)\n• [Site](https://example.com/site)"),
        // Text the HTML doesn't describe, hidden text and scripts.
        ("Other words", #"<p><a href="https://example.com">Docs</a></p>"#, "Other words"),
        ("See docs", #"<p>See <script>x()</script><span style="display:none">secret</span><a href="https://example.com/d">docs</a></p>"#,
         "See [docs](https://example.com/d)"),
        ("See docs", #"<p>See <a href="javascript:alert(1)">docs</a></p>"#, "See docs"),
    ])
    func restore(plain: String, html: String, expected: String) {
        #expect(PastedMarkdownLinks.restore(plain: plain, html: html) == expected)
    }

    /// A page decides what its HTML holds: nesting that would overflow the stack pastes as plain text.
    @MainActor @Test(arguments: [600, 9_000, 400_000]) func deepNestingPastesPlain(levels: Int) {
        let html = #"<a href="https://e.com">x</a>"# + String(repeating: "<div>", count: levels) + "deep"
        #expect(PastedMarkdownLinks.restore(plain: "x deep", html: html) == "x deep")
    }

    @Test func autolinkEndDropsUnbalancedParens() {
        for (text, end) in [("https://e.com/a(b)", 18), ("https://e.com/a(b)).", 18), ("https://e.com/a))", 15)] {
            #expect(PastedMarkdownLinks.gfmAutolinkEnd(Array(text)) == end, "\(text)")
        }
    }
}
