import AppKit
import DesignSystem
import ImageIO
import UniformTypeIdentifiers

/// Drawing on an image attachment (6316 chat/ImageAnnotationOverlay.tsx, lib/annotationStroke.ts; #44657 ee961f64c8,
/// arrows and text #45251 cd9cda589b, 38e18bde99). Marks live in the shown image's points, top down, and are painted
/// over the original pixels only when the user saves.
public enum ImageAnnotation {
    public enum Tool: String, CaseIterable, Sendable { case draw, arrow, text, erase }

    /// Colors are resolved sRGB colors, so a mark paints the same off the main thread.
    public struct Mark: Equatable, @unchecked Sendable {
        public enum Kind: Equatable {
            case draw([CGPoint])
            case arrow(CGPoint, CGPoint)
            /// A label's text and its top-left corner.
            case text(String, CGPoint)
        }
        public var kind: Kind
        public var color: NSColor
        public var width: CGFloat
        /// A label's outline (`labelColors`).
        public var outline: NSColor = .clear
    }

    /// `STROKE_SCREEN_WIDTH`, `LABEL_SCREEN_SIZE` (ImageAnnotationOverlay.tsx:88-89).
    public static let strokeWidth: CGFloat = 4
    public static let labelSize: CGFloat = 20

    /// `STROKE_COLORS`: the theme's primary, red, orange, green, white, black.
    @MainActor public static let swatches: [(label: String, color: NSColor)] = [
        ("Theme color", Themed.color(\.primary)),
        ("Red", NSColor(srgbRed: 0xef / 255, green: 0x44 / 255, blue: 0x44 / 255, alpha: 1)),
        ("Orange", NSColor(srgbRed: 0xf5 / 255, green: 0x9e / 255, blue: 0x0b / 255, alpha: 1)),
        ("Green", NSColor(srgbRed: 0x22 / 255, green: 0xc5 / 255, blue: 0x5e / 255, alpha: 1)),
        ("White", .white),
        ("Black", .black),
    ]

    /// `labelColors`: a light outline under black or the theme color, a dark one under the rest.
    static func labelOutline(swatch: Int) -> NSColor {
        swatch == 0 || swatch == 5 ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85) : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6)
    }

    /// A stroke through its points: quadratic curves to each midpoint, then a line to the last
    /// (`addStrokePoint`, `openStrokePath`, annotationStroke.ts:35-63).
    static func strokePath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in points.indices.dropFirst().dropLast() {
            let p = points[i], next = points[i + 1]
            path.addQuadCurve(to: CGPoint(x: (p.x + next.x) / 2, y: (p.y + next.y) / 2), control: p)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    /// `arrowPath` (ImageAnnotationOverlay.tsx:118-143): the shaft is cut at the image's edge, and the head is
    /// 4.5 widths long at most, at 1/7 of a turn each side. Nil for an arrow shorter than its width.
    static func arrowPath(_ from: CGPoint, _ to: CGPoint, width: CGFloat, image: CGSize) -> CGPath? {
        let dx = to.x - from.x, dy = to.y - from.y
        let fraction = min(1, dx == 0 ? 1 : ((dx > 0 ? image.width : 0) - from.x) / dx,
                           dy == 0 ? 1 : ((dy > 0 ? image.height : 0) - from.y) / dy)
        let length = hypot(dx, dy) * fraction
        guard length >= width else { return nil }
        let tip = CGPoint(x: from.x + dx * fraction, y: from.y + dy * fraction)
        let angle = atan2(dy, dx), head = min(width * 4.5, length * 0.65)
        func point(_ a: CGFloat) -> CGPoint { CGPoint(x: tip.x - head * cos(a), y: tip.y - head * sin(a)) }
        let path = CGMutablePath()
        path.move(to: from); path.addLine(to: tip)
        path.move(to: point(angle - .pi / 7)); path.addLine(to: tip); path.addLine(to: point(angle + .pi / 7))
        return path
    }

    static func labelAttributes(_ mark: Mark, outline: Bool) -> [NSAttributedString.Key: Any] {
        // The label is part of the user's image and is saved into it, so no theme changes its weight.
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: mark.width, weight: .semibold)] // redesign-weight-exempt: saved into the image
        if outline {
            // `labelOutlineWidth`: an SVG stroke size / 7 wide, drawn under the fill (`paint-order: stroke`). AppKit's
            // stroke width is in percent of the font size and also centers on the outline.
            attributes[.strokeColor] = mark.outline
            attributes[.strokeWidth] = 100 / 7.0
            attributes[.foregroundColor] = NSColor.clear
        } else {
            attributes[.foregroundColor] = mark.color
        }
        return attributes
    }

    /// Draws `marks` into the current context, which is flipped and in the shown image's points.
    static func draw(_ marks: [Mark], image: CGSize, in context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for mark in marks {
            switch mark.kind {
            case .text(let text, let origin):
                for outline in [true, false] {
                    NSAttributedString(string: text, attributes: labelAttributes(mark, outline: outline)).draw(at: origin)
                }
            case .draw, .arrow:
                guard let path = path(mark, image: image) else { continue }
                context.setStrokeColor(mark.color.cgColor)
                context.setLineWidth(mark.width)
                context.addPath(path)
                context.strokePath()
            }
        }
    }

    static func path(_ mark: Mark, image: CGSize) -> CGPath? {
        switch mark.kind {
        case .draw(let points): strokePath(points)
        case .arrow(let from, let to): arrowPath(from, to, width: mark.width, image: image)
        case .text: nil
        }
    }

    /// The mark Erase takes at `point`: the topmost whose stroke or label is under it.
    static func hit(_ marks: [Mark], at point: CGPoint, image: CGSize) -> Int? {
        marks.indices.reversed().first { i in
            let mark = marks[i]
            if case .text(let text, let origin) = mark.kind {
                let size = NSAttributedString(string: text, attributes: labelAttributes(mark, outline: false)).size()
                return CGRect(origin: origin, size: size).insetBy(dx: -4, dy: -4).contains(point)
            }
            guard let path = path(mark, image: image) else { return false }
            return path.copy(strokingWithWidth: mark.width + 8, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(point)
        }
    }

    public struct Saved: Sendable {
        public let url: URL
        public let name: String
        public let mimeType: String
        public let sizeBytes: Int
    }

    /// `flattenAnnotatedImage` (ImageAnnotationOverlay.tsx:216-262): the original pixels upright, at their own size, with
    /// the marks scaled up from the shown size. JPEG stays JPEG at quality 0.92; anything else becomes PNG, named .png.
    /// Nil when the image can't be read or written.
    public nonisolated static func flatten(_ source: URL, name: String, mimeType: String, marks: [Mark], shown: CGSize,
                                           into directory: URL) -> Saved? {
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              shown.width > 0, shown.height > 0 else { return nil }
        // The thumbnail call applies the EXIF orientation, as `imageOrientation: "from-image"` does.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
        guard let upright = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary) else { return nil }
        let width = upright.width, height = upright.height
        let space = upright.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space.model == .rgb ? space : CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(upright, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / shown.width, y: -CGFloat(height) / shown.height)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(marks, image: shown, in: context)
        NSGraphicsContext.current = previous
        guard let flattened = context.makeImage() else { return nil }
        let jpeg = mimeType == "image/jpeg"
        let type = jpeg ? UTType.jpeg : UTType.png
        let outName = jpeg ? name : ((name as NSString).deletingPathExtension.isEmpty ? name : (name as NSString).deletingPathExtension) + ".png"
        let url = directory.appendingPathComponent("annotated-\(UUID().uuidString.lowercased()).\(jpeg ? "jpg" : "png")")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, flattened, (jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.92] : [:]) as CFDictionary)
        guard CGImageDestinationFinalize(out) else { try? FileManager.default.removeItem(at: url); return nil }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Saved(url: url, name: outName, mimeType: jpeg ? "image/jpeg" : "image/png", sizeBytes: bytes)
    }
}

/// The canvas over the shown image while drawing. Draws only when a mark changes; nothing runs while idle.
@MainActor
public final class ImageAnnotationCanvas: DSView, NSTextFieldDelegate {
    public var tool: ImageAnnotation.Tool = .draw { didSet { finishLabel() } }
    /// The chosen color's index in `ImageAnnotation.swatches`.
    public var swatch = 0 { didSet { label?.textColor = resolvedColor } }
    public private(set) var marks: [ImageAnnotation.Mark] = [] { didSet { needsDisplay = true; onChange?() } }
    private var active: ImageAnnotation.Mark? { didSet { needsDisplay = true } }
    private var label: NSTextField?
    public var onChange: (() -> Void)?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var wantsUpdateLayer: Bool { false }

    /// The swatch in this view's appearance as plain sRGB, so the saved image gets what the canvas shows.
    private var resolvedColor: NSColor {
        var color = ImageAnnotation.swatches[swatch].color
        effectiveAppearance.performAsCurrentDrawingAppearance { color = color.usingColorSpace(.sRGB) ?? color }
        return color
    }

    private func mark(_ kind: ImageAnnotation.Mark.Kind, width: CGFloat) -> ImageAnnotation.Mark {
        .init(kind: kind, color: resolvedColor, width: width, outline: ImageAnnotation.labelOutline(swatch: swatch))
    }

    public var hasMarks: Bool { !marks.isEmpty || active != nil || !(label?.stringValue.isEmpty ?? true) }

    public func undo() {
        if label != nil { label?.removeFromSuperview(); label = nil; onChange?(); return }
        if !marks.isEmpty { marks.removeLast() }
    }

    /// Commits a label being typed, so Done saves it.
    public func finishLabel() {
        guard let field = label else { return }
        label = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = field.frame.origin
        field.removeFromSuperview()
        guard !text.isEmpty else { return }
        marks.append(mark(.text(text, CGPoint(x: origin.x + 2, y: origin.y)), width: ImageAnnotation.labelSize))
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch tool {
        case .draw: active = mark(.draw([point]), width: ImageAnnotation.strokeWidth)
        case .arrow: active = mark(.arrow(point, point), width: ImageAnnotation.strokeWidth)
        case .erase: erase(at: point)
        case .text:
            finishLabel()
            let field = NSTextField(string: "")
            field.placeholderString = "Text label"
            field.setAccessibilityLabel("Text label")
            field.font = .systemFont(ofSize: ImageAnnotation.labelSize, weight: .semibold) // redesign-weight-exempt: matches the saved label
            field.textColor = resolvedColor
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.delegate = self
            field.frame = NSRect(x: point.x - 2, y: point.y - 14, width: max(120, bounds.width - point.x), height: 28)
            addSubview(field)
            label = field
            window?.makeFirstResponder(field)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard var mark = active else { return }
        let point = convert(event.locationInWindow, from: nil)
        switch mark.kind {
        case .draw(let points): mark.kind = .draw(points + [point])
        case .arrow(let from, _): mark.kind = .arrow(from, point)
        case .text: return
        }
        active = mark
    }

    public override func mouseUp(with event: NSEvent) {
        guard let mark = active else { return }
        active = nil
        append(mark)
    }

    /// Keeps a finished stroke or arrow; an arrow shorter than its width is dropped.
    func append(_ mark: ImageAnnotation.Mark) {
        if case .text = mark.kind { marks.append(mark); return }
        if ImageAnnotation.path(mark, image: bounds.size) != nil { marks.append(mark) }
    }

    func erase(at point: CGPoint) {
        if let i = ImageAnnotation.hit(marks, at: point, image: bounds.size) { marks.remove(at: i) }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            finishLabel()
            window?.makeFirstResponder(self)
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            label?.removeFromSuperview(); label = nil
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        ImageAnnotation.draw(marks + [active].compactMap { $0 }, image: bounds.size, in: context)
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair)
    }
}

/// The toolbar floating above the image while drawing (ImageAnnotationOverlay.tsx:614-700): tools, colors, Undo and Done
/// on the popover surface, radius 8, padding 4, gap 4.
@MainActor
public final class ImageAnnotationToolbar: BoxView {
    public let tools: [ButtonView]
    public let swatches: [ImageAnnotationSwatch]
    public let undo = ButtonView("Undo", icon: .undo2, variant: .ghost, size: .sm)
    public let done = ButtonView("Done", size: .sm)
    private let error = LabelView("The drawing could not be saved. Try again or cancel.", font: DSFont.ui(12), color: Themed.color(\.destructive))
    public var onTool: ((ImageAnnotation.Tool) -> Void)?
    public var onColor: ((Int) -> Void)?

    static let toolLook: [(ImageAnnotation.Tool, String, IconName, String)] = [
        (.draw, "Draw", .pencil, "Draw freehand (D)"),
        (.arrow, "Arrow", .arrowUpRight, "Draw an arrow (A)"),
        (.text, "Text", .type, "Add a text label (T)"),
        (.erase, "Erase", .eraser, "Erase a stroke (E)"),
    ]

    public override init(frame frameRect: NSRect) {
        tools = Self.toolLook.map { look in
            let b = ButtonView(look.1, icon: look.2, variant: .ghost, size: .sm)
            b.setAccessibilityLabel(look.3)
            b.setTooltip(look.3)
            return b
        }
        swatches = ImageAnnotation.swatches.map { ImageAnnotationSwatch(color: $0.color, label: $0.label) }
        super.init(frame: frameRect)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Drawing tool")
        var box = PopupSurface.opaque.box(radius: 8)
        box.beforeShadows = []
        box.shadows = [BoxShadow(y: 10, blur: 15, spread: -3, color: PopupSurface.stockShadow(Themed.black(0.1))),
                       BoxShadow(y: 4, blur: 6, spread: -4, color: PopupSurface.stockShadow(Themed.black(0.1))),
                       PopupSurface.redesignFloating]
        boxStyle = box
        for (i, b) in tools.enumerated() {
            b.action = { [weak self] in self?.select(Self.toolLook[i].0); self?.onTool?(Self.toolLook[i].0) }
        }
        for (i, s) in swatches.enumerated() {
            s.action = { [weak self] in
                self?.selectColor(i)
                self?.onColor?(i)
            }
        }
        error.isHidden = true
        (tools as [NSView] + swatches + [undo, done, error]).forEach(addSubview)
        select(.draw)
        selectColor(0)
        frame.size = intrinsicContentSize
    }
    required init?(coder: NSCoder) { fatalError() }

    public func select(_ tool: ImageAnnotation.Tool) {
        for (i, b) in tools.enumerated() { b.variant = Self.toolLook[i].0 == tool ? .secondary : .ghost }
    }

    public func selectColor(_ index: Int) {
        for (i, s) in swatches.enumerated() { s.isSelected = i == index }
    }

    public var failed = false {
        didSet { error.isHidden = !failed; invalidateIntrinsicContentSize(); frame.size = intrinsicContentSize; needsLayout = true }
    }

    private var row: [NSView] { tools as [NSView] + swatches + [undo, done] }

    public override var intrinsicContentSize: NSSize {
        let widths = row.map(\.intrinsicContentSize.width)
        let w = widths.reduce(0, +) + CGFloat(widths.count - 1) * 4 + 8 + 8 // the swatch group's px-1
        return NSSize(width: w, height: 32 + 8 + (failed ? 20 : 0))
    }

    public override func layout() {
        super.layout()
        var x: CGFloat = 4
        for (i, v) in row.enumerated() {
            let size = v.intrinsicContentSize
            if i == tools.count || i == tools.count + swatches.count { x += 4 }
            v.frame = NSRect(x: x, y: 4 + (32 - size.height) / 2, width: size.width, height: size.height)
            x += size.width + (i >= tools.count && i < tools.count + swatches.count - 1 ? 0 : 4)
        }
        error.frame = NSRect(x: 12, y: 38, width: bounds.width - 24, height: 16)
    }
}

/// One stroke color: a 16pt dot in a 28pt square, on the accent fill while chosen.
@MainActor
public final class ImageAnnotationSwatch: DSView {
    public let color: NSColor
    public var action: (() -> Void)?
    public var isSelected = false { didSet { needsDisplay = true; setAccessibilityValue(isSelected ? "1" : "0") } }

    init(color: NSColor, label: String) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    public override var isFlipped: Bool { true }
    public override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    public override var wantsUpdateLayer: Bool { false }

    public override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            Themed.color(\.accent).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let dot = NSRect(x: 6, y: 6, width: 16, height: 16)
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        Themed.color(\.foreground, 0.2).setStroke()
        let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()
    }

    public override func mouseDown(with event: NSEvent) { action?() }
    public override func accessibilityPerformPress() -> Bool { action?(); return true }
}
