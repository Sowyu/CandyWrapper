import T3Protocol

/// Sorts a shell row change into activity and structure.
///
/// T3's server sets `thread.updatedAt` on every non-cleanup event (apps/server/src/orchestration-v2/ProjectionStore.ts:1347-1361
/// at 6316) and the shell row carries it, so a working thread or subagent changes its row on every streamed batch. T3's web
/// client stopped re-rendering on these ticks by narrowing each selector (c3bb57696a #56123, ccf6d99fde #55462 and about
/// 40 more, docs/research/nightly-diff-6316-perf.md P1). CandyWrapper's main-thread consumers read whole snapshots, so
/// they ask this instead: a tick that moved only the activity fields needs the sidebar row and the open thread's visit,
/// and nothing else.
public enum ShellTick {
    public enum Kind: Equatable, Sendable {
        /// Only `updatedAt`, `latestVisibleMessage`, `itemCount` or `visibleItemCount` moved.
        case activity
        /// Anything else, or a row that appeared or went.
        case structural
    }

    public static func classify(before: ThreadShell, after: ThreadShell) -> Kind {
        if before == after { return .activity }
        // Without `latestRunCompletedAt` an idle row's completion falls back to `updatedAt` (`presentLatestRun`), so
        // on such a server the stamp is status.
        if before.updatedAt != after.updatedAt, before.latestRunCompletedAt.isAbsent || after.latestRunCompletedAt.isAbsent {
            return .structural
        }
        return cleared(before) == cleared(after) ? .activity : .structural
    }

    /// The same answer for a 6316 `thread.patched` from its keys alone, without comparing rows: the keys are the fields
    /// that changed.
    public static func classify(before: ThreadShell, patchKeys: some Sequence<String>) -> Kind {
        for key in patchKeys {
            switch key {
            case "latestVisibleMessage", "itemCount", "visibleItemCount": continue
            case "updatedAt" where !before.latestRunCompletedAt.isAbsent: continue
            default: return .structural
            }
        }
        return .activity
    }

    /// The row with the activity fields set to fixed values, as `ThreadReduction.growsStreamingText` clears text.
    private static func cleared(_ row: ThreadShell) -> ThreadShell {
        var row = row
        row.updatedAt = T3Timestamp("")
        row.latestVisibleMessage = nil
        row.itemCount = 0
        row.visibleItemCount = 0
        return row
    }
}
