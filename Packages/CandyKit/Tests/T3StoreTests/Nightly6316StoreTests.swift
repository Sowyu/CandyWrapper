import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// Store rules from nightly-diff-6316-wire.md B4 and B5.
struct Nightly6316StoreTests {
    /// B4: a scheduled check that said nothing has no result to mark Done (threadStatus.ts:46-47).
    @Test func quietRunIsNotUnread() {
        let run = ThreadRunSummary(runId: "r1", status: .completed, completedAt: T3Timestamp("2026-12-16T10:00:00Z"))
        let visited = T3Timestamp("2026-12-16T09:00:00Z")
        #expect(SidebarModel.hasUnseenCompletion(latestRun: run, lastVisitedAt: visited))
        #expect(!SidebarModel.hasUnseenCompletion(latestRun: run, lastVisitedAt: visited, quiet: true))
    }

    /// B5: a background wait marked `needsUserAction` asks for input (models.ts:356, 393), and with no question
    /// open it is the `action` kind of input (threadStatus.ts:58-77). 5258 never sends the keys.
    @Test func waitNeedingTheUserAsksForInput() throws {
        let task = try JSONDecoder().decode(PendingBackgroundTask.self, from: Data(
            #"{"taskId":"b1","kind":"background_task","awaited":true,"needsUserAction":true,"needsUserActionAt":"2026-12-16T10:00:00.000Z"}"#.utf8))
        #expect(task.needsUserAction && task.needsUserActionAt == "2026-12-16T10:00:00.000Z")
        let old = try JSONDecoder().decode(PendingBackgroundTask.self, from: Data(#"{"taskId":"b1","kind":"command"}"#.utf8))
        #expect(!old.needsUserAction && old.needsUserActionAt == nil)

        let waiting = sidebarThread("t") { $0.pendingBackgroundTasks = [task] }
        #expect(waiting.hasPendingUserInput && waiting.waitsOnlyOnUserAction)
        #expect(SidebarModel.resolveThreadStatusPill(waiting, lastVisitedAt: nil)?.label == .awaitingInput)
        let asking = sidebarThread("t") {
            $0.pendingBackgroundTasks = [task]
            $0.pendingRuntimeRequest = PendingRuntimeRequestSummary(id: "q", kind: .userInput, createdAt: T3Timestamp("2026-12-16T10:00:00Z"))
        }
        #expect(asking.hasPendingUserInput && !asking.waitsOnlyOnUserAction)
        #expect(!sidebarThread("t").hasPendingUserInput)
    }

    /// A8: a workflow member the run's Stop ended reads as stopped, not failed, a reused answer is `cached`, and an
    /// own `completedAt` wins over start plus duration (subagentRuntime.ts:185-227). A parked idle child reads as
    /// waiting (orchestrationV2.ts:1207-1212).
    @Test func workflowMembersAndParkedSubagents() throws {
        let coordinator = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"id":"sub-1","status":"cancelled","completedAt":null,"workflow":{"name":"Review","agents":[
          {"index":0,"label":"A","state":"failed","stopped":true,"result":"stopped"},
          {"index":1,"label":"B","state":"completed","cached":true,"startedAt":1760090000000,"durationMs":5000,"completedAt":1760090009000},
          {"index":2,"label":"C","state":"failed","result":"boom"}]}}
        """#.utf8))
        let g = try #require(SubagentWorkflowGroup(coordinator: coordinator))
        #expect(g.unphased.map(\.status) == ["cancelled", "completed", "failed"])
        #expect(g.unphased[0].error == nil && g.unphased[2].error == "boom")
        #expect(g.unphased.map(\.cached) == [false, true, false])
        #expect(g.unphased[1].completedAt?.epochMs == 1_760_090_009_000)

        let parked = try #require(ProjectedSubagent(try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"id":"s","status":"idle","parked":true,"prompt":"p"}"#.utf8))))
        #expect(parked.parked && parked.displayStatus == "waiting")
        let idle = try #require(ProjectedSubagent(try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":"s","status":"idle"}"#.utf8))))
        #expect(idle.displayStatus == "idle")
    }

    /// B7: `minSelections` holds a multi-select answer back until enough options are checked, and on a required question
    /// text cannot stand in for them (pendingUserInput.ts:66-96).
    @Test func multiSelectNeedsItsMinimum() throws {
        let q = try JSONDecoder().decode(UserInputQuestion.self, from: Data(
            #"{"id":"q","header":"H","question":"Pick","options":[{"label":"A","description":"a"},{"label":"B","description":"b"},{"label":"C","description":"c"}],"multiSelect":true,"minSelections":2,"required":true}"#.utf8))
        #expect(q.minSelections == 2)
        #expect(UserInputAnswers.resolve(q, UserInputDraft(selectedOptionValues: ["A"])) == nil)
        #expect(UserInputAnswers.resolve(q, UserInputDraft(selectedOptionValues: ["A", "C"])) == .values(["A", "C"]))
        #expect(UserInputAnswers.resolve(q, UserInputDraft(customAnswer: "both")) == nil)
        var loose = q
        loose.required = nil
        #expect(UserInputAnswers.resolve(loose, UserInputDraft(customAnswer: "both")) == .text("both"))
        #expect(UserInputAnswers.resolve(loose, UserInputDraft(selectedOptionValues: ["B"])) == nil)
    }

    /// B6: an `optional` field may stay empty and the answer leaves it out; a required one still blocks, and an
    /// answer needs one value at least (client-runtime secretRequest.ts:327-333).
    @Test func optionalSecretFieldsMayStayEmpty() throws {
        let fields = try JSONDecoder().decode([TurnItem.SecretRequestField].self, from: Data(
            #"[{"name":"user","label":"User","secret":false},{"name":"otp","label":"Code","optional":true}]"#.utf8))
        #expect(SecretRequests.inputs(label: "", placeholder: nil, fields: fields).map(\.label) == ["User", "Code (optional)"])
        let answer = { (values: [String: String]) in
            SecretRequests.answerInput(threadId: "t", itemId: "i", fields: fields, .values(values))?["answer"]?["values"]
        }
        #expect(answer(["user": "ana"]) == .object(["user": .string("ana")]))
        #expect(answer(["user": "ana", "otp": " 12 "]) == .object(["user": .string("ana"), "otp": .string("12")]))
        #expect(answer(["otp": "12"]) == nil)
        let onlyOptional = [TurnItem.SecretRequestField(name: "otp", label: "Code", optional: true)]
        #expect(SecretRequests.answerInput(threadId: "t", itemId: "i", fields: onlyOptional, .values([:])) == nil)
    }
}
