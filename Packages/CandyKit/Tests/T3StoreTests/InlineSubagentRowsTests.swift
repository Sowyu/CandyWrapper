import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// Subagents inline with the turn's work (T3 6316 #54172, MessagesTimeline.logic.ts:520-530, 965-991, 2023-2083,
/// TimelineV2EventRow.tsx:23-50). The live-batch cases port MessagesTimeline.logic.test.ts:3666-3787.
@Suite struct InlineSubagentRowsTests {
    static let run: RunId = "parent-run"

    static func at(_ second: Int) -> T3Timestamp { T3Timestamp(String(format: "2026-10-06T10:00:%02dZ", second)) }

    static func prompt(_ id: String = "user", run: RunId = run, second: Int = 0) -> TimelineEntry {
        .message(id, ChatMessage(id: MessageId(id), role: .user, text: "Delegate the review", runId: run, streaming: false,
                                 createdAt: at(second), updatedAt: at(second)))
    }

    static func answer(_ id: String = "assistant", run: RunId = run, second: Int = 50) -> TimelineEntry {
        .message(id, ChatMessage(id: MessageId(id), role: .assistant, text: "Done.", runId: run, streaming: false,
                                 createdAt: at(second), updatedAt: at(second)))
    }

    static func command(_ id: String = "command", run: RunId = run, second: Int = 2) -> TimelineEntry {
        var entry = WorkLogEntry(id: id, createdAt: at(second), runId: run, label: "Ran command", tone: .tool)
        entry.itemType = .commandExecution
        entry.toolLifecycleStatus = .completed
        return .work(id, entry)
    }

    static func child(_ id: String, _ second: Int, _ status: String, run: RunId = run, turn: String = "parent-provider-turn") -> TimelineEntry {
        let item = turnItem("""
            {"id":"\(id)","type":"subagent","runId":"\(run.rawValue)","providerTurnId":"\(turn)","status":"\(status)",
             "subagentId":"\(id)","origin":"app_owned","driver":"codex","providerInstanceId":"codex",
             "childThreadId":"\(id)-thread","prompt":"Inspect \(id)","result":null,"updatedAt":"\(at(second).raw)"}
            """)
        return TimelineEntry(id: id, createdAt: at(second), kind: .event(ProjectedTurnItem(local: item)))
    }

    static func wake(_ id: String, run: RunId, second: Int, tasks: [String], outcome: String = "completed") -> TimelineEntry {
        let ids = tasks.map { "\"\($0)\"" }.joined(separator: ",")
        let item = turnItem("""
            {"id":"\(id)","type":"notification","runId":"\(run.rawValue)","outcome":"\(outcome)",
             "source":{"kind":"delegated_task","taskIds":[\(ids)],"childThreadId":"\(tasks.first ?? "")-thread"},
             "updatedAt":"\(at(second).raw)"}
            """)
        var entry = WorkLogEntry(id: id, createdAt: at(second), runId: run, label: "Task finished", tone: .info)
        entry.itemType = .notification
        entry.projectedItem = ProjectedTurnItem(local: item)
        return .work(id, entry)
    }

    static func settled(_ children: [TimelineEntry], _ edit: (inout TimelineRowsInput) -> Void = { _ in }) -> [TimelineRow] {
        var input = TimelineRowsInput(entries: [prompt(), command()] + children + [answer()])
        input.latestRun = TimelineLatestRun(runId: run, status: .completed, startedAt: at(0), completedAt: at(50))
        edit(&input)
        return TimelineRows.derive(input)
    }

    static func working(_ children: [TimelineEntry], _ edit: (inout TimelineRowsInput) -> Void = { _ in }) -> [TimelineRow] {
        var input = TimelineRowsInput(entries: [prompt(), command()] + children)
        input.latestRun = TimelineLatestRun(runId: run, status: .running, startedAt: at(0))
        input.runningRunId = run
        input.isWorking = true
        input.activeTurnStartedAt = at(0)
        edit(&input)
        return TimelineRows.derive(input)
    }

    /// The subagents each row draws, by id.
    static func agents(_ rows: [TimelineRow]) -> [String] {
        rows.flatMap { row -> [String] in
            guard case .event(let p, let group, _) = row.kind, p.item.type == .subagent else { return [] }
            return (group ?? [p]).map(\.item.id.rawValue)
        }
    }

    static func disclosure(_ rows: [TimelineRow]) -> TimelineRow.AgentDisclosure? {
        rows.compactMap(\.agentDisclosure).last
    }

    // MessagesTimeline.logic.test.ts:3770-3778
    @Test func keepsARunningChildVisibleWhileTheRestOfTheSettledTurnFolds() {
        let rows = Self.settled([Self.child("child", 3, "running")])
        #expect(rows.map(\.id) == ["user", "turn-fold:parent-run", "child", "assistant"])
    }

    // MessagesTimeline.logic.test.ts:3780-3786
    @Test func keepsALaunchBatchVisibleWhileAnyMemberIsStillRunning() {
        let rows = Self.settled([Self.child("done", 3, "completed"), Self.child("live", 4, "running")])
        #expect(rows.map(\.id) == ["user", "turn-fold:parent-run", "done", "assistant"])
        #expect(Self.agents(rows) == ["done", "live"])
    }

    @Test func aLiveBatchOverTheLimitFoldsAndTheFoldRowCountsItsLiveMembers() {
        let rows = Self.settled((0..<4).map { Self.child("c\($0)", 3 + $0, "running") })
        #expect(rows.map(\.id) == ["user", "turn-fold:parent-run", "assistant"])
        #expect(rows[1].agents == TimelineRow.TurnAgents(running: 4))
    }

    @Test func showsThreeRowsThenShowMoreAndShowLess() {
        let children = (0..<4).map { Self.child("c\($0)", 3 + $0, "completed") }
        let open: (inout TimelineRowsInput) -> Void = { $0.expandedRunIds = [Self.run] }
        let rows = Self.settled(children, open)
        #expect(Self.agents(rows) == ["c0", "c1", "c2"])
        #expect(Self.disclosure(rows) == TimelineRow.AgentDisclosure(groupId: "agents:parent-run", count: 1, expanded: false))
        let all = Self.settled(children) { open(&$0); $0.expandedWorkGroupIds = ["agents:parent-run"] }
        #expect(Self.agents(all) == ["c0", "c1", "c2", "c3"])
        #expect(Self.disclosure(all) == TimelineRow.AgentDisclosure(groupId: "agents:parent-run", count: 1, expanded: true))
    }

    @Test func runningRowsComeBeforeSettledOnesWhenTheListIsCut() {
        let children = [Self.child("a", 3, "completed"), Self.child("b", 4, "completed"), Self.child("c", 5, "running"),
                        Self.child("d", 6, "running")]
        let rows = Self.working(children)
        #expect(Self.agents(rows) == ["a", "c", "d"])
        #expect(Self.disclosure(rows)?.count == 1)
    }

    @Test func twelveSubagentsShowThreeAndCountTheRest() {
        let children = (0..<12).map { Self.child("c\($0)", 3 + $0, $0 < 5 ? "running" : "completed") }
        let live = Self.working(children)
        #expect(Self.agents(live) == ["c0", "c1", "c2"])
        #expect(Self.disclosure(live)?.count == 9)
        #expect(live.first { $0.id == TimelineRows.workingRowId }?.agents
                == TimelineRow.TurnAgents(running: 5, groupId: "collapsed-work:parent-run", expanded: true))
        let settled = Self.settled((0..<12).map { Self.child("c\($0)", 3 + $0, "completed") }) { $0.expandedRunIds = [Self.run] }
        #expect(Self.agents(settled) == ["c0", "c1", "c2"])
        #expect(Self.disclosure(settled)?.count == 9)
    }

    @Test func oneAndThreeSubagentsNeedNoDisclosure() {
        for n in [1, 3] {
            let rows = Self.working((0..<n).map { Self.child("c\($0)", 3 + $0, "running") })
            #expect(Self.agents(rows).count == n)
            #expect(Self.disclosure(rows) == nil)
        }
    }

    @Test func failedWaitingAndNeedsInputAlwaysShowInAFoldedTurn() {
        let children = [Self.child("ok", 3, "completed"), Self.child("bad", 4, "failed"), Self.child("asks", 5, "completed"),
                        Self.child("waits", 6, "waiting")]
        let rows = Self.settled(children) { $0.subagentRequests = [ThreadId("asks-thread"): .userInput] }
        #expect(rows.map(\.id).prefix(2) == ["user", "turn-fold:parent-run"])
        #expect(Self.agents(rows) == ["bad", "asks", "waits"])
    }

    @Test func attentionRowsDoNotCountTowardTheLimit() {
        let children = [Self.child("bad", 3, "failed")] + (0..<3).map { Self.child("c\($0)", 4 + $0, "completed") }
        let rows = Self.settled(children) { $0.expandedRunIds = [Self.run] }
        #expect(Self.agents(rows) == ["bad", "c0", "c1", "c2"])
        #expect(Self.disclosure(rows) == nil)
    }

    @Test func foldingTheWorkingRowHidesTheTurnsWorkAndAgents() {
        let children = [Self.child("a", 3, "running"), Self.child("bad", 4, "failed")]
        let open = Self.working(children)
        #expect(open.contains { $0.id == "command" || $0.id.hasSuffix("command") })
        let folded = Self.working(children) { $0.expandedWorkGroupIds = ["collapsed-work:parent-run"] }
        #expect(folded.first?.id == "user")
        #expect(folded.first { $0.id == TimelineRows.workingRowId }?.agents
                == TimelineRow.TurnAgents(running: 1, groupId: "collapsed-work:parent-run", expanded: false))
        #expect(Self.agents(folded) == ["bad"])
        #expect(!folded.contains { if case .thinking = $0.kind { true } else { false } })
        #expect(!folded.contains { $0.id.contains("command") })
    }

    @Test func aCompletedDelegatedWakeHidesWhenTheLaunchingTurnShowsTheResult() {
        let next: RunId = "wake-run"
        let entries = [Self.prompt(), Self.child("task-1", 3, "completed"), Self.answer(second: 10),
                       Self.wake("wake", run: next, second: 20, tasks: ["task-1"]), Self.answer("after", run: next, second: 25)]
        var input = TimelineRowsInput(entries: entries)
        input.latestRun = TimelineLatestRun(runId: next, status: .completed, startedAt: Self.at(20), completedAt: Self.at(25))
        let rows = TimelineRows.derive(input)
        #expect(!rows.contains { $0.id == "wake" })
        // A failed task's wake stays.
        input.entries[3] = Self.wake("wake", run: next, second: 20, tasks: ["task-1"], outcome: "failed")
        #expect(TimelineRows.derive(input).contains { $0.id == "wake" })
        // A task the previous turn did not launch stays too.
        input.entries[3] = Self.wake("wake", run: next, second: 20, tasks: ["other"])
        #expect(TimelineRows.derive(input).contains { $0.id == "wake" })
    }

    /// `groupTimelineEntriesByTurn` (MessagesTimeline.logic.ts:1208-1268 at 6316): the run a subagent's wake starts
    /// folds into the turn that launched it, so the thread shows one "Worked for" row and the last answer.
    @Test func aWakeRunFoldsIntoTheLaunchingTurn() {
        let next: RunId = "wake-run"
        let entries = [Self.prompt(), Self.child("task-1", 3, "completed"), Self.answer("interim", second: 10),
                       Self.wake("wake", run: next, second: 20, tasks: ["task-1"]), Self.command("later", run: next, second: 22),
                       Self.answer("after", run: next, second: 25)]
        var input = TimelineRowsInput(entries: entries)
        input.latestRun = TimelineLatestRun(runId: next, status: .completed, startedAt: Self.at(20), completedAt: Self.at(25))
        let rows = TimelineRows.derive(input)
        let folds = rows.compactMap { row -> String? in if case .turnFold(_, let label, _, _) = row.kind { return label }; return nil }
        // 6360 (#58145): 10s of the launching run and the wake run's 5s, not the 10s wait between them.
        #expect(folds == ["Worked for 15s"])
        #expect(!rows.contains { $0.id == "interim" })
        // A wake a day later still counts only the work (MessagesTimeline.logic.test.ts:3013-3085 at 6360).
        var late = input
        let dayLater = { (s: Int) in T3Timestamp(String(format: "2026-10-07T10:00:%02dZ", s)) }
        late.entries[3] = Self.wake("wake", run: next, second: 20, tasks: ["task-1"])
        late.entries[3].createdAt = dayLater(20)
        if case .work(var w) = late.entries[3].kind { w.createdAt = dayLater(20); late.entries[3].kind = .work(w) }
        late.entries[4] = Self.command("later", run: next, second: 22)
        if case .work(var w) = late.entries[4].kind { w.createdAt = dayLater(22); late.entries[4] = .work("later", w) }
        late.entries[5] = .message("after", ChatMessage(id: "after", role: .assistant, text: "Done.", runId: next, createdAt: dayLater(25)))
        late.latestRun = TimelineLatestRun(runId: next, status: .completed, startedAt: dayLater(20), completedAt: dayLater(25))
        let lateFolds = TimelineRows.derive(late).compactMap { row -> String? in if case .turnFold(_, let label, _, _) = row.kind { return label }; return nil }
        #expect(lateFolds == ["Worked for 15s"])
        #expect(rows.contains { $0.id == "after" })
        // While the wake's run is live it stays its own turn.
        input.latestRun = TimelineLatestRun(runId: next, status: .running, startedAt: Self.at(20))
        input.runningRunId = next
        input.isWorking = true
        #expect(TimelineRows.derive(input).contains { $0.id == "interim" })
    }
}
