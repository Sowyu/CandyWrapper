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
        // Data URLs stay in the page, so images, fonts and media given as data URLs load as T3's blob URLs do (#52962).
        #expect(rules.count == 3 && EpubSchemeHandler.policy.contains("media-src cw-epub: data:"))
    }

    /// One book for each kind of contents label T3's `navLabelText` and `shortTitle` decide at 6360 (#57102, #57016,
    /// #53077, #53035, #52963, #52749, #52720, #52660, #52949, #48897, #48681), a spine item reached through its
    /// fallback (#48740), image/jpg in the manifest (#52589) and a chapter named by its own heading (#43747).
    @Test func contentsTitlesFollowT3() throws {
        let labels = [
            #"Line<br/>break"#,
            #"<svg:svg><svg:title>Drawn</svg:title><svg:desc>no</svg:desc><svg:metadata>no</svg:metadata><svg:style>no</svg:style><svg:script>no</svg:script></svg:svg> title"#,
            #"<m:math><m:semantics><m:mi>x</m:mi><m:annotation encoding="TeX">x</m:annotation></m:semantics></m:math> squared"#,
            #"<ruby>漢<rt>kan</rt>字<rp>(</rp><rt>ji</rt><rp>)</rp></ruby>"#,
            #"<ruby>東<rtc>tō</rtc></ruby>"#,
            #"<epub:switch><epub:case required-namespace="http://www.w3.org/1998/Math/MathML">case</epub:case><epub:default>default</epub:default></epub:switch>"#,
            #"<img src="x.png" alt="Pictured"/>"#,
            String(repeating: "a", count: 116) + "🇯🇵🇯🇵",
        ]
        let links = labels.enumerated().map { #"<li><a href="text/c\#($0.offset).xhtml">\#($0.element)</a></li>"# }.joined()
            + #"<li><a href="text/x.xhtml" aria-label="Named">ignored</a></li><li><a href="text/gone.html">Through fallback</a></li>"#
        let nav = #"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xmlns:svg="http://www.w3.org/2000/svg" xmlns:m="http://www.w3.org/1998/Math/MathML"><body><nav epub:type="toc"><ol>\#(links)</ol></nav></body></html>"#
        let ids = labels.indices.map { "c\($0)" } + ["x", "gone", "plain", "pic"]
        let items = labels.indices.map { #"<item id="c\#($0)" href="text/c\#($0).xhtml" media-type="application/xhtml+xml"/>"# }.joined()
            + #"<item id="x" href="text/x.xhtml" media-type="Application/XHTML+XML"/><item id="gone" href="text/gone.html" media-type="text/plain" fallback="plain"/>"#
            + #"<item id="plain" href="text/plain.xhtml" media-type="application/xhtml+xml"/><item id="pic" href="pic.jpg" media-type="image/jpg"/>"#
        let opf = #"<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\#(items)</manifest><spine>\#(ids.map { #"<itemref idref="\#($0)"/>"# }.joined())</spine></package>"#
        let page = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title> </title></head><body><h1>Own <br/>heading</h1></body></html>"#
        let files = [("mimetype", "application/epub+zip"), container, ("OPS/book.opf", opf), ("OPS/nav.xhtml", nav), ("OPS/pic.jpg", "jpg")]
            + ids.dropLast().map { ("OPS/text/\($0 == "gone" ? "gone.html" : $0 + ".xhtml")", page) }
        let book = try Epub.open(zip(files))
        #expect(book.contents.map(\.title) == ["Line break", "Drawn title", "x squared", "漢(kan)字(ji)", "東(tō)", "case", "Pictured",
                                               String(repeating: "a", count: 116) + "🇯🇵", "Named", "Through fallback"])
        #expect(book.chapters.last?.mime == "image/jpeg")
        #expect(book.location(base: "OPS/nav.xhtml", href: "text/gone.html")?.index == labels.count + 1)
        let unnamed = labels.count + 2
        #expect(book.pageTitle(unnamed) == "Own heading")
        #expect(book.options(page: (unnamed, "Own heading"))[unnamed].title == "Own heading")
    }
}
