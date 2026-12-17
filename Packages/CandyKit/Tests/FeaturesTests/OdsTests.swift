import Foundation
import Testing
@testable import Features

/// The `.ods` reader against content.xml written here, following extendedDocumentPreview.ts `openDocument` at 6360.
struct OdsTests {
    private func content(_ tables: String, styles: String = "") -> Data {
        Data(("""
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" \
        xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" \
        xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
        <office:automatic-styles>\(styles)</office:automatic-styles><office:body><office:spreadsheet>\(tables)</office:spreadsheet></office:body>
        </office:document-content>
        """).utf8)
    }

    @Test func readsVisibleSheetsWithRealPositions() throws {
        let hiddenStyle = #"<style:style style:name="ta2" style:family="table"><style:table-properties table:display="false"/></style:style>"#
        let first = #"<table:table table:name="Budget"><table:table-column/><table:table-column table:visibility="collapse"/><table:table-column table:number-columns-repeated="2"/>"#
            + #"<table:table-row><table:table-cell><text:p>a<text:s text:c="2"/>b</text:p><text:p>line</text:p></table:table-cell>"#
            + #"<table:table-cell><text:p>hidden</text:p></table:table-cell><table:table-cell office:value-type="float" office:value="3"/>"#
            + #"<table:table-cell><office:annotation><text:p>note</text:p></office:annotation><draw:frame><text:p>drawn</text:p></draw:frame><text:p>kept</text:p></table:table-cell></table:table-row>"#
            + #"<table:table-row table:visibility="filter"><table:table-cell><text:p>filtered</text:p></table:table-cell></table:table-row>"#
            + #"<table:table-row table:number-rows-repeated="2"/>"#
            + #"<table:table-row table:number-rows-repeated="2"><table:table-cell table:number-columns-repeated="2"><text:p>x</text:p></table:table-cell><table:covered-table-cell><text:p>merged</text:p></table:covered-table-cell></table:table-row>"#
            + "</table:table>"
        let secret = #"<table:table table:name="Secret" table:style-name="ta2"><table:table-row><table:table-cell><text:p>s</text:p></table:table-cell></table:table-row></table:table>"#
        let empty = #"<table:table table:name=" "/>"#
        let sheets = try Ods.sheets(content(first + secret + empty, styles: hiddenStyle))
        #expect(sheets.count == 2)
        let budget = sheets[0]
        #expect(budget.name == "Budget")
        #expect(budget.rows == [["a  b\nline", "3", "kept"], [], [], ["x"], ["x"]])
        #expect(budget.columnIndexes?.prefix(3) == [0, 2, 3])
        #expect(budget.rowIndexes == [0, 2, 3, 4, 5])
        #expect(!budget.truncated)
        #expect(Ods.grid(budget)[0].prefix(4) == ["", "A", "C", "D"])
        #expect(Ods.grid(budget).map(\.first) == ["", "1", "3", "4", "5", "6"])
        #expect(sheets[1].name == nil && sheets[1].rows.isEmpty)
        #expect(Ods.copyText(budget) == "a  b\nline\t3\tkept\n\n\nx\nx")
    }

    @Test func capsRepeatsAndRejectsBadContent() throws {
        let tall = #"<table:table><table:table-row table:number-rows-repeated="1048576"><table:table-cell table:number-columns-repeated="16384"><text:p>v</text:p></table:table-cell></table:table-row></table:table>"#
        let sheet = try #require(try Ods.sheets(content(tall)).first)
        #expect(sheet.rows.count == 500 && sheet.columns == 50 && sheet.truncated)
        #expect(throws: Ods.Failure.repeatedInvalid) {
            try Ods.sheets(content(#"<table:table><table:table-row table:number-rows-repeated="-1"/></table:table>"#))
        }
        #expect(throws: Ods.Failure.sheetCount) { try Ods.sheets(content("")) }
        let big = String(repeating: "z", count: 10_001)
        #expect(throws: Ods.Failure.cellTooLarge) {
            try Ods.sheets(content(#"<table:table><table:table-row><table:table-cell><text:p>\#(big)</text:p></table:table-cell></table:table-row></table:table>"#))
        }
        #expect(Ods.columnLabel(1) == "A" && Ods.columnLabel(27) == "AA" && Ods.columnLabel(703) == "AAA")
    }
}
