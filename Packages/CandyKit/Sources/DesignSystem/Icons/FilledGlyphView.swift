import AppKit

/// T3's `FilledGlyphIcon` (6316 web/components/Icons.tsx:590-700): a shape filled and stroked 2 wide in the current
/// color, a mark knocked out of it with a 2.5 wide round stroke, and an accent stroked beside it, on a 24 viewBox.
public enum FilledGlyph: String, Sendable, CaseIterable {
    case circleCheck, circleAlert, circleHelp, shieldAlert, userAlert, user, alarmClock

    struct Parts {
        var shapes: [IconShape]
        var glyph: String?
        var accent: String?
    }

    private static let disc = IconShape.circle(cx: 12, cy: 12, r: 10)

    var parts: Parts {
        switch self {
        case .circleCheck: Parts(shapes: [Self.disc], glyph: "m7.5 12 3 3 6-6")
        case .circleAlert: Parts(shapes: [Self.disc], glyph: "M12 7v5.5M12 16.5h.01")
        case .circleHelp: Parts(shapes: [Self.disc], glyph: "M9.1 9a3 3 0 0 1 5.82 1c0 2-2.91 3-2.91 3M12 17h.01")
        case .shieldAlert:
            Parts(shapes: [.path(d: "M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z")],
                  glyph: "M12 8v4M12 16h.01")
        case .userAlert:
            Parts(shapes: [.circle(cx: 10, cy: 8, r: 4), .path(d: "M2 21a8 8 0 0 1 12-6.9V21z")], accent: "M20 13v4.5M20 21h.01")
        case .user: Parts(shapes: [.circle(cx: 12, cy: 8, r: 4), .path(d: "M4 21a8 8 0 0 1 16 0z")])
        case .alarmClock: Parts(shapes: [.circle(cx: 12, cy: 13, r: 8)], glyph: "M12 9.5V13l2.25 2", accent: "M5 3 2 6m20 0-3-3")
        }
    }

    static func path(_ shape: IconShape) -> CGPath? {
        switch shape {
        case .circle(let cx, let cy, let r): CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r), transform: nil)
        case .path(let d): try? SVGPath.parse(d)
        default: nil
        }
    }

    /// Draws the glyph into `rect` of a y-down context in `color`.
    public func draw(in ctx: CGContext, rect: CGRect, color: CGColor) {
        let parts = parts
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / 24, y: rect.height / 24)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2)
        for shape in parts.shapes {
            guard let p = Self.path(shape) else { continue }
            ctx.addPath(p)
            ctx.drawPath(using: .fillStroke)
        }
        if let glyph = parts.glyph, let p = try? SVGPath.parse(glyph) {
            ctx.setBlendMode(.clear)
            ctx.setLineWidth(2.5)
            ctx.addPath(p)
            ctx.strokePath()
            ctx.setBlendMode(.normal)
        }
        ctx.endTransparencyLayer()
        if let accent = parts.accent, let p = try? SVGPath.parse(accent) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(2)
            ctx.addPath(p)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// A `FilledGlyph` at the view's size, in a themed color.
public final class FilledGlyphView: DSView {
    public var glyph: FilledGlyph { didSet { if glyph != oldValue { needsDisplay = true } } }
    public var color: NSColor { didSet { needsDisplay = true } }

    public init(_ glyph: FilledGlyph, color: NSColor) {
        self.glyph = glyph
        self.color = color
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override var wantsUpdateLayer: Bool { false }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        glyph.draw(in: ctx, rect: bounds, color: color.cgColor(in: self))
    }
}
