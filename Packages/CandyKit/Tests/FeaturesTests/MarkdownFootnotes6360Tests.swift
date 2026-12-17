import Foundation
import Testing
@testable import Features

/// Footnotes whose pieces sit apart: notes of several paragraphs (35d6cb6146, #53478) and pull request text that lifted
/// media splits (web pullRequestMarkdown.logic.test.ts at 6360: #47397, #51595, #55173). Our ids carry the label where
/// T3's carry a number.
@Suite struct MarkdownFootnotes6360Tests {
    typealias S = PullRequestBodySegments.Segment

    static func find(_ text: String) -> [String] {
        MarkdownPiecesIndex.build([text], math: false).text[0].components(separatedBy: "\0")
    }

    @Test func aNoteKeepsItsIndentedParagraphs() {
        #expect(Self.find("See.[^1]\n\n[^1]: Summary\n\n    Also this.\n\n    Last.\n\nAfter") == ["See.1", "After", "Summary", "Also this.", "Last. ↩"])
        #expect(Self.find("A[^1] B[^2]\n\n[^1]: One\n\n\tMore one\n[^2]: Two\nlazy\n\n- item") == ["A1 B2", "item", "One", "More one ↩", "Two lazy ↩"])
    }

    @Test func aNoteKeepsItsListAndCode() throws {
        let blocks = MarkdownDocument(parsing: "A[^1]\n\n[^1]: Steps\n\n    - one\n    - two\n\n        code\n\n+ mine").blocks
        guard blocks.count == 3, case .list(let mine) = blocks[1], case .container(let c) = blocks[2], case .list(let notes)? = c.blocks.first
        else { Issue.record("\(blocks)"); return }
        #expect(mine.items.count == 1)
        let note = try #require(notes.items.first).blocks
        // Steps, the list, and the back link on its own.
        #expect(note.count == 3)
        if case .list(let steps) = note[1] { #expect(steps.items.count == 2) } else { Issue.record("\(note)") }
    }

    @Test func aRepeatedLabelKeepsItsFirstNote() {
        #expect(Self.find("A[^1]\n\n[^1]: First\n\n[^1]: Second\nmore\n\n    and more") == ["A1", "First ↩"])
    }

    @Test func indentedCodeAfterOtherTextStaysCode() {
        let blocks = MarkdownDocument(parsing: "A[^1]\n\n[^1]: Note\n\nText\n\n    code").blocks
        #expect(blocks.contains { if case .code = $0 { true } else { false } })
    }

    @Test func namesTellCitedFilesApartInAContinuation() {
        func cite(_ path: String) -> String { ":codex-file-citation{path=\"\(path)\" line_range_start=\"3\"}" }
        let text = "Edited \(cite("src/app.ts")).[^1]\n\n[^1]: Summary\n\n    Also \(cite("lib/app.ts"))."
        let found = MarkdownPiecesIndex.build([text], math: false, links: .init(cwd: "/work")).text[0].components(separatedBy: "\0")
        #expect(found == ["Edited app.ts · work/src · L3.1", "Summary", "Also app.ts · work/lib · L3. ↩"])
    }

    // MARK: Pull requests

    func render(_ segment: S?) -> (text: String, anchors: [String], mode: MarkdownFootnotes.Mode?) {
        let (text, mode): (String, MarkdownFootnotes.Mode?) = switch segment {
        case .markdown(let t)?: (t, nil)
        case .footnoted(let t, let m)?: (t, m)
        default: ("", nil)
        }
        var blocks = MarkdownDocument(parsing: text, headingIDs: false).blocks
        if let mode {
            blocks = MarkdownFootnotes.applying(mode, to: blocks)
        }
        return (blocks.map { MarkdownPiecesIndex.findText($0) }.joined(separator: "\n"), MarkdownFragments.explicitIDs(blocks), mode)
    }

    @Test func numbersFootnotesAcrossLiftedVideo() {
        let body = ["See[^a].", "https://example.com/demo.mp4", "    npm test", "Also[^b] and[^a] [docs](https://example.com).",
                    "> [^a]: First note", "- [^b]: Second note"].joined(separator: "\n\n")
        let segments = PullRequestBodySegments.split(body)
        #expect(segments.count == 4)
        #expect(segments.map { render($0).mode } == [.omit, nil, .omitSeeded, .only])
        #expect(render(segments[0]).anchors == ["user-content-user-content-fnref-a"])
        #expect(render(segments[0]).text.contains("See1."))
        #expect(render(segments[2]).anchors == ["user-content-user-content-fnref-b", "user-content-user-content-fnref-a-2"])
        #expect(render(segments[2]).text.contains("Also2 and1"))
        #expect(render(segments[2]).text.contains("npm test"))
        #expect(render(segments.last).text.contains("First note") && render(segments.last).text.contains("Second note"))
    }

    @Test func numbersAFootnoteCitedInATableCell() {
        let table = ["<table>", "<tr><td>", "", "Before[^a]", "", "</td><td>", ""]
        let video = ["https://example.com/after.mp4", "", "</td></tr>", "</table>", ""]
        let segments = PullRequestBodySegments.split((table + video + ["Then[^b].", "", "[^a]: First", "", "[^b]: Second"]).joined(separator: "\n"))
        guard case .table(let rows)? = segments.first else { Issue.record("expected a table"); return }
        #expect(render(rows[0][0].segments.first).anchors == ["user-content-user-content-fnref-a"])
        #expect(render(segments[1]).anchors == ["user-content-user-content-fnref-b"])
        #expect(render(segments[1]).text.contains("Then2."))
        #expect(render(segments[2]).text.range(of: "First[\\s\\S]*Second", options: .regularExpression) != nil)

        let cellOnly = (table + video + ["[^a]: First"]).joined(separator: "\n")
        #expect(render(PullRequestBodySegments.split(cellOnly).last).text.contains("First"))

        // GitHub reads a cell with no blank lines as raw HTML, so it cites nothing.
        let raw = ["<table>", "<tr><td>Before[^a]</td><td>", ""] + video + ["Then[^a] and[^b]."]
        let rawCell = PullRequestBodySegments.split((raw + ["", "[^a]: First", "", "[^b]: Second"]).joined(separator: "\n"))
        guard case .table(let rawRows)? = rawCell.first else { Issue.record("expected a table"); return }
        #expect(rawRows[0][0].segments.first == .markdown("Before[^a]"))
        #expect(render(rawCell[1]).anchors == ["user-content-user-content-fnref-a", "user-content-user-content-fnref-b"])
    }

    @Test func keepsATableCellInMarkdownAfterLiftedMedia() {
        func cell(_ open: String) -> String {
            ["<table>\n<tr><td>\(open)https://example.com/demo.mp4\nAfter[^a]\n\n</td></tr>\n</table>", "Then[^b].", "[^a]: First", "[^b]: Second"]
                .joined(separator: "\n\n")
        }
        let segments = PullRequestBodySegments.split(cell("\n\n"))
        guard case .table(let rows)? = segments.first, rows[0][0].segments.count > 1 else { Issue.record("expected a table"); return }
        #expect(render(rows[0][0].segments[1]).anchors == ["user-content-user-content-fnref-a"])
        #expect(render(segments[1]).anchors == ["user-content-user-content-fnref-b"])
        #expect(render(segments[2]).text.range(of: "First[\\s\\S]*Second", options: .regularExpression) != nil)
        // Without a blank line the cell stays raw HTML across the video, so b is the first note cited.
        let raw = PullRequestBodySegments.split(cell("\n"))
        #expect(render(raw[1]).anchors == ["user-content-user-content-fnref-b"])
        #expect(render(raw[1]).text.contains("Then1."))
    }

    @Test func pastTheBudgetTheBodyStaysWhole() {
        let label = String(repeating: "x", count: 900)
        let cell = "See[^\(label)].\n\nhttps://example.com/demo.mp4\n\n"
        let body = String(repeating: cell, count: 60) + String(repeating: "See[^\(label)][^\(label)][^\(label)].\n\n", count: 60) + "[^\(label)]: Note"
        #expect(PullRequestBodySegments.split(body + String(repeating: "\n\nhttps://example.com/a.mp4\n\n[^\(label)]", count: 3)).count == 1)
    }
}
