import Foundation
import Testing
@testable import Features

/// `openNotebook`'s cases from FilePreviewPanel.test.ts:266-466 at 6347.
struct NotebookTests {
    private func open(_ json: String) throws -> Notebook { try Notebook.open(Data(json.utf8)) }

    @Test func savedCellsAndPreferredOutputs() throws {
        let notebook = try open(#"""
        {"nbformat":4,"metadata":{"language_info":{"name":"python"}},"cells":[
          {"cell_type":"markdown","source":["# Results"]},
          {"cell_type":"code","source":["print(42)"],"outputs":[
            {"output_type":"stream","text":["\n  "]},
            {"output_type":"display_data","data":{}},
            {"data":{"text/html":[""]}},
            {"data":{"text/html":[],"text/plain":"array fallback"}},
            {"data":{"text/html":"","text/plain":"\u001b[1mstring fallback\u001b[0m"}},
            {"data":{"text/html":"  ","text/plain":"space fallback"}},
            {"output_type":"stream","text":["\u001b[","32m42\u001b[0m\n"]},
            {"output_type":"stream","name":"stderr","text":["\r 10%|#         |","\r100%|##########|\n","done\r\n","🚀 ready\rX\n"]},
            {"data":{"text/html":["<b>Results</b>"],"text/plain":["Results"]}},
            {"output_type":"display_data","data":{"text/markdown":["| a |\n","|---|"]}},
            {"data":{"text/plain":"plain wins","text/markdown":"**markdown**"}},
            {"data":{"text/plain":"","text/markdown":"**ready**"}},
            {"data":{"text/plain":"\u001b[0m\u001b[2K\u001b[?25l\u001b]0;title\u0007\u001b]0;title\u001b\\","text/markdown":"ANSI fallback"}},
            {"output_type":"stream","name":"stdout","text":"Status: 10%"},
            {"output_type":"stream","name":"stdout","text":["\r","Status: Done\n"]},
            {"output_type":"stream","name":"stderr","text":"\rDiagnostic"},
            {"output_type":"stream","name":"stdout","text":"Keep this"},
            {"output_type":"display_data","data":{"text/plain":"Saved result"}},
            {"output_type":"stream","name":"stdout","text":"\rNext"},
            {"output_type":"display_data","data":{"text/plain":"\u001b]0;Analysis\u0007Finished\u001b]2;x\u001b\\"}},
            {"output_type":"stream","name":"stdout","text":"\u001b]0;Run\u0007Streamed"},
            {"output_type":"display_data","data":{"text/plain":"\u009d0;C1\u009cEight-bit"}},
            {"output_type":"display_data","data":{"text/plain":"\u001b]0;Analysis\u009cKept\u0007Done"}}
          ]}
        ]}
        """#)
        #expect(notebook.language == "python")
        #expect(notebook.cells.map(\.kind) == [.markdown, .code])
        #expect(notebook.cells[0].source == "# Results" && notebook.cells[0].outputs.isEmpty)
        #expect(notebook.cells[1].source == "print(42)")
        // T3 shows `<b>Results</b>` in a frame here; this viewer shows the output's text/plain.
        let texts: [Notebook.Output] = ["array fallback", "string fallback", "space fallback", "42\n",
                                        "100%|##########|\ndone\nX  ready\n", "Results", "| a |\n|---|", "plain wins",
                                        "**ready**", "ANSI fallback", "Status: Done\n", "Diagnostic", "Keep this",
                                        "Saved result", "Next", "Finished", "Streamed", "Eight-bit", "Kept\u{7}Done"].map { .text($0) }
        #expect(notebook.cells[1].outputs == texts)
    }

    @Test func language() throws {
        for name in ["", "Питон"] {
            #expect(try open(#"{"nbformat":4,"metadata":{"language_info":{"name":"\#(name)"}},"cells":[]}"#).language == "text")
        }
        let kernelspec = #"{"name":"python3","display_name":"Python 3","language":"python"}"#
        let table: [(String, String)] = [
            (#"{"kernelspec":\#(kernelspec)}"#, "python"),
            (#"{"language_info":{"name":""},"kernelspec":\#(kernelspec)}"#, "python"),
            (#"{"language_info":{"name":"python"},"kernelspec":{"language":"r"}}"#, "python"),
            (#"{"kernelspec":{"name":"Python3"}}"#, "python"),
            (#"{"kernelspec":{"name":"julia-1.11","display_name":"Julia 1.11"}}"#, "julia"),
            (#"{"kernelspec":{"name":"Julia"}}"#, "julia"),
            (#"{"language_info":{"name":"python"},"kernelspec":{"name":"julia-1.11"}}"#, "python"),
            (#"{"kernelspec":{"name":"juliaish-1.0"}}"#, "text"),
            (#"{"kernelspec":{"name":{"toString":null}}}"#, "text"),
            (#"{"language_info":{"name":{"toString":null}},"kernelspec":{"language":"r"}}"#, "r"),
        ]
        for (metadata, language) in table {
            #expect(try open(#"{"nbformat":4,"metadata":\#(metadata),"cells":[]}"#).language == language, "\(metadata)")
        }
    }

    @Test func tracebacksAndErrorSummaries() throws {
        let notebook = try open(#"""
        {"nbformat":4,"cells":[{"cell_type":"code","source":"fail()","outputs":[
          {"output_type":"error","traceback":["-----","ValueError    Traceback (most recent call last)","Cell In[1], line 4\n----> 4 fail()\n","Cell In[1], line 2, in fail()\n----> 2     raise ValueError()\n","ValueError: preview proof"]},
          {"output_type":"error","traceback":["Traceback (most recent call last):\n","  Cell In[2], line 5\n    fail()\n","ValueError: preview proof\n"]},
          {"output_type":"error","traceback":["\u001b[31mTraceback (most recent call last):\n\u001b[0m","\u001b[38:2::255:0:0mCell In[3], line 1\n----> 1 fail()\n\u001b[0m\u001b[39m","\u001b[31mValueError: preview proof\n\u001b]0;title\u0007","final entry"]},
          {"output_type":"error","ename":"ZeroDivisionError","evalue":"division by zero","traceback":[]},
          {"output_type":"error","evalue":"\u001b]0;title\u0007\u001b[31mbad input\u001b[0m","traceback":[]},
          {"output_type":"error","ename":"RuntimeError","evalue":"kernel reset","traceback":["\u001b[31m\u001b[0m","  \n"]}
        ]}]}
        """#)
        #expect(notebook.cells[0].outputs == [
            "-----\nValueError    Traceback (most recent call last)\nCell In[1], line 4\n----> 4 fail()\nCell In[1], line 2, in fail()\n----> 2     raise ValueError()\nValueError: preview proof",
            "Traceback (most recent call last):\n  Cell In[2], line 5\n    fail()\nValueError: preview proof\n",
            "Traceback (most recent call last):\nCell In[3], line 1\n----> 1 fail()\nValueError: preview proof\nfinal entry",
            "ZeroDivisionError: division by zero",
            "bad input",
            "RuntimeError: kernel reset",
        ].map { .text($0) })
    }

    @Test func limits() throws {
        #expect(throws: Notebook.Failure.unsupported) { try open(#"{"nbformat":3,"cells":[]}"#) }
        let cells = Array(repeating: "{}", count: 501).joined(separator: ",")
        #expect(throws: Notebook.Failure.unsupported) { try open(#"{"nbformat":4,"cells":[\#(cells)]}"#) }
        #expect(throws: Notebook.Failure.parse) { try open("{") }
        let outputs = Array(repeating: #"{"output_type":"display_data","data":{"text/plain":"x"}}"#, count: 101).joined(separator: ",")
        #expect(throws: Notebook.Failure.tooManyOutputs) { try open(#"{"nbformat":4,"cells":[{"cell_type":"code","outputs":[\#(outputs)]}]}"#) }
        let big = String(repeating: "a", count: 256_001)
        #expect(throws: Notebook.Failure.cellTooLarge) { try open(#"{"nbformat":4,"cells":[{"cell_type":"code","source":"\#(big)"}]}"#) }
        #expect(throws: Notebook.Failure.tooLarge) { try Notebook.open(Data(count: Notebook.maxBytes + 1)) }
    }

    @MainActor @Test func imagesNeedAHeaderThatFits() throws {
        // A 1x1 PNG.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let notebook = try open(#"""
        {"nbformat":4,"cells":[{"cell_type":"code","source":"","outputs":[
          {"output_type":"display_data","data":{"image/png":"\#(png)","text/plain":"<Figure>"}},
          {"output_type":"display_data","data":{"image/png":"bm90IGFuIGltYWdl","text/plain":"broken"}}
        ]}]}
        """#)
        #expect(notebook.cells[0].outputs == [.image(Data(base64Encoded: png)!), .text("broken")])
        #expect(NotebookCellView.fileName(.code, "C++17") == "cell.cpp")
        #expect(NotebookCellView.fileName(.code, "F#") == "cell.fs")
        #expect(NotebookCellView.fileName(.raw, "python") == "cell.txt")
        #expect(FilePreviewKind.of("a/b.ipynb") == .notebook)
    }

    /// Cell Markdown keeps link text and image alt text but no link, image or inline code (wordsHast.ts makeInert).
    @Test func markdownCellsAreInert() {
        let doc = MarkdownDocument(parsing: "See [site](https://example.com) and `x` ![chart](https://e.com/a.png)\n\n```mermaid\ngraph TD\n```").inert
        guard case .paragraph(let runs) = doc.blocks.first else { Issue.record("no paragraph"); return }
        #expect(runs.allSatisfy { $0.link == nil && $0.image == nil && !$0.code })
        #expect(runs.map(\.text).joined().contains("site"))
        guard case .code(let language, _, _) = doc.blocks.last else { Issue.record("no fence"); return }
        #expect(language == "text")
        // Raw HTML's containers lose their addresses too, on every level.
        let html = MarkdownDocument(parsing: """
            <details><summary><a href="https://e.com/s">more</a></summary>

            [in](https://e.com/in)

            </details>

            <picture><source media="(prefers-color-scheme: dark)" srcset="https://e.com/dark.png"><img alt="plot" src="https://e.com/light.png" width="40"></picture>
            """)
        #expect("\(html.blocks)".contains("e.com/in"), "\(html.blocks)")
        #expect("\(html.blocks)".contains("e.com/light.png"), "\(html.blocks)")
        #expect(!"\(html.inert.blocks)".contains("e.com") && "\(html.inert.blocks)".contains("plot"))
    }
}
