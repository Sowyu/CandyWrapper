import AppKit
import Foundation
import Testing
@testable import DesignSystem
import T3Protocol
@testable import T3Store
@testable import Features

/// Subagents inline with the turn's work (T3 6316 #54172), drawn by the timeline: one line each, three at a time.
@MainActor
struct SubagentRowsRenderTests {
    static let run: RunId = "parent-run"
    static func at(_ second: Int) -> T3Timestamp { T3Timestamp(String(format: "2026-10-28T11:59:%02dZ", second)) }

    static func child(_ i: Int, status: String) -> TimelineEntry {
        let titles = ["Audit the upload queue", "Trace the retry path", "Read the server logs", "Check the cache keys",
                      "Review the migration", "Profile the list view"]
        let started = at(2 + i).raw
        let completed = ["completed", "failed"].contains(status) ? "\"\(at(20 + i).raw)\"" : "null"
        let json = """
            {"id":"agent-\(i)","type":"subagent","threadId":"thread-1","runId":"\(run.rawValue)","nodeId":null,
             "providerThreadId":null,"providerTurnId":"turn","nativeItemRef":null,"parentItemId":null,"ordinal":\(i),
             "status":"\(status)","title":"\(titles[i % titles.count])","startedAt":"\(started)","completedAt":\(completed),
             "updatedAt":"\(started)","subagentId":"agent-\(i)","origin":"app_owned","driver":"\(i % 2 == 0 ? "codex" : "claudeAgent")",
             "providerInstanceId":"\(i % 2 == 0 ? "codex" : "claudeAgent")","childThreadId":"child-\(i)",
             "prompt":"Look at part \(i)","result":\(status == "completed" ? "\"Found two retries that drop their place.\"" : "null")}
            """
        let item = try! JSONDecoder().decode(TurnItem.self, from: Data(json.utf8))
        return TimelineEntry(id: "agent-\(i)", createdAt: at(2 + i), kind: .event(ProjectedTurnItem(local: item)))
    }

    /// A turn with `count` subagents, live or settled.
    static func rows(count: Int, live: Bool, expanded: Bool = false) -> [TimelineRow] {
        var entries: [TimelineEntry] = [
            .message("user", ChatMessage(id: MessageId("user"), role: .user, text: "Split the review across subagents", runId: run,
                                         streaming: false, createdAt: at(0), updatedAt: at(0))),
        ]
        entries += (0..<count).map { child($0, status: live ? ($0 == 1 ? "failed" : "running") : "completed") }
        if !live {
            entries.append(.message("answer", ChatMessage(id: MessageId("answer"), role: .assistant, text: "All of them reported back.",
                                                          runId: run, streaming: false, createdAt: at(40), updatedAt: at(40))))
        }
        var input = TimelineRowsInput(entries: entries)
        input.latestRun = TimelineLatestRun(runId: run, status: live ? .running : .completed, startedAt: at(0), completedAt: live ? nil : at(40))
        if live { input.runningRunId = run; input.isWorking = true; input.activeTurnStartedAt = at(0) }
        input.expandedRunIds = [run]
        if expanded { input.expandedWorkGroupIds = ["agents:\(run.rawValue)"] }
        return TimelineRows.derive(input)
    }

    static func timeline(count: Int, live: Bool, expanded: Bool = false, size: NSSize = NSSize(width: 640, height: 260)) -> TimelineView {
        let t = TimelineView(frame: NSRect(origin: .zero, size: size))
        t.context.now = { RedesignBaselineTests.now }
        t.layoutSubtreeIfNeeded()
        t.setItems(rows(count: count, live: live, expanded: expanded).map { TimelineItem(row: $0) })
        t.layoutSubtreeIfNeeded()
        return t
    }

    @Test func eachSubagentIsOneLineAndTheFourthWaitsBehindShowMore() throws {
        let t = Self.timeline(count: 4, live: false)
        let row = try #require(t.view(forRow: "agent-0") as? SubagentCardRowView)
        #expect(row.links.count == 3)
        #expect(row.links.allSatisfy { $0.frame.height == SubagentLineView.height })
        #expect(row.accessibilityChildren()?.isEmpty == false)
    }

    @Test func redesignSaysWhatTheStatusIsOnlyWhenItMatters() {
        let live = SubagentCardPresentation(Self.child(0, status: "running").eventItem!)
        let done = SubagentCardPresentation(Self.child(0, status: "completed").eventItem!)
        let failed = SubagentCardPresentation(Self.child(0, status: "failed").eventItem!)
        #expect(SubagentLineView.redesignStatus(live, attention: nil) == "Working")
        #expect(SubagentLineView.redesignStatus(done, attention: nil) == nil)
        #expect(SubagentLineView.redesignStatus(failed, attention: nil) == "Failed")
        #expect(SubagentLineView.redesignStatus(done, attention: "Needs input") == "Needs input")
    }

    @Test func foldAndWorkingRowsCountActiveAgents() {
        #expect(WorkingRowView.activeAgents(0) == "")
        #expect(WorkingRowView.activeAgents(1) == " · 1 active agent")
        #expect(WorkingRowView.activeAgents(4) == " · 4 active agents")
    }
}
