import Testing
@testable import Features
import T3Protocol

/// T3 6347 ChatView.logic.test.ts "worktree setup visibility" and worktreeSetup.ts rules.
struct ThreadWorktreeSetupViewTests {
    static func snap(_ phase: String = "running", sequence: Int = 1, attempt: String? = "attempt-1", endedAt: String? = nil,
                     failed: Bool = false) -> ThreadWorktreeSetupSnapshot {
        ThreadWorktreeSetupSnapshot(threadId: "t", phase: phase, sequence: sequence, startedAt: "2026-03-28T23:58:00.000Z", endedAt: endedAt,
                                    branch: nil, baseRef: nil, worktreePath: nil,
                                    stages: [.init(id: "checkout", status: failed ? "failed" : "done", startedAt: nil, endedAt: nil, percent: nil, detail: nil, tail: [])],
                                    error: nil, setupScript: nil, attemptId: attempt)
    }

    @Test func holdKeepsTheNewestSnapshotOfAnAttempt() {
        let running = Self.snap(sequence: 7)
        // The server confirms it has none: a held running setup is stale, a finished one stays released.
        #expect(ThreadWorktreeSetupSnapshot.hold(.init(snapshot: running, released: false), nil) == nil)
        let done = Self.snap("done", sequence: 7, endedAt: "2026-03-29T00:00:00.000Z")
        #expect(ThreadWorktreeSetupSnapshot.hold(.init(snapshot: done, released: false), nil) == .init(snapshot: done, released: true))
        #expect(ThreadWorktreeSetupSnapshot.hold(nil, Self.snap(sequence: 0))?.snapshot.sequence == 0)
        // An older sequence of the same attempt loses; a new attempt wins whatever its sequence.
        #expect(ThreadWorktreeSetupSnapshot.hold(.init(snapshot: running, released: false), Self.snap(sequence: 3))?.snapshot.sequence == 7)
        let retry = Self.snap(sequence: 4, attempt: "attempt-2")
        #expect(ThreadWorktreeSetupSnapshot.hold(.init(snapshot: Self.snap("failed", sequence: 9), released: false), retry)?.snapshot == retry)
    }

    @Test func visibleFollowsRunsAndFollowUps() {
        let ended = "2026-03-29T00:00:00.000Z"
        let endedMs = T3Timestamp.parseEpochMs(ended)!
        let first = [(id: "m1", createdAtMs: Optional(endedMs - 120_000))]
        let done = Self.snap("done", endedAt: ended)
        let started = [(status: "running", started: true, userMessageId: Optional("m1"), requestedAtMs: Optional<Int64>(nil))]
        #expect(ThreadWorktreeSetupSnapshot.visible(Self.snap(), runs: [], messages: first + [(id: "m2", createdAtMs: endedMs + 1)]) != nil)
        #expect(ThreadWorktreeSetupSnapshot.visible(done, runs: [], messages: first) == done)
        #expect(ThreadWorktreeSetupSnapshot.visible(done, runs: started, messages: first) == nil)
        let failed = Self.snap("done", endedAt: ended, failed: true)
        #expect(ThreadWorktreeSetupSnapshot.visible(failed, runs: started, messages: first) == failed)
        // A failure that ends after a follow-up still shows; one that ended before it does not.
        let followUp = first + [(id: "m2", createdAtMs: endedMs - 60_000)]
        #expect(ThreadWorktreeSetupSnapshot.visible(failed, runs: started, messages: followUp) == failed)
        let late = first + [(id: "m2", createdAtMs: endedMs + 60_000)]
        #expect(ThreadWorktreeSetupSnapshot.visible(failed, runs: started, messages: late) == nil)
        // A queued follow-up counts as sent.
        let queued = started + [(status: "queued", started: false, userMessageId: Optional("m3"), requestedAtMs: Optional(endedMs + 5))]
        #expect(ThreadWorktreeSetupSnapshot.visible(failed, runs: queued, messages: first) == nil)
    }
}
