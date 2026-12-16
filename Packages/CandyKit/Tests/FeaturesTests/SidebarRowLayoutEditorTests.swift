import AppKit
import Foundation
import Testing
import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// Settings > Appearance > Sidebar thread rows (6316 web/components/settings/SidebarRowLayoutRow.tsx). With
/// CANDY_ROWS_SHOTS set to a folder, renders the dialog light and dark there to look at.
@MainActor
@Suite(.serialized) struct SidebarRowLayoutEditorTests {
    typealias E = SidebarRowLayoutEditor

    static func context(_ stored: StoredSidebarRowLayout = [:]) -> (SettingsPageContext, () -> [[String: JSONValue]]) {
        let c = SettingsPageContext()
        var client = ClientSettings.defaults
        client.apply(["sidebarRowLayout": SidebarRowLayouts.json(stored)])
        c.client = client
        var writes: [[String: JSONValue]] = []
        c.writeClient = { [weak c] patch in
            writes.append(patch)
            guard let c else { return }
            var next = c.client
            next.apply(patch)
            c.client = next
            c.didChange()
        }
        return (c, { writes })
    }

    @Test func arrowKeysMoveWithinALineAndBetweenLines() {
        let d = SidebarRowLayouts.default
        #expect(E.keyTarget(d, key: "projectName", direction: .left) == E.Target(line: .top, index: 0))
        #expect(E.keyTarget(d, key: "projectIcon", direction: .left) == nil)
        #expect(E.keyTarget(d, key: "time", direction: .right) == nil)
        #expect(E.keyTarget(d, key: "projectName", direction: .down) == E.Target(line: .middle, index: 1))
        #expect(E.keyTarget(d, key: "projectIcon", direction: .up) == nil)
        // The title never goes to Hidden.
        #expect(E.keyTarget(SidebarRowLayouts.move(d, key: "title", to: .bottom, at: 0), key: "title", direction: .down) == nil)
        #expect(E.keyTarget(d, key: "agents", direction: .down) == E.Target(line: .hidden, index: 1))
    }

    @Test func aDropLandsBeforeTheFirstItemPastThePointer() {
        let lines: [(line: SidebarRowLine, rect: CGRect)] = [(.top, CGRect(x: 0, y: 0, width: 400, height: 44)),
                                                             (.hidden, CGRect(x: 0, y: 50, width: 400, height: 44))]
        let items: [(key: String, line: SidebarRowLine, rect: CGRect)] = [
            ("a", .top, CGRect(x: 80, y: 8, width: 60, height: 28)), ("b", .top, CGRect(x: 146, y: 8, width: 60, height: 28)),
            ("c", .top, CGRect(x: 212, y: 8, width: 60, height: 28)),
        ]
        #expect(E.target(lines: lines, items: items, key: "a", id: .time, point: CGPoint(x: 190, y: 20)) == E.Target(line: .top, index: 1))
        #expect(E.target(lines: lines, items: items, key: "c", id: .time, point: CGPoint(x: 10, y: 20)) == E.Target(line: .top, index: 0))
        #expect(E.target(lines: lines, items: items, key: "a", id: .time, point: CGPoint(x: 10, y: 70)) == E.Target(line: .hidden, index: 0))
        #expect(E.target(lines: lines, items: items, key: "a", id: .title, point: CGPoint(x: 10, y: 70)) == nil)
        #expect(E.target(lines: lines, items: items, key: "a", id: .time, point: CGPoint(x: 10, y: 200)) == nil)
    }

    @Test func savesEmptyForTheDefaultAndStampsNoOlderThanAnAgentSet() {
        var client = ClientSettings.defaults
        client.apply(["sidebarRowLayoutSetAt": .string("2999-01-01T00:00:00.000Z")])
        let patch = E.patch(SidebarRowLayouts.default, client)
        #expect(patch["sidebarRowLayout"] == .object([:]))
        #expect(patch["sidebarRowLayoutSetAt"] == .string("2999-01-01T00:00:00.000Z"))
        let moved = E.patch(SidebarRowLayouts.hiding(SidebarRowLayouts.default, .agents), .defaults)
        #expect(SidebarRowLayouts.stored(moved["sidebarRowLayout"])["hidden"] == ["branch:wide", "agents"])
        #expect(moved["sidebarRowLayoutSetAt"]?.stringValue?.hasPrefix("20") == true)
    }

    @Test func keyboardMovesSaveAnnounceAndKeepFocus() throws {
        let (context, writes) = Self.context()
        let dialog = E.make(context: context)
        let editor = try #require(dialog.panelContent.first as? E.EditorView)
        editor.move("projectName", .down)
        #expect(writes().count == 1)
        #expect(E.layout(context.client).middle.map(\.id) == [.title, .projectName])
        #expect(editor.announcement == "Project name moved to Middle, position 2 of 2.")
        // A spacer moved to Hidden is removed.
        editor.move("spacer-1", .down)
        #expect(editor.announcement == "Removed Spacer.")
        #expect(E.layout(context.client).bottom.filter { $0.id == .spacer }.isEmpty)
        // The lanes follow the saved layout.
        #expect(editor.lanes.first { $0.line == .middle }?.chips.map(\.token.id) == [.title, .projectName])
    }

    @Test func theRowStaysAwayUnderRedesign() {
        #expect(SettingsSearch.hiddenUnderRedesign.contains("sidebar-row-layout"))
        #expect(SettingsSearch.item("sidebar-row-layout")?.title == "Sidebar thread rows")
        let previous = ThemeRuntime.input
        defer { ThemeRuntime.apply(previous) }
        let page = AppearanceSettingsView(context: SettingsPageContext())
        #expect(page.anchor("sidebar-row-layout") != nil)
        var dither = previous
        dither.ditherLight = true; dither.ditherDark = true
        ThemeRuntime.apply(dither)
        let redesign = AppearanceSettingsView(context: SettingsPageContext())
        #expect(redesign.anchor("sidebar-row-layout") == nil)
    }

    @Test func previewDrawsEverySampleWithTheLayout() {
        let compact = SidebarRowLayouts.resolve(["top": ["projectIcon", "title", "time"], "middle": [],
                                                 "bottom": ["environment:compact", "branch:compact", "spacer", "pullRequest", "agents"]])
        let rows = E.previewRows(compact, several: true, selected: nil)
        #expect(rows.count == E.samples.count)
        #expect(rows.allSatisfy { $0.cardLines?.titleLine == .top })
        #expect(rows.filter { $0.environmentLabel == "Studio Mac" }.count == 3)
        #expect(E.previewRows(compact, several: false, selected: nil).allSatisfy { $0.environmentLabel == "This Mac" })
    }

    @Test func rendersTheDialogToLookAt() throws {
        guard let dir = ProcessInfo.processInfo.environment["CANDY_ROWS_SHOTS"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (name, stored) in [("default", StoredSidebarRowLayout()),
                               ("edited", ["top": ["projectIcon", "title:wrap", "time"], "middle": [],
                                           "bottom": ["environment:compact", "spacer", "branch:wide", "spacer", "pullRequest", "agents"],
                                           "hidden": ["projectName", "terminals", "subagents", "issues"], "keep": ["middle", "bottom"]])] {
            for dark in [false, true] {
                let (context, _) = Self.context(stored)
                let dialog = E.make(context: context)
                let width: CGFloat = 768
                dialog.frame = NSRect(x: 0, y: 0, width: width, height: 100)
                let height = dialog.height(forWidth: width)
                let image = Snapshot.image(of: dialog, size: NSSize(width: width, height: height), scale: 2, dark: dark)
                try Snapshot.writePNG(image, to: out.appendingPathComponent("dialog-\(name).\(dark ? "dark" : "light").png"))
            }
        }
    }
}
