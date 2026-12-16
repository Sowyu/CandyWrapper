import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// A subagent tab restored after a relaunch (6316 SideThreadPane.tsx:160-195, RightPanelTabs.tsx:689-691, 841-846): the
/// tab comes back before the shell list knows its thread, and the shell list can leave an idle subagent out for good,
/// so the thread's own projection titles it. Until anything loads it is a subagent titled "Thread", never "deleted".
struct SideChatRestoreTests {
    static func projection(title: String, sideChat: Bool, deleted: Bool = false) -> ThreadProjection {
        let lineage = #"{"relationshipToParent":"\#(sideChat ? "side_chat" : "subagent")","parentThreadId":"parent","rootThreadId":"parent","sideChat":\#(sideChat)}"#
        let json = #"""
            {"thread":{"id":"child","title":"\#(title)","lineage":\#(lineage)\#(deleted ? #","deletedAt":"2026-12-17T00:00:00Z""# : "")},
             "runs":[],"updatedAt":"2026-12-17T00:00:00Z"}
            """#
        return try! JSONDecoder().decode(ThreadProjection.self, from: Data(json.utf8))
    }

    @Test func restoredTabThenThreadsArrive() {
        // 1. The tab is back, nothing has loaded: a subagent, "Thread", not missing.
        var pane = SideChats.pane(shell: nil, projection: nil, deleted: false)
        #expect(pane.isSubagent && pane.title == nil && !pane.missing)
        #expect(SideChats.tabTitle(shell: nil, projection: nil) == "Thread")
        // 2. Its own subscription delivers the projection while the shell list still leaves it out.
        let loaded = Self.projection(title: "Subagent: Audit the upload queue", sideChat: false)
        pane = SideChats.pane(shell: nil, projection: loaded, deleted: false)
        #expect(pane.isSubagent && pane.title == "Subagent: Audit the upload queue" && !pane.missing)
        #expect(SideChats.tabTitle(shell: nil, projection: loaded) == "Audit the upload queue")
        // Behind another tab nothing of its own is loaded, so the parent's Subagents list names it.
        #expect(SideChats.tabTitle(shell: nil, projection: nil, listed: "Audit the upload queue") == "Audit the upload queue")
        // 3. The shell arrives later and wins.
        let shell = thread("child") { $0.title = "Subagent: Audit the queue" }
        #expect(SideChats.tabTitle(shell: shell, projection: loaded) == "Audit the queue")
    }

    @Test func aRestoredSideChatKeepsItsOwnTitle() {
        let loaded = Self.projection(title: "Deploy question", sideChat: true)
        #expect(!SideChats.pane(shell: nil, projection: loaded, deleted: false).isSubagent)
        #expect(SideChats.tabTitle(shell: nil, projection: loaded) == "Deploy question")
    }

    @Test func aThreadThatIsGoneSaysSo() {
        #expect(SideChats.pane(shell: nil, projection: nil, deleted: true).missing)
        #expect(SideChats.pane(shell: nil, projection: Self.projection(title: "x", sideChat: false, deleted: true), deleted: false).missing)
    }
}
