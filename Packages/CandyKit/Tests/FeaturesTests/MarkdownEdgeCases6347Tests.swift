import Foundation
import Testing
@testable import Features

/// T3 6347's Markdown parsing fixes, checked against their own test inputs (markdownChunks.test.ts,
/// markdownMath.test.ts, wordsHast.test.ts). Many fix T3's remark-backed chunker, which ours is not.
struct MarkdownEdgeCases6347Tests {
    func starts(_ text: String) -> [String] {
        MarkdownChunks.split(text, targetChars: 1).chunks.map { $0.text.components(separatedBy: "\n")[0] }
    }

    func headings(_ blocks: [MarkdownBlock]) -> [[InlineRun]] {
        blocks.compactMap { if case .heading(_, let runs) = $0 { runs } else { nil } }
    }

    func maths(_ blocks: [MarkdownBlock]) -> [MarkdownMath] {
        blocks.flatMap { block -> [MarkdownMath] in
            switch block {
            case .math(let m): [m]
            case .list(let l): l.items.flatMap { maths($0.blocks) }
            case .blockquote(let b): maths(b)
            default: []
            }
        }
    }

    func hasCode(_ blocks: [MarkdownBlock]) -> Bool {
        blocks.contains { block in
            switch block {
            case .code: true
            case .list(let l): l.items.contains { hasCode($0.blocks) }
            default: false
            }
        }
    }

    /// #46886: `<pre\u{A0}>` is no HTML block, so it holds no piece open.
    @Test func invalidTagWhitespaceOpensNoHTMLBlock() {
        let text = ["<pre\u{A0}>", "", String(repeating: "x", count: 4100), "", "# heading"].joined(separator: "\n")
        #expect(MarkdownChunks.split(text).chunks.map { $0.text.components(separatedBy: "\n")[0] } == ["<pre\u{A0}>", "# heading"])
    }

    /// #46914: unclosed display math in a list item ends with the item. The indented `<pre>` case and #43807's
    /// definitions with a wrapped label need T3's container-aware chunker, which this one is not.
    /// #53426: a `\[` opener on the line after a bare label is no shared definition destination. At 6360 only web's
    /// renderer reads `\[` as math (`mathHtmlBlocks`, markdownChunks.ts:298-309), which the file preview passes.
    @Test func bracketMathIsNoDefinitionDestination() {
        #expect(MarkdownChunks.split("[label]:\n\\[\nx = 1\n\\]\n\n[label] here", mathHtmlBlocks: true).definitions == "")
    }

    @Test func mathInAListEndsWithTheItem() {
        #expect(starts("- Item\n\n  $$\n  a\n$$\n\n# Heading") == ["- Item", "# Heading"])
    }

    /// #52925: unclosed bracket math at a whitespace end stays text and never traps.
    @Test func unclosedBracketMathStaysText() {
        #expect(maths(MarkdownDocument(parsing: "\\[\nx\n  \\]", math: true).blocks).map(\.tex) == ["x"])
        for text in ["\\[\n  ", "\\[\n1]"] { #expect(maths(MarkdownDocument(parsing: text, math: true).blocks).isEmpty) }
        let response = "Where\n\\[\n  x + y\n  \\]\ndone."
        for end in 0...response.utf16.count {
            _ = MarkdownDocument(parsing: String(response.utf16.prefix(end)) ?? "", math: true)
        }
    }

    /// #43450: a math fence closed with CR line endings is still math; an unclosed or mismatched one is not.
    @Test func mathFencesWithCRLineEndings() {
        #expect(maths(MarkdownDocument(parsing: "```math\rx^2\r```", math: true).blocks).map(\.tex) == ["x^2"])
        for text in ["```math\rx^2", "````math\rx^2\r```", "```math\rx^2\r~~~"] {
            #expect(maths(MarkdownDocument(parsing: text, math: true).blocks).isEmpty, "\(text)")
        }
    }

    /// #47993: CR-only text keeps a list item's indented code on its next line, as LF text does.
    @Test func crOnlyListItemsKeepIndentedCode() {
        #expect(MarkdownDocument(parsing: "-\r       code") == MarkdownDocument(parsing: "-\n       code"))
        #expect(hasCode(MarkdownDocument(parsing: "-\r       code").blocks))
        #expect(MarkdownDocument(parsing: "-      a\r\r-      b") == MarkdownDocument(parsing: "-      a\n\n-      b"))
    }

    /// #50490: an underlined heading over two lines keeps its line break in a sent message.
    @Test func underlinedHeadingsKeepLineBreaks() {
        let runs = headings(MarkdownDocument(parsing: "Plan for today\nthen tomorrow\n===", preservesLineBreaks: true).blocks).first ?? []
        #expect(runs.contains { $0.isBreak && $0.text == "\n" })
        let plain = headings(MarkdownDocument(parsing: "Plan for today\nthen tomorrow\n===").blocks).first ?? []
        #expect(!plain.contains { $0.isBreak && $0.text == "\n" })
    }

    /// #46710: an insight opener inside an HTML comment opens nothing.
    @Test func insightOpenersInCommentsAreIgnored() {
        let doc = MarkdownDocument(parsing: MarkdownDocument.rewritingInsights("<!--\n★ Insight ───\n-->\n\nVisible text"))
        #expect(!doc.blocks.contains { if case .alert(.insight, _) = $0 { true } else { false } })
    }

    /// #57855: a heading slugs math from its TeX.
    @Test func headingsWithMathSlugTheirTeX() {
        let doc = MarkdownDocument(parsing: "[e](#energy-emc2)\n\n## Energy $E=mc^2$", math: true)
        let ids = headings(doc.blocks).flatMap { $0.compactMap { $0.extras?.anchor } }
        #expect(ids == ["user-content-energy-emc2"])
    }
}
