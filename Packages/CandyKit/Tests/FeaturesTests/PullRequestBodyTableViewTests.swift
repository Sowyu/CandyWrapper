import AppKit
import Testing
@testable import DesignSystem
@testable import Features

extension GlobalThemeSuites {
/// The media table lays out its cells side by side (6360 PullRequestMarkdown.tsx:117-148), in both themes. Pictures
/// land in the fidelity output folder under `pr-table`.
@MainActor @Suite(.serialized) struct PullRequestBodyTableViewTests {
    static let body = """
    Intro paragraph.

    <table>
    <tr><th>Before</th><th>After</th></tr>
    <tr>
    <td>

    \(PullRequestBodyTableTests.before)

    </td>
    <td>

    \(PullRequestBodyTableTests.after)

    </td>
    </tr>
    </table>

    Outro paragraph.
    """

    @Test(arguments: ModelPickerShrinkTests.Theme.allCases)
    func cellsSitSideBySide(_ theme: ModelPickerShrinkTests.Theme) throws {
        try ModelPickerShrinkTests.withTheme(theme) {
            let view = PullRequestBodyView()
            view.setMarkdown(Self.body, preservesLineBreaks: false)
            let width: CGFloat = 600
            view.frame = NSRect(x: 0, y: 0, width: width, height: view.height(forWidth: width))
            view.layoutSubtreeIfNeeded()
            let table = try #require(view.subviews.compactMap { $0 as? PullRequestBodyTableView }.first)
            #expect(table.cells.map(\.count) == [2, 2])
            let (left, right) = (table.cells[1][0].frame, table.cells[1][1].frame)
            #expect(left.minY == right.minY)
            #expect(left.width == (width - 12) / 2)
            #expect(right.minX == left.maxX + 12)
            // The header row sits above the media row.
            #expect(table.cells[0][0].frame.maxY + 12 <= left.minY)
            let out = Fidelity.root.appendingPathComponent("pr-table")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for dark in [false, true] {
                let image = Snapshot.image(of: ThreadFidelityTests.onSurface(view), size: view.frame.size, scale: 2, dark: dark)
                try image.representation(using: .png, properties: [:])!
                    .write(to: out.appendingPathComponent("\(theme)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
}
