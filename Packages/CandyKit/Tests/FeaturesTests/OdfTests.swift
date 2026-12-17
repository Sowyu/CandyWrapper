import Foundation
import Testing
@testable import Features

/// T3's ODT and ODP cases for `openDocument` (6360 FilePreviewPanel.test.ts:522-821).
@MainActor struct OdfTests {
    nonisolated static let office = #"xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0""#
    nonisolated static let text = #"xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0""#
    static let draw = #"xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0""#
    static let style = #"xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0""#
    static let fo = #"xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0""#
    nonisolated static let table = #"xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0""#
    static let presentation = #"xmlns:presentation="urn:oasis:names:tc:opendocument:xmlns:presentation:1.0""#
    static let svg = #"xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0""#
    static let xlink = #"xmlns:xlink="http://www.w3.org/1999/xlink""#
    static let loext = #"xmlns:loext="urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0""#

    private func open(_ content: String, styles: String? = nil, slides: Bool) throws -> [String] {
        var files = [("content.xml", Data(content.utf8))]
        if let styles { files.append(("styles.xml", Data(styles.utf8))) }
        return try Odf.open(ThemeImportTests.zip(files), slides: slides).pages.map(\.html)
    }
    /// Runs `work` on a thread with `stack` bytes of stack, by default the 512 KB of a background thread or task.
    nonisolated static func onStack(_ stack: Int = 512 * 1024, _ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                work()
                done.resume()
            }
            thread.stackSize = stack
            thread.start()
        }
    }

    /// Content nested to the XML depth limit: spans in a paragraph, and tables in table cells.
    nonisolated static var deepContent: [String] {
        let ns = "\(office) \(text) \(table)"
        let spans = String(repeating: "<text:span>", count: 96) + "deep" + String(repeating: "</text:span>", count: 96)
        let paragraph = "<office:document-content \(ns)><office:body><office:text><text:p>\(spans)</text:p></office:text></office:body></office:document-content>"
        var cells = "<text:p>core</text:p>"
        for _ in 0..<32 { cells = "<table:table><table:table-row><table:table-cell>\(cells)</table:table-cell></table:table-row></table:table>" }
        let tables = "<office:document-content \(ns)><office:body><office:text>\(cells)</office:text></office:body></office:document-content>"
        return [paragraph, tables]
    }

    /// EPUB reads SMIL and TTML with `XNode` on ordinary background threads, so the tree must fit 512 KB.
    @Test(arguments: deepContent) func deepXMLFitsABackgroundStack(_ content: String) async {
        let xml = Data(content.utf8)
        nonisolated(unsafe) var text = ""
        await Self.onStack { text = (try? XNode.parse(xml).plainText) ?? "failed" }
        #expect(text == "deep" || text == "core")
    }

    /// The document renderer recurses deeper per level, so `DocumentPagesView` runs it on `ParseThread`.
    @Test(arguments: deepContent) func deepDocumentFitsTheParseThread(_ content: String) async {
        let data = ThemeImportTests.zip([("content.xml", Data(content.utf8))])
        nonisolated(unsafe) var html = ""
        await Self.onStack(ParseThread.stackSize) { html = (try? Odf.open(data, slides: false).pages.first?.html) ?? "failed" }
        #expect(html.contains("deep") || html.contains("core"), "\(html.prefix(200))")
    }

    private func squeeze(_ xml: String) -> String { xml.replacingOccurrences(of: #">\s+<"#, with: "><", options: .regularExpression) }

    @Test func hiddenLayers() throws {
        let ns = [Self.office, Self.text, Self.draw].joined(separator: " ")
        func frame(_ layer: String, _ words: String) -> String {
            #"<draw:frame draw:layer="\#(layer)"><draw:text-box><text:p>\#(words)</text:p></draw:text-box></draw:frame>"#
        }
        let styles = #"<office:document-styles \#(ns)><office:styles/><office:master-styles><draw:layer-set><draw:layer draw:name="layout"/><draw:layer draw:name="Draft" draw:display="none"/><draw:layer draw:name="HandoutLayer" draw:display="printer"/></draw:layer-set></office:master-styles></office:document-styles>"#
        let content = #"<office:document-content \#(ns)><office:body><office:presentation><draw:page draw:name="page1">\#(frame("layout", "Visible slide text"))\#(frame("Draft", "Draft note"))\#(frame("HandoutLayer", "Printed handout only"))</draw:page></office:presentation></office:body></office:document-content>"#
        #expect(try open(content, styles: styles, slides: true) == ["<p>Visible slide text</p>"])
    }

    @Test func slideNameFields() throws {
        let field = "<loext:page-name>&lt;slide-name&gt;</loext:page-name>"
        func page(_ name: String) -> String {
            #"<draw:page draw:name="\#(name)"><draw:frame><draw:text-box><text:p>Name \#(field)</text:p></draw:text-box></draw:frame></draw:page>"#
        }
        let content = "<office:document-content \(Self.office) \(Self.text) \(Self.draw) \(Self.loext)><office:body><office:presentation>\(page("Intro"))\(page("page2"))</office:presentation></office:body></office:document-content>"
        let document = try Odf.open(ThemeImportTests.zip([("content.xml", Data(content.utf8))]), slides: true)
        #expect(document.navigation == .slide)
        #expect(document.pages.map(\.html) == ["<p>Name Intro</p>", "<p>Name Slide 2</p>"])
        #expect(document.pages.map(\.title) == ["Intro", "page2"])
    }

    @Test func slideListNumbering() throws {
        func numbered(_ name: String, _ format: String = "1", _ suffix: String = ".") -> String {
            #"<text:list-style style:name="\#(name)"><text:list-level-style-number text:level="1" style:num-suffix="\#(suffix)" style:num-format="\#(format)"/></text:list-style>"#
        }
        func list(_ style: String, _ words: String...) -> String {
            #"<text:list text:style-name="\#(style)">"# + words.map { "<text:list-item><text:p>\($0)</text:p></text:list-item>" }.joined() + "</text:list>"
        }
        func cell(_ content: String) -> String { "<table:table-cell>\(content)</table:table-cell>" }
        let ns = [Self.office, Self.style, Self.text, Self.draw, Self.table].joined(separator: " ")
        let l7 = numbered("L7").replacingOccurrences(of: #"text:level="1""#, with: #"text:level="1" text:start-value="7""#)
        let freshToo = list("L3", "Fresh too").replacingOccurrences(of: "<text:list ", with: #"<text:list text:continue-numbering="false" "#)
        let content = "<office:document-content \(ns)><office:automatic-styles>\(numbered("L2"))\(numbered("L3"))\(l7)</office:automatic-styles><office:body><office:presentation><draw:page draw:name=\"Plan\"><draw:frame><draw:text-box>\(list("L2", "First"))\(list("L3", "Second", "Third"))<text:p>Note</text:p>\(list("L3", "Fresh"))\(freshToo)\(list("L7", "Seven"))</draw:text-box></draw:frame><draw:custom-shape>\(list("L3", "Shape"))</draw:custom-shape><draw:frame><table:table><table:table-row>\(cell(list("L2", "A")))\(cell(list("L3", "B")))</table:table-row></table:table></draw:frame></draw:page></office:presentation></office:body></office:document-content>"
        #expect(try open(content, slides: true) == [#"<ol><li><p>First</p></li></ol><ol start="2"><li><p>Second</p></li><li><p>Third</p></li></ol><p>Note</p><ol start="4"><li><p>Fresh</p></li></ol><ol><li><p>Fresh too</p></li></ol><ol start="7"><li><p>Seven</p></li></ol><ol><li><p>Shape</p></li></ol><table><tr><td><ol><li><p>A</p></li></ol></td><td><ol><li><p>B</p></li></ol></td></tr></table>"#])
        let formats = "<office:document-content \(ns)><office:automatic-styles>\(numbered("L2", "1", "."))\(numbered("L3", "a", ")"))\(numbered("L4", "1", "."))</office:automatic-styles><office:body><office:presentation><draw:page draw:name=\"Plan\"><draw:frame><draw:text-box>\(list("L2", "One", "Two"))\(list("L3", "Alpha", "Beta"))\(list("L4", "Three"))</draw:text-box></draw:frame></draw:page></office:presentation></office:body></office:document-content>"
        #expect(try open(formats, slides: true) == [#"<ol><li><p>One</p></li><li><p>Two</p></li></ol><ol type="a"><li data-odf-prefix="" data-odf-suffix=")" data-odf-format="a"><p>Alpha</p></li><li data-odf-prefix="" data-odf-suffix=")" data-odf-format="a"><p>Beta</p></li></ol><ol><li><p>Three</p></li></ol>"#])
    }

    @Test func textNotesAndUnsupportedXML() throws {
        let content = "<office:document-content \(Self.office) \(Self.text) \(Self.draw) \(Self.presentation)><office:body><office:text><text:p>Field<text:s text:c=\"0\"/> notes<text:note text:id=\"ftn1\" text:note-class=\"footnote\"><text:note-citation>1</text:note-citation><text:note-body>\n  <text:p>Sourced on site</text:p></text:note-body></text:note> today<text:note text:id=\"edn1\" text:note-class=\"endnote\"><text:note-citation>i</text:note-citation><text:note-body><text:h>Appendix</text:h></text:note-body></text:note></text:p></office:text></office:body></office:document-content>"
        #expect(try open(content, slides: false) == ["<p>Field notes<sup>1</sup> today<sup>i</sup></p><hr><p><sup>1</sup>Sourced on site</p><p><sup>i</sup></p><h2>Appendix</h2>"])
        let slide = "<office:document-content \(Self.office) \(Self.text) \(Self.draw) \(Self.presentation)><office:body><office:presentation><draw:page draw:name=\"Overview\"><text:h>Launch plan</text:h><presentation:notes><draw:frame><draw:text-box><text:p>Speaker only</text:p></draw:text-box></draw:frame></presentation:notes></draw:page></office:presentation></office:body></office:document-content>"
        #expect(try open(slide, slides: true) == ["<h2>Launch plan</h2>"])
        for source in [
            #"<!DOCTYPE x [<!ENTITY external SYSTEM "file:///etc/passwd">]><x>&external;</x>"#,
            #"<!DOCTYPE x [<!ENTITY e "boom">]><x>&e;</x>"#,
            "<html><body>" + String(repeating: "<!--", count: 2_000) + "</body></html>",
            "<html><body>" + String(repeating: "<![CDATA[", count: 2_000) + "</body></html>",
            #"<x a="<">y</x>"#,
        ] {
            #expect(throws: Odf.Failure.xmlInvalid) { try open(source, slides: false) }
        }
        let deep = String(repeating: "<text:span>", count: 150) + String(repeating: "</text:span>", count: 150)
        #expect(throws: Odf.Failure.xmlTooDeep) {
            try open("<office:document-content \(Self.office) \(Self.text)><office:body><office:text><text:p>\(deep)</text:p></office:text></office:body></office:document-content>", slides: false)
        }
        #expect(throws: Odf.Failure.noContent) { try Odf.open(ThemeImportTests.zip([("styles.xml", Data("<x/>".utf8))]), slides: false) }
        #expect(throws: Odf.Failure.pageCount) { try open("<office:document-content \(Self.office)/>", slides: true) }
    }

    @Test func shapeAndTitleStyles() throws {
        let ns = [Self.office, Self.style, Self.text, Self.draw, Self.fo].joined(separator: " ")
        let styles = ##"<office:document-styles \##(ns)><office:styles><style:style style:name="Graphic" style:family="graphic"/><style:style style:name="Shapes" style:family="graphic" style:parent-style-name="Graphic"><style:text-properties fo:font-size="18pt" fo:font-weight="bold"/></style:style><style:style style:name="Filled" style:family="graphic" style:parent-style-name="Shapes"><style:graphic-properties draw:fill="gradient"/></style:style><style:style style:name="Filled_20_Blue" style:display-name="Filled Blue" style:family="graphic" style:parent-style-name="Filled"><style:text-properties fo:color="#ffffff"/></style:style></office:styles></office:document-styles>"##
        let content = #"<office:document-content \#(ns)><office:automatic-styles><style:style style:name="gr1" style:family="graphic" style:parent-style-name="Filled_20_Blue"><style:graphic-properties fo:min-height="0cm" fo:min-width="0cm"/><style:paragraph-properties style:writing-mode="lr-tb"/></style:style><style:style style:name="gr2" style:family="graphic"><style:text-properties style:text-underline-style="solid" style:text-line-through-style="solid" style:text-position="sub 58%"/></style:style><style:style style:name="P1" style:family="paragraph"><style:text-properties style:text-underline-style="none" style:text-line-through-style="none" style:text-position="0%"/></style:style></office:automatic-styles><office:body><office:presentation><draw:page draw:name="page1"><draw:custom-shape draw:style-name="gr1" draw:layer="layout"><text:p>Filled blue label</text:p><draw:enhanced-geometry draw:type="rectangle"/></draw:custom-shape><draw:custom-shape draw:style-name="gr2"><text:p>Old price</text:p><text:p text:style-name="P1">New price</text:p></draw:custom-shape></draw:page></office:presentation></office:body></office:document-content>"#
        #expect(try open(content, styles: styles, slides: true) == ["<strong><p>Filled blue label</p></strong><p><sub><u><s>Old price</s></u></sub></p><p>New price</p>"])
        let ns2 = ns + " " + Self.presentation
        let titleStyles = #"<office:document-styles \#(ns2)><office:styles><style:style style:name="Sunset-title" style:family="presentation"><style:graphic-properties draw:fill="none"><text:list-style style:name="Sunset-title"><text:list-level-style-bullet text:level="1" text:bullet-char="●"><style:text-properties fo:font-size="45%"/></text:list-level-style-bullet></text:list-style></style:graphic-properties><style:text-properties fo:font-size="33pt" fo:font-style="normal" fo:font-weight="bold"/></style:style></office:styles></office:document-styles>"#
        let title = #"<office:document-content \#(ns2)><office:automatic-styles><style:style style:name="pr1" style:family="presentation" style:parent-style-name="Sunset-title"><style:graphic-properties fo:min-height="2.5cm"/></style:style></office:automatic-styles><office:body><office:presentation><draw:page draw:name="page1"><draw:frame presentation:style-name="pr1" draw:layer="layout" presentation:class="title"><draw:text-box><text:p>Quarterly results</text:p></draw:text-box></draw:frame></draw:page></office:presentation></office:body></office:document-content>"#
        #expect(try open(title, styles: titleStyles, slides: true) == ["<strong><p>Quarterly results</p></strong>"])
    }

    @Test func textLists() throws {
        let ns = [Self.office, Self.style, Self.text].joined(separator: " ")
        let brackets = #"<office:document-content \#(ns)><office:automatic-styles><text:list-style style:name="L1"><text:list-level-style-number text:level="1" style:num-suffix=")" style:num-format="1"/></text:list-style><text:list-style style:name="L2"><text:list-level-style-number text:level="1" style:num-prefix="(" style:num-suffix=")" style:num-format="i"/></text:list-style><text:list-style style:name="L3"><text:list-level-style-number text:level="1" style:num-suffix="." style:num-format="a"/></text:list-style></office:automatic-styles><office:body><office:text><text:list text:style-name="L1"><text:list-item><text:p>One</text:p></text:list-item></text:list><text:list text:style-name="L2"><text:list-item><text:p>Two</text:p></text:list-item></text:list><text:list text:style-name="L3"><text:list-item><text:p>Three</text:p></text:list-item></text:list></office:text></office:body></office:document-content>"#
        #expect(try open(brackets, slides: false) == [#"<ol><li data-odf-prefix="" data-odf-suffix=")" data-odf-format="1"><p>One</p></li></ol><ol type="i"><li data-odf-prefix="(" data-odf-suffix=")" data-odf-format="i"><p>Two</p></li></ol><ol type="a"><li><p>Three</p></li></ol>"#])
        let style = #"<text:list-style style:name="Numbered"><text:list-level-style-number text:level="1" text:start-value="2" style:num-format="1"/><text:list-level-style-number text:level="2" style:num-format="a"/></text:list-style>"#
        let nested = "<text:list><text:list-item><text:p>Subitem</text:p></text:list-item></text:list>"
        let markerless = squeeze("""
            <office:document-content \(ns)><office:automatic-styles>\(style)</office:automatic-styles><office:body><office:text>
              <text:list text:style-name="Numbered">
                <text:list-item>\(nested)</text:list-item>
                <text:list-item><text:p>Three</text:p></text:list-item>
                <text:list-item>\(nested)</text:list-item>
                <text:list-item><text:p>Four</text:p></text:list-item>
              </text:list>
              <text:list text:style-name="Numbered" text:continue-numbering="true" xml:id="second">
                <text:list-item text:start-value="19">\(nested)</text:list-item>
                <text:list-item><text:p>Five</text:p></text:list-item>
              </text:list>
              <text:list text:style-name="Numbered" text:continue-list="second">
                <text:list-item><text:p>Six</text:p></text:list-item>
                <text:list-item text:start-value="7"><text:p>Seven</text:p>\(nested)</text:list-item>
              </text:list>
            </office:text></office:body></office:document-content>
            """)
        let sublist = #"<ol type="a"><li><p>Subitem</p></li></ol>"#
        #expect(try open(markerless, slides: false) == [
            #"<ol start="3">\#(sublist)<li><p>Three</p></li>\#(sublist)<li><p>Four</p></li></ol>"#
                + #"<ol start="5">\#(sublist)<li><p>Five</p></li></ol>"#
                + #"<ol start="6"><li><p>Six</p></li><li value="7"><p>Seven</p>\#(sublist)</li></ol>"#,
        ])
        let unmarked = squeeze("""
            <office:document-content \(ns)><office:automatic-styles>
              <text:list-style style:name="Steps">
                <text:list-level-style-number text:level="1" style:num-format=""/>
                <text:list-level-style-number text:level="2" style:num-format="a"/>
              </text:list-style>
            </office:automatic-styles><office:body><office:text>
              <text:list text:style-name="Steps"><text:list-item><text:p>Note</text:p>
                <text:list><text:list-item><text:p>Letter</text:p></text:list-item></text:list>
              </text:list-item></text:list>
            </office:text></office:body></office:document-content>
            """)
        #expect(try open(unmarked, slides: false) == [#"<ul data-odf-unmarked><li><p>Note</p><ol type="a"><li><p>Letter</p></li></ol></li></ul>"#])
        let bullets = squeeze("""
            <office:document-content \(Self.office) \(Self.text) \(Self.draw)><office:body><office:presentation><draw:page draw:name="Slide"><draw:frame><draw:text-box>
              <text:list>
                <text:list-item><text:soft-page-break/><text:list>
                  <text:list-item><text:p>Indented first</text:p></text:list-item>
                  <text:list-item><text:list><text:list-item><text:p>Deep</text:p></text:list-item></text:list></text:list-item>
                </text:list></text:list-item>
                <text:list-item><text:p>Top</text:p></text:list-item>
              </text:list>
            </draw:text-box></draw:frame></draw:page></office:presentation></office:body></office:document-content>
            """)
        #expect(try open(bullets, slides: true) == ["<ul><ul><li><p>Indented first</p></li><ul><li><p>Deep</p></li></ul></ul><li><p>Top</p></li></ul>"])
    }

    @Test func textParagraphsAndMarks() throws {
        let ns = [Self.office, Self.style, Self.text, Self.fo].joined(separator: " ")
        let blank = #"<office:document-content \#(ns)><office:automatic-styles><style:style style:name="T1" style:family="text"><style:text-properties text:display="none"/></style:style></office:automatic-styles><office:body><office:text><text:p>Dear team,</text:p><text:p/><text:p><text:soft-page-break/></text:p><text:p><text:bookmark text:name="_GoBack"/></text:p><text:p><text:span text:style-name="T2"/></text:p><text:p><text:span text:style-name="T1">Draft</text:span></text:p><text:p>Thanks</text:p><text:h text:outline-level="1"/></office:text></office:body></office:document-content>"#
        #expect(try open(blank, slides: false) == ["<p>Dear team,</p><p><br></p><p><br></p><p><br></p><p><br></p><p></p><p>Thanks</p><h1><br></h1>"])
        let off = #"<office:document-content \#(ns)><office:automatic-styles><style:style style:name="P1" style:family="paragraph" style:parent-style-name="Standard"><style:text-properties style:text-line-through-style="solid" style:text-line-through-type="single" style:text-underline-style="solid" style:text-underline-width="auto" style:text-underline-color="font-color"/></style:style><style:style style:name="T1" style:family="text"><style:text-properties style:text-line-through-style="none" style:text-line-through-type="none" style:text-underline-style="none"/></style:style></office:automatic-styles><office:body><office:text><text:p text:style-name="P1">Underlined <text:span text:style-name="T1">plain</text:span> end</text:p><text:p text:style-name="P1">Outer <text:span><text:span text:style-name="T1">nested</text:span></text:span></text:p><text:p text:style-name="P1">word<text:note text:id="ftn1" text:note-class="footnote"><text:note-citation>1</text:note-citation><text:note-body><text:p>note</text:p></text:note-body></text:note></text:p></office:text></office:body></office:document-content>"#
        #expect(try open(off, slides: false) == ["<p><u><s>Underlined </s></u><span>plain</span><u><s> end</s></u></p><p><u><s>Outer </s></u><span><span>nested</span></span></p><p><u><s>word</s></u><u><s><sup>1</sup></s></u></p><hr><p><sup>1</sup>note</p>"])
        let ns2 = [Self.office, Self.style, Self.text, Self.draw, Self.svg, Self.fo, Self.xlink].joined(separator: " ")
        let frames = #"<office:document-content \#(ns2)><office:automatic-styles><style:style style:name="P2" style:family="paragraph"><style:text-properties fo:font-weight="bold"/></style:style><style:style style:name="T1" style:family="text"><style:text-properties fo:font-style="italic"/></style:style><style:style style:name="P1" style:family="paragraph" style:parent-style-name="Standard"><style:text-properties style:text-underline-style="solid" style:text-underline-width="auto" style:text-underline-color="font-color" fo:font-weight="bold"/></style:style><style:style style:name="fr1" style:family="graphic" style:parent-style-name="Frame"><style:graphic-properties style:vertical-pos="top" style:vertical-rel="paragraph-content" style:horizontal-pos="center" style:horizontal-rel="paragraph-content"/></style:style></office:automatic-styles><office:body><office:text><text:p text:style-name="P1"><draw:frame draw:style-name="fr1" draw:name="Frame1" text:anchor-type="paragraph" svg:width="1.9689in" draw:z-index="0"><draw:text-box fo:min-height="0in"><text:p text:style-name="Frame_20_contents">Inside frame</text:p></draw:text-box></draw:frame>Bold intro tail</text:p><text:p text:style-name="P2">Bold <text:a xlink:type="simple" xlink:href="https://example.com/">link <draw:frame draw:name="F1" text:anchor-type="as-char" svg:width="1in"><draw:text-box><text:p text:style-name="Frame_20_contents">In link</text:p></draw:text-box></draw:frame> more</text:a></text:p><text:p text:style-name="P2">Bold <text:span text:style-name="T1"><draw:frame draw:name="F2" text:anchor-type="as-char" svg:width="1in"><draw:text-box><text:p text:style-name="Frame_20_contents">In span</text:p></draw:text-box></draw:frame></text:span> end</text:p></office:text></office:body></office:document-content>"#
        #expect(try open(frames, slides: false) == ["<p><p>Inside frame</p><strong><u>Bold intro tail</u></strong></p><p><strong>Bold link </strong><p>In link</p><strong> more</strong></p><p><strong>Bold </strong><span><p>In span</p></span><strong> end</strong></p>"])
        let spanFrame = #"<office:document-content \#(ns2)><office:automatic-styles><style:style style:name="T1" style:family="text"><style:text-properties fo:font-style="italic" fo:font-weight="bold"/></style:style><style:style style:name="fr1" style:family="graphic" style:parent-style-name="Frame"><style:graphic-properties style:vertical-pos="top" style:vertical-rel="baseline"/></style:style></office:automatic-styles><office:body><office:text><text:p text:style-name="Standard">Start <text:span text:style-name="T1">bold </text:span><text:span text:style-name="T1"><draw:frame draw:style-name="fr1" draw:name="Frame1" text:anchor-type="as-char" svg:width="2in" draw:z-index="0"><draw:text-box fo:min-height="0.3in"><text:p text:style-name="Standard">Inside frame</text:p></draw:text-box></draw:frame></text:span><text:span text:style-name="T1"><text:s/>after</text:span> end</text:p></office:text></office:body></office:document-content>"#
        #expect(try open(spanFrame, slides: false) == ["<p>Start <span><strong><em>bold </em></strong></span><span><p>Inside frame</p></span><span><strong><em><span data-odf-whitespace> </span>after</em></strong></span> end</p>"])
        let normal = #"<office:document-content \#(ns)><office:automatic-styles><style:style style:name="P1" style:family="paragraph"><style:text-properties fo:font-weight="normal" fo:font-style="normal"/></style:style></office:automatic-styles><office:body><office:text><text:p>Body<text:note text:id="ftn1" text:note-class="footnote"><text:note-citation>1</text:note-citation><text:note-body><text:p text:style-name="P1">Note</text:p></text:note-body></text:note></text:p></office:text></office:body></office:document-content>"#
        #expect(try open(normal, slides: false) == ["<p>Body<sup>1</sup></p><hr><p data-odf-normal-weight data-odf-normal-style><sup>1</sup>Note</p>"])
    }

    @Test func untrustedArchivePaths() {
        #expect(Odf.archivePath("content.xml", "Pictures/a.png") == "Pictures/a.png")
        #expect(Odf.archivePath("OEBPS/text/c.xhtml", "../img/a%20b.png?x#y") == "OEBPS/img/a b.png")
        for bad in ["/etc/passwd", "\\x", "https://example.com/a.png", "../a.png", "%zz"] { #expect(Odf.archivePath("content.xml", bad) == nil) }
        #expect(throws: Odf.Failure.repeatedInvalid) { try Odf.repeatCount("1.5", max: 9) }
        #expect(throws: Odf.Failure.repeatedInvalid) { try Odf.repeatCount("1e400", max: 9) }
        #expect((try? Odf.repeatCount("999999999", max: 50)) == 50)
    }

    /// T3's apps/web/test/fixtures/file-passwords/locked.odt, whose password is "open me".
    @Test func passwordProtectedDocument() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/t3/locked.odt")
        let data = try Data(contentsOf: url)
        #expect(throws: Odf.Failure.encryption(.passwordRequired)) { try Odf.open(data, slides: false) }
        #expect(throws: Odf.Failure.encryption(.passwordIncorrect)) { try Odf.open(data, slides: false, password: "wrong") }
        let html = try Odf.open(data, slides: false, password: "open me").pages.map(\.html).joined()
        #expect(html.contains("Unlocked"), "\(html)")
    }
}
