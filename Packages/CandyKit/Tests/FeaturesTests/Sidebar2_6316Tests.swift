import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// The second sidebar batch of the 6316 catch-up. Redesign renders compare pixel for pixel with `design/redesign-baseline`
/// in light and dark (record with CANDY_RECORD_REDESIGN_BASELINE=1). With CANDY_SIDEBAR2_SHOTS set to a folder, the
/// default look is written there too, to look at; its references have to come from T3.
@MainActor
@Suite(.serialized) struct Sidebar2_6316Tests {
    static func shell(_ id: String, project: String, worktree: String? = nil) -> ThreadShell {
        let json = """
            {"id":"\(id)","projectId":"\(project)","title":"Thread","providerInstanceId":"codex",
             "modelSelection":{"instanceId":"codex","model":"gpt-5.4"},"runtimeMode":"full-access",
             "interactionMode":"default","branch":null,"worktreePath":\(worktree.map { "\"\($0)\"" } ?? "null"),"activeProviderThreadId":null,
             "lineage":{"rootThreadId":"\(id)","parentThreadId":null,"relationshipToParent":null},
             "forkedFrom":null,"createdBy":"user","creationSource":"web","latestRunId":null,"activeRunId":null,
             "status":"idle","pendingRuntimeRequest":null,"latestVisibleMessage":null,"latestUserMessageAt":null,
             "hasActionableProposedPlan":false,"itemCount":0,"visibleItemCount":0,
             "createdAt":"2026-06-20T00:00:00.000Z","updatedAt":"2026-06-20T00:00:00.000Z","archivedAt":null,
             "settledOverride":null,"settledAt":null,"lastVisitedAt":null,"deletedAt":null}
            """
        return try! JSONDecoder().decode(ThreadShell.self, from: Data(json.utf8))
    }

    static func project(_ id: String, _ title: String, _ root: String) -> ProjectShell {
        let json = """
            {"id":"\(id)","title":"\(title)","workspaceRoot":"\(root)","repositoryIdentity":null,
             "defaultModelSelection":null,"scripts":[],"createdAt":"2026-06-20T00:00:00.000Z","updatedAt":"2026-06-20T00:00:00.000Z"}
            """
        return try! JSONDecoder().decode(ProjectShell.self, from: Data(json.utf8))
    }

    static let projects = [
        project("p1", "candy-wrapper", "/Users/me/src/candy-wrapper"),
        project("p2", "zen-browser", "/Users/me/src/zen-browser"),
        project("scratch", "No project", "/Users/me/.t3/scratch"),
    ]

    static func workspaceDialog(preselected: ProjectId? = ProjectId("p2")) -> ThreadWorkspaceDialog {
        ThreadWorkspaceDialog(mode: .project, thread: shell("t1", project: "p1"), projects: projects,
                              scratchRoot: "/Users/me/.t3/scratch", preselected: preselected)
    }

    // MARK: Item 1, Move to project

    @Test func workspaceDialogPicksAListedProjectOrNoProject() {
        let dialog = Self.workspaceDialog(preselected: nil)
        #expect(dialog.visible.map(\.id.rawValue) == ["p2"])
        #expect(dialog.showsScratch)
        #expect(dialog.target == nil)
        let picked = Self.workspaceDialog()
        #expect(picked.target == .project(ProjectId("p2")))
        // A thread already in No project gets no No project card.
        let scratchThread = ThreadWorkspaceDialog(mode: .project, thread: Self.shell("t2", project: "scratch"), projects: Self.projects,
                                                  scratchRoot: "/Users/me/.t3/scratch")
        #expect(!scratchThread.showsScratch)
        #expect(scratchThread.visible.map(\.id.rawValue) == ["p1", "p2"])
        // Scratch mode always moves to No project.
        let scratch = ThreadWorkspaceDialog(mode: .scratch, thread: Self.shell("t1", project: "p1"), projects: Self.projects, scratchRoot: nil)
        #expect(scratch.target == .scratch)
    }

    @Test func workspaceDialogHoldsWhileTheMoveRuns() {
        let dialog = Self.workspaceDialog()
        var sent: [ThreadWorkspaceMove.Destination] = []
        var cancelled = 0
        dialog.onMove = { sent.append($0) }
        dialog.onCancel = { cancelled += 1 }
        dialog.footerButtons.last.flatMap { $0 as? ButtonView }?.action?()
        #expect(sent == [.project(ProjectId("p2"))])
        #expect(dialog.pending)
        dialog.onClose?()
        #expect(cancelled == 0)
        dialog.finish(error: "This thread's workspace folder no longer exists or is not a directory: /x")
        #expect(!dialog.pending)
        dialog.onClose?()
        #expect(cancelled == 1)
    }

    // MARK: Renders

    struct Scene {
        let name: String
        let size: NSSize
        let view: @MainActor () -> NSView
    }

    static var scenes: [Scene] {
        [
            Scene(name: "move-to-project-dialog", size: NSSize(width: 560, height: 420)) {
                let dialog = workspaceDialog()
                let frame = DialogFrame(dialog)
                return frame
            },
        ]
    }

    /// The dialog at its own size on the page background, as ModalHost shows it.
    final class DialogFrame: DSView {
        let dialog: DialogView
        init(_ dialog: DialogView) {
            self.dialog = dialog
            super.init(frame: .zero)
            addSubview(dialog)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func updateLayer() { layer?.backgroundColor = Themed.color(\.background).cgColor(in: self) }
        override func layout() {
            super.layout()
            let w = dialog.preferredWidth(in: CGSize(width: bounds.width - 16, height: bounds.height))
            // The panel's rows measure against the width they were laid out at, so lay out once before measuring.
            dialog.frame = NSRect(x: (bounds.width - w) / 2, y: 24, width: w, height: bounds.height - 48)
            dialog.layoutSubtreeIfNeeded()
            let h = min(bounds.height - 48, dialog.height(forWidth: w))
            dialog.frame = NSRect(x: (bounds.width - w) / 2, y: 24, width: w, height: h)
        }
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

    @Test func renders() throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input
        let motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); FontRuntime.apply(fonts); Motion.reducedOverride = motion; NSApp?.appearance = appearance }
        Motion.reducedOverride = true
        let env = ProcessInfo.processInfo.environment
        let record = env["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        let shots = env["CANDY_SIDEBAR2_SHOTS"].map { URL(fileURLWithPath: $0) }
        if let shots { try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: RedesignBaselineTests.output, withIntermediateDirectories: true)
        for redesign in shots == nil ? [true] : [true, false] {
            Self.theme(redesign: redesign)
            for dark in [false, true] {
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for scene in Self.scenes {
                    let base = "\(scene.name).\(dark ? "dark" : "light")"
                    let ours = RedesignBaselineTests.image(scene.view(), size: scene.size, dark: dark)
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
