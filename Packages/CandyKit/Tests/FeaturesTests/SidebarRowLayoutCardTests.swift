import AppKit
import Foundation
import Testing
import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// The default themes' card drawn from Appearance's row layout (6316 SidebarThreadRow.tsx:1640-1840, 2140-2322).
/// With CANDY_ROWS_SHOTS set to a folder, renders three layouts light and dark there to look at.
@MainActor
@Suite(.serialized) struct SidebarRowLayoutCardTests {
    typealias L = SidebarCardLineLayout

    @Test func textSharesTheLineUpToItsWidthAndSpacersTakeTheRest() {
        // icon, name, spacer, badge: the spacer cancels its gap, the badge ends the line.
        let f = L.place([.fixed(16), .text(natural: 40, min: 0), .spacer, .fixed(20)], from: 0, to: 200)
        #expect(f[0].x == 0 && f[0].width == 16)
        #expect(f[1].x == 22 && f[1].width == 40)
        #expect(f[2].x == 62)
        #expect(f[3].x == 180 && f[3].width == 20)
        // Two long texts split the free space evenly.
        let even = L.place([.text(natural: 500, min: 0), .text(natural: 500, min: 0)], from: 0, to: 206)
        #expect(even[0].width == 100 && even[1].x == 106 && even[1].width == 100)
        // A short text gives back what it doesn't need.
        let short = L.place([.text(natural: 30, min: 0), .text(natural: 500, min: 0)], from: 0, to: 206)
        #expect(short[0].width == 30 && short[1].width == 170)
        // A stretched title takes the line beside a provider, which ends it.
        let title = L.place([.stretch(min: 48), .fixed(14)], from: 10, to: 246)
        #expect(title[0].width == 216 && title[1].x == 232)
        // A crowded line keeps the title's 48 and clips what runs past the end.
        let crowded = L.place([.stretch(min: 48), .fixed(100)], from: 0, to: 100)
        #expect(crowded[0].width == 48 && crowded[1].width == 46)
    }

    @Test func cardHeightFollowsTheLines() {
        let d = SidebarCardLines.default
        #expect(d.height == 82 && d.timeInSlot && d.statusInSlot && d.titleStretches)
        #expect(d.top.map(\.id) == [.projectIcon, .projectName, .spacer])
        // Nothing for the meta line: it folds and the provider joins the title, 64 like today's card.
        let bare = SidebarCardLines.resolve(SidebarRowLayouts.default) { $0.id == .title || $0.id == .time || $0.id == .agents }
        #expect(bare.height == 64 && bare.bottom == nil && bare.middle?.map(\.id) == [.title, .agents])
        // Same height keeps it.
        let kept = SidebarCardLines.resolve(SidebarRowLayouts.setSameHeight(SidebarRowLayouts.default, true)) { $0.id == .title }
        #expect(kept.height == 82)
        // A wrapping title reserves its second line; the title on the bottom line makes it 20 tall.
        let wrap = SidebarCardLines.resolve(SidebarRowLayouts.resolve(Self.with("middle", ["title:wrap"]))) { _ in true }
        #expect(wrap.height == 102 && wrap.titleWraps)
        let bottom = SidebarCardLines.resolve(SidebarRowLayouts.resolve(["top": ["projectIcon", "projectName", "spacer", "time"],
                                                                          "middle": ["environment"], "bottom": ["title", "agents"]])) { _ in true }
        #expect(bottom.height == 86 && bottom.titleLine == .bottom)
        // A time off the top line leaves the slot without it; a hidden time leaves the status there.
        let inline = SidebarCardLines.resolve(SidebarRowLayouts.resolve(Self.with("top", ["projectIcon", "time", "projectName"]))) { _ in true }
        #expect(!inline.timeInSlot && !inline.statusInSlot)
        let hidden = SidebarCardLines.resolve(SidebarRowLayouts.resolve(Self.with("top", ["projectIcon", "projectName"])
            .merging(["hidden": ["branch", "time"]]) { $1 })) { _ in true }
        #expect(!hidden.timeInSlot && hidden.statusInSlot)
    }

    @Test func fitGrowsAWrappedTitleOnlyWhenItNeedsTheLine() {
        let fit = SidebarRowLayouts.resolve(Self.with("middle", ["title:wrap"]))
        #expect(SidebarCardLines.titleGrows(fit))
        let one = SidebarCardLines.resolve(fit, titleFitsOneLine: true) { _ in true }
        #expect(one.height == 82 && !one.titleWraps)
        #expect(SidebarCardLines.resolve(fit, titleFitsOneLine: false) { _ in true }.height == 102)
        // Same height and the top line always reserve it.
        #expect(!SidebarCardLines.titleGrows(SidebarRowLayouts.setSameHeight(fit, true)))
        // Drafts take a card with every item, the title on one line, at least 64.
        #expect(SidebarDraftRowModel.height(fit) == 82 && SidebarDraftRowModel.height(SidebarRowLayouts.default) == 82)
        let rows = SidebarRowLayoutEditor.previewRows(fit, several: false, selected: nil, cardWidth: 248)
        let short = rows.first { $0.title == "Rename the settings sections" }, long = rows.first { $0.title.hasPrefix("Find out why") }
        #expect(short?.cardLines?.height == 82 && long?.cardLines?.height == 102)
    }

    @Test func folderRowsJoinTheOtherLinesUnderTheTitle() {
        let all: (SidebarRowToken) -> Bool = { _ in true }
        // Default: nothing beside the title, one line of the bottom items; an outline row ends it with PR and agents.
        let folder = SidebarCardLines.folder(SidebarRowLayouts.default, outline: false, hasContent: all)
        #expect(folder.titleLine.isEmpty)
        #expect(folder.meta?.map(\.id) == [.environment, .spacer, .terminals, .subagents, .pullRequest, .issues, .agents])
        let outline = SidebarCardLines.folder(SidebarRowLayouts.default, outline: true, hasContent: all)
        #expect(outline.meta?.map(\.id) == [.environment, .spacer, .terminals, .subagents, .issues, .pullRequest, .agents])
        // Nothing to show: a folder row folds the line and its agents join the title; an outline row keeps it.
        let bare = SidebarCardLines.folder(SidebarRowLayouts.default, outline: false) { $0.id == .agents }
        #expect(bare.meta == nil && bare.titleLine.map(\.id) == [.agents])
        #expect(SidebarCardLines.folder(SidebarRowLayouts.default, outline: true) { $0.id == .agents }.meta != nil)
        // The title's line keeps its other items.
        let beside = SidebarCardLines.folder(SidebarRowLayouts.resolve(Self.with("middle", ["title", "branch:compact"])),
                                             outline: false, hasContent: all)
        #expect(beside.titleLine.map(\.id) == [.branch])
        // Randomize draws one mix per seed.
        let a = SidebarRowLayoutEditor.randomSamples(seed: 7).map(\.title), b = SidebarRowLayoutEditor.randomSamples(seed: 7).map(\.title)
        #expect(a == b && Set(a).count == 8)
    }

    static func with(_ line: String, _ items: [String]) -> StoredSidebarRowLayout {
        var layout = SidebarRowLayouts.defaultStored; layout[line] = items; return layout
    }

    /// The default layout, everything on two lines with icons only, and a wrapping title over the branch.
    static let layouts: [(String, StoredSidebarRowLayout)] = [
        ("default", [:]),
        ("compact", ["top": ["projectIcon", "title", "time"], "middle": [],
                     "bottom": ["environment:compact", "branch:compact", "spacer", "subagents", "pullRequest", "agents"],
                     "hidden": ["projectName", "terminals", "issues"]]),
        ("wrap", ["top": ["projectIcon", "projectName", "spacer", "subagents", "time"], "middle": ["title:wrap"],
                  "bottom": ["branch:wide", "spacer", "pullRequest", "agents"], "hidden": ["environment", "terminals", "issues"],
                  "keep": ["middle", "bottom"]]),
    ]

    static func content(_ stored: StoredSidebarRowLayout, dark: Bool) -> SidebarContentView {
        let content = SidebarContentView()
        content.hideWorkingShelf()
        content.now = { SidebarPreview.referenceNow }
        var state = SidebarListState()
        state.rowLayout = SidebarRowLayouts.resolve(stored)
        content.state = state
        content.setSnapshot(SidebarPreview.snapshot(projects: [SidebarPreview.project("p1", "candy-wrapper")], threads: [
            SidebarPreview.thread("a", "Port the sidebar row layout editor from the nightly", project: "p1", kind: .working, minutesAgo: 3,
                                  extra: ["branch": "t3code/rows-6316", "worktreePath": "/Users/demo/.t3/worktrees/rows", "runningSubagentCount": 2]),
            SidebarPreview.thread("b", "Fix the composer", project: "p1", kind: .done, minutesAgo: 20, extra: ["branch": "main"]),
            SidebarPreview.thread("c", "Plain thread", project: "p1", kind: .read, minutesAgo: 90),
        ]), animated: false)
        return content
    }

    @Test func rowsTakeTheLayoutsHeightsAndShowItsItems() throws {
        let content = Self.content(Self.layouts[2].1, dark: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 256, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        content.frame = NSRect(x: 0, y: 0, width: 256, height: 600)
        content.layoutSubtreeIfNeeded()
        content.list.layoutSubtreeIfNeeded()
        let card = try #require(content.list.rowView("thread:a") as? SidebarCardRowView)
        card.layoutSubtreeIfNeeded()
        // Same height with a wrapping title: 4 + 16 + 20 + 24 + 18 + 20.
        #expect(card.frame.height == 102)
        let plain = try #require(content.list.rowView("thread:c") as? SidebarCardRowView)
        #expect(plain.frame.height == 102)
        let labels = card.subviews.compactMap { $0 as? LabelView }.filter { !$0.isHidden }.map(\.text)
        #expect(labels.contains("t3code/rows-6316"))
        #expect(labels.contains("2"))
        #expect(card.subviews.contains { ($0 as? TextBlockView)?.isHidden == false })
        // Each icon answers with its own tooltip, not the provider's.
        let tips = card.layoutTooltips.keys.map { card.view(card, stringForToolTip: $0, point: .zero, userData: nil) }
        #expect(Set(tips) == ["Worktree (t3code/rows-6316)", "2 subagents running"])
        // Redesign keeps its own rows: the layout changes nothing there.
        var dither = SidebarListState()
        dither.dither = true
        dither.rowLayout = SidebarRowLayouts.resolve(Self.layouts[2].1)
        let model = SidebarListBuilder.rowModel(SidebarThread(SidebarPreview.snapshot(projects: [], threads: [
            SidebarPreview.thread("d", "Dither", project: "p1", kind: .read, minutesAgo: 5)]).threads[0]),
            section: .active, project: nil, group: nil, state: dither, nowMs: 0)
        #expect(model.cardLines == nil)
    }

    @Test func rendersLayoutsToLookAt() throws {
        guard let dir = ProcessInfo.processInfo.environment["CANDY_ROWS_SHOTS"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (name, stored) in Self.layouts {
            for dark in [false, true] {
                let container = SidebarContainerView()
                container.content = Self.content(stored, dark: dark)
                let image = Snapshot.image(of: container, size: NSSize(width: 256, height: 420), scale: 2, dark: dark)
                try Snapshot.writePNG(image, to: out.appendingPathComponent("card-\(name).\(dark ? "dark" : "light").png"))
            }
        }
    }
}
