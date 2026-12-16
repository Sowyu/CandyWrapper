import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// Redesign's subagent rows and Subagents panel, pixel for pixel against `design/redesign-baseline`: threads with 1, 3,
/// 4 and 12 subagents, live and settled, in light and dark. Record with CANDY_RECORD_REDESIGN_BASELINE=1. With
/// CANDY_SUBAGENT_SHOTS set to a folder, both looks are also written there to look at; the default themes get no
/// baseline here, since their references have to come from T3.
@MainActor
@Suite(.serialized) struct SubagentRedesignBaselineTests {
    static let counts = [1, 3, 4, 12]

    static func panel(count: Int, live: Bool) -> SubagentsPanelView {
        let titles = ["Audit the upload queue", "Trace the retry path", "Read the server logs", "Check the cache keys",
                      "Review the migration", "Profile the list view"]
        let records: [JSONValue] = (0..<count).map { i in
            let status = live ? (i == 1 ? "failed" : "running") : "completed"
            let started = SubagentRowsRenderTests.at(2 + i).raw
            let completed = ["completed", "failed"].contains(status) ? "\"\(SubagentRowsRenderTests.at(20 + i).raw)\"" : "null"
            let json = """
                {"id":"agent-\(i)","threadId":"parent","runId":"run-1","origin":"app_owned","driver":"\(i % 2 == 0 ? "codex" : "claudeAgent")",
                 "providerInstanceId":"\(i % 2 == 0 ? "codex" : "claudeAgent")","childThreadId":"child-\(i)","prompt":"Look at part \(i) of the upload path",
                 "title":"\(titles[i % titles.count])","model":"\(i % 2 == 0 ? "gpt-5" : "claude-sonnet-5-5")","status":"\(status)",
                 "result":null,"startedAt":"\(started)","completedAt":\(completed),"updatedAt":"\(started)"}
                """
            return try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        }
        let view = SubagentsPanelView()
        view.content = .loaded(ThreadSubagentsOverview.make(currentThreadId: "parent", subagents: records, shells: []))
        return view
    }

    /// A subagent tab's header (6316 SideThreadPane.tsx:69-120): running with Stop, failed, and done.
    static let headers: [(String, SubagentPaneHeaderView.State)] = [
        ("running", .init(title: "Audit the upload queue", driver: "codex", providerName: "Codex", status: "running",
                          startedAt: SubagentRowsRenderTests.at(2), canStop: true, canOpenInMain: true)),
        ("failed", .init(title: "Trace the retry path", driver: "claudeAgent", providerName: "Claude", status: "failed",
                         startedAt: SubagentRowsRenderTests.at(2), completedAt: SubagentRowsRenderTests.at(20), canOpenInMain: true)),
        ("done", .init(title: "Read the server logs", driver: "codex", providerName: "Codex", status: "completed",
                       startedAt: SubagentRowsRenderTests.at(2), completedAt: SubagentRowsRenderTests.at(40), canOpenInMain: true)),
    ]

    /// The Background work dialog's content (6316 BackgroundWorkDetails.tsx): a subagent waiting on an approval, one
    /// running, and a command with its `$` line.
    static func backgroundWork() -> NSView {
        var sections = BackgroundWorkDetails.Sections()
        func row(_ id: String, _ kind: BackgroundTaskKind, title: String, command: String? = nil, child: ThreadId? = nil) -> BackgroundWorkDetails.Row {
            .init(task: PendingBackgroundTask(taskId: id, kind: kind, childThreadId: child), title: title, command: command,
                  commandAsTitle: command != nil, outputItemId: nil, outputThreadId: "parent", childThreadId: child, agentTitle: nil,
                  waiting: false, startedAt: SubagentRowsRenderTests.at(2), itemStatus: "running", addsToLine: true)
        }
        sections.agents = [row("a", .subagent, title: "Trace the retry path", child: "child-a"),
                           row("b", .subagent, title: "Audit the upload queue", child: "child-b")]
        sections.other = [row("c", .command, title: "Command", command: "npm run dev -- --port 5173")]
        // Four watched pull requests (WatchedPullRequests.tsx): conflicts, changes requested, approved, and one in
        // another repository, which shows repository names and Show less.
        let watched: [(Int, String, String?, String?)] = [(12, "o/app", "approved", nil), (14, "o/app", "changes-requested", nil),
                                                          (15, "o/app", nil, "conflicting"), (3, "o/docs", nil, nil)]
        let watchLinks = watched.map { number, repo, review, merge in
            let snapshot = #"{"state":"open","title":"Fix upload retry \#(number)","headBranch":"fix-\#(number)","baseBranch":"main","isDraft":false,"syncedAt":"2026-09-01T00:00:00Z","reviewDecision":\#(review.map { "\"\($0)\"" } ?? "null"),"mergeability":\#(merge.map { "\"\($0)\"" } ?? "null"),"additions":\#(number * 3),"deletions":\#(number)}"#
            let json = #"{"host":"github.com","repository":"\#(repo)","number":\#(number),"url":"https://github.com/\#(repo)/pull/\#(number)","source":"manual","linkedAt":"2026-09-01T00:00:00Z","snapshot":\#(snapshot)}"#
            return try! JSONDecoder().decode(ThreadPullRequestLink.self, from: Data(json.utf8))
        }
        sections.watches = watchLinks.map { PendingBackgroundTask(taskId: BackgroundWorkDetails.watchTaskId($0), kind: .monitor) }
        let body = BackgroundWorkDetailsBody(sections: sections, childState: { id in
            id == "child-b" ? .init(status: "running", request: .approval) : .init(status: "running")
        }, watchLinks: watchLinks, subscribeOutput: nil)
        body.frame = NSRect(x: 0, y: 0, width: 624, height: 420)
        return body
    }

    private static func theme(redesign: Bool) {
        FontRuntime.apply(.init())
        guard redesign else { ThemeRuntime.apply(ThemeRuntimeInput()); return }
        var input = ThemeRuntimeInput(
            light: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .light)!),
            dark: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .dark)!))
        input.ditherLight = true; input.ditherDark = true; input.ditherGradientAnimates = false
        ThemeRuntime.apply(input)
    }

    @Test func rowsAndPanel() throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input, clock = SubagentClock.now
        let motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer {
            ThemeRuntime.apply(previous); FontRuntime.apply(fonts); SubagentClock.now = clock
            Motion.reducedOverride = motion; NSApp?.appearance = appearance
        }
        SubagentClock.now = { RedesignBaselineTests.now }
        Motion.reducedOverride = true
        let env = ProcessInfo.processInfo.environment
        let record = env["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        let shots = env["CANDY_SUBAGENT_SHOTS"].map { URL(fileURLWithPath: $0) }
        if let shots { try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: RedesignBaselineTests.output, withIntermediateDirectories: true)
        for redesign in shots == nil ? [true] : [true, false] {
            Self.theme(redesign: redesign)
            for dark in [false, true] {
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                func capture(_ name: String, _ view: NSView, _ size: NSSize) throws {
                    let base = "\(name).\(dark ? "dark" : "light")"
                    let ours = RedesignBaselineTests.image(view, size: size, dark: dark)
                    if let shots { try Snapshot.writePNG(ours, to: shots.appendingPathComponent((redesign ? "redesign-" : "default-") + base + ".png")) }
                    guard redesign else { return }
                    let url = RedesignBaselineTests.directory.appendingPathComponent(base + ".png")
                    if record { try Snapshot.writePNG(ours, to: url); return }
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        Issue.record("Missing Redesign baseline: \(url.path)"); return
                    }
                    let reference = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
                    try RedesignBaselineTests.compare(reference, ours, name: base)
                }
                for (name, state) in Self.headers {
                    let pane = SideChatPaneView(threadId: "child-0")
                    pane.onBackToSubagents = {}
                    pane.apply(.init(title: state.title, isSubagent: true, subagent: state))
                    try capture("subagent-pane-header-\(name)", pane, NSSize(width: 420, height: 48))
                    if name == "running", redesign {
                        pane.subagentHeader.pressStop()
                        try capture("subagent-pane-header-armed", pane, NSSize(width: 420, height: 48))
                    }
                }
                try capture("background-work-details", Self.backgroundWork(), NSSize(width: 624, height: 420))
                try capture("thread-popped-out", PoppedOutThreadStateView(frame: NSRect(x: 0, y: 0, width: 720, height: 420)),
                            NSSize(width: 720, height: 420))
                for count in Self.counts {
                    for live in [true, false] {
                        let state = live ? "live" : "settled"
                        try capture("subagent-rows-\(count)-\(state)", SubagentRowsRenderTests.timeline(count: count, live: live),
                                    NSSize(width: 640, height: 260))
                        try capture("subagents-panel-\(count)-\(state)", Self.panel(count: count, live: live),
                                    NSSize(width: 360, height: count > 4 ? 560 : 300))
                    }
                }
            }
        }
    }
}
