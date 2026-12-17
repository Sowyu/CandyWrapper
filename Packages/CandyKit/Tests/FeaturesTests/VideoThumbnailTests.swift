import AppKit
import AVFoundation
import Testing
@testable import Features

/// 3dbf819c5c and c7a6f43eae: video attachments show their first frame in the composer and in sent messages.
@MainActor
struct VideoThumbnailTests {
    /// A one-second 64x48 video, solid red.
    static func redVideo() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cw-video-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 48])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<2 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
            for i in stride(from: 0, to: CVPixelBufferGetBytesPerRow(pixels) * 48, by: 4) {
                base[i] = 0; base[i + 1] = 0; base[i + 2] = 255; base[i + 3] = 255
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 1))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    @Test func firstFrameDecodesOffTheMainThreadAndBadFilesGiveNil() async throws {
        let url = try await Self.redVideo()
        defer { try? FileManager.default.removeItem(at: url) }
        let frame = try #require(await ComposerImageIO.videoFrame(url, side: 32, cover: false))
        #expect(frame.width <= 64 && frame.width >= 32)
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent("cw-junk-\(UUID().uuidString).mp4")
        try Data("not a video".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        #expect(await ComposerImageIO.videoFrame(junk, side: 32) == nil)
    }

    @Test func videoTilesShowAPlayGlyphOverBlack() {
        let shelf = ComposerImageShelfView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        shelf.tiles = [
            .init(id: "i", name: "a.png", status: .ready, fileURL: nil),
            .init(id: "v", name: "clip.mov", status: .ready, fileURL: URL(fileURLWithPath: "/nonexistent.mov"), video: true),
        ]
        shelf.layoutSubtreeIfNeeded()
        let tiles = shelf.subviews.compactMap { $0 as? ComposerImageShelfView.TileView }
        #expect(tiles.count == 2)
        #expect(tiles[0].playGlyph.isHidden && !tiles[1].playGlyph.isHidden)
        #expect(tiles[1].accessibilityLabel() == "Play clip.mov")
    }
}
