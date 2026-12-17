import Foundation
import Testing
@testable import Features

/// T3's `openRtf` cases (6360 FilePreviewPanel.test.ts:102-265, and the text box, footnote and table cases of
/// #44598, #45559, #44694, #44379 and #44910).
struct RtfTests {
    private func pages(_ source: String) throws -> [String] {
        try Rtf.open(Data(source.utf8)).pages.map(\.html)
    }
    private func page(_ source: String) throws -> String { try pages(source)[0] }
    private func p(_ html: String) -> String { "<p data-rtf-whitespace>\(html)</p>" }

    @Test func formattingAndUnicode() throws {
        let html = try page(#"{\rtf1\ansi{\fonttbl{\f0 Hidden font;}}Hello \b bold\b0\par Unicode: \u945?{\*\unknown hidden\_\emspace\zwj}{\field{\*\fldinst HYPERLINK "https://example.com"}{\fldrslt visible}}}"#)
        #expect(html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression) == "Hello boldUnicode: αvisible")
        #expect(html.contains("<strong>") && !html.contains("https:"))
        let table: [(String, [String])] = [
            ("{\\rtf1\\ansi\\b \\uc0\\u55357 \\u56960  Launch\\b0  \\i\\uc1\\u-10187?\\u-8904?\\i0}", [p("<strong>🚀 Launch</strong> <em>𝔸</em>")]),
            ("{\\rtf1\\b\\uc1\\u-10179\\_\\uc0\\u-8576 }", [p("<strong>🚀</strong>")]),
            (#"{\rtf1\ansi\uc11\u945abcdefghijkZ}"#, [p("αZ")]),
            (#"{\rtf1\ansi kit 42-\zwnbo A}"#, [p("kit 42-\u{2060}A")]),
            ("{\\rtf1\\b A\\u66\\\nC\\par D}", [p("<strong>ABC</strong><br><strong>D</strong>")]),
            (#"{\rtf1\uc0 A\u8232 B\u8233 \pagebb C}"#, [p("A<br>B<br>"), p("C")]),
            (#"{\rtf1\ansi{\ul single} {\uldb double\uldb0  plain} {\ulw words} {\uld dotted} {\ulwave wave} {\ulc1 color}}"#,
             [p("<u>single</u> <u>double</u> plain <u>words</u> <u>dotted</u> <u>wave</u> color")]),
            (#"{\rtf1\ansi{\strike old} \strike on\strike0  off \striked1 dbl\striked0  plain x\super 2\nosupersub+H\sub 2\super+\nosupersub O {\sub scoped} \strike\super both\plain  reset}"#,
             [p("<s>old</s> <s>on</s> off <s>dbl</s> plain x<sup>2</sup>+H<sub>2</sub><sup>+</sup>O <sub>scoped</sub> <sup><s>both</s></sup> reset")]),
            // An escaped character in a \u word's place stays escaped.
            (#"{\rtf1\uc0 a\u60 b}"#, [p("a&lt;b")]),
        ]
        for (source, expected) in table { #expect(try pages(source) == expected, "\(source)") }
    }

    @Test func listBullets() throws {
        let table: [(String, String)] = [
            // LibreOffice, however the marker names its font (#56384).
            (#"{\rtf1\ansi\deff4{\fonttbl{\f4 Calibri;}{\f6 Wingdings;}{\f8 Symbol;}}{\listtext\pard\plain \rtlch\af8 \ltrch\dbch\af8 \u61623\'3f\tab}one\par{\listtext\pard\plain  \u61607\'3f\tab}two\par{\listtext\pard\plain \f6 \u-3929\'3f\tab}three\par body \u61623\'3f}"#,
             "\u{2022}\tone<br> \u{25aa}\ttwo<br>\u{25aa}\tthree<br>body \u{f0b7}"),
            // Word's symbol font bytes (#56476).
            (#"{\rtf1\ansi\deff0{\fonttbl{\f0 Times New Roman;}{\f3\fcharset2 Symbol;}{\f10\fnil\fcharset2 Wingdings;}{\f11\fcharset0 Courier New;}}{\listtext\pard\plain \f3\loch\af3\hich\f3 \'b7\tab}one\par{\listtext\pard\plain \f11 o\tab}two\par{\listtext\pard\plain \f10\loch\af10\hich\f10 \'a7\tab}three\par body {\f3 \'b7}}"#,
             "\u{2022}\tone<br>o\ttwo<br>\u{25aa}\tthree<br>body \u{b7}"),
            // WordPad's \pntext (#56558).
            (#"{\rtf1\ansi\deff0{\fonttbl{\f0\fswiss\fcharset0 Arial;}{\f1\fnil\fcharset2 Symbol;}}\pard{\pntext\f1\'B7\tab}{\*\pn\pnlvlblt\pnf1\pnindent0{\pntxtb\'B7}}\fi-720\li720 one\par{\pntext\f0 1.\tab}two\par}"#,
             "\u{2022}\tone<br>1.\ttwo<br>"),
        ]
        for (source, expected) in table { #expect(try page(source) == p(expected)) }
    }

    /// #56501, #56599.
    @Test func macroButtonPlaceholders() throws {
        let source = #"{\rtf1\ansi Name: {\field{\*\fldinst MACROBUTTON  None "# + "\r\n" + #" fill me}} {\field{\*\fldinst MACROBUTTON  None caf\u233\'e9 \u1048\'3f\u1084\'3f\u1103\'3f \u21517\'3f\u21069\'3f a \{b\} c\\d}} {\v{\field{\*\fldinst MACROBUTTON  None secret}}}{\field{\*\fldinst MACROBUTTON NoMacro [old]}{\fldrslt [shown]}}{\field{\*\fldinst MACROBUTTON NoMacro}{\fldrslt  once}}\par}"#
        #expect(try page(source) == p("Name: fill me caf\u{e9} \u{418}\u{43c}\u{44f} \u{540d}\u{524d} a {b} c\\d [shown] once<br>"))
    }

    @Test func codePages() throws {
        let mac = #"\'8f\'f0\'e8 \'a2\'b6\'ff"#
        let table: [(String, String)] = [
            (#"{\rtf1\ansi\ansicpg10007 "# + mac + "}", "При ¢∂¤"),
            (#"{\rtf1\ansi{\fonttbl{\f0\fcharset89 Mac;}}\f0 "# + mac + "}", "При ¢∂¤"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg10007 Mac;}}\f0 "# + mac + "}", "При ¢∂¤"),
            (#"{\rtf1\ansi\ansicpg20866 \'f0\'d2\'c9}"#, "При"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg20866 K;}}\f0 \'f0\'d2\'c9}"#, "При"),
            (#"{\rtf1\ansi\ansicpg21866 \'a6\'a7}"#, "ії"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg21866 K;}}\f0 \'a6\'a7}"#, "ії"),
            (#"{\rtf1\ansi\ansicpg65001 A{\b \'ef\'bb\'bfB}}"#, "A<strong>\u{FEFF}B</strong>"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg65001 U;}}\f0 A{\b \'ef\'bb\'bfB}}"#, "A<strong>\u{FEFF}B</strong>"),
            (#"{\rtf1\ansi\ansicpg65001{\fonttbl{\f0\fcharset1 U;}}\f0 A{\b \'ef\'bb\'bfB}}"#, "A<strong>\u{FEFF}B</strong>"),
            (#"{\rtf1\ansi{\fonttbl{\f0\fcharset1 A;}}\ansicpg1251\f0 \'cf\'f0\'e8}"#, "При"),
            (#"{\rtf1\ansi{\fonttbl{\f0\fcharset204\fcharset1 A;}}\ansicpg1250\f0 \'e8}"#, "č"),
            (#"{\rtf1\ansi\ansicpg1251{\fonttbl{\f0\fcharset0 A;}}\f0 \'cf\'f0\'e8}"#, "Ïðè"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg1251\fcharset1 A;}}\f0 \'df}"#, "Я"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg1251 A;}{\f0\fcharset0 B;}}\f0 \'df}"#, "ß"),
            (#"{\rtf1\ansi\ansicpg28595 \'bf\'e0\'d8}"#, "При"),
            (#"{\rtf1\ansi{\fonttbl{\f0\cpg28592 I;}}\f0 \'e8}"#, "č"),
        ]
        for (source, expected) in table { #expect(try page(source) == p(expected), "\(source)") }
        #expect(throws: Rtf.Failure.codePage) { try Rtf.open(Data(#"{\rtf1\ansicpg437 x}"#.utf8)) }
    }

    /// #44598: a text box shows once, without its shape properties or Word's drawing for older readers.
    @Test func textBoxes() throws {
        for result in ["", #"{\shprslt{\*\do\dobxcolumn{\dptxbx{\dptxbxtext\pard Trucks leave at noon\par}}}}"#, #"{\shprslt\pard Trucks leave at noon\par}"#] {
            let source = #"{\rtf1\ansi Before\par{\shp{\*\shpinst\shpleft0{\sp{\sn shapeType}{\sv 202}}{\shptxt\pard Trucks leave at noon\par}}"# + result + #"}After\par}"#
            #expect(try page(source) == p("Before<br>Trucks leave at noon<br>After<br>"))
        }
    }

    /// #45559.
    @Test func footnotesAfterBlankLines() throws {
        let source = #"{\rtf1 A{\super\chftn}{\*"# + String(repeating: "\r\n", count: 40) + #"\footnote\pard{\super\chftn} Comment.}B}"#
        #expect(try page(source) == p("A<sup>1</sup>B") + "<hr>" + p("<sup>1</sup> Comment."))
    }

    /// #44694, #44379, #44910.
    @Test func tables() throws {
        for cell in [#"\pard\intbl Apples\par\pard\intbl green\cell"#, "\\pard\\intbl\\itap1 Apples\\\ngreen\\cell ",
                     #"\pard\intbl Apples\line green\cell"#, #"\pard\intbl Apples\uc0\u8232 green\cell"#] {
            let source = #"{\rtf1\ansi\trowd\cellx1000\cellx2000"# + cell + #"\pard\intbl 3\cell\row\pard After\par}"#
            #expect(try page(source) == p("Apples green\t3\t<br>After<br>"), "\(cell)")
        }
        // T3 compares this one's text without tags.
        let nested = try page(#"{\rtf1\ansi\trowd\cellx3000\pard\intbl\itap2 Inner A\nestcell\pard\intbl\itap2 Inner B\nestcell{\*\nesttableprops\trowd\cellx1500\cellx3000\nestrow}\pard\intbl\itap1\cell\row}"#)
        #expect(nested.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression) == "Inner A\tInner B\t")
        let rows = #"""
        {\rtf1\ansi
        \pard Before table\par
        \trowd\cellx3000
        \pard\intbl\itap2 Item\nestcell\pard\intbl\itap2 Quantity\nestcell
        {\*\nesttableprops\trowd\cellx1500\cellx3000\nestrow}{\nonesttables\par}
        \pard\intbl\itap2 Bolts\nestcell\pard\intbl\itap2 Four\nestcell
        {\*\nesttableprops\trowd\cellx1500\cellx3000\nestrow}{\nonesttables\par}
        \pard\intbl\itap1\cell\row
        \pard After table\par
        }
        """#
        #expect(try page(rows) == p("Before table<br>Item\tQuantity\t<br>Bolts\tFour\t<br>After table<br>"))
        let boundaries: [(String, String)] = [
            (#"A{\*\nesttableprops{\*\vendor\nestrow}\nestrow}B"#, "A<br>B"),
            (#"{\intbl\itap2 A\nestcell}{\*\nesttableprops\nestrow}{\nonesttables\par}{\intbl\itap2 B\nestcell}{\*\nesttableprops\nestrow}"#, "A\t<br>B\t<br>"),
            (#"\intbl A\nestcell\nestrow B\nestcell\nestrow"#, "A\t<br>B\t<br>"),
        ]
        for (source, expected) in boundaries { #expect(try page(#"{\rtf1\ansi "# + source + "}") == p(expected)) }
    }

    @Test func untrustedInput() throws {
        #expect(throws: Rtf.Failure.invalid) { try Rtf.open(Data("not rtf".utf8)) }
        #expect(throws: Rtf.Failure.damaged) { try Rtf.open(Data(#"{\rtf1 {a}"#.utf8)) }
        #expect(throws: Rtf.Failure.damaged) { try Rtf.open(Data(#"{\rtf1 a}}"#.utf8)) }
        #expect(throws: Rtf.Failure.tooDeep) { try Rtf.open(Data((#"{\rtf1 "# + String(repeating: "{", count: 200)).utf8)) }
        #expect(throws: Rtf.Failure.byteEscape) { try Rtf.open(Data(#"{\rtf1 \'zz}"#.utf8)) }
        #expect(throws: Rtf.Failure.binaryData) { try Rtf.open(Data(#"{\rtf1 \bin99999999999999999999999 x}"#.utf8)) }
        #expect(throws: Rtf.Failure.tooManyPages) { try Rtf.open(Data((#"{\rtf1 "# + String(repeating: #"a\page "#, count: 501) + "}").utf8)) }
        // \bin skips its bytes, braces included; huge numbers saturate instead of trapping.
        let huge = try page(#"{\rtf1 a\bin3 {{{b\u99999999999999999999 c\uc99999999999999999999 d}"#)
        #expect(huge.hasPrefix("<p data-rtf-whitespace>ab") && huge.hasSuffix("d</p>"))
        // Every prefix of a sample parses or fails without trapping.
        let sample = Data(#"{\rtf1\ansi{\fonttbl{\f0\cpg1251 A;}}\upr{a}{\*\ud{\u945?}}\f0 \'cf{\field{\*\fldinst MACROBUTTON  None x}}\bin2 ab\page}"#.utf8)
        for cut in 0...sample.count { _ = try? Rtf.open(sample.prefix(cut)) }
    }

    /// `\upr` shows its Unicode group, not its ANSI one.
    @Test func unicodePairs() throws {
        #expect(try page(#"{\rtf1 {\upr{ansi}{\*\ud{\u945?}}}}"#) == p("α"))
    }
}
