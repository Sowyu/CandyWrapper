import AppKit
import Testing
@testable import Features

struct RTFFileViewTests {
    /// T3 keeps bold and italic but draws every run in the page's font, size and color (6347 extendedDocumentPreview.ts).
    @Test func parseKeepsTextAndEmphasisOnly() throws {
        let rtf = #"{\rtf1\ansi\ansicpg1252{\fonttbl\f0 Times;}{\colortbl;\red255\green0\blue0;}\f0\fs48 Big {\cf1 red} {\b bold} caf\'e9\tab x}"#
        let parsed = try #require(RTFFileView.parse(Data(rtf.utf8)))
        #expect(parsed.string == "Big red bold café\tx")
        #expect(parsed.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor == NSColor.textColor)
        let plain = try #require(parsed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let bold = try #require(parsed.attribute(.font, at: 8, effectiveRange: nil) as? NSFont)
        #expect(plain.pointSize == 15 && bold.pointSize == 15)
        #expect(!plain.fontDescriptor.symbolicTraits.contains(.bold) && bold.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(RTFFileView.parse(Data("not rtf".utf8)) == nil)
    }
}
