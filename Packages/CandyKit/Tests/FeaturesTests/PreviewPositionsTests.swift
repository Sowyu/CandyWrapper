import AppKit
import Testing
@testable import Features

/// previewPosition.ts and the "keeps their place across files and threads" cases of FilePreviewPanel.browser.test.tsx
/// at 6347 (#44374, #43254).
@MainActor
struct PreviewPositionsTests {
    func origin(_ surface: FileSurfaceView) -> CGFloat {
        func scroll(_ view: NSView) -> NSScrollView? {
            if let s = view as? NSScrollView { return s }
            for sub in view.subviews { if let s = scroll(sub) { return s } }
            return nil
        }
        return scroll(surface)?.contentView.bounds.minY ?? -1
    }

    func open(_ surface: FileSurfaceView, _ path: String, key: String, _ text: String) {
        surface.positionKey = key
        surface.show(path: path, revealLine: nil)
        surface.setContent(.text(text, truncated: false, byteLength: text.utf8.count, editable: false))
        surface.layoutSubtreeIfNeeded()
    }

    func scrollTo(_ surface: FileSurfaceView, _ y: CGFloat) {
        func find(_ view: NSView) -> NSScrollView? {
            if let s = view as? NSScrollView { return s }
            for sub in view.subviews { if let s = find(sub) { return s } }
            return nil
        }
        guard let scroll = find(surface) else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @Test func codeAndMarkdownKeepTheirPlacePerFileAndThread() {
        let surface = FileSurfaceView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        let code = (0..<2000).map { "let line\($0) = \($0)" }.joined(separator: "\n")
        let markdown = (0..<300).map { "## Part \($0)\n\nText for part \($0)." }.joined(separator: "\n\n")
        open(surface, "a.swift", key: "env\0t1\0/repo\0a.swift", code)
        scrollTo(surface, 3000)
        open(surface, "notes.md", key: "env\0t1\0/repo\0notes.md", markdown)
        #expect(origin(surface) == 0)
        scrollTo(surface, 1500)
        // The same file in another thread starts at the top.
        open(surface, "a.swift", key: "env\0t2\0/repo\0a.swift", code)
        #expect(origin(surface) == 0)
        open(surface, "a.swift", key: "env\0t1\0/repo\0a.swift", code)
        #expect(origin(surface) == 3000)
        open(surface, "notes.md", key: "env\0t1\0/repo\0notes.md", markdown)
        #expect(abs(origin(surface) - 1500) < 1)
    }

    @Test func memoryKeepsTheLastHundredFiles() {
        for i in 0..<(PreviewPositions.limit + 1) { PreviewPositions.set("test", "f\(i)", .origin(CGPoint(x: 0, y: CGFloat(i)))) }
        #expect(PreviewPositions.get("test", "f0") == nil)
        #expect(PreviewPositions.get("test", "f1") == .origin(CGPoint(x: 0, y: 1)))
        // Setting a file again makes it the newest.
        PreviewPositions.set("test", "f1", .origin(.zero))
        PreviewPositions.set("test", "new", .origin(.zero))
        #expect(PreviewPositions.get("test", "f1") != nil && PreviewPositions.get("test", "f2") == nil)
    }
}
