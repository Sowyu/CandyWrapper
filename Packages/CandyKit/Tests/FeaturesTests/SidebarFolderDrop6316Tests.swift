import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// Item 4 of the second sidebar batch: a thread dragged over another project's folder lights the header (6316
/// Sidebar.tsx:2037-2135, #53170), and the folder's new thread button is a plus (#44842). Redesign compares with
/// `design/redesign-baseline` (record with CANDY_RECORD_REDESIGN_BASELINE=1); CANDY_SIDEBAR2_SHOTS keeps the default look.
@MainActor
@Suite(.serialized) struct SidebarFolderDrop6316Tests {
    static func header(dropTarget: Bool, hovered: Bool) -> NSView {
        let frame = FrameView()
        let row = SidebarProjectHeaderRowView()
        var model = SidebarProjectHeaderModel(key: "g1", label: "zen-browser", projectTitle: "zen-browser", count: 4, expanded: true)
        model.folder = true
        row.configure(.projectHeader(model))
        if hovered { var s = row.state; s.hovered = true; row.previewState(s) }
        row.isFileDragOver = dropTarget
        frame.row = row
        frame.addSubview(row)
        return frame
    }

    final class FrameView: DSView {
        var row: NSView?
        override func updateLayer() { layer?.backgroundColor = SB.c(\.sidebar).cgColor(in: self) }
        override func layout() { super.layout(); row?.frame = NSRect(x: 8, y: 8, width: bounds.width - 16, height: 32) }
    }

    @Test func dropTargetDrawsTheRing() {
        let row = SidebarProjectHeaderRowView()
        var model = SidebarProjectHeaderModel(key: "g1", label: "zen-browser", projectTitle: "zen-browser", count: 4, expanded: true)
        model.folder = true
        row.configure(.projectHeader(model))
        row.isFileDragOver = true
        #expect(row.layer?.borderWidth == 1)
        row.isFileDragOver = false
        #expect(row.layer?.borderWidth == 0)
    }

    /// The group heading's Edit group and Ungroup threads line up with the other items (SidebarThreadGroup.tsx:560-567).
    @Test func groupMenuItemsHaveIcons() {
        #expect(ThemedItemContextMenu.icons["edit-group"] == .pencil)
        #expect(ThemedItemContextMenu.icons["ungroup"] == .ungroup)
        #expect(IconName.ungroup.lucideName == "ungroup")
    }

    @Test func renders() throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input
        let motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); FontRuntime.apply(fonts); Motion.reducedOverride = motion; NSApp?.appearance = appearance }
        Motion.reducedOverride = true
        let env = ProcessInfo.processInfo.environment
        let record = env["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        let shots = env["CANDY_SIDEBAR2_SHOTS"].map { URL(fileURLWithPath: $0) }
        let size = NSSize(width: 280, height: 48)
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
                for (name, view) in [("folder-drop-target", Self.header(dropTarget: true, hovered: false)),
                                     ("folder-header-hover", Self.header(dropTarget: false, hovered: true))] {
                    let base = "\(name).\(dark ? "dark" : "light")"
                    let ours = RedesignBaselineTests.image(view, size: size, dark: dark)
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
}
