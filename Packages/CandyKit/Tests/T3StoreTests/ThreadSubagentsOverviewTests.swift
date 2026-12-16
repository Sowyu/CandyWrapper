import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// The Subagents panel's data (6316 client-runtime state/threadSubagents.ts `deriveThreadSubagentsOverview`,
/// subagentDisplay.ts `summarizeSubagentStatuses`) and its right panel surface (rightPanelStore.ts:1070-1097).
@Suite struct ThreadSubagentsOverviewTests {
    private func agent(_ id: String, child: String?, status: String, started: String = "2026-10-23T10:00:00.000Z",
                       extra: String = "") -> JSONValue {
        let childField = child.map { "\"\($0)\"" } ?? "null"
        let json = """
            {"id":"\(id)","threadId":"parent","runId":"run-1","origin":"app_owned","driver":"codex",
             "providerInstanceId":"codex","childThreadId":\(childField),"prompt":"Inspect `src/app.ts`\\n- twice","title":"Task \(id)",
             "model":"gpt-5","status":"\(status)","result":null,"startedAt":"\(started)","completedAt":null,
             "updatedAt":"\(started)"\(extra)}
            """
        return try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private func shell(_ id: String, parent: String, _ edit: (inout ThreadShell) -> Void = { _ in }) -> ThreadShell {
        thread(id) {
            $0.lineage.parentThreadId = ThreadId(parent)
            $0.lineage.relationshipToParent = .subagent
            $0.title = "Child \(id)"
            edit(&$0)
        }
    }

    @Test func summarizesStatusesInT3sOrder() {
        #expect(ThreadSubagentsOverview.summarize(["completed", "running", "pending", "failed", "cancelled", "idle"])
                == "2 working · 1 done · 1 failed · 1 stopped · 1 idle")
        #expect(ThreadSubagentsOverview.summarize([]) == "")
    }

    @Test func normalizesServerStatuses() {
        #expect(ThreadSubagentsOverview.normalize("queued") == "pending")
        #expect(ThreadSubagentsOverview.normalize("in_progress") == "running")
        #expect(ThreadSubagentsOverview.normalize("blocked") == "waiting")
        #expect(ThreadSubagentsOverview.normalize("error") == "failed")
        #expect(ThreadSubagentsOverview.normalize("rolled_back") == "interrupted")
        #expect(ThreadSubagentsOverview.normalize("bogus") == "idle")
    }

    @Test func liveRowsComeFirstThenTheNewestWithChildrenNested() {
        let records = [agent("a", child: "c1", status: "completed", started: "2026-10-23T10:00:00.000Z"),
                       agent("b", child: "c2", status: "completed", started: "2026-10-23T10:05:00.000Z"),
                       agent("c", child: "c3", status: "running", started: "2026-10-23T09:00:00.000Z")]
        let shells = [shell("c1", parent: "parent"), shell("c2", parent: "parent"), shell("c3", parent: "parent"),
                      shell("g1", parent: "c1") { $0.activityRunStatus = .running }]
        let overview = ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: records, shells: shells)
        // c3 runs, c1 has a running child, then b by time.
        #expect(overview.rows.map(\.key) == ["thread:c1", "thread:g1", "thread:c3", "thread:c2"])
        #expect(overview.rows.map(\.depth) == [0, 1, 0, 0])
        #expect(overview.rows[0].childCount == 1 && overview.rows[0].subtreeActive && !overview.rows[0].active)
        // The child's shell title wins over the record's.
        #expect(overview.rows[2].title == "Child c3")
        #expect(overview.footer == "2 working · 2 done · 4 subagents")
        #expect(overview.activeKeys == ["thread:c1", "thread:c3"])
    }

    @Test func aFollowUpTaskOnTheSameChildIsOneRowAndALiveOneWins() {
        let records = [agent("a", child: "c1", status: "running"), agent("b", child: "c1", status: "completed")]
        let overview = ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: records, shells: [shell("c1", parent: "parent")])
        #expect(overview.rows.map(\.recordId) == ["a"])
        #expect(overview.rows[0].status == "running")
    }

    @Test func previewIsOneLineWithoutMarks() {
        let overview = ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: [agent("a", child: nil, status: "running")], shells: [])
        #expect(overview.rows[0].preview == "Inspect src/app.ts twice")
        #expect(overview.rows[0].key == "agent:a")
    }

    @Test func aChildThatWaitsOnTheUserSaysSo() {
        let waiting = shell("c1", parent: "parent") {
            $0.activityRunStatus = .waiting
            $0.status = .waiting
            $0.pendingRuntimeRequest = PendingRuntimeRequestSummary(id: RuntimeRequestId("r1"), kind: .userInput, createdAt: "2026-10-23T10:00:00.000Z")
        }
        let overview = ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: [agent("a", child: "c1", status: "running")],
                                                    shells: [waiting])
        #expect(overview.rows[0].request == .userInput)
    }

    // MARK: The surface

    @Test func panelStatesSavedBeforeTheSubagentsTabStillDecode() throws {
        let old = #"{"isOpen":true,"activeSurfaceId":"diff","surfaces":[{"diff":{}},{"files":{}}]}"#
        let state = try JSONDecoder().decode(RightPanelState.self, from: Data(old.utf8))
        #expect(state.surfaces == [.diff, .files] && state.proactiveSubagentsKey == nil)
        var next = state
        next.open(.subagents)
        let round = try JSONDecoder().decode(RightPanelState.self, from: JSONEncoder().encode(next))
        #expect(round.active == .subagents && round.surfaces.last?.title == "Subagents")
    }

    @Test func offeringOpensAClosedPanelOnTheTabOnceForTheSameSubagents() {
        var state = RightPanelState()
        var opened = state.offerSubagents(["thread:c1"])
        #expect(opened)
        #expect(state.isOpen && state.activeSurfaceId == "subagents")
        // The user closes it: the same subagents never reopen it.
        state.isOpen = false
        opened = state.offerSubagents(["thread:c1"])
        #expect(!opened)
        #expect(!state.isOpen)
        // A new one does.
        opened = state.offerSubagents(["thread:c1", "thread:c2"])
        #expect(opened)
        #expect(state.isOpen)
        opened = state.offerSubagents([])
        #expect(!opened)
    }

    @Test func subagentsRunningWhenTheThreadOpensOnlyCountAsOffered() {
        var state = RightPanelState()
        var opened = state.offerSubagents(["thread:c1"], opening: false)
        #expect(!opened)
        #expect(!state.isOpen && state.surfaces.isEmpty)
        opened = state.offerSubagents(["thread:c1"])
        #expect(!opened)
        opened = state.offerSubagents(["thread:c2"])
        #expect(opened)
    }

    @Test func offeringNeverTakesATabTheUserHasOpen() {
        var state = RightPanelState()
        state.open(.diff)
        var opened = state.offerSubagents(["thread:c1"])
        #expect(opened)
        #expect(state.activeSurfaceId == "diff")
        #expect(state.surfaces == [.diff, .subagents])
        // Already there: nothing changes.
        opened = state.offerSubagents(["thread:c2"])
        #expect(!opened)
        #expect(state.activeSurfaceId == "diff")
        #expect(!state.isEmpty)
    }
}
