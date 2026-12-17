import Foundation
import Testing
@testable import Features

/// epubMedia.test.ts at 6360 with the caption cases of 9fe10dc6d2 and 50e40fdc86, and the chapter cases of
/// 13df0d6ae9 and c0f6b79d5a.
@MainActor struct EpubMediaTests {
    static func captions(_ xml: String) throws -> String { EpubMedia.ttmlCaptions(try XNode.parse(Data(xml.utf8))) }

    @Test func captionsShowOnlyCaptionText() throws {
        let vtt = try Self.captions("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body><div><p begin="1s" end="2s"><ttm:title>Editor note</ttm:title
            ><x:note xmlns:x="urn:example">Cue 7</x:note><span>Door closes</span></p></div></body>
        </tt>
        """)
        #expect(vtt == "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nDoor closes\n")
    }

    /// A 20-digit time is a finite Double that no Int holds.
    @Test func anAbsurdTimeIsSkipped() throws {
        let vtt = try Self.captions("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="99999999999999999999s">Far</p
          ><p begin="99999999999999999999s" end="999999999999999999999s">Farther</p><p begin="1s" end="2s">Near</p></div></body></tt>
        """)
        #expect(vtt == "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nNear\n")
    }

    @Test func october2006Namespace() throws {
        let vtt = try Self.captions("""
        <tt xmlns="http://www.w3.org/2006/10/ttaf1" xmlns:ttp="http://www.w3.org/2006/10/ttaf1#parameter" ttp:frameRate="25">
          <body><div><p begin="00:00:01:15" end="00:00:03:00">Stage lights fade in</p></div></body>
        </tt>
        """)
        #expect(vtt == "WEBVTT\n\n00:00:01.600 --> 00:00:03.000\nStage lights fade in\n")
    }

    @Test(arguments: [
        (#"ttp:frameRate="25""#, #"begin="00:00:01:25" end="2s""#),
        (#"ttp:timeBase="clock""#, #"begin="1s" end="2s""#),
        (#"ttp:timeBase="smpte""#, #"begin="10t" end="20t""#),
    ])
    func skipsUnsupportedTimes(_ parameters: String, _ timing: String) throws {
        let vtt = try Self.captions("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttp="http://www.w3.org/ns/ttml#parameter" \(parameters)>
          <body><div><p \(timing)>Door closes</p></div></body>
        </tt>
        """)
        #expect(vtt == "")
    }

    nonisolated static let ttml = "http://www.w3.org/ns/ttml", dfxp = "http://www.w3.org/2006/04/ttaf1"
    nonisolated static let smpte = #"p:timeBase="smpte" p:markerMode="continuous""#
    nonisolated static let ntsc = #"p:frameRate="30" p:frameRateMultiplier="1000 1001""#

    @Test(arguments: [
        (ttml, "", "00:01:01:15", "00:01:03:00", "00:01:01.500 --> 00:01:03.000"),
        (ttml, #"p:frameRate="25""#, "25f", "50f", "00:00:01.000 --> 00:00:02.000"),
        (dfxp, #"p:frameRate="24" p:frameRateMultiplier="1000 1001""#, "24f", "48f", "00:00:01.001 --> 00:00:02.002"),
        (ttml, #"p:frameRate="24" p:subFrameRate="2""#, "00:00:01:12.1", "00:00:02:00.0", "00:00:01.521 --> 00:00:02.000"),
        (ttml, "\(smpte) p:dropMode=\"nonDrop\" p:frameRate=\"25\"", "00:00:01:12", "00:00:02:00", "00:00:01.480 --> 00:00:02.000"),
        (ttml, "\(smpte) \(ntsc)", "00:00:01:00", "00:00:02", "00:00:01.001 --> 00:00:02.002"),
        (ttml, "\(smpte) \(ntsc) p:dropMode=\"dropNTSC\"", "00:00:59:29", "00:01:00:02", "00:01:00.027 --> 00:01:00.060"),
        (ttml, "\(smpte) \(ntsc) p:dropMode=\"dropPAL\"", "00:01:59:29", "00:02:00:04", "00:02:00.087 --> 00:02:00.120"),
        (ttml, "\(smpte) \(ntsc) p:dropMode=\"dropNTSC\"", "00:00:59:27", "00:01:00", "00:00:59.960 --> 00:00:59.993"),
        (ttml, "\(smpte) \(ntsc) p:dropMode=\"dropPAL\"", "00:01:59:25", "00:02:00", "00:01:59.953 --> 00:01:59.987"),
        (ttml, #"p:tickRate="10000000""#, "10010000t", "30030000t", "00:00:01.001 --> 00:00:03.003"),
        (ttml, "", "2t", "4t", "00:00:02.000 --> 00:00:04.000"),
        (ttml, #"p:frameRate="25" p:subFrameRate="2""#, "50t", "125t", "00:00:01.000 --> 00:00:02.500"),
    ])
    func keepsCaptions(_ namespace: String, _ parameters: String, _ begin: String, _ end: String, _ timing: String) throws {
        let vtt = try Self.captions("""
        <tt xmlns="\(namespace)" xmlns:p="\(namespace)#parameter" \(parameters)>
          <body><div><p begin="\(begin)" end="\(end)">Door closes</p></div></body>
        </tt>
        """)
        #expect(vtt == "WEBVTT\n\n\(timing)\nDoor closes\n")
    }

    @Test func chapterSwitchShowsOneBranch() throws {
        let math = "http://www.w3.org/1998/Math/MathML", svg = "http://www.w3.org/2000/svg"
        let ops = "http://www.idpf.org/2007/ops", cml = "http://www.xml-cml.org/schema"
        let page = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="\(ops)" xmlns:ops="\(ops)"><body>
          <epub:switch>
            <epub:case required-namespace="\(math)"><math xmlns="\(math)"><mi>x</mi></math></epub:case>
            <epub:case required-namespace="\(svg)">skip second match</epub:case>
            <epub:default>skip math fallback</epub:default>
          </epub:switch>
          <ops:switch>
            <ops:case required-namespace="\(svg)"><svg xmlns="\(svg)"><switch><text>SVG switch</text></switch></svg></ops:case>
            <ops:default>skip SVG fallback</ops:default>
          </ops:switch>
          <epub:switch>
            <epub:case required-namespace="\(cml)"><cml xmlns="\(cml)">skip CML</cml></epub:case>
            <epub:default><span>CML fallback</span></epub:default>
          </epub:switch>
        </body></html>
        """
        let html = String(decoding: Epub.rewriteChapter(Data(page.utf8)), as: UTF8.self)
        #expect(html.contains("<mi>x</mi>"))
        #expect(html.contains("<text>SVG switch</text>"))
        #expect(html.contains("<span>CML fallback</span>"))
        #expect(!html.contains("skip "))
        #expect(!html.contains("switch>\n"), "no epub:switch element is left")
    }

    @Test func chapterObjectImages() throws {
        let jpeg = "/9j/4AAQSkZJRgABAQAAAQABAAD/wAALCAABAAEBAREA/9k="
        let page = """
        <html xmlns="http://www.w3.org/1999/xhtml"><body>
          <object data="data:image/jpeg;base64,\(jpeg)" type="image/jpeg">Map</object>
          <object data="images/plan.png" class="wide">Floor plan</object>
          <object data="clip.swf" type="application/x-shockwave-flash">Kept fallback</object>
          <object data="data:text/html,hello">Kept too</object>
        </body></html>
        """
        let html = String(decoding: Epub.rewriteChapter(Data(page.utf8)), as: UTF8.self)
        #expect(html.contains(#"alt="Map""#))
        #expect(html.contains(#"src="data:image/jpeg;base64,\#(jpeg)""#))
        #expect(html.contains(#"alt="Floor plan""#) && html.contains(#"src="images/plan.png""#) && html.contains(#"class="wide""#))
        #expect(html.components(separatedBy: "<img").count == 3)
        #expect(html.contains("<object data=\"clip.swf\""))
        #expect(html.contains("<object data=\"data:text/html,hello\""))
        // A chapter without either element is served byte for byte.
        let plain = Data("<html><body><p>Hi</p></body></html>".utf8)
        #expect(Epub.rewriteChapter(plain) == plain)
    }

    @Test func narrationCues() throws {
        let files: [(String, Data)] = [
            ("META-INF/container.xml", Data(#"<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>"#.utf8)),
            ("OPS/book.opf", Data("""
            <package><manifest>
              <item id="a" href="one.xhtml" media-type="application/xhtml+xml" media-overlay="m"/>
              <item id="b" href="two.xhtml" media-type="application/xhtml+xml"/>
              <item id="m" href="one.smil" media-type="application/smil+xml"/>
            </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>
            """.utf8)),
            ("OPS/one.xhtml", Data(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><p id="s1">One</p><p id="s2">Two</p></body></html>"#.utf8)),
            ("OPS/two.xhtml", Data(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Two</p></body></html>"#.utf8)),
            ("OPS/audio/one.mp3", Data([0xff, 0xfb, 0x90, 0x00])),
            ("OPS/one.smil", Data("""
            <smil xmlns="http://www.w3.org/ns/SMIL"><body><seq>
              <par><text src="one.xhtml#s1"/><audio src="audio/one.mp3" clipBegin="0:00:01.5" clipEnd="2.5s"/></par>
              <par><text src="one.xhtml#s2"/><audio src="audio/one.mp3" clipBegin="2.5s"/></par>
              <par><text src="two.xhtml#x"/><audio src="audio/one.mp3" clipBegin="9s" clipEnd="10s"/></par>
              <par><text src="one.xhtml#s1"/><audio src="audio/one.mp3" clipBegin="5s" clipEnd="4s"/></par>
              <par><text src="one.xhtml#s1"/><audio src="../../outside.mp3"/></par>
            </seq></body></smil>
            """.utf8)),
        ]
        let book = try Epub.open(ThemeImportTests.zip(files))
        #expect(book.chapters[0].narration == "OPS/one.smil")
        #expect(book.chapters[1].narration == nil)
        #expect(book.narration(0) == [
            Epub.Cue(audio: "OPS/audio/one.mp3", begin: 1.5, end: 2.5, anchor: "s1"),
            Epub.Cue(audio: "OPS/audio/one.mp3", begin: 2.5, end: nil, anchor: "s2"),
        ])
        #expect(book.narration(1).isEmpty)
    }

    @Test func mediaTimes() {
        #expect(EpubMedia.mediaTime("1:02:03.5") == 3723.5)
        #expect(EpubMedia.mediaTime("npt=90") == 90)
        #expect(EpubMedia.mediaTime("1.5min") == 90)
        #expect(EpubMedia.mediaTime("250ms") == 0.25)
        #expect(EpubMedia.mediaTime("bad") == nil)
        #expect(EpubMedia.mediaTime("") == nil)
    }
}
