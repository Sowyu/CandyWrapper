import AppKit
import Foundation
import Testing
import T3Protocol
@testable import Features

/// The review guide tour (6360 client-runtime/reviewGuideTour.test.ts and the guide components).
@MainActor
struct PullRequestGuideTests {
    static let patch = """
    diff --git a/src/tray.ts b/src/tray.ts
    --- a/src/tray.ts
    +++ b/src/tray.ts
    @@ -10,5 +10,6 @@ function tray()
     const a = 1;
    -const size = pick();
    +const size = "xs";
    +const variant = "tray";
     const b = 2;
     const c = 3;
     const d = 4;
    @@ -40,3 +41,2 @@ function footer()
     keep();
    -dropped();
     tail();

    """

    func rows(_ diff: UnifiedDiff, _ indices: [Int]) -> [[String]] {
        indices.map { i in
            let l = diff.lines[i]
            return ["\(l.kind)", l.kind == .addition ? "-" : "\(l.oldNumber)", l.kind == .deletion ? "-" : "\(l.newNumber)"]
        }
    }

    @Test func excerptsQuoteTheirRowsAndCutPatchesPerHunk() throws {
        let diff = UnifiedDiff(Self.patch)
        let file = try #require(diff.files.first)
        // excerptRows: an excerpt starting on an addition brings the line it replaced.
        let shown = PullRequestGuideLogic.excerptRows(diff, file: file, side: "new", start: 11, end: 12)
        #expect(rows(diff, shown.rows).map(\.[0]) == ["deletion", "addition", "addition"])
        #expect(shown.total == 10)
        // rowsToPatch: the slice parses back to the same lines and numbers.
        let lf = PullRequestGuideLogic.excerptRows(diff, file: file, side: "new", start: 10, end: 13)
        let slice = PullRequestGuideLogic.excerptDiff(diff, file: file, rows: lf.rows)
        #expect(rows(slice, Array(slice.lines.indices)) == rows(diff, lf.rows))
        // One hunk per source hunk.
        let old = PullRequestGuideLogic.excerptRows(diff, file: file, side: "old", start: 14, end: 42)
        let two = PullRequestGuideLogic.excerptDiff(diff, file: file, rows: old.rows)
        #expect(two.files.first?.hunks.map { [$0.oldStart, $0.oldCount, $0.newStart, $0.newCount] } == [[14, 1, 15, 1], [40, 3, 41, 2]])
        #expect(PullRequestGuideLogic.excerptRows(diff, file: file, side: "new", start: 90, end: 99).rows.isEmpty)
    }

    @Test func tourRules() {
        #expect(PullRequestGuideLogic.step(0, -1, stopCount: 3) == 0)
        #expect(PullRequestGuideLogic.step(2, 1, stopCount: 3) == 2)
        #expect(PullRequestGuideLogic.step(1, 1, stopCount: 3) == 2)
        // #46271: one diff line reads in the singular.
        #expect(PullRequestGuideLogic.excerptHeader(side: "new", shown: 1, total: 1) == "showing 1 of 1 diff line")
        #expect(PullRequestGuideLogic.excerptHeader(side: "old", shown: 2, total: 5) == "removed code, showing 2 of 5 diff lines")
        let stop = PullRequestReviewGuide.Stop(
            title: "T", summary: "", attention: nil,
            excerpts: [.init(path: "a.ts", side: "new", start: 1, end: 5, caption: "")],
            files: [.init(path: "a.ts", note: nil), .init(path: "b.ts", note: "x")],
            notes: [.init(path: "a.ts", line: 3, title: "One", body: ""), .init(path: "a.ts", line: 3, title: "Two", body: ""),
                    .init(path: "b.ts", line: 1, title: "Three", body: "")],
            questions: [])
        #expect(PullRequestGuideLogic.filePaths(stop) == ["a.ts", "b.ts"])
        #expect(PullRequestGuideLogic.subline(stop) == "2 files")
        let notes = PullRequestGuideLogic.letteredNotes(stop)
        #expect(notes.lettered.map(\.marker) == ["A", "B", "C"])
        #expect(notes.byExcerpt[0].map(\.line) == [3])
        #expect(notes.byExcerpt[0][0].markers.map(\.marker) == ["A", "B"])
        #expect(PullRequestGuideLogic.marker(26) == "27")
    }

    @Test func resultDecodesRunsAndState() throws {
        let json = #"{"guide":null,"run":{"_tag":"Failed","headSha":"b","failedAt":"2026-12-01T00:00:00.000Z","detail":"no model"},"currentHeadSha":"b"}"#
        let result = try JSONDecoder().decode(PullRequestReviewGuideResult.self, from: Data(json.utf8))
        #expect(result.failure == "no model")
        #expect(!result.running)
        let running = try JSONDecoder().decode(PullRequestReviewGuideResult.self, from: Data(#"{"guide":null,"run":{"_tag":"Running","headSha":"a","startedAt":"x"},"currentHeadSha":"b"}"#.utf8))
        #expect(running.running && running.failure == nil)
    }

    /// J and K step the tour only while it shows and no text field has the keys (#43939, #57321).
    @Test func jAndKStepTheTour() throws {
        let view = PullRequestGuideView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let stop = PullRequestReviewGuide.Stop(title: "S", summary: "", attention: nil, excerpts: [], files: [], notes: [], questions: [])
        view.progressKey = "test-\(UUID().uuidString)"
        view.result = PullRequestReviewGuideResult(guide: PullRequestReviewGuide(headSha: "h", generatedAt: "", stops: [stop, stop, stop]),
                                                   run: nil, currentHeadSha: "h")
        func key(_ c: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: c == "j" ? 38 : 40)!
        }
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        guard window.isKeyWindow else { return } // headless runs give no key window
        #expect(!view.handleTourKey(key("j")), "inactive")
        view.active = true
        #expect(view.handleTourKey(key("j")))
        #expect(view.position == 1)
        #expect(view.handleTourKey(key("k")))
        #expect(view.position == 0)
        view.active = false
    }

    /// With guides off, the tab bar keeps its three tabs at their old width.
    @Test func hiddenGuideTabTakesNoSlot() {
        let detail = PullRequestDetailView()
        let off = detail.tabs.intrinsicContentSize.width
        detail.guideEnabled = true
        let on = detail.tabs.intrinsicContentSize.width
        #expect(on > off)
        detail.guideEnabled = false
        #expect(detail.tabs.intrinsicContentSize.width == off)
    }
}
