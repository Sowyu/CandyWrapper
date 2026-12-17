import AppKit
import Testing
@testable import Features

/// Markdown and quoting fixes from T3 6360, each named by its T3 commit.
@Suite struct MarkdownQuoting6360Tests {
    func doc(_ s: String, lineBreaks: Bool = false, math: Bool = false) -> MarkdownDocument {
        MarkdownDocument(parsing: s, preservesLineBreaks: lineBreaks, math: math)
    }

    /// d78904d879, 663346de11: a host that can't open `C:\x` keeps it as code, and it names no other chip.
    @Test func drivePathsOnAHostThatCannotOpenThem() {
        let text = "See `C:\\repo\\a.ts`, `/home/a/b.ts` and `C:\\ci\\src\\app.ts` beside `src/app.ts`."
        let linux = FileChipResolver(document: doc(text), cwd: "/home/a", windowsDrivePaths: false)
        #expect(linux.inlineCode("C:\\repo\\a.ts") == nil)
        #expect(linux.inlineCode("/home/a/b.ts") != nil)
        #expect(linux.inlineCode("src/app.ts").map(linux.label) == "app.ts")
        let unknown = FileChipResolver(document: doc(text), cwd: "/home/a")
        #expect(unknown.inlineCode("C:\\repo\\a.ts") != nil)
        #expect(unknown.inlineCode("src/app.ts").map(unknown.label) != "app.ts")
    }

    /// 1a77ea0fe2: an underlined heading over two lines keeps its line break when breaks are on.
    @Test func setextHeadingKeepsItsBreak() {
        guard case .heading(1, let runs)? = doc("Plan for today\nthen tomorrow\n===", lineBreaks: true).blocks.first else {
            Issue.record("no heading"); return
        }
        #expect(runs.contains { $0.isBreak && $0.text == "\n" })
        guard case .heading(1, let plain)? = doc("Plan for today\nthen tomorrow\n===").blocks.first else { Issue.record("no heading"); return }
        #expect(!plain.contains { $0.isBreak && $0.text == "\n" })
    }

    /// fafe64b436: an insight opener inside an HTML comment opens nothing.
    @Test func insightOpenerInAComment() {
        let blocks = doc(MarkdownDocument.rewritingInsights("<!--\n★ Insight ───\n-->\n\nVisible text")).blocks
        #expect(blocks.count == 1)
        if case .paragraph(let runs)? = blocks.first { #expect(runs.map(\.text).joined() == "Visible text") } else { Issue.record("\(blocks)") }
        let real = doc(MarkdownDocument.rewritingInsights("<!--\n★ Insight ───\n-->\n\n★ Insight ───\nreal insight\n───\n\nAfter")).blocks
        #expect(real.contains { if case .alert = $0 { true } else { false } })
    }

    /// fc65ae0380: CR-only and CRLF line endings read like LF in list items.
    @Test func carriageReturnListItems() {
        #expect(doc("-\r       code").blocks == doc("-\n       code").blocks)
        #expect(doc("-      a\r\r-      b").blocks == doc("-      a\n\n-      b").blocks)
        #expect(doc("-      a\r\n-      b").blocks == doc("-      a\n-      b").blocks)
    }

    /// ccb829ab9c, 9856991e89: CR math fences close; unclosed bracket math at a whitespace end stays text.
    @Test func mathEdges() {
        let fence = doc("```math\rx^2\r```", math: true).blocks
        #expect(fence.contains { if case .math(let m) = $0 { m.tex == "x^2" } else { false } })
        for s in ["\\[\n  ", "\\[\n1]", "Where\n\\[\n  x + y\n  ", "$$ \n "] {
            #expect(!doc(s, math: true).blocks.contains { if case .math = $0 { true } else { false } })
        }
        #expect(doc("\\[\nx\n  \\]", math: true).blocks.contains { if case .math(let m) = $0 { m.tex.trimmingCharacters(in: .whitespacesAndNewlines) == "x" } else { false } })
    }

    /// 98eb4c0347: the minimap tooltip runs summary and definition list text together.
    @Test func minimapRunsSummaryAndDefinitionsTogether() {
        let details = ThreadMinimapItem(id: "t", rowIndex: 0, userText: "",
                                        assistantText: "<details>\n<summary>Test output (<code>vp test</code>)</summary>\n\nAll 12 tests passed.\n\n</details>")
        #expect(details.resolvedPreview.assistant == "Test output (vp test) All 12 tests passed.")
        let list = ThreadMinimapItem(id: "t", rowIndex: 0, userText: "",
                                     assistantText: "<dl>\n<dt><code>--force</code>:</dt>\n<dd>Skips the <b>check</b>.</dd>\n</dl>")
        #expect(list.resolvedPreview.assistant == "--force: Skips the check.")
    }

    /// cd8743eb5a: math after an insight block still parses where it is written.
    @Test func mathAfterAnInsight() {
        let blocks = doc(MarkdownDocument.rewritingInsights("★ Insight ─────\nA $x$ here\n─────\n\n$$y^2$$"), math: true).blocks
        #expect(blocks.contains { if case .math(let m) = $0 { m.tex == "y^2" } else { false } })
        guard case .alert(_, let inner)? = blocks.first, case .paragraph(let runs)? = inner.first else { Issue.record("\(blocks)"); return }
        #expect(runs.contains { $0.math?.tex == "x" })
    }

    /// dfb7fc0ee7: a heading with math gets the id its rendered text gives.
    @Test func headingWithMathId() {
        guard case .heading(_, let runs)? = doc("## Energy $E=mc^2$\n\n[go](#energy-emc2)", math: true).blocks.first else { Issue.record("no heading"); return }
        #expect(runs.compactMap { $0.extras?.anchor } == ["user-content-energy-emc2"])
    }
}

@MainActor @Suite struct MarkdownCodeLabel6360Tests {
    /// 1dec48e1f2: a code block's label is no part of a selection, a quote or a reply opening.
    @Test func codeBlockLabelIsNotSelectable() {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.setMarkdown("Intro\n\n```swift\nlet x = 1\n```")
        #expect(view.selectionText == "Intro\nlet x = 1")
    }
}
