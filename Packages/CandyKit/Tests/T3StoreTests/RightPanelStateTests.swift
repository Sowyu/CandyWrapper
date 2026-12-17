import Foundation
import Testing
@testable import T3Store

/// The right panel's tab store and the closed tab stack against rightPanelStore.ts and
/// closedViewStore.ts behavior.
struct RightPanelStateTests {
    /// rightPanelStore.test.ts at 6347, "reuses a file preview while preserving files opened permanently" (#49834).
    @Test func previewFileTabIsReusedUntilKept() throws {
        var s = RightPanelState()
        s.open(.files)
        s.openFile("src/index.ts", preview: true)
        s.openFile("README.md", preview: true)
        #expect(s.surfaces.map(\.id) == ["file:README.md"])
        s.openFile("README.md")
        s.openFile("src/app.ts", preview: true)
        s.openFile("README.md", preview: true)
        s.openFile("package.json", preview: true)
        #expect(s.surfaces.map(\.id) == ["file:README.md", "file:package.json"])
        #expect(s.activeSurfaceId == "file:package.json" && s.isPreviewFile("file:package.json") && !s.isPreviewFile("file:README.md"))
        s.keepFile("file:package.json")
        #expect(!s.isPreviewFile("file:package.json"))
        s.openFile("src/other.ts", preview: true)
        #expect(s.surfaces.map(\.id) == ["file:README.md", "file:package.json", "file:src/other.ts"])
        let decoded = try JSONDecoder().decode(RightPanelState.self, from: JSONEncoder().encode(s))
        #expect(decoded.isPreviewFile("file:src/other.ts"))
        // A moved preview tab is kept.
        s.move("file:src/other.ts", to: 0)
        #expect(!s.isPreviewFile("file:src/other.ts"))
    }

    @Test func openFileReplacesExplorerAndCountsReveals() {
        var s = RightPanelState()
        s.open(.files)
        #expect(s.isOpen && s.activeSurfaceId == "files")
        s.openFile("src/a.ts", line: 0)
        #expect(s.surfaces == [.file(path: "src/a.ts", revealLine: 1, revealRequestId: 1)])
        s.open(.diff)
        s.openFile("src/a.ts/", line: 12)
        // Same tab, same place, one more reveal.
        #expect(s.surfaces.first == .file(path: "src/a.ts", revealLine: 12, revealRequestId: 2))
        #expect(s.activeSurfaceId == "file:src/a.ts")
        s.openFile(".")
        #expect(s.activeSurfaceId == "files")
    }

    @Test func closeActivatesNeighborAndClosesPanelWithLastTab() {
        var s = RightPanelState()
        s.open(.diff); s.openFile("a"); s.openFile("b")
        s.activate("file:a")
        #expect(s.close("file:a") == [.file(path: "a", revealLine: nil, revealRequestId: 1)])
        #expect(s.activeSurfaceId == "file:b")
        s.close("file:b")
        #expect(s.activeSurfaceId == "diff" && s.isOpen)
        s.close("diff")
        #expect(!s.isOpen && s.activeSurfaceId == nil && s.isEmpty)
    }

    /// #43946: selected tabs close and move together.
    @Test func selectedTabsCloseAndMoveTogether() {
        var s = RightPanelState()
        s.open(.diff); s.openFile("a"); s.openFile("b"); s.openFile("c"); s.openFile("d")
        s.move(["file:a", "file:b"], to: "file:d")
        #expect(s.surfaces.map(\.id) == ["diff", "file:c", "file:d", "file:a", "file:b"])
        s.move(["file:a", "file:b"], to: "diff")
        #expect(s.surfaces.map(\.id) == ["file:a", "file:b", "diff", "file:c", "file:d"])
        s.move(["file:a"], to: "file:a")
        #expect(s.surfaces.map(\.id) == ["file:a", "file:b", "diff", "file:c", "file:d"])
        s.activate("file:b")
        #expect(s.close(["file:b", "diff"]).map(\.id) == ["diff", "file:b"])
        #expect(s.activeSurfaceId == "file:c")
        s.activate("file:d")
        s.close(["file:c", "file:d"])
        #expect(s.activeSurfaceId == "file:a" && s.isOpen)
        s.close(["file:a"])
        #expect(!s.isOpen && s.activeSurfaceId == nil)
    }

    @Test func closeOthersAndToRightRememberActiveLast() {
        var s = RightPanelState()
        s.open(.diff); s.openFile("a"); s.openFile("b"); s.openFile("c")
        s.activate("file:b")
        let right = s.closeToRight("file:a")
        #expect(right.map(\.id) == ["file:c", "file:b"])
        #expect(s.activeSurfaceId == "file:a")
        let others = s.closeOthers("diff")
        #expect(others.map(\.id) == ["file:a"])
        #expect(s.surfaces == [.diff])
        #expect(s.closeAll().map(\.id) == ["diff"])
    }

    @Test func toggleClosesWhenShowingKind() {
        var s = RightPanelState()
        s.toggle(.diff)
        #expect(s.isOpen && s.active == .diff)
        s.toggle(.diff)
        #expect(!s.isOpen && s.surfaces == [.diff])
        s.toggle(.files)
        #expect(s.isOpen && s.active == .files)
    }

    @Test func closedTabsDedupeCapAndSkipOpen() {
        var c = ClosedPanelTabs()
        for i in 0..<25 { c.remember(.file(path: "f\(i)", revealLine: nil, revealRequestId: 1), threadKey: "t") }
        c.remember(.file(path: "f24", revealLine: 3, revealRequestId: 2), threadKey: "t")
        #expect(c.entries.count == 20)
        #expect(c.entries[0].surface == .file(path: "f24", revealLine: 3, revealRequestId: 2))
        c.remember(.diff, threadKey: "gone")
        var open = RightPanelState()
        open.openFile("f24")
        let next = c.popNext(threadExists: { $0 == "t" }, panel: { _ in open })
        // The deleted thread's entry and the already open tab are dropped.
        #expect(next?.surface.id == "file:f23")
        var restored = RightPanelState()
        ClosedPanelTabs.restore(next!.surface, into: &restored)
        #expect(restored.active?.filePath == "f23")
    }

    @Test func codableRoundTrip() throws {
        var s = RightPanelState()
        s.open(.diff); s.openFile("x/y.md", line: 4)
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(RightPanelState.self, from: data) == s)
    }

    /// 6347 rightPanelStore.test.ts "drops panel terminals the server stopped listing, even behind another tab" (#48802).
    @Test func terminalsClosedElsewhereLeaveThePanel() {
        var s = RightPanelState()
        s.openTerminal("term-1")
        s.splitTerminal("terminal:term-1", terminalId: "term-2", direction: .horizontal)
        s.openTerminal("term-3")
        s.openTerminal("term-4")
        s.open(.diff)
        // The first listing is a baseline; term-4 is not listed yet, as right after this client opens it.
        var seen = s.reconcileTerminals(listed: ["term-1", "term-2", "term-3"], previous: [])
        #expect(seen == ["term-1", "term-2", "term-3"])
        #expect(s.surfaces.map(\.id) == ["terminal:term-1", "terminal:term-3", "terminal:term-4", "diff"])
        // term-2 and term-3 closed elsewhere while Diff shows; term-4, never listed, stays.
        seen = s.reconcileTerminals(listed: ["term-1", "term-4"], previous: seen)
        #expect(seen == ["term-1", "term-4"])
        #expect(s.surfaces.map(\.id) == ["terminal:term-1", "terminal:term-4", "diff"])
        #expect(s.surfaces.first?.terminal?.terminalIds == ["term-1"])
        #expect(s.activeSurfaceId == "diff")
    }
}
