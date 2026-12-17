import AppKit
import Testing
@testable import Features

/// The font specimen (FontViewer.tsx at 6360, 950e5cc357).
@MainActor
struct FontFileViewTests {
    @Test func fontPathsOpenTheSpecimen() {
        for path in ["a.ttf", "b.OTF", "c.woff", "fonts/d.woff2"] { #expect(FilePreviewKind.of(path) == .font, "\(path)") }
        #expect(FilePreviewKind.of("e.ttc") == .text)
        #expect(FilePreviewKind.font.isAsset)
    }

    @Test func untrustedBytesDecodeOrFail() throws {
        #expect(FontFileView.descriptor(Data(repeating: 7, count: 100)) == nil)
        #expect(FontFileView.descriptor(Data()) == nil)
        #expect(FontFileView.descriptor(Data(count: FontFileView.maxBytes + 1)) == nil)
        let url = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")
        guard let data = try? Data(contentsOf: url) else { return }
        let view = FontFileView(url: URL(fileURLWithPath: "/dev/null"))
        view.opened(FontFileView.descriptor(data))
        #expect(view.descriptor != nil && view.failure == nil)
        view.opened(FontFileView.descriptor(Data("not a font".utf8)))
        #expect(view.failure == "The font is damaged or unsupported.")
    }
}
