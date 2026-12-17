import Foundation
import Testing
import T3Protocol
@testable import Features

/// `linkedPullRequestRowDetails` (6360 pullRequestList.logic.test.ts) and the shared store's newest-wins rule.
@MainActor
struct PullRequestSummaryStoreTests {
    private func link(_ snapshot: PullRequestSnapshot?) throws -> ThreadPullRequestLink {
        let snap = try snapshot.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? "null"
        let json = """
        {"host":"github.com","repository":"o/r","number":7,"url":"https://github.com/o/r/pull/7","source":"manual",
         "linkedAt":"2026-12-01T00:00:00.000Z","snapshot":\(snap)}
        """
        return try JSONDecoder().decode(ThreadPullRequestLink.self, from: Data(json.utf8))
    }

    private func snapshot() throws -> PullRequestSnapshot {
        try JSONDecoder().decode(PullRequestSnapshot.self, from: Data("""
        {"state":"open","title":"Saved","headBranch":"a","baseBranch":"main","isDraft":false,"updatedAt":"2026-12-02T00:00:00.000Z",
         "syncedAt":"2026-12-02T00:00:00.000Z","checksState":"pending","reviewDecision":"review_required","additions":1,"deletions":2}
        """.utf8))
    }

    @Test func liveSummaryWinsAndClears() throws {
        let l = try link(snapshot())
        let saved = try #require(PullRequestSummaryStore.merged(l, summary: nil))
        #expect(saved.title == "Saved")
        #expect(saved.checksState == "pending")
        #expect(saved.updatedAt == "2026-12-02T00:00:00.000Z")
        var live = PullRequestListEntry(projectId: "p", repository: "o/r", number: 7, title: "Live", state: "merged",
                                        additions: 9, deletions: 0, updatedAt: PullRequestSummaryStore.undated)
        live.checksState = nil
        let merged = try #require(PullRequestSummaryStore.merged(l, summary: live))
        #expect(merged.title == "Live")
        #expect(merged.state == "merged")
        // A nil in the live summary clears the saved value.
        #expect(merged.checksState == nil)
        #expect(merged.reviewDecision == nil)
        #expect(merged.additions == 9)
        // An undated summary keeps the saved date.
        #expect(merged.updatedAt == "2026-12-02T00:00:00.000Z")
        #expect(PullRequestSummaryStore.merged(try link(nil), summary: nil) == nil)
    }

    @Test func olderReadsNeverReplaceNewer() {
        let store = PullRequestSummaryStore()
        let newer = PullRequestListEntry(host: "GitHub.com", projectId: "p", repository: "O/R", number: 7, title: "New", updatedAt: "2026-12-05T00:00:00.000Z")
        let older = PullRequestListEntry(projectId: "p", repository: "o/r", number: 7, title: "Old", updatedAt: "2026-12-01T00:00:00.000Z")
        store.observe([newer])
        store.observe([older])
        #expect(store.summary(host: "github.com", repository: "o/r", number: 7)?.title == "New")
    }
}
