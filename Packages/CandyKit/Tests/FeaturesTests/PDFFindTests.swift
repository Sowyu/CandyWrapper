import AppKit
import PDFKit
import Testing
@testable import Features

struct PDFFindTests {
    /// pdfLayout.test.ts `pdfFindIncludes` cases at 6347.
    @Test(arguments: [
        ("Q3 quarterly\noutlook ahead, the quar-\nterly report", "Quarterly  OUTLOOK", true),
        ("Q3 quarterly\noutlook ahead, the quar-\nterly report", "quarterly report", true),
        ("Q3 quarterly\noutlook ahead, the quar-\nterly report", "bud-get", false),
        ("Q3 quarterly\noutlook ahead, the quar-\nterly report", " ", false),
        ("Q3 Quarterly\noutlook", "QUARTERLY", true),
        ("Milk: ½ cup", "1/2 cup", true),
        ("1/4 cup", "¼ cup", true),
        ("ΟΣ", "οσ", true),
        ("COVID\u{2010}19 cases rose", "covid-19 cases", true),
        ("İSTANBUL Şubesi", "istanbul", true),
        ("İzmir", "İZMİR", true),
        ("Cafe\u{0301} au lait", "caf\u{00E9}", true),
        ("ΜΑΙ\u{0308}\u{0301}ΟΥ", "μα\u{0390}ου", true),
        ("季度\n报告", "季度报告", true),
        ("四半期\nレポート", "四半期レポート", true),
        ("季度 报告", "季度报告", false),
        ("人々\nの暮らし", "人々の暮らし", true),
        ("cases of COVID-\n19 rose in 2020-\n2021", "COVID-19", true),
        ("cases of COVID-\n19 rose in 2020-\n2021", "2020-2021", true),
        ("cases of COVID-\n19 rose in 2020-\n2021", "COVID- 19", false),
        ("a list -\nitem", "list - item", true),
        ("COVID-\n\n19", "COVID-19", false),
    ])
    func includes(_ page: String, _ query: String, _ expected: Bool) {
        #expect(PDFFind.includes(page, query) == expected, "\(page) / \(query)")
    }

    /// 76531c91d5: the marks find a Greek word-final sigma whichever case the page and the query use, as
    /// `pdfFindMatchRuns(["Ο", "Σ"], "ΟΣ")` does. `reveal` marks with this search.
    @Test(arguments: [("ΟΣ", "οσ"), ("ΟΣ", "ΟΣ"), ("λόγος", "ΛΟΓΟΣ"), ("ΛΟΓΟΣ", "λογος")])
    func greekMarks(_ page: String, _ query: String) {
        #expect((page as NSString).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]).location == 0, "\(page) / \(query)")
    }

    /// Three pages, the query on the first and third: the count is pages, Enter steps through them and wraps,
    /// Shift+Enter goes back, and Esc empties the field and drops the page text.
    @MainActor @Test func findStepsThroughMatchingPages() async throws {
        let view = PDFFileView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        #expect(view.show(Self.pdf(pages: ["Quarterly outlook", "Filler", "The quarterly report"])))
        view.showFind()
        #expect(view.isFindShown)
        view.findWidget.field.text = "QUARTERLY"
        view.findWidget.field.onChange?("QUARTERLY")
        for _ in 0..<100 where view.matches.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(view.matches == [0, 2])
        #expect(view.findWidget.countText == "1/2")
        view.step(1)
        #expect(view.findWidget.countText == "2/2")
        #expect(view.pdf.currentPage == view.pdf.document?.page(at: 2))
        view.step(1)
        #expect(view.match == 0)
        view.step(-1)
        #expect(view.match == 1)
        view.closeFind()
        #expect(!view.isFindShown && view.matches.isEmpty && view.findWidget.field.text.isEmpty)
        #expect(!view.show(Data("not a pdf".utf8)))
    }

    static func pdf(pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let consumer = CGDataConsumer(data: data)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for text in pages {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
            context.textPosition = CGPoint(x: 20, y: 100)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
