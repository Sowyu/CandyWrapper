import AppKit
import Foundation
import Testing
import T3Protocol
@testable import Features

/// T3's attachment and stash rules (composerAttachmentFiles.test.ts, attachmentUploadState.test.ts,
/// promptStashStore.ts, ComposerStashMenu.tsx).
@MainActor
struct ComposerAttachmentsTests {
    typealias R = ComposerAttachmentRules

    @Test func svgThumbnailUsesNativeRenderingAndInvalidFilesKeepTheFileIcon() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let svg = directory.appendingPathComponent("drawing.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="24"><rect width="32" height="24" fill="red"/></svg>"#.utf8).write(to: svg)
        let image = await ComposerImageIO.thumbnail(svg, side: 40, cover: false)
        #expect(image != nil)
        let broken = directory.appendingPathComponent("broken.svg")
        try Data("invalid svg".utf8).write(to: broken)
        #expect(await ComposerImageIO.thumbnail(broken, side: 40, cover: false) == nil)
    }

    /// composerDraftStore.ts:2224-2240, 2510-2546: images upload again, finished files are checked, unfinished
    /// files come back as attach-again markers that block the send until replaced.
    /// #58012 (useComposerAttachmentIntake.ts:229, 432 at 6360): a name of only spaces uploads as "file" or "image".
    @Test func blankFileNamesFallBack() {
        let cases: [(name: String?, mime: String?, expected: String)] = [
            ("   ", "text/plain", "file"), ("  ", "image/png", "image"), ("", nil, "file"), (" a.txt", "text/plain", " a.txt"),
        ]
        for c in cases {
            #expect(ComposerIncomingFile(url: URL(fileURLWithPath: "/tmp/x"), name: c.name, mimeType: c.mime).name == c.expected, "\(String(describing: c.name))")
        }
    }

    @Test func draftAttachmentsSurviveARelaunchLikeT3() throws {
        let url = URL(fileURLWithPath: "/sandbox/a.png")
        let image = ComposerAttachment(id: "i", kind: .image, name: "a.png", mimeType: "image/png", sizeBytes: 3,
                                       fileURL: url, status: .ready, attachmentId: "up-i", environmentId: "env")
        let done = ComposerAttachment(id: "f", kind: .file, name: "notes.txt", mimeType: "text/plain", sizeBytes: 5,
                                      fileURL: url, status: .ready, attachmentId: "up-f", environmentId: "env")
        let halfway = ComposerAttachment(id: "h", kind: .file, name: "big.zip", mimeType: "application/zip", sizeBytes: 9,
                                         fileURL: url, status: .uploading(0.5), attachmentId: "minted", environmentId: "env")
        let records = try JSONDecoder().decode([DraftAttachmentRecord].self, from: JSONEncoder().encode(
            [image, done, halfway].map { DraftAttachmentRecord(draftKey: "draft", attachment: $0) }))
        #expect(records[0].attachmentId == nil)
        #expect(records[2].attachmentId == nil)
        #expect(records[0].restore(fileExists: { _ in false }) == nil)
        let restoredImage = try #require(records[0].restore(fileExists: { _ in true }))
        #expect(restoredImage.pending == .upload && restoredImage.attachment.attachmentId == nil)
        let restoredFile = try #require(records[1].restore(fileExists: { _ in false }))
        #expect(restoredFile.pending == .verify && restoredFile.attachment.attachmentId == "up-f" && restoredFile.attachment.status != .ready)
        let marker = try #require(records[2].restore(fileExists: { _ in true }))
        #expect(marker.pending == .reattach && marker.attachment.needsReattach)
        #expect(R.uploadBlockReason([marker.attachment]) == "Attach the interrupted file again or remove it")
        #expect(R.uploadBlockReason([marker.attachment, marker.attachment]) == "Attach the interrupted files again or remove them")
        #expect(R.matchesReattachMarker(marker.attachment, name: "big.zip", mimeType: "application/zip", sizeBytes: 9))
        #expect(!R.matchesReattachMarker(marker.attachment, name: "big.zip", mimeType: "application/zip", sizeBytes: 8))
        var video = marker.attachment; video.name = "clip.mov"; video.mimeType = ""
        #expect(R.matchesReattachMarker(video, name: "clip.mov", mimeType: "video/quicktime", sizeBytes: 9))
    }

    @Test func stashLineCount() {
        #expect(PromptStashEntry.lineCount("") == 0)
        #expect(PromptStashEntry.lineCount("  \n ") == 0)
        #expect(PromptStashEntry.lineCount("one") == 1)
        #expect(PromptStashEntry.lineCount("\none\n\ntwo\r\nthree\n") == 4)
    }

    @Test func classifiesLikeT3() {
        #expect(R.classify(name: "a.png", mimeType: "image/png") == .image)
        #expect(R.classify(name: "photo.jpg", mimeType: "") == .image)
        #expect(R.classify(name: "photo.JPG", mimeType: "application/octet-stream") == .image)
        // DNG originals attach as plain files, uploaded as image/x-adobe-dng (14b828e58e).
        #expect(R.classify(name: "raw.DNG", mimeType: "image/x-adobe-dng") == .file)
        #expect(R.classify(name: "raw", mimeType: "image/dng; q=1") == .file)
        #expect(R.mimeType(for: URL(fileURLWithPath: "/tmp/raw.dng")) == "image/x-adobe-dng")
        #expect(R.shouldHandlePaste(files: [(name: "raw.dng", mimeType: "")], plainText: ""))
        #expect(R.classify(name: "IMG.HEIC", mimeType: "") == .image)
        #expect(R.classify(name: "x", mimeType: "image/heif") == .image)
        #expect(R.classify(name: "a.svg", mimeType: "image/svg+xml") == .file)
        #expect(R.classify(name: "DRAWING.SVG", mimeType: "application/octet-stream") == .file)
        #expect(R.classify(name: "drawing", mimeType: "IMAGE/SVG+XML; charset=utf-8") == .file)
        #expect(R.fileMimeType(name: "drawing.svg", mimeType: "text/plain") == "image/svg+xml")
        #expect(R.shouldHandlePaste(files: [(name: "drawing.svg", mimeType: "image/svg+xml")], plainText: ""))
        #expect(R.classify(name: "a.bmp", mimeType: "image/bmp") == .unsupportedImage)
        #expect(R.classify(name: "notes.txt", mimeType: "text/plain") == .file)
        #expect(R.classify(name: "clip.mov", mimeType: "video/quicktime") == .file)
        #expect(R.inferImageMimeType(name: ".png") == nil)
        #expect(R.inferImageMimeType(name: "a.webp") == "image/webp")
    }

    @Test func limitsAndMessages() {
        #expect(R.stagingLimit(capabilityKnown: false, maxUploadBytes: nil) == 50 * 1024 * 1024)
        #expect(R.stagingLimit(capabilityKnown: true, maxUploadBytes: nil) == nil)
        #expect(R.stagingLimit(capabilityKnown: true, maxUploadBytes: 100 * 1024 * 1024) == 50 * 1024 * 1024)
        #expect(R.stagingLimit(capabilityKnown: true, maxUploadBytes: 2048) == 2048)
        // A direct route takes the server's larger offer, up to 2 GiB (6347 attachments.ts:210-221).
        let gib = 1024 * 1024 * 1024
        #expect(R.stagingLimit(capabilityKnown: true, maxUploadBytes: 50 * 1024 * 1024, directBytes: 2 * gib) == 2 * gib)
        #expect(R.stagingLimit(capabilityKnown: true, maxUploadBytes: 50 * 1024 * 1024, directBytes: 4 * gib) == 2 * gib)
        #expect(R.stagingLimit(capabilityKnown: true, maxUploadBytes: nil, directBytes: 2 * gib) == nil)
        #expect(R.sizeFields(10) == ["sizeBytes": .number(10)])
        #expect(R.sizeFields(gib) == ["sizeBytes": .number(Double(50 * 1024 * 1024)), "fullSizeBytes": .number(Double(gib))])
        #expect(R.tooLargeMessage("a.zip", 50 * 1024 * 1024) == "'a.zip' exceeds the 50 MB attachment limit.")
        #expect(R.tooLargeMessage("a", 2048) == "'a' exceeds the 2 KB attachment limit.")
        #expect(R.tooLargeMessage("a", 1) == "'a' exceeds the 1 byte attachment limit.")
        #expect(R.uploadBlockReason([.ready]) == nil)
        #expect(R.uploadBlockReason([.uploading(0.5), .ready]) == "Attachment still uploading")
        #expect(R.uploadBlockReason([.uploading(0.5), .uploading(0)]) == "Attachments still uploading")
        #expect(R.uploadBlockReason([.uploading(0.5), .failed("x")]) == "Attachment still uploading")
        #expect(R.uploadBlockReason([.failed("x"), .ready]) == nil)
        #expect(R.providerLimitError(Array(repeating: (false, 1), count: 101)) != nil)
        #expect(R.providerLimitError([(true, 50 * 1024 * 1024), (true, 31 * 1024 * 1024)])?.hasPrefix("Images can total up to 80 MiB") == true)
        #expect(R.providerLimitError([(false, 50 * 1024 * 1024), (false, 50 * 1024 * 1024)]) == nil)
    }

    /// 5258 composerAttachmentFiles.test.ts (#40686, #40909): Word's picture of its text never wins over the text.
    @Test func pasteRules() {
        #expect(!R.shouldHandlePaste(files: [("image.png", "image/png")], plainText: "hello"))
        #expect(R.shouldHandlePaste(files: [("image.png", "image/png")], plainText: "https://example.com/image.png", htmlIsOnlyImage: true))
        #expect(R.shouldHandlePaste(files: [("image.png", "image/png")], plainText: "image.png"))
        #expect(R.htmlImageContent(#"<meta charset="utf-8"><img src="https://example.com/a.png">"#) == .onlyImage)
        #expect(R.htmlImageContent(#"<html><head><style>p{}</style></head><body><p>Hi</p><img src="a.png"></body></html>"#) == .imageAndText)
        #expect(R.htmlImageContent("<p class=MsoNormal>Word text</p>") == .none)
        let files = [("notes.txt", "text/plain"), ("image.png", "image/png")]
        #expect(R.imagesBesidePastedText(files: files, plainText: "Hi", htmlImageContent: .imageAndText) == [1])
        #expect(R.imagesBesidePastedText(files: files, plainText: "Hi", htmlImageContent: .none).isEmpty)
        #expect(!R.shouldHandlePaste(files: [("a.txt", "text/plain")], plainText: "hello"))
        #expect(R.shouldHandlePaste(files: [("a.txt", "text/plain")], plainText: ""))
        #expect(!R.shouldHandlePaste(files: [], plainText: ""))
    }

    @Test func largePastesFoldIntoFiles() {
        let big = String(repeating: "a", count: 32 * 1024)
        #expect(R.foldsPastedText(big, bypass: false, wouldExceedLimit: false))
        #expect(!R.foldsPastedText(big, bypass: true, wouldExceedLimit: true))
        #expect(!R.foldsPastedText(String(big.dropLast()), bypass: false, wouldExceedLimit: false))
        // Bytes count too: 11,000 three-byte characters are 33,000 bytes.
        #expect(R.foldsPastedText(String(repeating: "€", count: 11_000), bypass: false, wouldExceedLimit: false))
        #expect(R.foldsPastedText("short", bypass: false, wouldExceedLimit: true))
        #expect(R.pasteWouldExceedLimit(promptLength: 119_990, selectedLength: 0, textLength: 11))
        #expect(!R.pasteWouldExceedLimit(promptLength: 119_990, selectedLength: 5, textLength: 15))
        #expect(R.nextPastedTextFileName([]) == "pasted-text.txt")
        #expect(R.nextPastedTextFileName(["Pasted-Text.txt", "pasted-text-2.txt"]) == "pasted-text-3.txt")
    }

    @Test func middleTruncate() {
        #expect(R.middleTruncate("short.png") == "short.png")
        let long = "a-very-long-screenshot-name-from-yesterday.png"
        let cut = R.middleTruncate(long)
        #expect(cut.count == 36)
        #expect(cut.hasSuffix("om-yesterday.png") == false)
        #expect(cut.hasSuffix("-yesterday.png"))
        #expect(cut.contains("…"))
    }

    @Test func attachmentWireShapes() {
        var a = ComposerAttachment(id: "d1", kind: .image, name: "shot.png", mimeType: "image/png", sizeBytes: 10,
                                   fileURL: URL(fileURLWithPath: "/tmp/x.png"), environmentId: "env")
        #expect(a.chatAttachment == nil)
        #expect(a.reference == "![shot.png](t3-context://v1/image/image_d1)")
        a.status = .ready
        a.attachmentId = "up-1"
        #expect(a.chatAttachment?["id"]?.stringValue == "up-1")
        #expect(a.chatAttachment?["type"]?.stringValue == "image")
        #expect(a.contextRecord?["attachmentId"]?.stringValue == "up-1")
        #expect(a.contextRecord?["contextId"]?.stringValue == "image_d1")
        // The chip's link is a context reference the composer reads back.
        #expect(ComposerContext.referencedIds("see \(a.reference) ") == ["image_d1"])
    }

    /// Deleting an entry shrinks the open menu: its host lays it out again from `preferredHeight`.
    @Test func stashMenuAsksItsHostToResize() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let menu = ComposerStashMenuView()
        host.addSubview(menu)
        menu.entries = [PromptStashEntry(id: "1", createdAt: "", prompt: "a"), PromptStashEntry(id: "2", createdAt: "", prompt: "b")]
        let two = menu.preferredHeight()
        host.layoutSubtreeIfNeeded()
        #expect(!host.needsLayout)
        menu.entries = [PromptStashEntry(id: "1", createdAt: "", prompt: "a")]
        #expect(host.needsLayout)
        #expect(menu.preferredHeight() == two - 25)
    }

    @Test func stashSnippetAndBudget() {
        var e = PromptStashEntry(id: "1", createdAt: "2026-10-10T10:00:00.000Z", prompt: "  fix\n\n the   bug  ")
        #expect(e.snippet == "fix the bug")
        e.prompt = String(repeating: "x", count: 100)
        #expect(e.snippet == String(repeating: "x", count: 90) + "…")
        e.prompt = ""
        #expect(e.snippet == "(empty)")
        e.attachments = [.init(id: "i", name: "a.png", mimeType: "image/png", sizeBytes: 1, file: "f")]
        #expect(e.snippet == "(1 image)")
        e.files = [.init(id: "f", name: "a.txt", mimeType: "text/plain", sizeBytes: 1, attachmentId: "u", environmentId: "e")]
        #expect(e.snippet == "(2 attachments)")
        let img = { (n: String) in PromptStashEntry.Image(id: n, name: n, mimeType: "image/png", sizeBytes: 1, file: n) }
        let (kept, dropped) = PromptStashStore.partition([(img("a"), 1_300_000), (img("b"), 1_300_000), (img("c"), 200_000)])
        #expect(kept.map(\.name) == ["a", "b"])
        #expect(dropped == ["c"])
    }

    @Test func fullStashRefusesAndSettlesOrphans() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stash-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PromptStashStore(directory: dir)
        #expect(PromptStashStore.maxEntries == 100)
        for i in 0..<(PromptStashStore.maxEntries - 1) {
            #expect(store.stash(PromptStashEntry(id: "\(i)", createdAt: "", prompt: "p\(i)")) == (false, true))
        }
        #expect(store.stash(PromptStashEntry(id: "new", createdAt: "", prompt: "n", pendingImageCount: 2)) == (false, true))
        // Full: the oldest stays and nothing is written (#43183).
        #expect(store.stash(PromptStashEntry(id: "more", createdAt: "", prompt: "m")) == (true, false))
        #expect(store.entries.first?.id == "new")
        #expect(store.entries.last?.id == "0")
        #expect(store.entries.count == PromptStashStore.maxEntries)
        // A relaunch settles the images that were still encoding.
        let reopened = PromptStashStore(directory: dir)
        #expect(reopened.entries.first?.pendingImageCount == 0)
        #expect(reopened.entries.first?.unreadableImageNames == ["image 1 (not saved before reload)", "image 2 (not saved before reload)"])
        #expect(reopened.take("new").entry?.prompt == "n")
        #expect(!reopened.finalizeImages("new", images: [], dropped: [], unreadable: []))
        #expect(PromptStashStore(directory: dir).entries.count == PromptStashStore.maxEntries - 1)
    }

    @Test func imagePreparationKeepsSmallFilesAndShrinksLargeOnes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prep-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 800, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        // A gradient with a little texture: PNG stays large, JPEG gets small.
        var seed: UInt64 = 42
        func noise() -> CGFloat { seed = seed &* 6_364_136_223_846_793_005 &+ 1; return CGFloat((seed >> 33) % 32) / 255 }
        for y in 0..<800 { for x in 0..<1200 { rep.setColor(NSColor(deviceRed: CGFloat(x) / 1400 + noise(), green: CGFloat(y) / 900 + noise(), blue: 0.5, alpha: 1), atX: x, y: y) } }
        let png = dir.appendingPathComponent("noise.png")
        try rep.representation(using: .png, properties: [:])!.write(to: png)
        let size = try png.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let same = try await ComposerImageIO.prepare(png, name: "noise.png", mimeType: "image/png", maxBytes: size, workDir: dir)
        #expect(same.url == png)
        // imageCompression tests at 6347 (#53677, #53877): a truncated image or text that claims to be one is refused.
        let truncated = dir.appendingPathComponent("cut.png"), fake = dir.appendingPathComponent("fake.png")
        try Data(try Data(contentsOf: png).prefix(size / 2)).write(to: truncated)
        try Data("not an image".utf8).write(to: fake)
        for url in [truncated, fake] {
            await #expect(throws: ComposerImageIO.PrepareFailure.unreadable) {
                try await ComposerImageIO.prepare(url, name: url.lastPathComponent, mimeType: "image/png", maxBytes: size, workDir: dir)
            }
        }
        // A phone photo carries a video or depth data after the picture and still counts; half of one doesn't.
        let photo = rep.representation(using: .jpeg, properties: [:])!
        let moving = dir.appendingPathComponent("moving.jpg"), cut = dir.appendingPathComponent("cut.jpg")
        try (photo + Data(repeating: 0, count: 4096)).write(to: moving)
        try Data(photo.prefix(photo.count / 2)).write(to: cut)
        #expect(try await ComposerImageIO.prepare(moving, name: "moving.jpg", mimeType: "image/jpeg", maxBytes: size, workDir: dir).url == moving)
        await #expect(throws: ComposerImageIO.PrepareFailure.unreadable) {
            try await ComposerImageIO.prepare(cut, name: "cut.jpg", mimeType: "image/jpeg", maxBytes: size, workDir: dir)
        }
        // imageCompression.browser.test.ts at 6347 (#48694): a re-encoded name stays within 255 UTF-16 units, whole scalars.
        #expect(ComposerAttachmentRules.compressedName(String(repeating: "a", count: 300), extension: ".jpg").utf16.count == 255)
        #expect(ComposerAttachmentRules.compressedName(String(repeating: "a", count: 250) + "😀😀", extension: ".jpg") == String(repeating: "a", count: 250) + ".jpg")
        // fddc7a1017 (#57317): `image/jpg` is a JPEG.
        #expect(ComposerAttachmentRules.classify(name: "photo.jpg", mimeType: "image/jpg") == .image)
        #expect(ComposerAttachmentRules.imageMimeTypeOverride(name: "photo.jpg", mimeType: "image/jpg") == "image/jpeg")
        let small = try await ComposerImageIO.prepare(png, name: "noise.png", mimeType: "image/png", maxBytes: size / 4, workDir: dir)
        #expect(small.mimeType == "image/jpeg")
        #expect(small.name == "noise.jpg")
        #expect(small.sizeBytes <= size / 4)
        // Thumbnails decode at the asked size: the short side covers 128.
        let thumb = await ComposerImageIO.thumbnail(png, side: 128, cover: true)
        #expect(thumb.map { min($0.width, $0.height) } == 128)
    }

    /// adb04202b: a PNG over 2000 px on a side is scaled to 2000 px and stays a PNG with its alpha,
    /// even when it was already under the byte limit.
    @Test func oversizedImagesFitTheEdgeInTheirOwnFormat() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prep-edge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = dir.appendingPathComponent("wide.png")
        try rep.representation(using: .png, properties: [:])!.write(to: png)
        let fitted = try await ComposerImageIO.prepare(png, name: "wide.png", mimeType: "image/png", maxBytes: 10 << 20, workDir: dir)
        #expect(fitted.url != png)
        #expect(fitted.name == "wide.png")
        #expect(fitted.mimeType == "image/png")
        #expect(ComposerImageIO.pixelSize(fitted.url) == CGSize(width: 2000, height: 667))
        // 2000 px on the long edge already fits and passes through untouched.
        let edge = try await ComposerImageIO.prepare(fitted.url, name: "wide.png", mimeType: "image/png", maxBytes: 10 << 20, workDir: dir)
        #expect(edge.url == fitted.url)
    }

    /// uploadProgress.test.ts at 6347 (#47441): exact ratios are not floored one under.
    @Test func wholeUploadPercent() {
        let shown = [475136.0 / 1638400, 57.0 / 100, 475135.0 / 1638400, 0.2899999999999999, .nan, 2].map(ComposerFileRow.formatProgress)
        #expect(shown == ["29%", "57%", "28%", "28%", "0%", "100%"])
    }
}
