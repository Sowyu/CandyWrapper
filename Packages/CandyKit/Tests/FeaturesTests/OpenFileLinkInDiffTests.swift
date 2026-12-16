import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// "Open diff" on a chat file chip (6316 ChatMarkdown.tsx:1043-1079, #53194).
struct OpenFileLinkInDiffTests {
    private func summary(_ run: String, _ files: [String], total: Int? = nil) -> TurnDiffSummary {
        TurnDiffSummary(checkpointId: CheckpointId(run), scopeId: "scope", runId: RunId(run), checkpointTurnCount: 1, checkpointRef: "ref",
                        status: "ready", files: files.map { CheckpointFile(path: $0) },
                        filesTotal: total.map { CheckpointFileTotals(count: $0, additions: 0, deletions: 0) },
                        assistantMessageId: nil, completedAt: T3Timestamp(stringLiteral: "2026-12-01T00:00:00Z"))
    }

    @Test func diffTargetPicksNewestTurnThatChangedTheFile() {
        let turns = [summary("r1", ["src/a.ts", "src/user.ts"]), summary("r2", ["src/b.ts"])]
        #expect(TurnDiffs.diffTarget(forLink: "src/a.ts", in: turns).map { "\($0.runId.rawValue) \($0.path)" } == "r1 src/a.ts")
        #expect(TurnDiffs.diffTarget(forLink: "user.ts", in: turns)?.path == "src/user.ts")
        #expect(TurnDiffs.diffTarget(forLink: "a.ts/x", in: turns) == nil)
        #expect(TurnDiffs.diffTarget(forLink: "README.md", in: turns) == nil)
    }

    @Test func diffTargetStopsAtAmbiguousOrIncompleteTurns() {
        let ambiguous = [summary("r1", ["lib/user.ts"]), summary("r2", ["a/user.ts", "b/user.ts"])]
        #expect(TurnDiffs.diffTarget(forLink: "user.ts", in: ambiguous) == nil)
        let truncated = [summary("r1", ["src/a.ts"]), summary("r2", ["src/b.ts"], total: 40)]
        #expect(TurnDiffs.diffTarget(forLink: "src/a.ts", in: truncated) == nil)
        #expect(TurnDiffs.diffTarget(forLink: "src/b.ts", in: truncated)?.runId.rawValue == "r2")
        #expect(TurnDiffs.diffTarget(forLink: "b.ts", in: truncated) == nil)
    }

    /// The chip menu offers it only for a link in the thread's own folder.
    @MainActor @Test func panelOffersItOnlyInTheThreadFolder() {
        let panel = ThreadPanelView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let meta = FileLinkMeta(filePath: "/elsewhere/src/a.ts", targetPath: "/elsewhere/src/a.ts", workspaceRelativePath: "src/a.ts",
                                basename: "a.ts", line: nil, column: nil)
        #expect(panel.openInDiffAction(meta, cwd: "/elsewhere") == nil)
    }
}
