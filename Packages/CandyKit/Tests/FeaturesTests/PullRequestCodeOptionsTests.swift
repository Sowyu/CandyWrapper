import AppKit
import Testing
import T3Protocol
@testable import Features

/// The PR Code tab's whitespace filter, line links into collapsed context and range comments (6360).
@MainActor
struct PullRequestCodeOptionsTests {
    @Test func hidingWhitespaceKeepsOnlyRealChanges() {
        let patch = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,4 +1,4 @@\n one\n-two\n-three\n+  two\n+THREE\n four\n"
        let d = UnifiedDiff(patch).hidingWhitespaceChanges()
        let lines = d.files[0].hunks[0].lines.map { d.lines[$0] }
        #expect(lines.map(\.kind) == [.context, .context, .deletion, .addition, .context])
        // The indented line shows its new text, with both numbers.
        #expect(d.text(lines[1]) == "  two" && lines[1].oldNumber == 2 && lines[1].newNumber == 2)
        #expect(d.text(lines[2]) == "three" && d.text(lines[3]) == "THREE")
        // A hunk with only additions stays as it was.
        let added = UnifiedDiff("diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1,1 +1,2 @@\n x\n+ \n").hidingWhitespaceChanges()
        #expect(added.files[0].hunks[0].lines.map { added.lines[$0].kind } == [.context, .addition])
    }

    @Test func aRewrittenHugeHunkStaysQuick() {
        let n = 20_000
        var patch = "diff --git a/big b/big\n--- a/big\n+++ b/big\n@@ -1,\(n) +1,\(n) @@\n"
        patch += (1...n).map { "-old \($0)\n" }.joined()
        patch += (1...n).map { "+new \($0)\n" }.joined()
        let diff = UnifiedDiff(patch)
        let clock = ContinuousClock()
        var hidden = diff
        let took = clock.measure { hidden = diff.hidingWhitespaceChanges() }
        // Past the limit the hunk stays as sent, and nothing quadratic runs.
        #expect(took < .seconds(2))
        #expect(hidden.files[0].hunks[0].lines.count == 2 * n)
        // A reindented file of the same size has nothing left to diff once the common ends are trimmed.
        var indented = "diff --git a/big b/big\n--- a/big\n+++ b/big\n@@ -1,\(n) +1,\(n) @@\n"
        indented += (1...n).map { "-x\($0)\n" }.joined() + (1...n).map { "+  x\($0)\n" }.joined()
        let reindent = UnifiedDiff(indented)
        var shown = reindent
        #expect(clock.measure { shown = reindent.hidingWhitespaceChanges() } < .seconds(2))
        #expect(shown.files[0].hunks[0].lines.allSatisfy { shown.lines[$0].kind == .context })
    }

    @Test func aHugeLinkedLineIsInNoGap() {
        let d = UnifiedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -10,2 +10,3 @@\n a\n+b\n c\n")
        #expect(DiffListView.gap(revealing: Int.max, side: "left", in: d.files[0]) == nil)
        #expect(DiffListView.gap(revealing: Int.max, side: "right", in: d.files[0]) == nil)
        #expect(DiffListView.gap(revealing: Int.min, side: "right", in: d.files[0]) == nil)
        // A hostile hunk header is bounded where it is read.
        let wild = UnifiedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -9223372036854775806,2 +1,1 @@\n-a\n-b\n+c\n")
        #expect(DiffListView.gap(revealing: Int(Int32.max), side: "left", in: wild.files[0]) != -1)
    }

    @Test func lineLinksFindTheCollapsedGap() {
        let d = UnifiedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -10,2 +10,3 @@\n a\n+b\n c\n@@ -40,1 +41,1 @@\n-d\n+e\n")
        let file = d.files[0]
        #expect(DiffListView.gap(revealing: 3, side: "right", in: file) == 0)
        #expect(DiffListView.gap(revealing: 11, side: "right", in: file) == nil)
        #expect(DiffListView.gap(revealing: 20, side: "right", in: file) == 1)
        #expect(DiffListView.gap(revealing: 90, side: "right", in: file) == 2)
        // Old line 30 is new line 31 once the first hunk's addition is counted.
        #expect(DiffListView.gap(revealing: 30, side: "left", in: file) == 1)
        #expect(DiffListView.gap(revealing: 40, side: "left", in: file) == nil)
    }

    @Test func rangeCommentsSendTheirFirstLine() {
        let draft = PullRequestReviewCommentDraft(id: "pending-1", path: "a.ts", position: .added(newLine: 6),
                                                  startPosition: .context(oldLine: 3, newLine: 4, side: "right"), body: "both")
        guard case .object(let o) = draft.json else { Issue.record("not an object"); return }
        #expect(o["startPosition"] == .object(["kind": .string("context"), "oldLine": .number(3), "newLine": .number(4), "side": .string("right")]))
        #expect(PullRequestReviewCommentDraft(id: "p", path: "a", position: .added(newLine: 1), body: "x").json["startPosition"] == nil)
    }
}
