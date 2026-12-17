import AppKit
import Testing
@testable import Features

/// A citation jump tints the quoted text (AssistantCitationSource.tsx at 6360) and finds it the way T3 does
/// (`findAssistantCitationText`, cases from apps/web/src/lib/assistantTextSelection.test.ts:311-345 at 6360).
@MainActor
struct CitationHighlightTests {
    func quote(_ text: String, start: Int = 0, end: Int? = nil, prefix: String = "", suffix: String = "") -> ThreadAssistantCitation {
        ThreadAssistantCitation(environmentId: "e", threadId: "t", messageId: "m", text: text, start: start,
                                end: end ?? (text as NSString).length, prefix: prefix, suffix: suffix)
    }

    @Test func findsTheQuoteLikeT3() {
        // Raw ranges of the reply's own text; T3's expectations are in normalized units.
        let cases: [(String, ThreadAssistantCitation, NSRange?)] = [
            ("An inserted paragraph. Before the selected text after.",
             quote("selected text", start: 11, end: 24, prefix: "Before the ", suffix: " after."), NSRange(location: 34, length: 13)),
            ("left quote one; other quote two; left quote two",
             quote("quote", start: 5, end: 10, prefix: "left ", suffix: " two"), NSRange(location: 38, length: 5)),
            ("quote / quote", quote("quote"), nil),
            // "\n\t" folds to one space, so the raw end is one past T3's normalized 30.
            ("Example:\nif (ready) {\n\trun();\n}\nDone.",
             quote("if (ready) {\r\n    run();\r\n}", prefix: "Example:\n", suffix: "\nDone."), NSRange(location: 9, length: 22)),
            ("nothing here", quote("missing"), nil),
        ]
        for (text, citation, expected) in cases {
            #expect(AssistantSelectionText.locate(citation, in: text) == expected, "\(text)")
        }
    }

    @Test func aCapturedQuoteIsFoundAgainAfterTextIsInserted() {
        let text = "selected\n  code 🚀 elsewhere\n😀" + String(repeating: "x", count: 31) + "selected\n  code 🚀" + String(repeating: "y", count: 31) + "🚀"
        let raw = (text as NSString).range(of: "selected\n  code 🚀", options: .backwards)
        let captured = AssistantSelectionText.capture(text, range: raw)!
        let citation = ThreadAssistantCitation.selection(environmentId: "e", threadId: "t", messageId: "m", selection: captured)
        #expect(AssistantSelectionText.locate(citation, in: text) == raw)
        let inserted = "Inserted paragraph.\n" + text
        #expect(AssistantSelectionText.locate(citation, in: inserted) == NSRange(location: raw.location + 20, length: raw.length))
    }

    @Test func pulsesTwiceHoldsThenFades() {
        let peak = MarkdownView.citationPeak, total = MarkdownView.citationTotal
        #expect(abs(total - 3.0) < 0.001)
        #expect(MarkdownView.citationOpacity(at: 0, reducedMotion: false) == 0)
        #expect(MarkdownView.citationOpacity(at: 0.325, reducedMotion: false) == peak)
        #expect(MarkdownView.citationOpacity(at: 0.65, reducedMotion: false) == 0)
        #expect(abs(MarkdownView.citationOpacity(at: 0.975, reducedMotion: false) - peak) < 0.001)
        #expect(MarkdownView.citationOpacity(at: 2.0, reducedMotion: false) == peak)
        #expect(abs(MarkdownView.citationOpacity(at: total - 0.225, reducedMotion: false) - peak / 2) < 0.001)
        #expect(MarkdownView.citationOpacity(at: total, reducedMotion: false) == 0)
        #expect(MarkdownView.citationOpacity(at: 0, reducedMotion: true) == peak)
    }
}
