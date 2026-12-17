import AppKit
import Testing
import DesignSystem
@testable import Features

/// macOS 27's AppKit hands a mouse event a view doesn't take to the sibling drawn behind it, so a click on the empty
/// part of the thread header opened or closed the work row scrolled under it. `DSView` sends it up to its superview instead.
@MainActor
struct HeaderClickTests {
    private final class Recorder: NSView {
        var heard: [String] = []
        override func mouseDown(with event: NSEvent) { heard.append("down") }
        override func mouseDragged(with event: NSEvent) { heard.append("dragged") }
        override func mouseUp(with event: NSEvent) { heard.append("up") }
        override func rightMouseDown(with event: NSEvent) { heard.append("rightDown") }
        override func rightMouseUp(with event: NSEvent) { heard.append("rightUp") }
        override func otherMouseDown(with event: NSEvent) { heard.append("otherDown") }
        override func otherMouseUp(with event: NSEvent) { heard.append("otherUp") }
    }

    private func heard(front: NSView) throws -> (behind: [String], parent: [String]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let parent = Recorder(frame: NSRect(x: 0, y: 0, width: 200, height: 100)), behind = Recorder(frame: parent.bounds)
        window.contentView = parent
        front.frame = parent.bounds
        parent.addSubview(behind)
        parent.addSubview(front)
        for (type, send) in [(NSEvent.EventType.leftMouseDown, front.mouseDown), (.leftMouseDragged, front.mouseDragged), (.leftMouseUp, front.mouseUp),
                             (.rightMouseDown, front.rightMouseDown), (.rightMouseUp, front.rightMouseUp),
                             (.otherMouseDown, front.otherMouseDown), (.otherMouseUp, front.otherMouseUp)] as [(NSEvent.EventType, (NSEvent) -> Void)] {
            send(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        return (behind.heard, parent.heard)
    }

    @Test func anOverlayKeepsItsClicksFromWhatLiesBehind() throws {
        let (behind, parent) = try heard(front: DSView())
        #expect(behind.isEmpty)
        #expect(parent == ["down", "dragged", "up", "rightDown", "rightUp", "otherDown", "otherUp"])
        #expect(try heard(front: ThreadHeaderView()).behind.isEmpty)
    }
}
