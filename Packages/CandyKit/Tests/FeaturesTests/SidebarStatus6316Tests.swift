import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// Item 2 of the second sidebar batch: T3 6316's filled status icons, the blue Woke and "Needs you" (#55647, #55660,
/// #56991). Redesign compares with `design/redesign-baseline` (record with CANDY_RECORD_REDESIGN_BASELINE=1); with
/// CANDY_SIDEBAR2_SHOTS set, the default look is written there too.
@MainActor
@Suite(.serialized) struct SidebarStatus6316Tests {
    /// Input with nothing to answer, the agent waiting on a sign-in only the user can finish.
    static let signIn: [String: Any] = [
        "status": "running", "activeRunId": "run-n1", "latestRunCompletedAt": NSNull(),
        "pendingBackgroundTasks": [["taskId": "bg-1", "kind": "command", "awaited": true, "needsUserAction": true,
                                    "needsUserActionAt": SidebarPreview.iso(3)]],
    ]

    static func snapshot() -> ShellSnapshot {
        let p = "project-demo"
        return SidebarPreview.snapshot(projects: [SidebarPreview.project(p, "demo-repo")], threads: [
            SidebarPreview.thread("n1", "Sign in to the staging dashboard", project: p, kind: .read, minutesAgo: 3, extra: signIn),
            SidebarPreview.thread("w1", "Check the nightly build again", project: p, kind: .read, minutesAgo: 40,
                                  extra: ["snoozedAt": SidebarPreview.iso(60), "snoozedUntil": SidebarPreview.iso(5), "lastVisitedAt": SidebarPreview.iso(30)]),
            SidebarPreview.thread("i1", "Ask me which port to use", project: p, kind: .input, minutesAgo: 6),
            SidebarPreview.thread("a1", "Create a file named approval-demo.txt", project: p, kind: .approval, minutesAgo: 7),
            SidebarPreview.thread("f1", "Run the migration", project: p, kind: .failed, minutesAgo: 8),
            SidebarPreview.thread("d1", "Write a short story", project: p, kind: .done, minutesAgo: 9),
            SidebarPreview.thread("r1", "Start the dev server", project: p, kind: .working, minutesAgo: 10),
        ])
    }

    static func sidebar() -> SidebarContentView {
        let sidebar = SidebarContentView()
        sidebar.windowedMac = false; sidebar.stage = .nightly
        sidebar.now = { SidebarPreview.referenceNow }
        sidebar.accountRow.set(name: "demo", image: nil, initials: nil)
        var state = SidebarListState(activeThreadId: "d1")
        state.capabilities = .init(threadSettlement: true, threadSnooze: true)
        sidebar.state = state
        sidebar.setSnapshot(snapshot(), animated: false)
        return sidebar
    }

    static func rows(_ sidebar: SidebarContentView) -> [String: SidebarRowModel] {
        Dictionary(sidebar.shownItems.compactMap { if case .row(let r) = $0 { (r.id.rawValue, r) } else { nil } }) { a, _ in a }
    }

    @Test func needsYouAndWokeResolve() {
        let rows = Self.rows(Self.sidebar())
        #expect(rows["n1"]?.topStatus == .action)
        #expect(rows["n1"]?.statusLabel == "Needs you")
        #expect(rows["w1"]?.topStatus == .woke)
        #expect(rows["i1"]?.topStatus == .input)
        #expect(SidebarModel.resolveSidebarV2TopStatus(status: .input, isUnread: false, isWoke: false, waitsOnlyOnUserAction: true) == .action)
        // A question to answer keeps Input, even with a sign-in pending.
        #expect(SidebarModel.resolveSidebarV2TopStatus(status: .input, isUnread: false, isWoke: false) == .input)
    }

    @Test func filledIconsAndColors() {
        #expect(SB.filledStatusIcon(.working) == nil && SB.filledStatusIcon(.waiting) == nil)
        #expect(SB.filledStatusIcon(.action) == .userAlert && SB.filledStatusIcon(.woke) == .alarmClock)
        #expect(SB.filledStatusIcon(.limited) == .circleAlert && SB.filledStatusIcon(.request) == .user)
        ThemeRuntime.apply(ThemeRuntimeInput())
        let light = NSAppearance(named: .aqua)!
        func rgb(_ c: NSColor) -> [CGFloat] {
            var out: [CGFloat] = []
            light.performAsCurrentDrawingAppearance { let s = c.usingColorSpace(.sRGB)!; out = [s.redComponent, s.greenComponent, s.blueComponent] }
            return out
        }
        #expect(rgb(SB.status(.woke)) == rgb(SB.status(.working)))
        #expect(rgb(SB.status(.action)) == rgb(SB.status(.input)))
    }

    /// The glyph knocks its mark out of the disc: the check's middle is clear, the disc's edge is not.
    @Test func filledGlyphKnocksOutItsMark() throws {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        ctx.translateBy(x: 0, y: 48); ctx.scaleBy(x: 1, y: -1)
        FilledGlyph.circleCheck.draw(in: ctx, rect: CGRect(x: 0, y: 0, width: 48, height: 48), color: NSColor.black.cgColor)
        // (10.5, 15) on the 24 grid lies on the check's stroke; (12, 4) inside the disc.
        #expect(rep.colorAt(x: 21, y: 30)!.alphaComponent < 0.2)
        #expect(rep.colorAt(x: 24, y: 8)!.alphaComponent > 0.9)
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
        let size = NSSize(width: 300, height: 820)
        for redesign in shots == nil ? [true] : [true, false] {
            FontRuntime.apply(.init())
            if redesign {
                var input = ThemeRuntimeInput(
                    light: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .light)!),
                    dark: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .dark)!))
                input.ditherLight = true; input.ditherDark = true; input.ditherGradientAnimates = false
                ThemeRuntime.apply(input)
            } else {
                ThemeRuntime.apply(ThemeRuntimeInput())
            }
            for dark in [false, true] {
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let base = "sidebar-status-6316.\(dark ? "dark" : "light")"
                let ours = RedesignBaselineTests.image(Self.sidebar(), size: size, dark: dark)
                if let shots { try Snapshot.writePNG(ours, to: shots.appendingPathComponent((redesign ? "redesign-" : "default-") + base + ".png")) }
                guard redesign else { continue }
                let url = RedesignBaselineTests.directory.appendingPathComponent(base + ".png")
                if record { try Snapshot.writePNG(ours, to: url); continue }
                guard FileManager.default.fileExists(atPath: url.path) else { Issue.record("Missing Redesign baseline: \(url.path)"); continue }
                let reference = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
                try RedesignBaselineTests.compare(reference, ours, name: base)
            }
        }
    }
}
