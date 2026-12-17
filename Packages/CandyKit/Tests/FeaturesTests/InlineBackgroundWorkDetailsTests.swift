import AppKit
import Testing
@testable import Features
import T3Protocol
import T3Store

/// Background work details under the status line (6360 BackgroundWorkDetails.tsx, #57935): rows hang off a rail
/// `ps-6` in, and "Subagents" shows only beside other work.
@MainActor struct InlineBackgroundWorkDetailsTests {
    private func row(_ id: String, _ kind: BackgroundTaskKind, child: ThreadId? = nil, command: String? = nil) -> BackgroundWorkDetails.Row {
        .init(task: PendingBackgroundTask(taskId: id, kind: kind, childThreadId: child), title: "Task " + id, command: command,
              commandAsTitle: command != nil, outputItemId: nil, outputThreadId: "parent", childThreadId: child, agentTitle: nil,
              waiting: false, startedAt: nil, itemStatus: "running", addsToLine: true)
    }

    private func body(_ sections: BackgroundWorkDetails.Sections) -> BackgroundWorkDetailsBody {
        let body = BackgroundWorkDetailsBody(sections: sections, childState: { _ in .init(status: "running") },
                                             watchLinks: [], subscribeOutput: nil, inline: true)
        body.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        body.layoutSubtreeIfNeeded()
        return body
    }

    @Test func subagentsAloneHangOffTheRailWithoutAHeading() {
        var sections = BackgroundWorkDetails.Sections()
        sections.agents = [row("a", .subagent, child: "child-a"), row("b", .subagent, child: "child-b")]
        let body = body(sections)
        #expect(body.agentRows.map(\.frame.minX) == [24, 24])
        #expect(body.agentRows.map(\.frame.height) == [22, 22])
        #expect(body.height(forWidth: 600) == CGFloat(22 * 2 + 6))
    }

    @Test func otherWorkBringsTheSubagentsHeading() {
        var sections = BackgroundWorkDetails.Sections()
        sections.agents = [row("a", .subagent, child: "child-a")]
        sections.other = [row("c", .command, command: "npm run dev")]
        let body = body(sections)
        #expect(body.agentRows[0].frame.minY == 20)
        #expect(body.commandBlocks[0].frame.minX == 24)
        #expect(body.commandBlocks[0].frame.minY == CGFloat(20 + 22 + 4))
    }
}
