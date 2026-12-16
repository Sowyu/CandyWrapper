import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// `withoutSubagentDelegationRows` (6316 MessagesTimeline.logic.ts:1652-1683, tests :2617-2779): a `delegate_task` call
/// whose child card exists draws no row, and "Waiting on N subagents" counts the children behind it.
struct SubagentDelegationRowsTests {
    static let at: T3Timestamp = "2026-09-08T10:00:02Z"

    static func item(_ json: String) -> TurnItem { turnItem(json) }

    static func child(_ id: String, status: String = "running") -> TimelineEntry {
        let item = item("""
            {"id":"\(id)","type":"subagent","runId":"r1","status":"\(status)","origin":"app_owned","subagentId":"\(id)",
             "prompt":"\(id)","childThreadId":null,"updatedAt":"\(at.raw)"}
            """)
        return TimelineEntry(id: id, createdAt: at, kind: .event(ProjectedTurnItem(local: item)))
    }

    /// `envelope`: "direct" `{taskId}`, "structured" `{content, structuredContent}`, "text" content blocks, nil none.
    static func delegation(_ id: String, task: String, status: String, envelope: String?, failed: Bool = false) -> TimelineEntry {
        let output: String = switch envelope {
        case "direct": #","output":{"taskId":"\#(task)"}"#
        case "structured": #","output":{"content":"{\"taskId\":\"\#(task)\"}","structuredContent":{"taskId":"\#(task)"}}"#
        case "text": #","output":{"content":[{"type":"text","text":"{\"taskId\":\"\#(task)\"}"}]}"#
        default: ""
        }
        let item = item("""
            {"id":"\(id)","type":"dynamic_tool","runId":"r1","status":"\(failed ? "failed" : status)",
             "toolName":"t3-code.delegate_task","input":{"task":"\(task)"}\(output),"updatedAt":"\(at.raw)"}
            """)
        var entry = WorkLogEntry(id: id, createdAt: at, runId: "r1", label: "Delegated a child task", tone: failed ? .error : .tool)
        entry.itemType = .dynamicTool
        entry.toolLifecycleStatus = failed ? .failed : status == "running" ? .inProgress : .completed
        entry.structuredPayload = item
        return TimelineEntry(id: id, createdAt: at, kind: .work(entry))
    }

    @Test(arguments: [("completed", "direct"), ("completed", "structured"), ("completed", "text"), ("running", "direct"), ("running", nil)]
          as [(String, String?)])
    func matchesDelegationCallsByChildIdentity(status: String, envelope: String?) {
        let entries = [
            Self.child("a"),
            Self.delegation("delegate-a", task: "a", status: status, envelope: envelope),
            Self.child("b"),
            Self.delegation("delegate-b", task: "b", status: status, envelope: envelope),
            Self.delegation("unmatched", task: "other-child", status: status, envelope: envelope),
            Self.child("c"),
            Self.delegation("failed", task: "c", status: status, envelope: envelope, failed: true),
        ]
        let ids = TimelineRows.withoutSubagentDelegationRows(entries).map(\.id)
        #expect(ids.contains("unmatched") && ids.contains("failed"))
        #expect(ids.contains("a") && ids.contains("b") && ids.contains("c"))
        // A call hides only once its output names the child.
        let hidden = envelope != nil
        #expect(ids.contains("delegate-a") != hidden && ids.contains("delegate-b") != hidden)
    }

    @Test func aThreadWithNoSubagentCardsKeepsEveryRow() {
        let entries = [Self.delegation("delegate-a", task: "a", status: "completed", envelope: "direct")]
        #expect(TimelineRows.withoutSubagentDelegationRows(entries).map(\.id) == ["delegate-a"])
    }

    @Test func countsDelegateTaskChildrenWhileTheirRowsTrailTheRun() {
        let entries = [Self.child("a"), Self.child("b"),
                       Self.delegation("delegate-a", task: "a", status: "completed", envelope: "direct"),
                       Self.delegation("delegate-b", task: "b", status: "completed", envelope: "direct")]
        var input = TimelineRowsInput(entries: entries, latestRun: TimelineLatestRun(runId: "r1", status: .running, startedAt: Self.at), isWorking: true)
        input.runningRunId = "r1"
        input.activeTurnStartedAt = Self.at
        let label = TimelineRows.derive(input).lazy.compactMap { if case .thinking(_, _, _, let label, _) = $0.kind { label } else { nil } }.first
        #expect(label == .some("Waiting on 2 subagents"))
    }
}
