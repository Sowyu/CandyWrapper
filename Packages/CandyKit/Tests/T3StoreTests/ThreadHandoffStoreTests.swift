import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// B2 of nightly-diff-6316-wire.md: the copy a move left behind (client-runtime state/threadShell.ts:86-119,
/// state/threadSearch.ts:113).
struct ThreadHandoffStoreTests {
    static func departed(to env: String, as id: String) -> ThreadHandoff {
        ThreadHandoff(state: .departed, handoffId: "h1", environmentId: env, label: "Mini", threadId: ThreadId(id))
    }

    /// The copy hides while the merge holds the thread it continues as on the other environment, archived or not,
    /// and stays when the continuation is missing.
    @Test func departedCopyHidesWhileTheShellHoldsItsContinuation() {
        var shells = MergedShell()
        let copy = thread("t1") { $0.handoff = Self.departed(to: "b", as: "thread:import:t1") }
        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 1, threads: [copy]), environmentId: "a")
        var merged = shells.merged(order: ["a", "b"])!
        #expect(merged.threads[0].handoff?.threadId == "b:thread:import:t1")
        #expect(merged.threads[0].lineage.isListed)

        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 1, threads: [thread("thread:import:t1")]), environmentId: "b")
        merged = shells.merged(order: ["a", "b"])!
        #expect(merged.threads.map(\.id) == ["a:t1", "b:thread:import:t1"])
        #expect(!merged.threads[0].lineage.isListed && merged.threads[1].lineage.isListed)

        // 4ce65c3f72: archiving the continuation keeps the copy hidden.
        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 2, threads: [thread("thread:import:t1") { $0.archivedAt = T3Timestamp("2026-12-16T10:00:00Z") }]),
                   environmentId: "b")
        #expect(!shells.merged(order: ["a", "b"])!.threads[0].lineage.isListed)

        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 3, threads: []), environmentId: "b")
        #expect(shells.merged(order: ["a", "b"])!.threads[0].lineage.isListed)
    }

    /// A pending or failed move leaves the thread listed.
    @Test func otherStatesStayListed() {
        var shells = MergedShell()
        let pending = thread("t1") { $0.handoff = ThreadHandoff(state: .pending, handoffId: "h", environmentId: "b", label: "Mini") }
        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 1, threads: [pending]), environmentId: "a")
        #expect(shells.merged(order: ["a"])!.threads[0].lineage.isListed)
    }

    /// Search drops every departed copy, even one whose continuation isn't listed.
    @Test func searchDropsDepartedCopies() {
        let threads = [sidebarThread("a") { $0.title = "Fix login" },
                       sidebarThread("b") { $0.title = "Fix login"; $0.handoff = Self.departed(to: "e2", as: "x") }]
        #expect(SidebarModel.searchSidebarThreads(threads, query: "login").map(\.id.rawValue) == ["a"])
    }
}
