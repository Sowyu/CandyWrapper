import Foundation
import Testing
@testable import Features

/// The EPUB reader against books built here (epubPreview.ts and EpubViewer.tsx at 6347).
struct EpubTests {
    private func le(_ v: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8((v >> (8 * $0)) & 0xFF) } }

    /// A stored ZIP of `files`.
    private func zip(_ files: [(String, String)]) -> Data {
        var body = Data(), directory = Data()
        for (name, text) in files {
            let content = Data(text.utf8), n = Array(name.utf8)
            let common = le(20, 2) + le(0x800, 2) + le(0, 2) + le(0, 2) + le(0x5A21, 2) + le(0, 4)
                + le(content.count, 4) + le(content.count, 4) + le(n.count, 2) + le(0, 2)
            let offset = body.count
            body += le(0x04034B50, 4) + common + n + content
            directory += le(0x02014B50, 4) + le(20, 2) + common + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(offset, 4) + n
        }
        return body + directory + le(0x06054B50, 4) + le(0, 4) + le(files.count, 2) + le(files.count, 2)
            + le(directory.count, 4) + le(body.count, 4) + le(0, 2)
    }

    private let container = ("META-INF/container.xml", #"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>"#)

    private func book(spine: String = #"<itemref idref="a"/><itemref idref="notes" linear="no"/><itemref idref="b"/>"#,
                      direction: String = "", extra: [(String, String)] = [], nav: Bool = true) -> Data {
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest>
        \(nav ? #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"# : "")
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="a" href="text/a.xhtml" media-type="application/xhtml+xml"/>
        <item id="b" href="text/b.xhtml" media-type="application/xhtml+xml"/>
        <item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
        <item id="missing" href="text/gone.xhtml" media-type="application/xhtml+xml" fallback="b"/>
        </manifest><spine toc="ncx"\(direction)>\(spine)</spine></package>
        """
        let navDoc = #"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="landmarks"><a href="text/notes.xhtml">Skip me</a></nav><nav epub:type="toc"><ol><li><a href="text/a.xhtml">  Opening   words </a></li><li><a href="text/b.xhtml#later">Later on</a></li><li><a href="../../etc/passwd">Escape</a></li></ol></nav></body></html>"#
        let ncx = #"<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap><navPoint><navLabel><text>From NCX</text></navLabel><content src="text/b.xhtml"/></navPoint></navMap></ncx>"#
        let page = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title></head><body><p id="later">Hi</p></body></html>"#
        return zip([("mimetype", "application/epub+zip"), container, ("OPS/book.opf", opf), ("OPS/nav.xhtml", navDoc), ("OPS/toc.ncx", ncx),
                    ("OPS/text/a.xhtml", page), ("OPS/text/b.xhtml", page), ("OPS/text/notes.xhtml", page)] + extra)
    }

    @Test func readsChaptersContentsAndReadingOrder() throws {
        let book = try Epub.open(book())
        #expect(book.chapters.map(\.path) == ["OPS/text/a.xhtml", "OPS/text/notes.xhtml", "OPS/text/b.xhtml"])
        #expect(book.chapters.map(\.linear) == [true, false, true])
        #expect(book.first == 0 && !book.rtl)
        // The landmarks nav and a link out of the book are left out.
        #expect(book.contents == [.init(location: .init(index: 0), title: "Opening words"), .init(location: .init(index: 2, anchor: "later"), title: "Later on")])
        #expect(book.options.map(\.title) == ["Opening words", "Chapter 2", "Later on"])
        // Previous and next skip a chapter outside the reading order.
        #expect(book.next(0) == 2 && book.previous(2) == 0 && book.next(2) == nil && book.previous(0) == nil)
        #expect(book.location(base: "OPS/text/a.xhtml", href: "b.xhtml#later") == .init(index: 2, anchor: "later"))
        #expect(book.location(base: "OPS/text/a.xhtml", href: "#later") == .init(index: 0, anchor: "later"))
        #expect(book.location(base: "OPS/text/a.xhtml", href: "https://example.com/b.xhtml") == nil)
        #expect(String(decoding: try book.resource("OPS/text/b.xhtml"), as: UTF8.self).contains("later"))
    }

    @Test func ncxFallbackRightToLeftAndSpineFallback() throws {
        let book = try Epub.open(book(spine: #"<itemref idref="missing"/><itemref idref="a"/>"#, direction: #" page-progression-direction="rtl""#, nav: false))
        #expect(book.chapters.map(\.path) == ["OPS/text/b.xhtml", "OPS/text/a.xhtml"])
        #expect(book.contents.map(\.title) == ["From NCX"])
        #expect(book.rtl)
    }

    /// A path that leaves the book never resolves and its entry is never served.
    @Test(arguments: ["../../etc/passwd", "/etc/passwd", "../../../OPS/text/a.xhtml", "file:///etc/passwd", "C:/x"])
    func linksOutOfTheBookGoNowhere(_ href: String) throws {
        let book = try Epub.open(book(extra: [("../evil.xhtml", "<p>evil</p>")]))
        #expect(book.location(base: "OPS/text/a.xhtml", href: href) == nil)
        #expect(throws: Archive.Failure.entryUnavailable) { try book.resource("../evil.xhtml") }
        #expect(EpubSchemeHandler.path(URL(string: "cw-epub://book/../evil.xhtml")!) != "../evil.xhtml")
        #expect(EpubSchemeHandler.path(URL(string: "https://book/OPS/text/a.xhtml")!) == nil)
        #expect(EpubSchemeHandler.path(URL(string: "cw-epub://other/OPS/text/a.xhtml")!) == nil)
    }

    @Test func failures() throws {
        let whole = book()
        #expect(throws: Epub.Failure.archive(.damaged)) { try Epub.open(whole.prefix(whole.count / 2)) }
        let crowded = zip((0...2048).map { ("f\($0)", "") })
        #expect(throws: Epub.Failure.archive(.tooManyEntries)) { try Epub.open(crowded) }
        #expect(throws: Epub.Failure.archive(.tooLarge)) { try Epub.open(Data(count: Archive.maxBytes + 1)) }
        #expect(throws: Epub.Failure.noPackage) { try Epub.open(zip([("a.txt", "x")])) }
        #expect(throws: Epub.Failure.drm) { try Epub.open(book(extra: [("META-INF/license.lcpl", "{}")])) }
        let encryption = #"<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/></enc:EncryptedData></encryption>"#
        #expect(throws: Epub.Failure.drm) { try Epub.open(book(extra: [("META-INF/encryption.xml", encryption)])) }
        let obfuscated = encryption.replacingOccurrences(of: "http://www.w3.org/2001/04/xmlenc#aes128-cbc", with: "http://www.idpf.org/2008/embedding")
        #expect(throws: Never.self) { try Epub.open(book(extra: [("META-INF/encryption.xml", obfuscated)])) }
        #expect(throws: Epub.Failure.chapterCount) { try Epub.open(book(spine: "")) }
        #expect(throws: Epub.Failure.noChapters) { try Epub.open(book(spine: #"<itemref idref="nav-missing"/>"#)) }
    }

    @Test func chapterPageStyle() throws {
        let plain = Data("<html><head><title>x</title></head><body/></html>".utf8)
        let dark = String(decoding: EpubSchemeHandler.prepare(plain, dark: true), as: UTF8.self)
        #expect(dark.hasPrefix("<html><head><style>") && dark.contains("color-scheme:dark") && dark.contains("animation:none"))
        let styled = Data(#"<html><HEAD lang="en"><link rel="stylesheet" href="a.css"/></HEAD></html>"#.utf8)
        #expect(String(decoding: EpubSchemeHandler.prepare(styled, dark: true), as: UTF8.self).contains(#"<HEAD lang="en"><style>"#))
        #expect(String(decoding: EpubSchemeHandler.prepare(styled, dark: true), as: UTF8.self).contains("color-scheme:light"))
        #expect(EpubSchemeHandler.policy.hasPrefix("default-src 'none'") && !EpubSchemeHandler.policy.contains("script-src"))
        let rules = try #require(JSONSerialization.jsonObject(with: Data(EpubFileView.ruleSource.utf8)) as? [[String: Any]])
        #expect(rules.count == 2)
    }
}
