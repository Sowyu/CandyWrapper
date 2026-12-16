import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// Activity ticks against structural shell changes (docs/research/nightly-diff-6316-perf.md P1).
struct ShellTickTests {
    private func working(_ id: String = "t1") -> ThreadShell {
        thread(id) {
            $0.status = .running
            $0.latestRunCompletedAt = .null
        }
    }

    private func ticked(_ row: ThreadShell, _ n: Int = 1) -> ThreadShell {
        var row = row
        row.updatedAt = T3Timestamp("2026-06-20T00:00:0\(n).000Z")
        row.latestVisibleMessage = .object(["text": .string("reply \(n)")])
        row.itemCount += n
        row.visibleItemCount += n
        return row
    }

    @Test func onlyTheActivityFieldsClassifyAsActivity() {
        let row = working()
        #expect(ShellTick.classify(before: row, after: row) == .activity)
        #expect(ShellTick.classify(before: row, after: ticked(row)) == .activity)
    }

    @Test func everyOtherChangeIsStructural() {
        let row = working()
        let edits: [(inout ThreadShell) -> Void] = [
            { $0.status = .idle },
            { $0.title = "Renamed" },
            { $0.branch = "feature" },
            { $0.archivedAt = T3Timestamp("2026-06-21T00:00:00.000Z") },
            { $0.pendingRuntimeRequest = PendingRuntimeRequestSummary(id: "r1", kind: .command, createdAt: "2026-06-20T00:00:00.000Z") },
            { $0.lastVisitedAt = .value(T3Timestamp("2026-06-20T00:00:05.000Z")) },
            { $0.latestRunCompletedAt = .value(T3Timestamp("2026-06-20T00:00:05.000Z")) },
        ]
        for edit in edits {
            var after = ticked(row)
            edit(&after)
            #expect(ShellTick.classify(before: row, after: after) == .structural)
        }
    }

    /// An idle row from a server without `latestRunCompletedAt` dates its completion by `updatedAt`.
    @Test func theStampIsStatusWithoutACompletionField() {
        let old = thread("t1")
        #expect(old.latestRunCompletedAt.isAbsent)
        #expect(ShellTick.classify(before: old, after: ticked(old)) == .structural)
    }

    @Test func theMergeReportsActivityOnlyTicks() {
        let a = working("a"), b = working("b")
        var shell = ShellSnapshot(schemaVersion: 1, snapshotSequence: 1, threads: [a, b], archivedThreads: [], projects: [project("p")])
        var merged = MergedShell()
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)

        shell.threads[1] = ticked(b)
        merged.set(shell, environmentId: "env")
        #expect(merged.lastActivityOnly)
        #expect(merged.lastChangedThreadIds == [ThreadId("env:b")])
        #expect(merged.merged(order: ["env"])?.threads[1].updatedAt == shell.threads[1].updatedAt)

        // Nothing moved at all.
        merged.set(shell, environmentId: "env")
        #expect(merged.lastActivityOnly && merged.lastChangedThreadIds == [])

        shell.threads[0].title = "Renamed"
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)

        shell.threads.append(working("c"))
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)

        shell.threads.swapAt(0, 1)
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)

        shell.projects[0].title = "Other"
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)

        shell.archivedThreads = [working("z")]
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)

        merged.remove("env")
        #expect(!merged.lastActivityOnly)
    }
}
