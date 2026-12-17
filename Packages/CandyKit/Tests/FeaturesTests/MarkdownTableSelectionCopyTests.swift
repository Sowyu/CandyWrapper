import AppKit
import Testing
@testable import Features

/// A selection inside a rendered table copies the cells as a table, Markdown and HTML (T3 f2a0609236 #44900,
/// ChatMarkdown.browser.test.tsx), and inline code keeps an escaped pipe in its cell (409f766e9c #57463).
@MainActor
struct MarkdownTableSelectionCopyTests {
    static let source = "| Name | Role | Score |\n| :--- | :---: | ---: |\n| Alice | Engineer | 10 |\n| Bob | Designer | 20 |"

    /// Selects from the start of `from` to the end of `to`, or to its start with `skipTo`.
    static func copy(_ markdown: String = source, from: String, to: String, skipTo: Bool = false) -> (markdown: String, html: String?) {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.setMarkdown(markdown)
        let text = view.selectionText as NSString
        let start = text.range(of: from).location
        let found = to.isEmpty ? nil : text.range(of: to, range: NSRange(location: start, length: text.length - start))
        let end = found.map { skipTo ? $0.location : NSMaxRange($0) } ?? text.length
        return view.copiedPayload(NSRange(location: start, length: end - start))
    }

    @Test func copiesTheCellsAsATable() {
        let cases: [(from: String, to: String, skipTo: Bool, text: String, cells: Int)] = [
            ("Name", "20", false, "| Name | Role | Score |\n| :--- | :---: | ---: |\n| Alice | Engineer | 10 |\n| Bob | Designer | 20 |", 9),
            ("Alice", "Engineer", false, "| Alice | Engineer |\n| :--- | :---: |", 2),
            ("Name", "Alice", true, "| Name | Role | Score |\n| :--- | :---: | ---: |", 3),
            // One cell copies as plain text.
            ("Alice", "Engineer", true, "Alice", 0),
        ]
        for c in cases {
            let copied = Self.copy(from: c.from, to: c.to, skipTo: c.skipTo)
            #expect(copied.markdown == c.text, "\(c.from)…\(c.to)")
            let html = copied.html ?? ""
            #expect(html.components(separatedBy: "<td ").count + html.components(separatedBy: "<th ").count - 2 == c.cells, "\(c.from)…\(c.to)")
        }
        // A selection that ends in an empty cell keeps it.
        let empty = Self.copy("| Item | Note |\n| --- | --- |\n| Alpha |  |", from: "Item", to: "")
        #expect(empty.markdown == "| Item | Note |\n| --- | --- |\n| Alpha |  |")
    }

    @Test func aTableAmongProseIsItsOwnBlock() {
        let copied = Self.copy("Before.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter.", from: "Before", to: "After")
        #expect(copied.markdown == "Before.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter")
        #expect(copied.html == nil)
    }

    @Test func inlineCodeKeepsEscapedPipesInItsCell() {
        #expect(MarkdownSelectionCopy.tableCode("a|b") == "`a\\|b`")
        #expect(MarkdownSelectionCopy.tableCode(#"red\|blue"#) == #"`red\`\|`blue`"#)
        #expect(MarkdownSelectionCopy.tableCode(#"red\\|blue"#) == #"`red\\\|blue`"#)
        #expect(MarkdownSelectionCopy.tableCode(#"red\\\|blue"#) == #"`red\\\`\|`blue`"#)
        #expect(MarkdownSelectionCopy.tableCode("plain") == "`plain`")
    }
}
