import Foundation
import T3Protocol
import Testing
@testable import T3Store

private func user(_ entryId: String, _ id: String, at: T3Timestamp, intent: InputIntent? = nil) -> TimelineEntry {
    .message(entryId, ChatMessage(id: MessageId(id), role: .user, text: id, createdAt: at, inputIntent: intent))
}

private func assistant(_ entryId: String, _ id: String, run: RunId?, at: T3Timestamp, updated: T3Timestamp, streaming: Bool = false) -> TimelineEntry {
    .message(entryId, ChatMessage(id: MessageId(id), role: .assistant, text: id, runId: run, streaming: streaming, createdAt: at, updatedAt: updated))
}

private func work(_ entryId: String, _ entry: WorkLogEntry, attempt: TimelineAttempt? = nil) -> TimelineEntry {
    .work(entryId, entry, attempt: attempt)
}

private func rows(_ entries: [TimelineEntry], _ edit: (inout TimelineRowsInput) -> Void = { _ in }) -> [TimelineRow] {
    var input = TimelineRowsInput(entries: entries)
    edit(&input)
    return TimelineRows.derive(input)
}

private func fold(_ rows: [TimelineRow]) -> (runId: RunId, label: String, expanded: Bool)? {
    for row in rows { if case .turnFold(let r, let l, let e, _) = row.kind { return (r, l, e) } }
    return nil
}

/// Ports of apps/web/src/components/chat/MessagesTimeline.logic.test.ts.
@Suite struct TimelineRowsTests {
    /// The row and entry payloads live in shared boxes (`indirect`). Inline, the largest case made each
    /// row 2 KB, and a long thread copies these arrays on every older page.
    @Test func rowsAndEntriesStaySmall() {
        #expect(MemoryLayout<TimelineRow>.stride <= 128)
        #expect(MemoryLayout<TimelineEntry>.stride <= 192)
    }

    /// #30473 (MessagesTimeline.logic.ts:718-727 at 4928): a tool group that opened images keeps them in a row below it.
    @Test func viewedImagesFollowTheirToolGroup() {
        func read(_ id: String, _ second: Int, _ path: String) -> TimelineEntry {
            work("\(id)-entry", WorkLogEntry(id: id, createdAt: T3Timestamp("2026-01-01T00:00:0\(second)Z"), runId: "turn-1", label: "Read",
                                          tone: .tool, viewedImagePath: path, itemType: .dynamicTool, toolLifecycleStatus: .completed))
        }
        let derived = rows([read("a", 1, "/w/one.png"), read("b", 2, "/w/two.png"), read("c", 3, "/w/one.png")]) { $0.expandedRunIds = ["turn-1"] }
        let images = derived.compactMap { row -> [String]? in if case .viewedImages(let paths, _) = row.kind { paths } else { nil } }
        #expect(images == [["/w/one.png", "/w/two.png"]])
        #expect(derived.last?.id.hasSuffix(":viewed-images") == true)
    }

    // LT:1300
    @Test func foldsTheFirstAssistantMessageAndSettledWorkBeforeTheTerminalResponse() {
        let entries = [
            user("user-entry", "user-1", at: "2026-01-01T00:00:00Z"),
            assistant("assistant-first-entry", "assistant-first", run: "turn-1", at: "2026-01-01T00:00:05Z", updated: "2026-01-01T00:00:06Z"),
            work("work-entry-1", WorkLogEntry(id: "work-1", createdAt: "2026-01-01T00:00:08Z", runId: "turn-1", label: "Ran command", tone: .tool)),
            assistant("assistant-final-entry", "assistant-final", run: "turn-1", at: "2026-01-01T00:00:20Z", updated: "2026-01-01T00:00:22Z"),
        ]
        let collapsed = rows(entries)
        #expect(fold(collapsed)?.runId == "turn-1" && fold(collapsed)?.expanded == false)
        #expect(fold(collapsed)?.label == "Worked for 22s")
        #expect(collapsed.map(\.id) == ["user-entry", "turn-fold:turn-1", "assistant-final-entry"])
        let expanded = rows(entries) { $0.expandedRunIds = ["turn-1"] }
        #expect(expanded.map(\.id) == ["user-entry", "turn-fold:turn-1", "assistant-first-entry", "work-entry-1", "assistant-final-entry"])
        #expect(fold(expanded)?.expanded == true)
    }

    // 80df91b52b: an answered question keeps its own row outside tool groups and the turn fold.
    @Test func answeredQuestionsStayVisibleAfterTheTurnSettles() {
        let runId: RunId = "turn-1"
        func command(_ id: String, _ second: Int) -> TimelineEntry {
            work("\(id)-entry", WorkLogEntry(id: id, createdAt: T3Timestamp("2026-01-01T00:00:0\(second)Z"), runId: runId, label: "Ran command",
                                          tone: .tool, itemType: .commandExecution, toolLifecycleStatus: .completed))
        }
        let question = work("question-entry", WorkLogEntry(
            id: "question", createdAt: "2026-01-01T00:00:02Z", runId: runId, label: "Answered questions", tone: .info,
            itemType: .userInputRequest, questionAnswer: .object(["requestId": "scope"])))
        let entries = [
            user("user-entry", "user-1", at: "2026-01-01T00:00:00Z"), command("before", 1), question, command("after", 3),
            assistant("answer-entry", "answer", run: runId, at: "2026-01-01T00:00:05Z", updated: "2026-01-01T00:00:05Z"),
        ]
        let latest = TimelineLatestRun(runId: runId, status: .completed, startedAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:06Z")
        #expect(rows(entries) { $0.latestRun = latest }.map(\.id) == ["user-entry", "turn-fold:turn-1", "question-entry", "answer-entry"])
        let expanded = rows(entries) { $0.latestRun = latest; $0.expandedRunIds = [runId] }
        #expect(expanded.contains { $0.id == "question-entry" && { if case .work(let g, _, _) = $0.kind { return g.count == 1 }; return false }($0) })
    }

    // a8bb769d65: steers split a settled turn's work; the top row keeps the whole turn's time.
    @Test func splitsASettledTurnsWorkAtEachSteer() {
        let runId: RunId = "steered-run"
        func at(_ second: Int) -> T3Timestamp { T3Timestamp(String(format: "2026-01-01T00:00:%02dZ", second)) }
        func message(_ id: String, _ second: Int, _ role: ChatMessage.Role, _ intent: InputIntent? = nil) -> TimelineEntry {
            .message(id, ChatMessage(id: MessageId(id), role: role, text: id, runId: runId, createdAt: at(second), inputIntent: intent))
        }
        let entries = [
            message("prompt", 0, .user, .turnStart),
            work("work-before-steer", WorkLogEntry(id: "w1", createdAt: at(4), runId: runId, label: "Ran command", tone: .tool)),
            message("steer", 10, .user, .steer),
            work("work-after-steer", WorkLogEntry(id: "w2", createdAt: at(15), runId: runId, label: "Ran command", tone: .tool)),
            message("final", 30, .assistant),
        ]
        let latest = TimelineLatestRun(runId: runId, status: .completed, startedAt: at(0), completedAt: at(30))
        let segment = RunId("steered-run:steer:steer")
        let collapsed = rows(entries) { $0.latestRun = latest }
        #expect(collapsed.map(\.id) == ["prompt", "turn-fold:steered-run", "steer", "turn-fold:steered-run:steer:steer", "final"])
        let labels = collapsed.compactMap { row -> String? in if case .turnFold(_, let l, _, _) = row.kind { return l }; return nil }
        #expect(labels == ["Worked for 30s", "Continued for 20s"])
        #expect(collapsed[3].createdAt == at(10))
        let open = rows(entries) { $0.latestRun = latest; $0.expandedRunIds = [segment] }
        #expect(open.map(\.id) == ["prompt", "turn-fold:steered-run", "steer", "turn-fold:steered-run:steer:steer", "work-after-steer", "final"])
    }

    // LT:1401
    @Test(arguments: [1, 2, 3])
    func foldsCompletedActivitiesAfterTheTerminalResponse(_ count: Int) {
        let runId: RunId = "turn-1"
        let after = (0..<count).map { i in
            work("work-entry-after-text-\(i)", WorkLogEntry(
                id: "work-after-text-\(i)", createdAt: T3Timestamp("2026-01-01T00:00:0\(i + 7)Z"), runId: runId, label: "Ran command",
                tone: .tool, itemType: .commandExecution, toolLifecycleStatus: .completed))
        }
        let entries = [
            work("work-entry-before-text", WorkLogEntry(id: "work-before-text", createdAt: "2026-01-01T00:00:01Z", runId: runId, label: "Status updated", tone: .info)),
            assistant("assistant-final-entry", "assistant-final", run: runId, at: "2026-01-01T00:00:05Z", updated: "2026-01-01T00:00:06Z"),
        ] + after
        let latest = TimelineLatestRun(runId: runId, status: .completed, startedAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:10Z")
        #expect(rows(entries) { $0.latestRun = latest }.map(\.id) == ["turn-fold:turn-1", "assistant-final-entry"])
        let expanded = rows(entries) { $0.latestRun = latest; $0.expandedRunIds = [runId] }
        #expect(expanded.contains { row in
            if row.id == "work-entry-after-text-0" { return true }
            if case .workToggle(let t) = row.kind { return row.id == "work-toggle:work-entry-after-text-0" && t.hiddenCount == count }
            return false
        })

        // A late failure stays visible even though successful work folds.
        var failed = entries
        failed[2].kind = .work({ var e = failed[2].work!; e.toolLifecycleStatus = .failed; return e }())
        #expect(rows(failed) { $0.latestRun = latest }.contains { $0.id == "work-entry-after-text-0" })

        var pending = entries
        pending[2].kind = .work({ var e = pending[2].work!; e.toolLifecycleStatus = .inProgress; return e }())
        let live = rows(pending) {
            $0.latestRun = TimelineLatestRun(runId: runId, status: .running, startedAt: "2026-01-01T00:00:00Z")
            $0.isWorking = true
            $0.activeTurnStartedAt = "2026-01-01T00:00:00Z"
        }
        #expect(live.contains { if case .workLive(let e, _, _, _, _, _) = $0.kind { return e.id == "work-after-text-0" }; return false })
    }

    // LT:1502
    @Test func foldsAllAssistantMessagesBeforeTheTerminalMessage() {
        let entries = [
            assistant("assistant-first-entry", "a1", run: "turn-1", at: "2026-01-01T00:00:01Z", updated: "2026-01-01T00:00:02Z"),
            assistant("assistant-middle-entry", "a2", run: "turn-1", at: "2026-01-01T00:00:03Z", updated: "2026-01-01T00:00:04Z"),
            assistant("assistant-final-entry", "a3", run: "turn-1", at: "2026-01-01T00:00:05Z", updated: "2026-01-01T00:00:06Z"),
        ]
        #expect(rows(entries).map(\.id) == ["turn-fold:turn-1", "assistant-final-entry"])
    }

    // LT:1559
    @Test func durationOfASteerSupersededTurnSpansFromItsPrompt() {
        let entries = [
            user("user-entry", "user-1", at: "2026-01-01T00:00:00Z"),
            work("work-entry-before-message", WorkLogEntry(id: "w0", createdAt: "2026-01-01T00:00:07Z", runId: "turn-1", label: "Status updated", tone: .info)),
            assistant("assistant-commentary-entry", "c", run: "turn-1", at: "2026-01-01T00:00:09Z", updated: "2026-01-01T00:00:09Z"),
            work("work-entry-1", WorkLogEntry(id: "w1", createdAt: "2026-01-01T00:00:12Z", runId: "turn-1", label: "Ran command", tone: .tool)),
            user("steer-user-entry", "user-2", at: "2026-01-01T00:00:14Z"),
            assistant("assistant-next-turn-entry", "next", run: "turn-2", at: "2026-01-01T00:00:17Z", updated: "2026-01-01T00:00:17Z", streaming: true),
        ]
        let result = rows(entries) {
            $0.latestRun = TimelineLatestRun(runId: "turn-2", status: .running, startedAt: "2026-01-01T00:00:14Z")
            $0.isWorking = true
            $0.activeTurnStartedAt = "2026-01-01T00:00:14Z"
        }
        #expect(fold(result)?.runId == "turn-1" && fold(result)?.label == "Worked for 12s")
    }

    // LT:1668
    @Test func usesLatestTurnTimingsAndTheStoppedLabelForAnInterruptedTurn() {
        let result = rows([work("work-entry-1", WorkLogEntry(id: "work-1", createdAt: "2026-01-01T00:00:05Z", runId: "turn-1", label: "Ran command", tone: .tool))]) {
            $0.latestRun = TimelineLatestRun(runId: "turn-1", status: .interrupted, startedAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:47Z")
        }
        #expect(result.count == 1 && fold(result)?.label == "You stopped after 47s" && fold(result)?.expanded == false)
    }

    // LT:2527
    @Test func rendersASingleCompletedToolCallDirectly() {
        let entries = [
            work("completed-command-entry", WorkLogEntry(
                id: "completed-command", createdAt: "2026-01-01T00:00:05Z", runId: "turn-1", label: "Ran rg", command: "rg toolCall",
                tone: .tool, requestKind: "command", toolLifecycleStatus: .completed)),
            assistant("assistant-commentary-entry", "assistant-commentary", run: "turn-1", at: "2026-01-01T00:00:06Z", updated: "2026-01-01T00:00:06Z"),
            work("running-command-entry", WorkLogEntry(
                id: "running-command", createdAt: "2026-01-01T00:00:07Z", runId: "turn-1", label: "Running tests", command: "vp test run",
                tone: .tool, requestKind: "command", toolLifecycleStatus: .inProgress)),
        ]
        let result = rows(entries) {
            $0.latestRun = TimelineLatestRun(runId: "turn-1", status: .running, startedAt: "2026-01-01T00:00:00Z")
            $0.isWorking = true
            $0.activeTurnStartedAt = "2026-01-01T00:00:00Z"
        }
        #expect(result.map(describe) == ["working", "work", "assistant", "work-live"])
        guard case .work(let grouped, false, let label) = result[1].kind else { Issue.record("not a work row"); return }
        #expect(grouped.map(\.id) == ["completed-command"] && label == "rg toolCall")
    }

    // LT:2768
    @Test(arguments: [
        (ToolLifecycleStatus?.none, Bool?.some(true)), (.inProgress, true), (.completed, false),
        (.failed, nil), (.declined, false), (.stopped, false),
    ])
    func respectsTheLifecycleOfTrailingTaskProgress(_ status: ToolLifecycleStatus?, _ active: Bool?) {
        let runId: RunId = "turn-task-progress"
        let result = rows([work("task-progress-entry", WorkLogEntry(
            id: "task-progress", createdAt: "2026-01-01T00:00:05Z", runId: runId, label: "Task progress", tone: .thinking,
            sourceActivityKind: "task.progress", toolLifecycleStatus: status))]) {
            $0.latestRun = TimelineLatestRun(runId: runId, status: .running, startedAt: "2026-01-01T00:00:00Z")
            $0.isWorking = true
            $0.activeTurnStartedAt = "2026-01-01T00:00:00Z"
        }
        let live = result.compactMap { row -> Bool? in if case .workLive(_, _, _, _, let a, _) = row.kind { return a }; return nil }.first
        if let active {
            #expect(live == active)
        } else {
            #expect(live == nil && result.last.map(describe) == "thinking" && result.last?.id == "live-activity-row")
        }
    }

    // LT:333 table: settled legacy T3 calls render directly with their completed label.
    @Test(arguments: [("preview_click", "Clicked in the preview browser"), ("task_status", "Got delegated task status")])
    func rendersASettledLegacyT3CallDirectly(_ tool: String, _ label: String) {
        let entry = WorkLogEntry(
            id: "tool-1", createdAt: "2026-09-01T12:00:00Z", label: "Tool call", tone: .tool,
            toolData: .object(["server": .string("t3-code"), "tool": .string(tool)]), itemType: .dynamicTool)
        let result = rows([work("browser-entry", entry)])
        guard case .work(let grouped, false, let display) = result.first?.kind else { Issue.record("no work row"); return }
        #expect(grouped.map(\.id) == ["tool-1"] && display == label)
    }

    /// session-logic.ts:527-552 at 4928 (#23249): an answer folds into its question's card only within the
    /// question's run; one that started a later run stays a message there.
    @Test func lateAsyncAnswersShowInTheirOwnRun() {
        let question = turnItem(#"{"id":"q","type":"user_input_request","runId":"r1","questionAnswer":{"requestId":"req"}}"#)
        func answer(_ run: String) -> TurnItem {
            turnItem(#"{"id":"a","type":"user_message","runId":"\#(run)","messageId":"async-answer:req","text":"yes"}"#)
        }
        let same = TimelineEntries.derive(visibleTurnItems: [question, answer("r1")].map { ProjectedTurnItem(local: $0) })
        #expect(!same.contains { $0.message?.id.rawValue == "async-answer:req" })
        let late = TimelineEntries.derive(visibleTurnItems: [question, answer("r2")].map { ProjectedTurnItem(local: $0) })
        #expect(late.contains { $0.message?.id.rawValue == "async-answer:req" })
    }

    @Test func dropsTheInterruptRequestAndKeepsTheResult() throws {
        let request = turnItem(#"{"id":"req","type":"run_interrupt_request","runId":"r2","message":"Interrupt requested"}"#)
        let result = turnItem(#"{"id":"res","type":"run_interrupt_result","runId":"r2","status":"interrupted","message":"Run interrupted"}"#)
        let entries = TimelineEntries.derive(visibleTurnItems: [request, result].map { ProjectedTurnItem(local: $0) })
        #expect(rows(entries).map(\.id) == ["res"])
    }

    @Test func stoppedCompactionDoesNotRepeatTheInterruptedDivider() {
        let prompt = ChatMessage(id: "u", role: .user, text: "/compact", runId: "r", createdAt: "2026-01-01T00:00:00Z")
        let compact = work("c", WorkLogEntry(id: "c", createdAt: "2026-01-01T00:00:01Z", runId: "r", label: "Context compaction stopped",
                                             tone: .info, sourceActivityKind: "context-compaction", toolLifecycleStatus: .completed))
        let result = turnItem(#"{"id":"res","type":"run_interrupt_result","runId":"r","status":"interrupted"}"#)
        let entries = [TimelineEntry.message("u", prompt), compact] + TimelineEntries.derive(visibleTurnItems: [ProjectedTurnItem(local: result)])
        #expect(!rows(entries).contains { $0.id == "res" })
        #expect(rows(entries).contains { $0.id == "c" })
    }

    // LT:3812 (only a superseded attempt's output collapses)
    @Test func collapsesOnlyTheSupersededAttempt() {
        let old = TimelineAttempt(id: "attempt-1", runId: "turn-1", rootNodeId: "root-1", status: "superseded")
        let current = TimelineAttempt(id: "attempt-2", runId: "turn-1", attemptOrdinal: 2, rootNodeId: "root-2", status: "running")
        let entries = [
            user("user-entry", "user-1", at: "2026-01-01T00:00:00Z"),
            work("old-work", WorkLogEntry(id: "old", createdAt: "2026-01-01T00:00:01Z", runId: "turn-1", label: "Ran command", tone: .tool, toolLifecycleStatus: .completed), attempt: old),
            user("steer-entry", "user-2", at: "2026-01-01T00:00:02Z", intent: .steer),
            assistant("answer-entry", "answer", run: "turn-1", at: "2026-01-01T00:00:03Z", updated: "2026-01-01T00:00:04Z"),
        ]
        var input = TimelineRowsInput(entries: entries)
        input.entries[3].attempt = current
        input.latestRun = TimelineLatestRun(runId: "turn-1", status: .running, startedAt: "2026-01-01T00:00:00Z")
        input.isWorking = true
        input.runningRunId = "turn-1"
        let result = TimelineRows.derive(input)
        #expect(result.map(\.id) == ["user-entry", "working-indicator-row", "attempt-fold:attempt-1", "steer-entry", "answer-entry", "live-activity-row"])
        input.expandedAttemptIds = ["attempt-1"]
        #expect(TimelineRows.derive(input).map(\.id).contains("old-work"))
    }

    // T3 2994 ec43786140 (MessagesTimeline.logic.ts:722-800): a reply that finished before the steer stays in the
    // timeline, so its attempt doesn't fold; one the steer cut off still folds.
    @Test func keepsAReplyThatFinishedBeforeTheSteer() {
        func result(replyCompletedAt: String, phase: String? = nil) -> [String] {
            let old = TimelineAttempt(id: "attempt-1", runId: "turn-1", rootNodeId: "root-1", status: "superseded",
                                      completedAt: "2026-01-01T00:00:03Z")
            let current = TimelineAttempt(id: "attempt-2", runId: "turn-1", attemptOrdinal: 2, rootNodeId: "root-2", status: "running")
            let phaseField = phase.map { #","phase":"\#($0)""# } ?? ""
            let item = turnItem(#"{"id":"old-reply","type":"assistant_message","runId":"turn-1","messageId":"old","text":"done","completedAt":"\#(replyCompletedAt)"\#(phaseField)}"#)
            let message = ChatMessage(id: MessageId("old"), role: .assistant, text: "done", runId: "turn-1", streaming: false,
                                      createdAt: "2026-01-01T00:00:01Z", updatedAt: "2026-01-01T00:00:02Z")
            let reply = TimelineEntry(id: "old-reply", createdAt: "2026-01-01T00:00:01Z",
                                      kind: .message(message, projectedItem: ProjectedTurnItem(local: item)), attempt: old)
            var input = TimelineRowsInput(entries: [
                user("user-entry", "user-1", at: "2026-01-01T00:00:00Z"),
                work("old-work", WorkLogEntry(id: "old-work", createdAt: "2026-01-01T00:00:01Z", runId: "turn-1", label: "Ran command",
                                              tone: .tool, toolLifecycleStatus: .completed), attempt: old),
                reply,
                user("steer-entry", "user-2", at: "2026-01-01T00:00:03Z", intent: .steer),
                assistant("answer-entry", "answer", run: "turn-1", at: "2026-01-01T00:00:04Z", updated: "2026-01-01T00:00:05Z"),
            ])
            input.entries[4].attempt = current
            input.latestRun = TimelineLatestRun(runId: "turn-1", status: .running, startedAt: "2026-01-01T00:00:00Z")
            input.isWorking = true
            input.runningRunId = "turn-1"
            return TimelineRows.derive(input).map(\.id)
        }
        let whole = result(replyCompletedAt: "2026-01-01T00:00:02Z")
        #expect(whole.contains("old-reply") && whole.contains("old-work") && !whole.contains("attempt-fold:attempt-1"))
        let cut = result(replyCompletedAt: "2026-01-01T00:00:04Z")
        #expect(cut.contains("attempt-fold:attempt-1") && !cut.contains("old-reply") && !cut.contains("old-work"))
        // 4928 #34501: a provider's `phase` decides instead of the timing. A final answer stays even when it closed after
        // the steer; commentary that finished first folds.
        let final = result(replyCompletedAt: "2026-01-01T00:00:04Z", phase: "final_answer")
        #expect(final.contains("old-reply") && !final.contains("attempt-fold:attempt-1"))
        let commentary = result(replyCompletedAt: "2026-01-01T00:00:02Z", phase: "commentary")
        #expect(commentary.contains("attempt-fold:attempt-1") && !commentary.contains("old-reply"))
    }

    // T3 3824 #26333 (MessagesTimeline.logic.ts:788): a handoff stays visible when its superseded attempt folds.
    @Test func keepsAHandoffOutOfTheSupersededFold() {
        let old = TimelineAttempt(id: "attempt-1", runId: "turn-1", rootNodeId: "root-1", status: "superseded")
        let handoff = TimelineEntry(id: "handoff", createdAt: "2026-01-01T00:00:02Z",
                                    kind: .event(ProjectedTurnItem(local: turnItem(#"{"id":"handoff","type":"handoff","runId":"turn-1"}"#))),
                                    attempt: old)
        var input = TimelineRowsInput(entries: [
            user("user-entry", "user-1", at: "2026-01-01T00:00:00Z"),
            work("old-work", WorkLogEntry(id: "old-work", createdAt: "2026-01-01T00:00:01Z", runId: "turn-1", label: "Ran command",
                                          tone: .tool, toolLifecycleStatus: .completed), attempt: old),
            handoff,
        ])
        input.latestRun = TimelineLatestRun(runId: "turn-1", status: .running, startedAt: "2026-01-01T00:00:00Z")
        input.isWorking = true
        input.runningRunId = "turn-1"
        let ids = TimelineRows.derive(input).map(\.id)
        #expect(ids.contains("attempt-fold:attempt-1") && ids.contains("handoff") && !ids.contains("old-work"))
    }

    // T3 3824 #26355 (session-logic.ts:606-611): a queued message that hasn't started shows only in the queue.
    @Test func leavesPendingQueuedMessagesToTheQueue() {
        for (intent, count) in [("queued_turn", 0), ("turn_start", 1), ("steer", 1), ("promoted_queued_to_steer", 1)] {
            let item = turnItem(#"{"id":"m","type":"user_message","messageId":"m","text":"hi","inputIntent":"\#(intent)","status":"pending"}"#)
            #expect(TimelineEntries.derive(visibleTurnItems: [ProjectedTurnItem(local: item)]).count == count, "\(intent)")
        }
    }

    @Test func movesTheFooterBelowToolRowsThatTrailTheAnswer() {
        let entries = [
            user("u", "u", at: "2026-01-01T00:00:00Z"),
            assistant("a", "a", run: "r", at: "2026-01-01T00:00:01Z", updated: "2026-01-01T00:00:02Z"),
            work("w1", WorkLogEntry(id: "w1", createdAt: "2026-01-01T00:00:03Z", runId: "r", label: "x", command: "ls", tone: .tool, toolLifecycleStatus: .failed)),
        ]
        let result = rows(entries) { $0.latestRun = TimelineLatestRun(runId: "r", status: .completed, startedAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:04Z") }
        #expect(result.map(\.id) == ["u", "a", "w1", "assistant-meta:a"])
        guard case .message(_, _, let meta, let copy, _) = result[1].kind else { Issue.record("no message"); return }
        #expect(!meta && !copy)
    }

    /// 6316 (#53135, #53138): "Run interrupted" is a work row, so the stopped reply's footer moves under it
    /// (MessagesTimeline.logic.ts:1582-1590) and it joins the work rows around it (:2892-2903).
    @Test func movesTheFooterBelowRunInterrupted() {
        let stop = TimelineEntry(id: "stop", createdAt: "2026-01-01T00:00:03Z", kind: .event(ProjectedTurnItem(local: turnItem(
            #"{"id":"stop","type":"run_interrupt_result","runId":"r","message":"Stopped by user","status":"completed"}"#))))
        let entries = [
            user("u", "u", at: "2026-01-01T00:00:00Z"),
            assistant("a", "a", run: "r", at: "2026-01-01T00:00:01Z", updated: "2026-01-01T00:00:02Z"),
            stop,
        ]
        let result = rows(entries) { $0.latestRun = TimelineLatestRun(runId: "r", status: .interrupted, startedAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:04Z") }
        #expect(result.map(\.id) == ["u", "a", "stop", "assistant-meta:a"])
        #expect(result[2].isWorkLog)
    }

    /// 6316 (#46443, #52794): a stopped turn folds once a newer run starts, and its time runs to the stop.
    @Test func foldsAStoppedTurnOnceANewRunStarts() {
        let stop = TimelineEntry(id: "stop", createdAt: "2026-01-01T00:00:10Z", kind: .event(ProjectedTurnItem(local: turnItem(
            #"{"id":"stop","type":"run_interrupt_result","runId":"r1","message":"Stopped by user","status":"completed"}"#))))
        let entries = [
            user("u1", "u1", at: "2026-01-01T00:00:00Z"),
            work("w1", WorkLogEntry(id: "w1", createdAt: "2026-01-01T00:00:01Z", runId: "r1", label: "x", command: "ls", tone: .tool, toolLifecycleStatus: .completed)),
            assistant("a1", "a1", run: "r1", at: "2026-01-01T00:00:02Z", updated: "2026-01-01T00:00:02Z"),
            stop,
            user("u2", "u2", at: "2026-01-01T00:00:11Z"),
            assistant("a2", "a2", run: "r2", at: "2026-01-01T00:00:12Z", updated: "2026-01-01T00:00:13Z"),
        ]
        let latest = TimelineLatestRun(runId: "r2", status: .completed, startedAt: "2026-01-01T00:00:11Z", completedAt: "2026-01-01T00:00:13Z")
        let labels = rows(entries) { $0.latestRun = latest }.compactMap { row -> String? in
            if case .turnFold(_, let label, _, _) = row.kind { return label }
            return nil
        }
        #expect(labels == ["You stopped after 10s"])
        // While it is the latest run it stays open.
        let open = rows(Array(entries.prefix(4))) {
            $0.latestRun = TimelineLatestRun(runId: "r1", status: .interrupted, startedAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:10Z")
        }
        #expect(open.map(\.id).contains("w1"))
    }

    /// The hidden stop request can be the first entry after the prompt, which is where the fold row sits
    /// (MessagesTimeline.logic.ts:2300-2346 at 6316).
    @Test func foldsAStoppedTurnThatStartsWithTheStopRequest() {
        let request = TimelineEntry(id: "req", createdAt: "2026-01-01T00:00:01Z", kind: .event(ProjectedTurnItem(local: turnItem(
            #"{"id":"req","type":"run_interrupt_request","runId":"r1","message":"Interrupt requested","status":"completed"}"#))))
        let entries = [
            user("u1", "u1", at: "2026-01-01T00:00:00Z"),
            request,
            work("w1", WorkLogEntry(id: "w1", createdAt: "2026-01-01T00:00:02Z", runId: "r1", label: "x", command: "ls", tone: .tool, toolLifecycleStatus: .completed)),
            user("u2", "u2", at: "2026-01-01T00:00:11Z"),
            assistant("a2", "a2", run: "r2", at: "2026-01-01T00:00:12Z", updated: "2026-01-01T00:00:13Z"),
        ]
        let result = rows(entries) {
            $0.latestRun = TimelineLatestRun(runId: "r2", status: .completed, startedAt: "2026-01-01T00:00:11Z", completedAt: "2026-01-01T00:00:13Z")
        }
        #expect(result.map(\.id).contains("turn-fold:r1"))
        #expect(!result.map(\.id).contains("w1") && !result.map(\.id).contains("req"))
    }

    /// MessagesTimeline.logic.ts:2409-2436 at 4928: your back-to-back messages form one burst, and a
    /// steer under a steer drops its label. A message from another agent breaks the burst.
    @Test func marksBackToBackUserMessagesAsABurst() {
        var agent = ChatMessage(id: MessageId("g"), role: .user, text: "g", createdAt: "2026-01-01T00:00:04Z")
        agent.createdBy = "agent"
        let entries = [
            user("u1", "u1", at: "2026-01-01T00:00:00Z"),
            user("u2", "u2", at: "2026-01-01T00:00:01Z", intent: .steer),
            user("u3", "u3", at: "2026-01-01T00:00:02Z", intent: .promotedQueuedToSteer),
            user("u4", "u4", at: "2026-01-01T00:00:03Z"),
            .message("g", agent),
            user("u5", "u5", at: "2026-01-01T00:00:05Z"),
        ]
        let result = rows(entries)
        #expect(result.map(\.id) == ["u1", "u2", "u3", "u4", "g", "u5"])
        #expect(result.map(\.groupedWithNext) == [true, true, true, false, false, false])
        #expect(result.map(\.groupedWithPrevious) == [false, true, true, true, false, false])
        #expect(result.map(\.continuesSteer) == [false, false, true, false, false, false])
    }

    @Test func marksAdjacentWorkRowsAsOneList() {
        // Failed tool calls group like any others since 6316 (#49837), so the list is a tool group and the
        // "Run interrupted" row, which is a work row too (#52794).
        let stop = TimelineEntry(id: "stop", createdAt: "2026-01-01T00:00:02Z", kind: .event(ProjectedTurnItem(local: turnItem(
            #"{"id":"stop","type":"run_interrupt_result","runId":"r1","message":"Stopped by user","status":"completed"}"#))))
        let entries = [
            work("w1", WorkLogEntry(id: "w1", createdAt: "2026-01-01T00:00:01Z", runId: "r1", label: "x", command: "ls", tone: .tool, toolLifecycleStatus: .failed)),
            stop,
        ]
        let result = rows(entries) {
            $0.latestRun = TimelineLatestRun(runId: "r1", status: .interrupted, completedAt: "2026-01-01T00:00:03Z")
        }.filter(\.isWorkLog)
        #expect(result.count == 2 && result.last?.id == "stop" && result.map(\.continuesWorkLog) == [true, false])
    }

    // LT:596
    /// A page that ends in reasoning without a completion: the old rows after it settle it, so the
    /// spliced front must show it settled, open or folded, settled or running.
    @Test(arguments: [false, true], [false, true])
    func pageEndingInOpenReasoningSettlesIt(_ expanded: Bool, _ working: Bool) {
        let reasoning = WorkLogEntry(id: "reason", createdAt: "2026-01-01T00:00:03Z", runId: "turn-1", label: "Thinking", detail: "Planning",
                                     tone: .thinking, itemType: .reasoning, toolLifecycleStatus: .inProgress)
        let page = [
            user("u1", "u1", at: "2026-01-01T00:00:00Z"),
            work("w1", WorkLogEntry(id: "w1", createdAt: "2026-01-01T00:00:02Z", runId: "turn-1", label: "Ran command", tone: .tool, itemType: .commandExecution, toolLifecycleStatus: .completed)),
            work("reason", reasoning),
        ]
        let old = [
            user("u2", "u2", at: "2026-01-01T00:00:10Z"),
            assistant("a2", "a2", run: "turn-2", at: "2026-01-01T00:00:12Z", updated: "2026-01-01T00:00:13Z"),
        ]
        func input(_ entries: [TimelineEntry]) -> TimelineRowsInput {
            var input = TimelineRowsInput(entries: entries)
            if expanded { input.expandedWorkGroupIds = ["work-group:w1"]; input.expandedRunIds = ["turn-1"] }
            if working {
                input.latestRun = TimelineLatestRun(runId: "turn-2", status: .running, startedAt: "2026-01-01T00:00:11Z")
                input.runningRunId = "turn-2"
                input.isWorking = true
                input.activeTurnStartedAt = "2026-01-01T00:00:11Z"
            }
            return input
        }
        var derived = TimelineRows.Derived(input(old))
        let splice = derived.prepend(input(page + old), count: page.count)
        #expect(splice != nil)
        #expect(derived.rows == TimelineRows.derive(input(page + old)))
    }

    @Test func copyStateNeedsSettledNonEmptyText() {
        #expect(TimelineRows.copyState(text: "Done", showCopyButton: true, streaming: false).visible)
        #expect(!TimelineRows.copyState(text: "Done", showCopyButton: true, streaming: true).visible)
        #expect(TimelineRows.copyState(text: "  ", showCopyButton: true, streaming: false) == (nil, false))
        #expect(!TimelineRows.copyState(text: "Done", showCopyButton: false, streaming: false).visible)
    }
}

/// `isWorkflowScriptMessage` (client-runtime state/subagentRuntime.ts:301-311).
@Suite struct WorkflowOpeningTests {
    @Test func theFlagWinsAndOlderThreadsFallBackToTheMetaExport() {
        #expect(WorkflowOpening.isScript(role: "user", text: "// plan\n/* x */\nexport const meta = {}", workflowScript: nil))
        #expect(!WorkflowOpening.isScript(role: "user", text: "please export const meta", workflowScript: nil))
        #expect(!WorkflowOpening.isScript(role: "user", text: "export const meta = {}", workflowScript: false))
        #expect(WorkflowOpening.isScript(role: "user", text: "prose", workflowScript: true))
        #expect(!WorkflowOpening.isScript(role: "assistant", text: "export const meta = {}", workflowScript: true))
    }
}
