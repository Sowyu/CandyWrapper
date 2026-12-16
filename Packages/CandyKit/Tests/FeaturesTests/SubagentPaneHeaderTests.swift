import AppKit
import DesignSystem
import Foundation
import T3Protocol
import T3Store
import Testing
@testable import Features

/// A subagent's tab (6316 SideThreadPane.tsx:69-120, 250-470): `SubagentPaneHeader` in place of the side chat's header,
/// its status from the parent's record or the child's shell, and the tab dots.
@MainActor
@Suite(.serialized) struct SubagentPaneHeaderTests {
    private func agent(_ status: String, child: String = "child") -> JSONValue {
        let json = """
            {"id":"agent-1","threadId":"parent","runId":"run-1","origin":"app_owned","driver":"codex",
             "providerInstanceId":"codex","childThreadId":"\(child)","prompt":"Look around","title":"Subagent: Look around",
             "model":"gpt-5","status":"\(status)","result":null,"startedAt":"2026-10-28T11:59:00Z","completedAt":null,
             "updatedAt":"2026-10-28T11:59:00Z"}
            """
        return try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    @Test func aSubagentTabDrawsTheSubagentHeader() {
        let pane = SideChatPaneView(threadId: ThreadId("a"))
        pane.onBackToSubagents = {}
        pane.apply(.init(title: "Alpha", isSubagent: true,
                         subagent: .init(title: "Alpha", status: "running", canStop: true, canOpenInMain: true)))
        let header = pane.subagentHeader
        #expect(!header.isHidden && pane.titleLabel.isHidden && pane.close.isHidden)
        #expect(!header.back.isHidden && !header.stop.isHidden && !header.openInMain.isHidden && !header.close.isHidden)
        // A side chat in the same pane hides it again.
        pane.apply(.init(title: "Side", canAddToChat: true))
        #expect(header.isHidden && !pane.titleLabel.isHidden && !pane.close.isHidden)
    }

    @Test func headerActionsCallBack() {
        let pane = SideChatPaneView(threadId: ThreadId("a"))
        var calls: [String] = []
        pane.onBackToSubagents = { calls.append("back") }
        pane.onOpenInMainView = { calls.append("open") }
        pane.onStopSubagent = { calls.append("stop") }
        pane.onClose = { calls.append("close") }
        pane.apply(.init(isSubagent: true, subagent: .init(title: "A", status: "running", canStop: true, canOpenInMain: true)))
        let h = pane.subagentHeader
        let previous = ThemeRuntime.input
        defer { ThemeRuntime.apply(previous) }
        ThemeRuntime.apply(ThemeRuntimeInput())
        for b in [h.back, h.openInMain, h.close] { b.action?() }
        h.stop.action?()
        #expect(calls == ["back", "open", "close", "stop"])
    }

    /// Redesign's Stop takes two clicks, as in the Subagents panel.
    @Test func redesignStopsOnTheSecondClick() {
        let previous = ThemeRuntime.input
        defer { ThemeRuntime.apply(previous) }
        var input = ThemeRuntimeInput()
        input.ditherLight = true; input.ditherDark = true
        ThemeRuntime.apply(input)
        let header = SubagentPaneHeaderView(frame: NSRect(x: 0, y: 0, width: 400, height: 36))
        var stops = 0
        header.onStop = { stops += 1 }
        header.apply(.init(title: "A", status: "running", canStop: true))
        header.pressStop()
        #expect(stops == 0 && header.armed && !header.confirmStop.isHidden && header.stop.isHidden)
        header.confirmStop.action?()
        #expect(stops == 1 && !header.armed)
    }

    @Test func statusTextAndStopFromTheParentsRecord() {
        let overview = ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: [agent("running")], shells: [])
        let row = overview.row(child: "child")
        #expect(row != nil)
        let state = SubagentPaneHeaderView.State.make(shell: nil, row: row, providers: [], canOperate: true, stopping: false, canGoBack: true)
        #expect(state.status == "running" && state.canStop && state.driver == "codex")
        let now = T3Timestamp("2026-10-28T12:02:00Z").epochMs!
        #expect(SubagentPaneHeaderView.statusText(state, nowMs: now) == "Running · 3m")
        // Without operate scope nothing stops.
        #expect(!SubagentPaneHeaderView.State.make(shell: nil, row: row, providers: [], canOperate: false, stopping: false, canGoBack: true).canStop)
        let done = ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: [agent("completed")], shells: []).row(child: "child")
        let settled = SubagentPaneHeaderView.State.make(shell: nil, row: done, providers: [], canOperate: true, stopping: false, canGoBack: true)
        #expect(!settled.canStop && SubagentPaneHeaderView.statusText(settled, nowMs: now) == "Done")
    }

    /// A provider's own subagent in a tab takes the read-only bar (`sideThreadComposer`, 6316 sideThread.ts:37-47),
    /// set up as the main chat sets it up.
    @Test func providerSubagentBarFromTheTabsProjection() throws {
        let json = #"""
            {"thread":{"id":"child","creationSource":"provider","lineage":{"relationshipToParent":"subagent","parentThreadId":"parent","rootThreadId":"parent"}},
             "runs":[],"nodes":[{"id":"n","threadId":"child","rootNodeId":"n","kind":"root_turn","runId":null,"status":"running","startedAt":"2026-10-28T11:59:00Z"}],
             "updatedAt":"2026-10-28T12:00:00Z"}
            """#
        let projection = try JSONDecoder().decode(ThreadProjection.self, from: Data(json.utf8))
        #expect(projection.thread.isProviderNativeSubagent)
        let bar = ProviderSubagentBarView()
        ThreadLineageController.configure(bar, projection: projection, shell: nil, providers: [])
        #expect(bar.status?.status == "running")
    }

    /// `subagentsTabStatus` (6316 ChatView.tsx:2441-2447): approval, then a question, then running.
    @Test func subagentsTabDot() {
        #expect(ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: [agent("running")], shells: []).tabState == .running)
        #expect(ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: [agent("completed")], shells: []).tabState == nil)
        #expect(ThreadSubagentsOverview().tabState == nil)
    }
}
