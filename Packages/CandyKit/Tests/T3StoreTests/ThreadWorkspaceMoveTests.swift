import Foundation
import T3Protocol
@testable import T3Store
import Testing

struct ThreadWorkspaceMoveTests {
    @Test func inputMatchesTheRpcShape() {
        #expect(ThreadWorkspaceMove.input(threadId: ThreadId("t1"), target: .project(ProjectId("p2")))
            == .object(["threadId": .string("t1"), "target": .object(["type": .string("project"), "projectId": .string("p2")])]))
        #expect(ThreadWorkspaceMove.input(threadId: ThreadId("t1"), target: .scratch)
            == .object(["threadId": .string("t1"), "target": .object(["type": .string("scratch")])]))
    }

    @Test func movesNeedTheCapabilityOperateAndNoHandoff() {
        let caps: Set<String> = ["threadWorkspaceMoves"]
        #expect(ThreadWorkspaceMove.canMove(thread(), capabilities: caps, canOperate: true))
        // A 5258 server has no such capability.
        #expect(!ThreadWorkspaceMove.canMove(thread(), capabilities: [], canOperate: true))
        #expect(!ThreadWorkspaceMove.canMove(thread(), capabilities: caps, canOperate: false))
        #expect(!ThreadWorkspaceMove.canMove(thread { $0.lineage.relationshipToParent = .subagent }, capabilities: caps, canOperate: true))
        let pending = ThreadHandoff(state: .pending, handoffId: "h", environmentId: "e2", label: "Mini")
        #expect(!ThreadWorkspaceMove.canMove(thread { $0.handoff = pending }, capabilities: caps, canOperate: true))
        var failed = pending
        failed.state = .failed
        #expect(ThreadWorkspaceMove.canMove(thread { $0.handoff = failed }, capabilities: caps, canOperate: true))
    }

    @Test func destinationsDropArchivedScratchAndTheThreadsOwnProject() {
        let projects = [
            project("project-v2"),
            project("other") { $0.title = "Café app"; $0.workspaceRoot = "/w/cafe" },
            project("old") { $0.archivedAt = T3Timestamp("2026-06-21T00:00:00.000Z") },
            project("scratch") { $0.workspaceRoot = "/home/.t3/scratch/" },
        ]
        let ids = { (t: ThreadShell, q: String) in
            ThreadWorkspaceMove.destinations(projects, thread: t, scratchRoot: "/home/.t3/scratch", query: q).map(\.id.rawValue)
        }
        #expect(ids(thread(), "") == ["other"])
        // A thread in its own worktree may move back to its project's folder.
        #expect(ids(thread { $0.worktreePath = "/wt/a" }, "") == ["project-v2", "other"])
        #expect(ids(thread { $0.worktreePath = "/wt/a" }, " cafe ") == ["other"])
        #expect(ids(thread { $0.worktreePath = "/wt/a" }, "/w/") == ["other"])
        #expect(ThreadWorkspaceMove.offersScratch(currentIsScratch: false, query: ""))
        #expect(!ThreadWorkspaceMove.offersScratch(currentIsScratch: false, query: "x"))
        #expect(!ThreadWorkspaceMove.offersScratch(currentIsScratch: true, query: ""))
    }
}
