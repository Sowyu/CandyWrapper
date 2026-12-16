import AppKit
import Testing
@testable import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// Pictures of thread groups for review, written to `CANDY_GROUP_SHOTS` when it is set: the default theme and
/// Redesign, light and dark, with groups open, collapsed and tinted. Invented data from `SidebarThreadGroupTests`.
@MainActor @Suite(.serialized)
struct SidebarThreadGroupShots {
    @Test func capture() throws {
        guard let dir = ProcessInfo.processInfo.environment["CANDY_GROUP_SHOTS"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let previous = ThemeRuntime.input, motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); Motion.reducedOverride = motion; NSApp?.appearance = appearance }
        Motion.reducedOverride = true
        for redesign in [false, true] {
            for dark in [true, false] {
                if redesign {
                    var input = ThemeRuntimeInput(
                        light: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .light)!),
                        dark: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .dark)!))
                    input.ditherLight = true; input.ditherDark = true
                    ThemeRuntime.apply(input)
                } else {
                    ThemeRuntime.apply(ThemeRuntimeInput())
                }
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let theme = redesign ? "redesign" : "default"
                try Self.shot("\(theme)-open", out, dark: dark) { _ in }
                try Self.shot("\(theme)-collapsed", out, dark: dark) { $0.toggledGroupKeys = ["g-docs", "g-release"] }
                try Self.shot("\(theme)-tinted", out, dark: dark) { $0.groupTint = true }
            }
        }
    }

    static func shot(_ name: String, _ out: URL, dark: Bool, _ edit: (inout SidebarListState) -> Void) throws {
        let sidebar = SidebarContentView()
        sidebar.windowedMac = false; sidebar.stage = .nightly
        sidebar.now = { SidebarPreview.referenceNow }
        sidebar.accountRow.set(name: "demo", image: nil, initials: nil)
        var state = SidebarListState(activeThreadId: "b2")
        state.capabilities = .init(threadSettlement: true, threadSnooze: true)
        state.threadGroupEnvironments = [""]
        edit(&state)
        sidebar.state = state
        sidebar.setSnapshot(SidebarThreadGroupTests.snapshot(), animated: false)
        let rep = RedesignBaselineTests.image(sidebar, size: NSSize(width: 280, height: 720), dark: dark)
        try Snapshot.writePNG(rep, to: out.appendingPathComponent("\(name).\(dark ? "dark" : "light").png"))
    }
}
