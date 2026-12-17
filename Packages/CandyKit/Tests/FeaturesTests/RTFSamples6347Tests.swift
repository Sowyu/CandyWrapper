import Foundation
import Testing
@testable import Features

/// T3's RTF preview samples from FilePreviewPanel.test.ts at 6347, run through AppKit's reader. T3 parses RTF
/// itself; CandyWrapper uses AppKit. On macOS 27.2 AppKit differs from T3 here:
/// - A Word or LibreOffice text box (`\shptxt`) loses its text; only a plain `\shprslt` fallback shows (#44598).
/// - A footnote's mark and text are dropped: `A{\super\chftn}…B` reads "AB" (#45559).
/// - Table cells go on separate lines instead of one tab-separated row, also nested ones (#44694, #44379, #44910).
/// - `\uc0舲` in a cell comes out as mojibake instead of a line break (#44694).
/// - A MACROBUTTON placeholder without a result loses its text ("fill me") (#56501, #56599).
/// What it gets right: a plain text box fallback, `\fldrslt` results, and hidden `\v` text stays hidden.
struct RTFSamples6347Tests {
    static let samples: [(String, String)] = [
        ("textBoxWord", #"{\rtf1\ansi Before\par{\shp{\*\shpinst\shpleft0{\sp{\sn shapeType}{\sv 202}}{\shptxt\pard Trucks leave at noon\par}}{\shprslt{\*\do\dobxcolumn{\dptxbx{\dptxbxtext\pard Trucks leave at noon\par}}}}}After\par}"#),
        ("textBoxPlain", #"{\rtf1\ansi Before\par{\shp{\*\shpinst\shpleft0{\sp{\sn shapeType}{\sv 202}}{\shptxt\pard Trucks leave at noon\par}}{\shprslt\pard Trucks leave at noon\par}}After\par}"#),
        ("textBoxLibreOffice", #"{\rtf1\ansi Before\par{\shp{\*\shpinst\shpleft0{\sp{\sn shapeType}{\sv 202}}{\shptxt\pard Trucks leave at noon\par}}}After\par}"#),
        ("footnote", #"{\rtf1 A{\super\chftn}{\*"# + String(repeating: "\r\n", count: 40) + #"\footnote\pard{\super\chftn} Comment.}B}"#),
        ("cellParagraphs", #"{\rtf1\ansi\trowd\cellx1000\cellx2000\pard\intbl Apples\par\pard\intbl green\cell\pard\intbl 3\cell\row\pard After\par}"#),
        ("cellTextEdit", "{\\rtf1\\ansi\\trowd\\cellx1000\\cellx2000\\pard\\intbl\\itap1 Apples\\\ngreen\\cell \\pard\\intbl 3\\cell\\row\\pard After\\par}"),
        ("cellLine", #"{\rtf1\ansi\trowd\cellx1000\cellx2000\pard\intbl Apples\line green\cell\pard\intbl 3\cell\row\pard After\par}"#),
        ("cellU8232", #"{\rtf1\ansi\trowd\cellx1000\cellx2000\pard\intbl Apples\uc0舲 green\cell\pard\intbl 3\cell\row\pard After\par}"#),
        ("nestedCells", #"{\rtf1\ansi\trowd\cellx3000\pard\intbl\itap2 Inner A\nestcell\pard\intbl\itap2 Inner B\nestcell{\*\nesttableprops\trowd\cellx1500\cellx3000\nestrow}\pard\intbl\itap1\cell\row}"#),
        ("nestedRows", #"""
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
        """#),
        ("macrobutton", #"{\rtf1\ansi Name: {\field{\*\fldinst MACROBUTTON  None fill me}} {\v{\field{\*\fldinst MACROBUTTON  None secret}}}{\field{\*\fldinst MACROBUTTON NoMacro [old]}{\fldrslt [shown]}}{\field{\*\fldinst MACROBUTTON NoMacro}{\fldrslt  once}}\par}"#),
    ]

    private func text(_ name: String) -> String? {
        Self.samples.first { $0.0 == name }.flatMap { RTFFileView.parse(Data($0.1.utf8))?.string }
    }

    /// The parts AppKit gets right, so a macOS change that breaks them shows.
    @Test func whatAppKitKeeps() {
        #expect(text("textBoxPlain") == "Before\nTrucks leave at noon\nAfter\n")
        #expect(text("macrobutton")?.contains("[shown] once") == true)
        #expect(text("macrobutton")?.contains("secret") == false)
        #expect(text("nestedRows")?.contains("Bolts") == true)
        for (name, _) in Self.samples { #expect(text(name) != nil, "\(name)") }
    }

    /// Truncated RTF of every sample parses or fails without trapping.
    @Test func truncatedSamplesNeverTrap() {
        for (_, source) in Self.samples {
            let bytes = Data(source.utf8)
            for cut in [1, 7, bytes.count / 2, bytes.count - 1] { _ = RTFFileView.parse(bytes.prefix(cut)) }
        }
    }
}
