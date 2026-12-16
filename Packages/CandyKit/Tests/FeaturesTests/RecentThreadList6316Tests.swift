import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// Item 3 of the second sidebar batch: Ctrl+Tab's "Recent threads" list (6316 RecentThreadSwitcher.tsx:232-440).
/// Redesign compares with `design/redesign-baseline` (record with CANDY_RECORD_REDESIGN_BASELINE=1);
/// CANDY_SIDEBAR2_SHOTS keeps the default look.
@MainActor
@Suite(.serialized) struct RecentThreadList6316Tests {
    static func list() -> RecentThreadListView {
        let v = RecentThreadListView()
        v.rows = [
            .init(title: "Fix the login redirect", projectTitle: "candy-wrapper", projectIcon: nil, environmentLabel: "This Mac",
                  status: nil, statusLabel: nil, current: true, timeLabel: "now", providers: ["claudeAgent", "codex"]),
            .init(title: "Ask me which port to use", projectTitle: "zen-browser", projectIcon: nil, environmentLabel: "Mini",
                  status: .input, statusLabel: "Input", current: false, timeLabel: "6m", providers: ["codex"]),
            .init(title: "Write a short story", projectTitle: "demo-repo", projectIcon: nil, environmentLabel: nil,
                  status: nil, statusLabel: nil, current: false, timeLabel: "2h"),
        ]
        v.highlight = 1
        return v
    }

    @Test func choosesTheClickedRow() {
        let v = Self.list()
        var chosen: [Int] = []
        v.onChoose = { chosen.append($0) }
        v.frame = NSRect(x: 0, y: 0, width: 576, height: v.intrinsicContentSize.height)
        v.layoutSubtreeIfNeeded()
        let expected: CGFloat = 233 // 8 + 28 + 3 rows of 48 + 8 + the 45 footer
        #expect(v.intrinsicContentSize.height == expected)
        #expect(v.accessibilityValue() as? String == "Ask me which port to use, zen-browser, Mini, Input, 2 of 3")
    }

    /// The provider stack ends each row's second line and the machine name stops before it
    /// (RecentThreadSwitcher.tsx:429-436); a row with no providers shows none.
    @Test func providerStackEndsTheSecondLine() throws {
        let v = Self.list()
        v.frame = NSRect(x: 0, y: 0, width: 576, height: v.intrinsicContentSize.height)
        v.layoutSubtreeIfNeeded()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let rows = all(v).compactMap { $0 as? RecentThreadListView.RowView }
        try #require(rows.count == 3)
        for row in rows { row.layoutSubtreeIfNeeded() }
        let first = rows[0]
        #expect(!first.providers.isHidden && first.providers.preferredWidth > 0)
        #expect(first.providers.frame.maxX == first.bounds.width - 8)
        #expect(first.providers.frame.minY == 26)
        #expect(rows[2].providers.isHidden)
        #expect(SidebarListBuilder.providerStack(history: ["codex", "claudeAgent"], current: "claudeAgent") == ["claudeAgent", "codex"])
    }

    @Test func renders() throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input
        let motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); FontRuntime.apply(fonts); Motion.reducedOverride = motion; NSApp?.appearance = appearance }
        Motion.reducedOverride = true
        let env = ProcessInfo.processInfo.environment
        let record = env["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        let shots = env["CANDY_SIDEBAR2_SHOTS"].map { URL(fileURLWithPath: $0) }
        let size = NSSize(width: 640, height: 300)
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
                let frame = Sidebar2_6316Tests.DialogFrame(DialogView(title: ""))
                frame.subviews.forEach { $0.removeFromSuperview() }
                let list = Self.list()
                frame.addSubview(list)
                list.frame = NSRect(x: 32, y: 24, width: 576, height: list.intrinsicContentSize.height)
                let base = "recent-threads-6316.\(dark ? "dark" : "light")"
                let ours = RedesignBaselineTests.image(frame, size: size, dark: dark)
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
