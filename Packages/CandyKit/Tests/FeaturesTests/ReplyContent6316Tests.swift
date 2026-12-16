import AppKit
import Testing
@testable import DesignSystem
import T3Store
@testable import Features

/// Markdown fences that render (6316 ChatMarkdown.tsx:2135-2225, #43101) and the file read viewer (#49341) in the
/// default themes. With `CANDY_CONTENT_SHOTS=<dir>` the renders are also written there for a look.
@MainActor struct ReplyContent6316Tests {
    static let markdown = "The README:\n\n```markdown\n---\ntitle: hidden\n---\n# Upload queue\n\nRetries keep their **place**.\n\n- one\n- two\n```"

    private func layout(_ previews: Bool, rendered: Set<Int> = []) -> MarkdownLayout {
        let diagrams = previews ? MarkdownLayout.Diagrams(enabled: true, palette: .current(dark: false), markdownFences: true, renderedMarkdown: rendered) : nil
        return MarkdownLayout(document: MarkdownDocument(parsing: Self.markdown), width: 480, wrapsCode: false, diagrams: diagrams)
    }

    private func toggle(_ layout: MarkdownLayout) -> MarkdownLayout.Control? {
        layout.controls.first { if case .toggleMarkdown = $0.action { true } else { false } }
    }

    @Test func settledReplyOffersThePreviewAndRendersBelowARule() throws {
        #expect(toggle(layout(false)) == nil)
        let source = layout(true)
        #expect(toggle(source)?.icon == .eye)
        #expect(source.height == layout(false).height)
        let rendered = layout(true, rendered: [0])
        #expect(toggle(rendered)?.icon == .code2)
        #expect(!rendered.controls.contains { if case .toggleWrap = $0.action { true } else { false } })
        #expect(rendered.height != source.height)
    }

    @Test func theChoiceStaysWithTheMessage() {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        view.messageID = "fence"; view.previewsMarkdownFences = true
        view.setMarkdown(Self.markdown)
        view.toggleRenderedMarkdown(0)
        #expect(view.layoutChoices.renderedMarkdown == [0])
        view.messageID = "other"
        #expect(view.layoutChoices.renderedMarkdown.isEmpty)
    }

    @Test func rendersForALook() throws {
        guard let dir = ProcessInfo.processInfo.environment["CANDY_CONTENT_SHOTS"] else { return }
        let appearance = NSApp?.appearance
        defer { NSApp?.appearance = appearance }
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let suffix = dark ? "dark" : "light"
            for rendered in [false, true] {
                let fence = MarkdownView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
                fence.messageID = "fence"; fence.previewsMarkdownFences = true
                fence.setMarkdown(Self.markdown)
                if rendered { fence.toggleRenderedMarkdown(0) }
                let image = RedesignBaselineTests.image(fence, size: NSSize(width: 480, height: 300), dark: dark)
                try Snapshot.writePNG(image, to: URL(fileURLWithPath: dir).appendingPathComponent("fence-\(rendered ? "rendered" : "source").\(suffix).png"))
            }
            let read = FileReadResultView()
            read.shownPath = "src/upload/queue.ts"
            read.excerpt = FileReadExcerpt(path: "/repo/src/upload/queue.ts", startLine: 10,
                                           lines: ["export function retry(job: Job) {", "  // keeps its place", "  return queue.push(job)", "}"],
                                           note: "Showing lines 10-13 of 80.")
            let size = NSSize(width: 480, height: FileReadResultView.height(read.excerpt!, width: 480))
            try Snapshot.writePNG(RedesignBaselineTests.image(read, size: size, dark: dark),
                                  to: URL(fileURLWithPath: dir).appendingPathComponent("file-read.\(suffix).png"))
            let table = MarkdownTable(alignments: [.none, .right], header: [[InlineRun(text: "Name")], [InlineRun(text: "Qty")]],
                                      rows: [[[InlineRun(text: "東京")], [InlineRun(text: "3")]]])
            if let png = MarkdownView.tablePNG(table, width: 360, appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!) {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("table-copy.\(suffix).png"))
            }
        }
    }
}
