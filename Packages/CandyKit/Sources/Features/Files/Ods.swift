import Foundation

/// An OpenDocument spreadsheet's cell values, read as T3 reads them (extendedDocumentPreview.ts `openDocument`
/// at 6360, lines 532-657): one sheet per visible table, at most 500 rows and 50 columns, hidden rows and
/// columns left out with the rest keeping their real positions, repeated rows and cells capped, 8 MB of text.
public struct Ods: Sendable {
    public struct Sheet: Equatable, Sendable {
        public var name: String?
        public var rows: [[String]]
        /// The source row of each row, set only when the sheet hides rows.
        public var rowIndexes: [Int]?
        /// The source column of each column, set only when the sheet hides columns.
        public var columnIndexes: [Int]?
        public var truncated: Bool
        public var columns: Int { rows.isEmpty ? 0 : rows.reduce(1) { max($0, $1.count) } }
    }

    public enum Failure: Error, Equatable {
        case archive(Archive.Failure), noContent, sheetCount, repeatedInvalid, cellTooLarge, tooMuchText
        /// previewFailureMessages.ts at 6360.
        public var message: String {
            switch self {
            case .archive(let failure): failure.message
            case .noContent: "This OpenDocument file has no readable content."
            case .sheetCount: "This workbook has no sheets or too many sheets to preview."
            case .repeatedInvalid: "This document contains invalid repeated content."
            case .cellTooLarge: "A spreadsheet cell is too large to preview."
            case .tooMuchText: "This spreadsheet has too much text to preview."
            }
        }
    }

    static let maxRows = 500
    static let maxColumns = 50

    public let sheets: [Sheet]

    public static func open(_ data: Data, allowLarge: Bool = false) throws(Failure) -> Ods {
        let archive: Archive
        do throws(Archive.Failure) { archive = try Archive.open(data, name: "sheet.zip", allowLarge: allowLarge) } catch { throw .archive(error) }
        guard let content = try? archive.entry("content.xml"), !content.isEmpty else { throw .noContent }
        return Ods(sheets: try sheets(content))
    }

    /// `repeat` in documentPreviewXml.ts: a missing value is 1, anything not a whole number at least `min` fails.
    static func count(_ value: String?, max: Int, min: Int = 1) throws(Failure) -> Int {
        guard let value else { return 1 }
        guard let n = Int(value.trimmingCharacters(in: .whitespaces)), n >= min, n <= 9_007_199_254_740_991 else { throw .repeatedInvalid }
        return Swift.min(n, max)
    }

    static func sheets(_ content: Data) throws(Failure) -> [Sheet] {
        guard let root = (try? XMLDocument(data: content, options: [.nodeLoadExternalEntitiesNever]))?.rootElement() else { throw .noContent }
        let tables = root.odsFind("table:table")
        guard !tables.isEmpty, tables.count <= 100 else { throw .sheetCount }
        var hidden = Set<String>()
        for style in root.odsFind("style:style", skip: "office:body")
        where style.odsAttr("style:family") == "table" {
            if let name = style.odsAttr("style:name"), !name.isEmpty,
               style.odsFind("style:table-properties").first?.odsAttr("table:display")?.trimmingCharacters(in: .whitespaces) == "false" {
                hidden.insert(name)
            }
        }
        let visible = tables.filter { !hidden.contains($0.odsAttr("table:style-name") ?? "") }
        guard !visible.isEmpty else { throw .sheetCount }
        var cellBytes = 0
        var sheets: [Sheet] = []
        for table in visible { sheets.append(try sheet(table, cellBytes: &cellBytes)) }
        return sheets
    }

    private static func sheet(_ table: XMLElement, cellBytes: inout Int) throws(Failure) -> Sheet {
        let unbounded = Int.max / 4
        func shown(_ node: XMLElement) -> Bool {
            !["collapse", "filter"].contains(node.odsAttr("table:visibility")?.trimmingCharacters(in: .whitespaces) ?? "")
        }
        func runEnd(_ node: XMLElement, _ start: Int) throws(Failure) -> Int {
            let end = start.addingReportingOverflow(try count(node.odsAttr("table:number-columns-repeated"), max: unbounded))
            guard !end.overflow, end.partialValue <= unbounded else { throw .repeatedInvalid }
            return end.partialValue
        }
        var columnIndexes: [Int] = []
        var omitted: [(start: Int, end: Int)] = []
        func addVisible(_ start: Int, _ end: Int) {
            var start = start
            while start < end, columnIndexes.count < maxColumns { columnIndexes.append(start); start += 1 }
            if start < end { omitted.append((start, end)) }
        }
        var sourceColumn = 0, hidesColumns = false
        for column in table.odsFind("table:table-column", skip: "table:table-row") {
            let end = try runEnd(column, sourceColumn)
            if shown(column) { addVisible(sourceColumn, end) } else { hidesColumns = true }
            sourceColumn = end
        }
        addVisible(sourceColumn, unbounded)
        var rows: [[String]] = [], rowIndexes: [Int] = [], pendingEmpty: [Int] = []
        var truncated = false, hidesRows = false, sourceRow = 0
        for row in table.odsFind("table:table-row", skip: "table:table-row") {
            let firstRow = sourceRow
            let repeated = try count(row.odsAttr("table:number-rows-repeated"), max: unbounded)
            sourceRow = min(unbounded, sourceRow + repeated)
            guard shown(row) else { hidesRows = true; continue }
            var cells: [String] = []
            var column = 0
            for cell in (row.children ?? []).compactMap({ $0 as? XMLElement })
            where cell.name == "table:table-cell" || cell.name == "table:covered-table-cell" {
                let display = cellText(cell)
                let blankParagraph = cell.children?.contains { ($0 as? XMLElement)?.name == "text:p" && ($0.childCount == 0) } ?? false
                let value = cell.name == "table:covered-table-cell" || (display.isEmpty && blankParagraph) ? ""
                    : [display, cell.odsAttr("office:value"), cell.odsAttr("office:date-value"), cell.odsAttr("office:time-value"),
                       cell.odsAttr("office:boolean-value"), cell.odsAttr("office:string-value")]
                        .compactMap { $0 }.first { !$0.isEmpty } ?? ""
                let end = try runEnd(cell, column)
                let visibleHere = cells.count < columnIndexes.count && columnIndexes[cells.count] < end
                if visibleHere, value.utf16.count > 10_000 { throw .cellTooLarge }
                while cells.count < columnIndexes.count, columnIndexes[cells.count] < end { cells.append(value) }
                if !value.isEmpty, !truncated, let first = omitted.first(where: { $0.end > column }) { truncated = first.start < end }
                column = end
            }
            while cells.last == "" { cells.removeLast() }
            let copies = min(sourceRow - firstRow, maxRows + 1)
            if cells.isEmpty {
                var i = 0
                while i < copies, pendingEmpty.count <= maxRows { pendingEmpty.append(firstRow + i); i += 1 }
                continue
            }
            for index in pendingEmpty where rows.count < maxRows { rows.append([]); rowIndexes.append(index) }
            pendingEmpty.removeAll()
            if rows.count + copies > maxRows { truncated = true }
            if rows.count >= maxRows { break }
            let size = cells.reduce(0) { $0 + $1.utf16.count }
            for i in 0..<copies where rows.count < maxRows {
                cellBytes += size
                if cellBytes > 8 * 1024 * 1024 { throw .tooMuchText }
                rows.append(cells)
                rowIndexes.append(firstRow + i)
            }
        }
        let name = table.odsAttr("table:name")
        return Sheet(name: name?.trimmingCharacters(in: .whitespaces).isEmpty == false ? name : nil, rows: rows,
                     rowIndexes: hidesRows ? rowIndexes : nil, columnIndexes: hidesColumns ? columnIndexes : nil, truncated: truncated)
    }

    /// `odsCellText`: the cell's paragraphs, one per line, without notes or drawings.
    static func cellText(_ cell: XMLElement) -> String {
        var paragraphs: [String] = []
        for child in (cell.children ?? []).compactMap({ $0 as? XMLElement })
        where child.name != "office:annotation" && !(child.name ?? "").hasPrefix("draw:") {
            let found = child.name == "text:p" ? [child] : child.odsFind("text:p", skip: "draw:")
            paragraphs += found.map { text($0, depth: 0) }
        }
        return paragraphs.contains { !$0.isEmpty } ? paragraphs.joined(separator: "\n") : ""
    }

    /// `text` in documentPreviewXml.ts, skipping drawings as `withoutOdsDrawings` does. libxml2 stops nesting at
    /// 256 levels, and the depth guard keeps this recursion bounded on its own.
    static func text(_ node: XMLNode, depth: Int) -> String {
        guard depth < 256 else { return "" }
        guard let element = node as? XMLElement else { return node.kind == .text ? node.stringValue ?? "" : "" }
        switch element.name ?? "" {
        case "office:annotation": return ""
        case "text:s": return String(repeating: " ", count: (try? count(element.odsAttr("text:c"), max: 100, min: 0)) ?? 0)
        case "text:tab": return "\t"
        case "text:line-break": return "\n"
        case let name where name.hasPrefix("draw:"): return ""
        default: return (element.children ?? []).map { text($0, depth: depth + 1) }.joined()
        }
    }

    /// Excel-style column letters, 1 for A (VirtualTablePreview.tsx `columnLabel`).
    static func columnLabel(_ index: Int) -> String {
        var value = index, label = ""
        while value > 0 {
            label = String(UnicodeScalar(UInt8(65 + (value - 1) % 26))) + label
            value = (value - 1) / 26
        }
        return label
    }

    static func copyText(_ sheet: Sheet) -> String { sheet.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n") }

    /// The table the view draws: a header of column letters and a first column of row numbers, both at their
    /// real positions in the sheet.
    static func grid(_ sheet: Sheet) -> [[String]] {
        let columns = sheet.columns
        let header = [""] + (0..<columns).map { columnLabel((sheet.columnIndexes?[$0] ?? $0) + 1) }
        let body = sheet.rows.enumerated().map { index, row in
            ["\((sheet.rowIndexes?[index] ?? index) + 1)"] + row + Array(repeating: "", count: columns - row.count)
        }
        return [header] + body
    }
}

private extension XMLElement {
    /// T3's `find`: elements named `name` under this one, not looking inside `skip` (a name or a name prefix ending in ":").
    func odsFind(_ name: String, skip: String? = nil) -> [XMLElement] {
        var found: [XMLElement] = []
        var stack = (children ?? []).reversed().compactMap { $0 as? XMLElement }
        while let node = stack.popLast() {
            let nodeName = node.name ?? ""
            if nodeName == name { found.append(node); continue }
            if let skip, skip.hasSuffix(":") ? nodeName.hasPrefix(skip) : nodeName == skip { continue }
            stack.append(contentsOf: (node.children ?? []).reversed().compactMap { $0 as? XMLElement })
        }
        return found
    }

    func odsAttr(_ name: String) -> String? { attribute(forName: name)?.stringValue }
}
