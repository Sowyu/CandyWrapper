import AppKit
import DesignSystem
import Foundation
import T3Protocol
import Testing
@testable import Features
@testable import T3Store

@MainActor
@Suite struct Moving6316Tests {
    private func workflow() throws -> SubagentWorkflowGroup {
        let coordinator = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"id":"sub-1","status":"running","workflow":{"name":"Review","agents":[
          {"index":0,"label":"A","state":"completed","cached":true,"startedAt":1760090000000,"durationMs":5000},
          {"index":1,"label":"B","state":"running","startedAt":1760090000000}]}}
        """#.utf8))
        return try #require(SubagentWorkflowGroup(coordinator: coordinator))
    }

    /// A Lineage workflow member whose answer a resumed run reused.
    static func cachedMember() throws -> ThreadLineageWorkflowMemberView {
        let coordinator = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"id":"sub-1","status":"running","driver":"claudeAgent","workflow":{"name":"Review","agents":[
          {"index":0,"label":"Scan the tests","state":"completed","cached":true,"startedAt":1760090000000,"durationMs":5000}]}}
        """#.utf8))
        let g = try #require(SubagentWorkflowGroup(coordinator: coordinator))
        let agent = try #require(ProjectedSubagent(coordinator))
        let v = ThreadLineageWorkflowMemberView(g.unphased[0], coordinator: agent, driver: "claudeAgent", providerName: "Claude",
                                                available: false, nowMs: 1_760_090_100_000)
        v.frame = NSRect(x: 0, y: 0, width: 300, height: 32)
        v.layoutSubtreeIfNeeded()
        return v
    }

    /// The machine load popover with an agent row's thread link and Force stop, and a shared agent.
    static func pressurePopover() -> PopoverView {
        let pressure = HostPressure(memory: .severe, heaviestAgents: [
            .init(threadId: "t1", agent: "claude", memoryBytes: 3 * 1024 * 1024 * 1024),
            .init(threadId: nil, agent: "codex", memoryBytes: 1024 * 1024 * 1024),
        ])
        var threads = HostPressureWarning.Threads()
        threads.title = { _, _ in "Fix the build" }
        threads.canForceStop = { _ in true }
        threads.forceStop = { _, _, _ in }
        let body = HostPressurePopoverView([.init(environmentId: "a", label: "Studio", pressure: pressure, kinds: [.memory])],
                                           canHideUntilClear: false, threads: threads)
        let popover = PopoverView(content: body, padding: .compact, width: .md)
        popover.frame = NSRect(origin: .zero, size: popover.intrinsicContentSize)
        popover.layoutSubtreeIfNeeded()
        return popover
    }

    /// A cached member reads "Cached" in place of its duration and never ticks (AgentElapsed.tsx:80-94 at 6316).
    @Test func cachedMemberReadsCached() throws {
        let g = try workflow()
        let cached = SubagentCardPresentation(member: g.unphased[0], driver: "claudeAgent")
        #expect(cached.trailing(now: 1_760_090_100_000) == "Cached")
        #expect(!cached.ticks)
        let running = SubagentCardPresentation(member: g.unphased[1], driver: "claudeAgent")
        #expect(running.trailing(now: 1_760_090_100_000) != "Cached")
        #expect(running.ticks)
    }

    /// The machine load popover names each agent by its thread, opens it, and offers Force stop where the machine
    /// allows it; the button reads "Force stopping..." until the request settles (SidebarHostPressureWarning.tsx:287-331).
    @Test func loadPopoverLinksThreadsAndForceStops() throws {
        let pressure = HostPressure(memory: .severe, heaviestAgents: [
            .init(threadId: "t1", agent: "claude", memoryBytes: 3 * 1024 * 1024 * 1024),
            .init(threadId: nil, agent: "codex", memoryBytes: 1024 * 1024 * 1024),
        ])
        let studio = HostPressureWarning.Strained(environmentId: "a", label: "Studio", pressure: pressure, kinds: [.memory])
        var threads = HostPressureWarning.Threads()
        threads.title = { env, id in env == "a" && id == "t1" ? "Fix the build" : nil }
        threads.canForceStop = { $0 == "a" }
        var stopped: [String] = []
        var finish: (@MainActor () -> Void)?
        threads.forceStop = { env, id, done in stopped.append("\(env)/\(id)"); finish = done }
        let body = HostPressurePopoverView([studio], canHideUntilClear: false, threads: threads)
        #expect(body.texts.contains("Fix the build 3.00 GB Force stop"))
        #expect(body.texts.contains("codex (shared) 1.00 GB"))

        let stop = try #require(body.forceStops["t1"])
        stop.action?()
        #expect(stopped == ["a/t1"])
        #expect(stop.title == "Force stopping..." && !stop.isEnabled)
        stop.action?()
        #expect(stopped == ["a/t1"])
        finish?()
        #expect(stop.title == "Force stop" && stop.isEnabled)

        threads.canForceStop = { _ in false }
        let plain = HostPressurePopoverView([studio], canHideUntilClear: false, threads: threads)
        #expect(plain.forceStops.isEmpty)
        #expect(plain.texts.contains("Fix the build 3.00 GB"))
    }

    static func requestItem(environmentId: String?, projectId: String? = nil) throws -> TurnItem {
        var fields = #","handoffStatus":"pending""#
        if let environmentId { fields += #","environmentId":"\#(environmentId)""# }
        if let projectId { fields += #","projectId":"\#(projectId)""# }
        return try JSONDecoder().decode(TurnItem.self, from: Data((#"{"id":"h1","threadId":"t1","type":"handoff_request","#
            + #""runId":null,"nodeId":null,"providerTurnId":null,"parentItemId":null,"ordinal":0,"status":"completed","updatedAt":"2026-12-16T10:00:00Z""#
            + fields + "}").utf8))
    }

    private func request(environmentId: String?, projectId: String? = nil) throws -> HandoffRequest {
        try #require(HandoffRequest(try Self.requestItem(environmentId: environmentId, projectId: projectId)))
    }

    /// Keeps the cards' models alive while a test or baseline draws them; the row holds its model weakly.
    static var models: [ThreadViewModel] = []

    /// The move request card on a machine to link: with projects already there ("Link and move" and the project
    /// picker), or with none, offering "Add project and move".
    static func card(projectsThere: Bool, width: CGFloat = 560) throws -> HandoffRequestRowView {
        let model = ThreadViewModel()
        models.append(model)
        model.canMoveThreads = { true }
        let synced = projectsThere ? [HandoffProjectPick.Synced(.init(id: "p", title: "demo-repo", workspaceRoot: "~/Projects/demo-repo"),
                                                                 canonicalKey: "github.com/demo/demo-repo")] : []
        model.handoffProjects = { _ in (synced, "github.com/demo/demo-repo", true) }
        model.cloneProjectForHandoff = { _, _ in }
        model.linkAndAnswerHandoff = { _, _, _, _ in nil }
        var state = ThreadViewModel.HandoffCard()
        state.options = [ThreadHandoffOption(environmentId: "mini", label: "Mac mini")]
        state.linkable = [.init(environmentId: "studio", label: "Studio")]
        state.picked = "studio"
        model.seedHandoffCard("h1", state)
        let row = HandoffRequestRowView()
        row.context = TimelineContext()
        row.context.model = model
        let item = try requestItem(environmentId: nil)
        row.configure(TimelineItem(row: TimelineRow(id: "h1", createdAt: nil,
                                                    kind: .event(ProjectedTurnItem(local: item), subagents: nil, resourceSummary: false))))
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.height(forWidth: width))
        row.layoutSubtreeIfNeeded()
        return row
    }

    static func buttons(_ view: NSView) -> [ButtonView] {
        view.subviews.flatMap { ($0 as? ButtonView).map { [$0] } ?? buttons($0) }
    }

    /// The card names the machine to link, offers the access picker and "Link and move" with the repository's project
    /// picked; with no project there it reads "Add project and move" (HandoffRequestCard.tsx:245-286).
    @Test func cardLinksAndAddsProjects() throws {
        let link = try Self.card(projectsThere: true)
        #expect(Self.buttons(link).contains { $0.title == "Link and move" && $0.isEnabled })
        let add = try Self.card(projectsThere: false)
        #expect(Self.buttons(add).contains { $0.title == "Add project and move" && $0.isEnabled })
        #expect(add.height(forWidth: 560) < link.height(forWidth: 560))
    }

    /// A machine the thread's machine isn't linked to yet is the card's target when picked or suggested, and always
    /// needs a project unless the agent named one with it (HandoffRequestCard.tsx:98-114).
    @Test func cardTargetsAMachineToLink() throws {
        let linked = ThreadHandoffOption(environmentId: "mini", label: "Mini")
        let studio = HandoffRequest.LinkTarget(environmentId: "studio", label: "Studio")
        let suggested = try request(environmentId: "studio", projectId: "p1")
        var c = suggested.choice([linked], picked: nil, linkable: [studio])
        #expect(c.toLink == studio && c.target == nil && c.suggestedProject == ProjectId("p1") && !c.needsProject)
        c = suggested.choice([linked], picked: "mini", linkable: [studio])
        #expect(c.toLink == nil && c.target == linked && !c.needsProject)
        c = try request(environmentId: nil).choice([linked], picked: "studio", linkable: [studio])
        #expect(c.toLink == studio && c.needsProject && c.targetLabel == "Studio")
        // A machine the options already list is never offered for linking.
        let both = ThreadHandoffOption(environmentId: "studio", label: "Studio")
        c = suggested.choice([both], picked: nil, linkable: [studio])
        #expect(c.toLink == nil && c.target == both)
    }

    /// `useHandoffProject`: server choices first, then synced projects; the one synced project from the same repository
    /// is picked without server choices; with nothing picked a clone is offered where allowed.
    @Test func handoffProjectPick() {
        let a = ThreadHandoffProjectChoice(id: "a", title: "App", workspaceRoot: "/a")
        let b = ThreadHandoffProjectChoice(id: "b", title: "Lib", workspaceRoot: "/b")
        let synced = [HandoffProjectPick.Synced(a, canonicalKey: "github.com/x/app"), HandoffProjectPick.Synced(b, canonicalKey: "github.com/x/lib")]
        var p = HandoffProjectPick.resolve(needsProject: false, projectChoices: nil, synced: synced, sourceKey: nil, picked: nil, canClone: true)
        #expect(p == HandoffProjectPick())
        p = HandoffProjectPick.resolve(needsProject: true, projectChoices: nil, synced: synced, sourceKey: "github.com/x/lib", picked: nil, canClone: true)
        #expect(p.candidates == [a, b] && p.projectId == "b" && !p.offersClone)
        p = HandoffProjectPick.resolve(needsProject: true, projectChoices: [b], synced: synced, sourceKey: "github.com/x/lib", picked: nil, canClone: true)
        #expect(p.candidates == [b, a] && p.projectId == nil && p.offersClone)
        p = HandoffProjectPick.resolve(needsProject: true, projectChoices: [b], synced: synced, sourceKey: nil, picked: "a", canClone: true)
        #expect(p.projectId == "a" && !p.offersClone)
        p = HandoffProjectPick.resolve(needsProject: true, projectChoices: nil, synced: [], sourceKey: "k", picked: nil, canClone: false)
        #expect(p.candidates.isEmpty && !p.offersClone)
    }

    /// The dialog reads "Add project and move" when the machine wants a project and none is there, and hands the
    /// machine to the owner instead of moving (ThreadHandoffDialog.tsx:180-193).
    @Test func dialogAddsProjectAndMoves() {
        let dialog = ThreadHandoffDialog()
        var cloned: [String] = []
        dialog.onCloneAndMove = { cloned.append($0.environmentId) }
        dialog.projects = { _ in ([], "k", true) }
        dialog.show(options: [ThreadHandoffOption(environmentId: "studio", label: "Studio", reason: "Pick a project", projectSelectionRequired: true)])
        #expect(dialog.pick.offersClone)
        let move = dialog.footerButtons.last as? ButtonView
        #expect(move?.title == "Add project and move")
        move?.action?()
        #expect(cloned == ["studio"])
    }
}
