import AppKit
import Testing
import T3Protocol
@testable import Features

/// The inline `FileQuoteCard` (6316 userMessage.ts:68-110, UserMessageContextChips.tsx:81-134).
@MainActor
struct FileQuoteCardTests {
    static func quote(_ id: String, range: String = "L12-13", diff: String = "let a = 1\nlet b = 2\nlet c = 3", text: String = "") -> JSONValue {
        .object(["kind": .string("review-comment"), "contextId": .string(id), "label": .string("a.swift \(range)"),
                 "sectionId": .string("file:Sources/a.swift"), "sectionTitle": .string("File comment"), "filePath": .string("Sources/a.swift"),
                 "rangeLabel": .string(range), "startIndex": .number(4), "diff": .string(diff), "text": .string(text)])
    }

    @Test func splitMovesOnlyFileQuotes() {
        let records = ["q1": Self.quote("q1"), "c1": Self.quote("c1", text: "rename this")]
        let source = "[a.swift L12-13](t3-context://v1/review-comment/q1) look here [a.swift L1](t3-context://v1/review-comment/c1)"
        let split = FileQuote.split(source, records: records)
        // The space after a leading quote goes with it; the comment with words stays a chip in the text.
        #expect(split.text == "look here [a.swift L1](t3-context://v1/review-comment/c1)")
        #expect(split.quotes.map(\.contextId) == ["q1"])
        #expect(split.quotes.first?.source == "[a.swift L12-13](t3-context://v1/review-comment/q1)")
        // No review comment records: nothing moves.
        #expect(FileQuote.split(source, records: [:]).text == source)
    }

    @Test func previewNumbersTheFirstTwoLines() {
        let preview = FileQuote.preview(Self.quote("q", diff: "a\r\nb\nc"))
        #expect(preview.lines.map(\.number) == [12, 13])
        #expect(preview.lines.map(\.text) == ["a", "b"])
        #expect(preview.code == "a\nb")
        // Without `L<n>` the lines count from `startIndex + 1`; a line past 1,000 characters stays plain.
        let long = FileQuote.preview(Self.quote("q", range: "selection", diff: String(repeating: "x", count: 1_001)))
        #expect(long.lines.map(\.number) == [5])
        #expect(long.code == nil)
        #expect(FileQuote.label(Self.quote("q"), fallback: "x") == "a.swift L12-13")
        #expect(FileQuote.label(Self.quote("q", range: "+3 to +5"), fallback: "x") == "x")
    }

    @Test func cardOpensTheCommentAndCopiesTheReference() {
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        var chips = MarkdownContextChips(records: ["q1": Self.quote("q1")])
        let source = "[a.swift L12-13](t3-context://v1/review-comment/q1)"
        chips.fileQuoteCards["q1"] = source
        view.contextChips = chips
        view.document = MarkdownDocument(blocks: [
            .paragraph([InlineRun(text: "look here")]),
            .paragraph([InlineRun(text: "a.swift L12-13", link: URL(string: "t3-context://v1/review-comment/q1"))]),
        ])
        let layout = view.layout(forWidth: 400)
        let card = layout.contextChips.first
        #expect(card?.card == true)
        #expect(card?.frame.width == 400)
        // 6 + title 16 + 2 + two 16pt lines + 6.
        #expect(card?.frame.height == 62)
        #expect(card?.action == .reviewComment(Self.quote("q1")))
        let all = view.copiedText(NSRange(location: 0, length: 100_000))
        // The title, numbers and lines are one card and copy as its reference, once.
        #expect(all.trimmingCharacters(in: .newlines) == "look here\n" + source, "\(all)")
    }

    @Test func saturateMatchesCSS() {
        let red = FileQuote.saturate(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), 0.65, alpha: 0.9)
        var out = red
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { out = red.usingColorSpace(.sRGB)! }
        #expect(abs(out.redComponent - (0.213 + 0.787 * 0.65)) < 0.001)
        #expect(abs(out.greenComponent - (0.213 - 0.213 * 0.65)) < 0.001)
        #expect(abs(out.alphaComponent - 0.9) < 0.001)
    }
}
