import AppKit
import DesignSystem

/// previewMiniPlayerLayout.ts:325-392. Corners project motion onto the aspect diagonal.
@MainActor
enum BrowserMiniPlayerResizeDirection: CaseIterable {
    case north, south, east, west, northEast, northWest, southEast, southWest
    var west: Bool { self == .west || self == .northWest || self == .southWest }
    var east: Bool { self == .east || self == .northEast || self == .southEast }
    var north: Bool { self == .north || self == .northEast || self == .northWest }
    var south: Bool { self == .south || self == .southEast || self == .southWest }
    func resized(_ start: CGRect, delta: CGPoint, container: CGSize) -> CGRect {
        guard start.width > 0, start.height > 0 else { return start }
        // A player already under the minimum does not grow on an inward drag (#26027).
        return PreviewMiniPlayerLayout.resize(start: start, direction: .init(north: north, south: south, east: east, west: west),
                                              delta: delta, source: start.size, container: container)
    }
}

final class BrowserMiniPlayerResizeView: DSView {
    let direction: BrowserMiniPlayerResizeDirection
    var onResize: ((CGRect) -> Void)?
    private var start = CGPoint.zero
    private var startFrame = CGRect.zero
    init(direction: BrowserMiniPlayerResizeDirection) { self.direction = direction; super.init(frame: .zero) }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: direction == .east || direction == .west ? .resizeLeftRight : direction == .north || direction == .south ? .resizeUpDown : .crosshair)
    }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow; startFrame = superview?.frame ?? .zero }
    override func mouseDragged(with event: NSEvent) {
        guard let parent = superview?.superview else { return }
        onResize?(direction.resized(startFrame, delta: CGPoint(x: event.locationInWindow.x - start.x, y: start.y - event.locationInWindow.y), container: parent.bounds.size))
    }
}
