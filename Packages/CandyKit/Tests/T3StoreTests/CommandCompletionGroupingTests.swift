import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// A background command that finishes during its turn joins the turn's work (T3 6347 #57355,
/// MessagesTimeline.logic.ts lastResponseBoundaryIndex and isStandaloneNotification, presentation.ts summarizedSteps).
@Suite struct CommandCompletionGroupingTests {
    typealias T = InlineSubagentRowsTests
    static let run = T.run

    static func completion(_ id: String = "done", run: RunId = run, second: Int, kind: String = "command", outcome: String = "completed") -> TimelineEntry {
        let item = turnItem("""
            {"id":"\(id)","type":"notification","runId":"\(run.rawValue)","outcome":"\(outcome)",
             "source":{"kind":"\(kind)"},"summary":"Command \\"npm test\\" finished","updatedAt":"\(T.at(second).raw)"}
            """)
        var entry = WorkLogEntry(id: id, createdAt: T.at(second), runId: run, label: "Command \"npm test\" finished", tone: .info)
        entry.itemType = .notification
        entry.structuredPayload = item
        entry.projectedItem = ProjectedTurnItem(local: item)
        return .work(id, entry)
    }

    @Test(arguments: [
        // (kind, outcome, starts a new response mid-turn)
        ("command", "completed", false),
        ("command", "failed", true),
        ("delegated_task", "completed", true),
    ])
    func aCompletionDuringItsTurnIsNoBoundary(kind: String, outcome: String, boundary: Bool) {
        let entries = [T.prompt(), T.command(), Self.completion(second: 3, kind: kind, outcome: outcome)]
        #expect(TimelineRows.lastResponseBoundaryIndex(entries) == (boundary ? 2 : 0))
    }

    @Test func aCompletionAfterTheAnswerStartsAResponse() {
        let entries = [T.prompt(), T.command(), T.answer(second: 4), Self.completion(run: "wake-run", second: 5)]
        #expect(TimelineRows.lastResponseBoundaryIndex(entries) == 3)
    }

    @Test func aCompletionDuringTheTurnJoinsTheLiveWorkRow() {
        let rows = T.working([Self.completion(second: 3), T.command("next", second: 4)])
        #expect(!rows.contains { $0.id == "done" })
        let live = rows.compactMap { row -> [WorkLogEntry]? in
            if case .workLive(_, let grouped, _, _, _, _) = row.kind { return grouped }
            return nil
        }.first
        #expect(live?.map(\.id).contains("done") == true)
    }

    @Test func aSettledTurnKeepsTheCompletionOnItsOwnRow() {
        let rows = T.settled([Self.completion(second: 3)])
        #expect(rows.contains { $0.id == "done" })
    }

    @Test func aCompletionDoesNotCountAsAStep() {
        let command = T.command().work!
        let notice = Self.completion(second: 3).work!
        #expect(WorkLog.summarizeToolGroup([command, notice]).summary == WorkLog.summarizeToolGroup([command]).summary)
        #expect(WorkLog.toolGroupSummaryKind([command, notice]) == WorkLog.toolGroupSummaryKind([command]))
    }
}
