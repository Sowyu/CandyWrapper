import AppKit
import DesignSystem
import Foundation
import T3Protocol
import T3Store
import Testing
@testable import Features

/// The Subagents panel's view (6316 ThreadSubagentsPanel.tsx): a row per subagent with a footer, its empty and
/// loading states, Stop only where a subagent can stop, and elapsed times that tick only while the panel shows.
@MainActor
@Suite(.serialized) struct SubagentsPanelViewTests {
    private func agent(_ id: String, status: String, startedAt: Date = Date().addingTimeInterval(-30)) -> JSONValue {
        let started = ISO8601DateFormatter.string(from: startedAt, timeZone: .gmt, formatOptions: [.withInternetDateTime])
        let json = """
            {"id":"\(id)","threadId":"parent","runId":"run-1","origin":"app_owned","driver":"codex",
             "providerInstanceId":"codex","childThreadId":null,"prompt":"Look around","title":"Task \(id)",
             "model":"gpt-5","status":"\(status)","result":null,"startedAt":"\(started)","completedAt":null,
             "updatedAt":"\(started)"}
            """
        return try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private func overview(_ records: [JSONValue]) -> ThreadSubagentsOverview {
        ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: records, shells: [])
    }

    @Test func rowsFooterAndStates() {
        let view = SubagentsPanelView(frame: NSRect(x: 0, y: 0, width: 360, height: 400))
        #expect(view.rows.isEmpty)
        view.content = .loaded(overview([agent("a", status: "running"), agent("b", status: "completed")]))
        #expect(view.rows.count == 2)
        #expect(view.rows.map { $0.row?.status } == ["running", "completed"])
        // Stop shows only where the subagent still runs.
        #expect(view.rows[0].onStop != nil)
        #expect(view.rows[1].onStop == nil)
        view.content = .loaded(overview([]))
        #expect(view.rows.isEmpty)
        view.content = .failed
        #expect(view.rows.isEmpty)
    }

    @Test func failedStateRunsTopDown() {
        let view = SubagentsPanelPlaceholder(frame: NSRect(x: 0, y: 0, width: 360, height: 400))
        view.state = .failed
        view.layoutSubtreeIfNeeded()
        // Icon, text, Retry, in a flipped view.
        let tops = view.subviews.map(\.frame.minY)
        #expect(view.isFlipped && tops == tops.sorted() && Set(tops).count == 3)
    }

    /// Redesign's panel opens by itself only beside the chat: where it would be a sheet, which dims the chat and takes
    /// the next click, it stays closed (T3's `!shouldUsePlanSidebarSheet`, 6316 ChatView.tsx:2484).
    @Test(arguments: [(1100, 836, false), (1400, 1136, true)] as [(CGFloat, CGFloat, Bool)])
    func opensByItselfOnlyBesideTheChat(window width: CGFloat, chat: CGFloat, opens: Bool) throws {
        try RedesignHeaderShadeTests.withRedesign(.gradient, dark: true) {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 780), styleMask: [.borderless], backing: .buffered, defer: true)
            let panel = try RedesignHeaderShadeTests.thread(width: chat, dark: true)
            window.contentView?.addSubview(panel)
            panel.offerSubagentsPanel([]) // the thread opened with none running
            panel.offerSubagentsPanel(["a"])
            #expect(panel.subagentsPanelShown == opens)
        }
    }

    /// Redesign's Stop takes two clicks (the user, 2026-10-23); T3's default panel stops on one.
    @Test func redesignStopsOnTheSecondClick() {
        let previous = ThemeRuntime.input
        defer { ThemeRuntime.apply(previous) }
        let view = SubagentsPanelView(frame: NSRect(x: 0, y: 0, width: 360, height: 400))
        var stopped: [String] = []
        view.onStop = { stopped.append($0.key) }
        view.content = .loaded(overview([agent("a", status: "running")]))
        let row = view.rows[0]
        ThemeRuntime.apply(ThemeRuntimeInput())
        row.pressStop()
        #expect(stopped.count == 1)
        var input = ThemeRuntimeInput()
        input.ditherLight = true; input.ditherDark = true
        ThemeRuntime.apply(input)
        row.pressStop()
        #expect(stopped.count == 1)
        #expect(row.armed && !row.confirmStop.isHidden)
        row.confirmStop.action?()
        #expect(stopped.count == 2)
        #expect(!row.armed && row.confirmStop.isHidden)
    }

    @Test func elapsedTimesTickOnlyWhileThePanelShows() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = SubagentsPanelView(frame: NSRect(x: 0, y: 0, width: 360, height: 400))
        view.content = .loaded(overview([agent("a", status: "running"), agent("b", status: "completed")]))
        let live = view.rows[0], settled = view.rows[1]
        // Out of a window nothing is scheduled.
        #expect(LabelClock.shared.due(for: live) == nil)
        window.contentView?.addSubview(view)
        #expect(LabelClock.shared.due(for: live) != nil)
        #expect(LabelClock.shared.due(for: settled) == nil)
        view.isHidden = true
        #expect(LabelClock.shared.due(for: live) == nil)
        view.isHidden = false
        #expect(LabelClock.shared.due(for: live) != nil)
        view.removeFromSuperview()
        #expect(LabelClock.shared.due(for: live) == nil)
    }
}
