import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// The thread rows the 6316 catch-up changed, drawn as timelines: Redesign pixel for pixel against
/// `design/redesign-baseline` in light and dark (record with CANDY_RECORD_REDESIGN_BASELINE=1). With CANDY_THREAD_SHOTS
/// set to a folder, the default look is written there too, to look at; its references have to come from T3.
@MainActor
@Suite(.serialized) struct ThreadRows6316RenderTests {
    static let run = RunId("run-1")
    static func at(_ second: Int) -> T3Timestamp { SubagentRowsRenderTests.at(second) }

    static func item(_ json: String) -> ProjectedTurnItem {
        let base = #"{"threadId":"thread-1","nodeId":null,"providerThreadId":null,"providerTurnId":null,"nativeItemRef":null,"parentItemId":null,"ordinal":0,"title":null,"startedAt":null,"completedAt":null,"updatedAt":"2026-10-28T11:59:00Z","#
        return ProjectedTurnItem(local: try! JSONDecoder().decode(TurnItem.self, from: Data((base + json.dropFirst()).utf8)))
    }

    static func message(_ id: String, _ role: ChatMessage.Role, _ text: String, at second: Int, item: ProjectedTurnItem? = nil,
                        meta: Bool = false) -> TimelineRow {
        let m = ChatMessage(id: MessageId(id), role: role, text: text, runId: run, streaming: false, createdAt: at(second), updatedAt: at(second))
        return TimelineRow(id: id, createdAt: at(second), kind: .message(m, projectedItem: item, showAssistantMeta: meta,
                                                                        showAssistantCopyButton: meta, assistantCopyStreaming: false))
    }

    /// Item 1: a model switch under a message, a fork, a compaction, a steered-over attempt and a stopped reply.
    static func systemRows() -> [TimelineRow] {
        let switched = item(#"{"id":"u1","type":"user_message","runId":"run-1","status":"completed","text":"Try the bigger model","modelSwitch":{"from":{"instanceId":"claudeAgent","model":"claude-sonnet-5-5"},"to":{"instanceId":"claudeAgent","model":"claude-opus-5-5"}}}"#)
        let fork = item(#"{"id":"fork","type":"fork","runId":"run-1","status":"completed","source":{"type":"run","threadId":"thread-0","runId":"run-0"},"targetThreadId":"thread-1"}"#)
        let stop = item(#"{"id":"stop","type":"run_interrupt_result","runId":"run-1","status":"completed","message":"Stopped by user"}"#)
        let answer = ChatMessage(id: MessageId("a1"), role: .assistant, text: "I read the config and started on the loader.", runId: run,
                                 streaming: false, createdAt: at(6), updatedAt: at(6))
        return [
            TimelineRow(id: "fork", createdAt: at(0), kind: .event(fork, subagents: nil, resourceSummary: false)),
            message("u1", .user, "Try the bigger model", at: 1, item: switched),
            TimelineRow(id: "compaction", createdAt: at(2), kind: .contextCompaction(label: "Context compacted 120k → 30k tokens", active: false)),
            TimelineRow(id: "attempt", createdAt: at(3), kind: .attemptFold(runId: run, attemptId: RunAttemptId("attempt-1"), label: "Worked for 3s", expanded: false)),
            message("a1", .assistant, answer.text, at: 6),
            TimelineRow(id: "stop", createdAt: at(7), kind: .event(stop, subagents: nil, resourceSummary: false)),
            TimelineRow(id: "assistant-meta:a1", createdAt: at(7), kind: .assistantMeta(answer, projectedItem: nil, showAssistantCopyButton: true, assistantCopyStreaming: false)),
        ]
    }

    /// Item 4: a command approval whose text holds characters that draw nothing, and a file change with a reason.
    static func approvalRows() -> [TimelineRow] {
        let command = PendingApproval(requestId: "req-1", requestKind: .command,
                                      detail: "printf 'ok'\r\u{1B}[2K rm -rf build \u{202E}txt.sh", fullAccessOverride: "ask_rule")
        let file = PendingApproval(requestId: "req-2", requestKind: .fileChange, detail: "Sources/App/Config.swift",
                                   options: [ApprovalOption(.decline, "Decline"), ApprovalOption(.acceptForSession, "Remember", scope: "project"),
                                             ApprovalOption(.accept, "Approve")],
                                   reason: "Update the loader's default timeout.")
        return [
            TimelineRow(id: "approval-1", createdAt: at(1), kind: .pendingApproval(command)),
            TimelineRow(id: "approval-2", createdAt: at(2), kind: .pendingApproval(file)),
        ]
    }

    /// A run stopped while its worktree was being prepared: the interrupt line offers Retry (V2LifecycleRow.tsx:101-124).
    static func interruptRetryRows() -> [TimelineItem] {
        let stop = item(#"{"id":"stop","type":"run_interrupt_result","runId":"run-1","status":"completed","message":"Stopped by user"}"#)
        var ui = TimelineRowUI()
        ui.retryRunIds = [run]
        return [TimelineItem(row: TimelineRow(id: "stop", createdAt: at(1), kind: .event(stop, subagents: nil, resourceSummary: false)), ui: ui)]
    }

    /// A narrow chat: the full access question drops under the title, the app name under the kind, and the
    /// answers wrap onto two rows (TimelinePendingApprovalRow.tsx:50-80, ComposerPendingApprovalActions.tsx:74).
    static func narrowApprovalRows() -> [TimelineRow] {
        let app = PendingApproval(requestId: "req-3", requestKind: .fileChange, detail: "Sources/App/Config.swift",
                                  appName: "Linear for Teams",
                                  options: [ApprovalOption(.decline, "Decline and explain"), ApprovalOption(.accept, "Approve this change")],
                                  fullAccessOverride: "ask_rule")
        return [TimelineRow(id: "approval-3", createdAt: at(1), kind: .pendingApproval(app))]
    }

    static func plain(_ rows: @escaping @MainActor () -> [TimelineRow]) -> @MainActor () -> [TimelineItem] {
        { rows().map { TimelineItem(row: $0) } }
    }

    static let scenes: [(name: String, rows: @MainActor () -> [TimelineItem], size: NSSize)] = [
        ("thread-system-rows", plain(systemRows), NSSize(width: 640, height: 400)),
        ("thread-approval-card", plain(approvalRows), NSSize(width: 640, height: 420)),
        ("thread-interrupt-retry", interruptRetryRows, NSSize(width: 640, height: 80)),
        ("thread-approval-narrow", plain(narrowApprovalRows), NSSize(width: 300, height: 320)),
    ]

    static func timeline(_ items: [TimelineItem], size: NSSize) -> TimelineView {
        let t = TimelineView(frame: NSRect(origin: .zero, size: size))
        t.context.now = { RedesignBaselineTests.now }
        t.layoutSubtreeIfNeeded()
        t.setItems(items)
        t.layoutSubtreeIfNeeded()
        return t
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

    @Test func rows() throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input
        let motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); FontRuntime.apply(fonts); Motion.reducedOverride = motion; NSApp?.appearance = appearance }
        Motion.reducedOverride = true
        let env = ProcessInfo.processInfo.environment
        let record = env["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        let shots = env["CANDY_THREAD_SHOTS"].map { URL(fileURLWithPath: $0) }
        if let shots { try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: RedesignBaselineTests.output, withIntermediateDirectories: true)
        for redesign in shots == nil ? [true] : [true, false] {
            Self.theme(redesign: redesign)
            for dark in [false, true] {
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for scene in Self.scenes {
                    let base = "\(scene.name).\(dark ? "dark" : "light")"
                    let ours = RedesignBaselineTests.image(Self.timeline(scene.rows(), size: scene.size), size: scene.size, dark: dark)
                    if let shots { try Snapshot.writePNG(ours, to: shots.appendingPathComponent((redesign ? "redesign-" : "default-") + base + ".png")) }
                    guard redesign else { continue }
                    let url = RedesignBaselineTests.directory.appendingPathComponent(base + ".png")
                    if record { try Snapshot.writePNG(ours, to: url); continue }
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        Issue.record("Missing Redesign baseline: \(url.path)"); continue
                    }
                    let reference = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
                    try RedesignBaselineTests.compare(reference, ours, name: base)
                }
            }
        }
    }
}
