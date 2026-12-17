import AppKit
import SwiftTerm
import Testing
@testable import Features

@MainActor
struct TerminalLifetimeTests {
    @Test func sharedGridClampsRenderingWithoutReportingItAsTheViewersSize() {
        let surface = TerminalSurfaceView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        var reports: [(Int, Int)] = []
        surface.onResize = { reports.append(($0, $1)) }
        surface.layoutSubtreeIfNeeded()
        let local = surface.grid
        #expect(local.cols > 40 && local.rows > 10)
        reports.removeAll()
        surface.setSharedGrid(cols: 40, rows: 10)
        #expect(surface.grid.cols == 40 && surface.grid.rows == 10)
        surface.resendSize()
        #expect(reports.last?.0 == local.cols && reports.last?.1 == local.rows)
        surface.setSharedGrid(cols: nil, rows: nil)
        #expect(surface.grid.cols == local.cols && surface.grid.rows == local.rows)
    }

    @Test func closingPaneReleasesViewAndBuffer() {
        let group = TerminalSplitGroupView()
        weak var surface: TerminalSurfaceView?
        weak var terminal: NSView?
        weak var buffer: AnyObject?
        autoreleasepool {
            let pane = TerminalSurfaceView()
            surface = pane
            terminal = pane.terminal
            buffer = pane.terminal.getTerminal()
            group.show([(id: "term-1", surface: pane)], direction: .horizontal, activeId: "term-1")
            pane.apply(.write(String(repeating: "terminal output\r\n", count: 500)))
            group.show([], direction: .horizontal, activeId: "")
        }
        #expect(surface == nil)
        #expect(terminal == nil)
        #expect(buffer == nil)
    }

    /// #53160: ⌘F finds in the terminal, starting at the newest match; closing drops the bar and the selection.
    @Test func findInTerminal() {
        let surface = TerminalSurfaceView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        surface.apply(.write("one foo\r\ntwo\r\nthree foo\r\n"))
        surface.layoutSubtreeIfNeeded()
        #expect(surface.findBar == nil)
        surface.showFind()
        let bar = surface.findBar
        #expect(bar != nil && bar?.superview === surface)
        #expect(bar?.input.placeholder == "Find in terminal")
        surface.changeFindQuery("foo")
        #expect(surface.terminal.searchMatchSummary("foo") == (2, 2))
        surface.stepFind(forward: false)
        #expect(surface.terminal.searchMatchSummary("foo") == (1, 2))
        surface.stepFind(forward: true)
        #expect(surface.terminal.searchMatchSummary("foo") == (2, 2))
        surface.showFind()
        #expect(surface.findBar === bar)
        surface.closeFind()
        #expect(surface.findBar == nil && bar?.superview == nil)
        #expect(surface.terminal.getSelection() == nil)
    }

    /// 6347 #57963: stepping reuses the scrollback's matches until output or a resize changes it.
    @Test func findReusesMatchesUntilOutputChanges() {
        let surface = TerminalSurfaceView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        surface.apply(.write(String(repeating: "line foo here\r\nplain line\r\n", count: 400)))
        surface.layoutSubtreeIfNeeded()
        surface.showFind()
        surface.changeFindQuery("foo")
        let total = surface.terminal.searchMatchSummary("foo").total
        let start = Date()
        for _ in 0..<40 { surface.stepFind(forward: false) }
        print("terminal find: 40 steps over \(total) matches took \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        #expect(surface.terminal.searchMatchSummary("foo") == (total - 40, total))
        surface.apply(.write("one more foo\r\n"))
        #expect(surface.terminal.searchMatchSummary("foo").total == total + 1)
        #expect(surface.terminal.searchMatchSummary("bar").total == 0)
    }

    /// 6347 #46703: Add to chat numbers only the selected rows that hold text.
    @Test func selectionLinesSkipBlankRows() {
        let surface = TerminalSurfaceView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        surface.apply(.write("top\r\n\r\nalpha\r\nbeta\r\n\r\nend"))
        surface.terminal.selection.setSelection(start: Position(col: 0, row: 1), end: Position(col: 0, row: 4))
        #expect(surface.selectionContext?.lineStart == 3)
        #expect(surface.selectionContext?.lineEnd == 4)
    }
}
