import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DesignSystem
@testable import Features

@MainActor final class SavedBox { var saves: [ImageAnnotation.Saved] = [] }

/// S10e and P32 of the 6316 docs: drawing, arrows and text on image attachments (ImageAnnotationOverlay.tsx).
@MainActor
struct ImageAnnotationTests {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("annotation-tests-\(getpid())")

    /// A solid gray image, optionally with an EXIF orientation.
    static func image(width: Int, height: Int, type: UTType, orientation: Int? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = directory.appendingPathComponent("\(UUID().uuidString).\(type == .jpeg ? "jpg" : "png")")
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let props: [CFString: Any] = orientation.map { [kCGImagePropertyOrientation: $0] } ?? [:]
        CGImageDestinationAddImage(out, try #require(context.makeImage()), props as CFDictionary)
        #expect(CGImageDestinationFinalize(out))
        return url
    }

    static func pixels(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    static let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    @Test func arrowsStopAtTheEdgeAndShortOnesDrawNothing() throws {
        let image = CGSize(width: 100, height: 100)
        #expect(ImageAnnotation.arrowPath(CGPoint(x: 10, y: 10), CGPoint(x: 12, y: 11), width: 4, image: image) == nil)
        let path = try #require(ImageAnnotation.arrowPath(CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50), width: 4, image: image))
        #expect(path.boundingBoxOfPath.maxX <= 100.001)
        #expect(path.boundingBoxOfPath.minX == 50)
    }

    @Test func eraseTakesTheTopmostMarkUnderThePointer() {
        let image = CGSize(width: 100, height: 100)
        let line = ImageAnnotation.Mark(kind: .draw([CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 50)]), color: Self.red, width: 4)
        let arrow = ImageAnnotation.Mark(kind: .arrow(CGPoint(x: 50, y: 10), CGPoint(x: 50, y: 90)), color: Self.red, width: 4)
        #expect(ImageAnnotation.hit([line, arrow], at: CGPoint(x: 50, y: 50), image: image) == 1)
        #expect(ImageAnnotation.hit([line, arrow], at: CGPoint(x: 20, y: 51), image: image) == 0)
        #expect(ImageAnnotation.hit([line, arrow], at: CGPoint(x: 20, y: 80), image: image) == nil)
    }

    /// The saved image keeps the original's pixel size, comes out upright, and has the mark where it was drawn.
    @Test func flattenKeepsSizeAndOrientation() throws {
        let png = try Self.image(width: 40, height: 20, type: .png)
        let line = ImageAnnotation.Mark(kind: .draw([CGPoint(x: 0, y: 5), CGPoint(x: 20, y: 5)]), color: Self.red, width: 2)
        let saved = try #require(ImageAnnotation.flatten(png, name: "shot.png", mimeType: "image/png", marks: [line],
                                                        shown: CGSize(width: 20, height: 10), into: Self.directory))
        #expect(saved.mimeType == "image/png" && saved.name == "shot.png" && saved.sizeBytes > 0)
        let out = try Self.pixels(saved.url)
        #expect(out.width == 40 && out.height == 20)
        // The stroke at y 5 of 10 shown points lands on row 10 of 20, painted red; row 18 stays gray.
        let rep = NSBitmapImageRep(cgImage: out)
        let marked = try #require(rep.colorAt(x: 20, y: 10)?.usingColorSpace(.sRGB))
        let plain = try #require(rep.colorAt(x: 20, y: 18)?.usingColorSpace(.sRGB))
        #expect(marked.redComponent > 0.9 && marked.greenComponent < 0.2)
        #expect(abs(plain.redComponent - plain.greenComponent) < 0.05)

        // A JPEG turned a quarter by EXIF (6) saves upright at 20 by 40, still JPEG.
        let jpeg = try Self.image(width: 40, height: 20, type: .jpeg, orientation: 6)
        let upright = try #require(ImageAnnotation.flatten(jpeg, name: "photo.jpg", mimeType: "image/jpeg", marks: [line],
                                                          shown: CGSize(width: 10, height: 20), into: Self.directory))
        let turned = try Self.pixels(upright.url)
        #expect(upright.mimeType == "image/jpeg" && upright.name == "photo.jpg")
        #expect(turned.width == 20 && turned.height == 40)

        // Anything else becomes PNG.
        let other = try #require(ImageAnnotation.flatten(png, name: "anim.gif", mimeType: "image/gif", marks: [],
                                                        shown: CGSize(width: 20, height: 10), into: Self.directory))
        #expect(other.mimeType == "image/png" && other.name == "anim.png")
    }

    @Test func canvasDrawsUndoesAndErases() {
        let canvas = ImageAnnotationCanvas(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var changes = 0
        canvas.onChange = { changes += 1 }
        canvas.append(.init(kind: .draw([CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 10)]), color: Self.red, width: 4))
        canvas.append(.init(kind: .arrow(CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 50)), color: Self.red, width: 4))
        #expect(canvas.marks.count == 2 && canvas.hasMarks && changes == 2)
        canvas.undo()
        #expect(canvas.marks.count == 1)
        canvas.tool = .erase
        canvas.erase(at: CGPoint(x: 30, y: 11))
        #expect(canvas.marks.isEmpty && !canvas.hasMarks)
    }

    static func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    /// 0d38e65611: only a press that starts and ends outside the image closes the preview.
    @Test func backdropClosesOnlyOnAPressThatStaysOutside() throws {
        let png = try Self.image(width: 40, height: 20, type: .png)
        let cg = try Self.pixels(png)
        var item = ExpandedImagePreviewView.Item(key: png.path, name: "shot.png") { _ in nil }
        item.preview = { cg }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        let preview = ExpandedImagePreviewView(items: [item], index: 0)
        var closed = 0
        preview.onClose = { closed += 1 }
        preview.present(in: window)
        preview.layoutSubtreeIfNeeded()
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: preview.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let corner = CGPoint(x: 4, y: 4), center = CGPoint(x: preview.bounds.midX, y: preview.bounds.midY)
        preview.mouseDown(with: mouse(.leftMouseDown, corner))
        preview.mouseUp(with: mouse(.leftMouseUp, center))
        #expect(closed == 0)
        preview.mouseDown(with: mouse(.leftMouseDown, corner))
        preview.mouseUp(with: mouse(.leftMouseUp, corner))
        #expect(closed == 1)
    }

    /// Escape drops a drawing without a save; Done with marks saves once and shows the item the save returned.
    @Test func previewSavesOnlyOnDone() async throws {
        let png = try Self.image(width: 40, height: 20, type: .png)
        let cg = try Self.pixels(png)
        let box = SavedBox()
        var item = ExpandedImagePreviewView.Item(key: png.path, name: "shot.png") { _ in nil }
        item.preview = { cg }
        let replacement = ExpandedImagePreviewView.Item(key: "replaced", name: "shot.png") { _ in nil }
        item.edit = .init(fileURL: png, name: "shot.png", mimeType: "image/png", directory: Self.directory) { saved in
            box.saves.append(saved)
            return replacement
        }
        let plain = ExpandedImagePreviewView(items: [ExpandedImagePreviewView.Item(key: "x", name: "x") { _ in nil }], index: 0)
        #expect(plain.editButton.isHidden)

        let preview = ExpandedImagePreviewView(items: [item], index: 0)
        preview.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        preview.layoutSubtreeIfNeeded()
        #expect(!preview.editButton.isHidden)
        preview.startDrawing()
        #expect(preview.editing && preview.editButton.isHidden && !preview.cancelDrawing.isHidden)
        preview.canvas?.append(.init(kind: .draw([CGPoint(x: 1, y: 1), CGPoint(x: 10, y: 5)]), color: Self.red, width: 4))
        preview.keyDown(with: Self.key(14, "e"))
        #expect(preview.canvas?.tool == .erase && preview.toolbar?.tools[3].variant == .secondary)
        preview.keyDown(with: Self.key(53, "\u{1b}"))
        #expect(!preview.editing && box.saves.isEmpty && preview.items[0].key == png.path)

        preview.startDrawing()
        preview.layoutSubtreeIfNeeded()
        preview.canvas?.append(.init(kind: .draw([CGPoint(x: 1, y: 1), CGPoint(x: 10, y: 5)]), color: Self.red, width: 4))
        preview.keyDown(with: Self.key(36, "\r"))
        for _ in 0..<200 where preview.editing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(box.saves.count == 1 && !preview.editing && preview.items[0].key == "replaced")
        #expect(box.saves.first.map { FileManager.default.fileExists(atPath: $0.url.path) } == true)
    }

    @Test func toolbarShowsTheChosenToolAndColor() {
        let bar = ImageAnnotationToolbar(frame: .zero)
        #expect(bar.tools.map(\.title) == ["Draw", "Arrow", "Text", "Erase"])
        #expect(bar.tools[0].variant == .secondary && bar.tools[1].variant == .ghost)
        var picked: [ImageAnnotation.Tool] = []
        bar.onTool = { picked.append($0) }
        bar.tools[1].action?()
        #expect(picked == [.arrow] && bar.tools[1].variant == .secondary && bar.tools[0].variant == .ghost)
        bar.swatches[2].action?()
        #expect(bar.swatches[2].isSelected && !bar.swatches[0].isSelected)
        #expect(bar.swatches.count == 6)
    }
}
