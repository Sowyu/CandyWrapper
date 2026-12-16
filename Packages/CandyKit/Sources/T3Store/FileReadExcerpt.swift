import Foundation
import T3Protocol

/// The lines a completed file read returned, drawn as a small code viewer (`fileReadExcerpt`, 6316
/// packages/client-runtime/src/work-log/itemDetail.ts:354-500, #49341 #50424). `startLine` is nil when the read
/// returned the whole file, so no line numbers show.
// ponytail: Claude, Grok and the plain `{content, totalLines, fileSize}` shapes only; port T3's text envelopes (Codex, OpenCode, Cursor) when those rows show up raw
public struct FileReadExcerpt: Hashable, Sendable {
    public var path: String
    public var startLine: Int?
    public var lines: [String]
    public var note: String?

    public init(path: String, startLine: Int?, lines: [String], note: String? = nil) {
        self.path = path; self.startLine = startLine; self.lines = lines; self.note = note
    }

    static let maxLines = 2000

    public static func of(_ item: TurnItem) -> FileReadExcerpt? {
        guard item.type == .dynamicTool, item.status == .completed, !item.outputOmitted else { return nil }
        let input = item.input?.objectValue
        let paths = collectToolFilePaths(.object(["input": item.input ?? .null]))
        func positive(_ value: JSONValue?) -> Int? { value?.intValue.flatMap { $0 > 0 ? $0 : nil } }
        let start = positive(input?["offset"]) ?? positive(input?["startLine"]) ?? positive(input?["start_line"]) ?? positive(input?["line"]) ?? 1
        let bounded = start > 1 || ["limit", "endLine", "end_line", "line_count"].contains { positive(input?[$0]) != nil }
        let output = item.output?.objectValue

        // Grok: `{type: "ReadFile", FileContent: {absolute_path, raw_output, offset, total_lines}}`.
        if output?["type"]?.stringValue == "ReadFile", let file = output?["FileContent"]?.objectValue,
           let path = file["absolute_path"]?.stringValue, !path.isEmpty, let raw = file["raw_output"]?.stringValue {
            guard let lines = split(raw) else { return nil }
            let first = positive(file["offset"]) ?? start
            // Grok counts the empty line after a trailing newline in total_lines.
            let returned = lines.count + (raw.hasSuffix("\n") ? 1 : 0)
            let total = positive(file["total_lines"])
            let partial = !lines.isEmpty && (first > 1 || (total.map { returned < $0 } ?? bounded))
            return FileReadExcerpt(path: path, startLine: partial ? first : nil, lines: lines)
        }
        // Claude: `{type: "text", file: {filePath, content, numLines, startLine, totalLines}}`.
        if output?["type"]?.stringValue == "text", let file = output?["file"]?.objectValue,
           let path = file["filePath"]?.stringValue, !path.isEmpty, let content = file["content"]?.stringValue {
            guard let startLine = positive(file["startLine"]), let lines = split(content, expected: file["numLines"]?.intValue) else { return nil }
            let total = positive(file["totalLines"])
            let partial = !lines.isEmpty && (startLine > 1 || (total.map { lines.count < $0 } ?? bounded))
            return FileReadExcerpt(path: path, startLine: partial ? startLine : nil, lines: lines)
        }
        if paths.count == 1, let content = output?["content"]?.stringValue, output?["totalLines"]?.doubleValue != nil,
           output?["fileSize"]?.doubleValue != nil, let lines = split(content) {
            return FileReadExcerpt(path: paths[0], startLine: nil, lines: lines)
        }
        return nil
    }

    /// `splitFileReadLines`: drops the empty line after a trailing newline unless `expected` counts it.
    static func split(_ text: String, expected: Int? = nil) -> [String]? {
        var lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        if lines.last == "", lines.count != expected { lines.removeLast() }
        if lines.count > maxLines { return nil }
        if let expected, lines.count != expected { return nil }
        return lines
    }
}
