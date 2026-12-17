import Foundation
import T3Protocol

/// The lines a completed file read returned, drawn as a small code viewer (`fileReadExcerpt`, 6316
/// packages/client-runtime/src/work-log/itemDetail.ts:354-543, #49341 #50424). `startLine` is nil when the read
/// returned the whole file, so no line numbers show.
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
        let path = paths.count == 1 ? paths[0] : nil
        if let path, let content = output?["content"]?.stringValue, output?["totalLines"]?.doubleValue != nil,
           output?["fileSize"]?.doubleValue != nil {
            return split(content).map { FileReadExcerpt(path: path, startLine: nil, lines: $0) }
        }

        // The text shapes (itemDetail.ts:465-542): Kiro's `<file name>` envelope, OpenCode 2's "Read file …, lines a-b",
        // fx's `<path>` envelope, then plain or numbered text with Codex, Claude or OpenCode continuation notes.
        let raw = item.output.flatMap { value -> String? in
            var previews = 0
            return TurnItemDetail.textFromBlocks(value, depth: 0, previews: &previews)
        }
        if let m = Match(Self.fileEnvelope, output?["message"]?.stringValue ?? raw ?? ""), let name = m[1], let body = m[2] {
            return split(body).map { FileReadExcerpt(path: path ?? name, startLine: !$0.isEmpty && bounded ? start : nil, lines: $0) }
        }
        guard let raw else { return nil }

        if let m = Match(Self.readFileHeader, raw), let name = m[1] {
            guard let first = Int(m[2] ?? ""), let last = Int(m[3] ?? ""),
                  let text = split(m.after, expected: last - first + 1),
                  let lines = numbered(text, Self.colonLine, from: first) else { return nil }
            return FileReadExcerpt(path: name, startLine: !lines.isEmpty && (first > 1 || bounded) ? first : nil, lines: lines)
        }

        if let m = Match(Self.pathHeader, raw), let name = m[1] {
            let closed = Match(Self.contentClose, raw)
            let ns = raw as NSString
            let body = ns.substring(with: NSRange(location: m.end, length: max(0, (closed?.start ?? ns.length) - m.end)))
            let note = Match(Self.showingNote, body)
            guard let text = split((body as NSString).substring(to: note?.start ?? (body as NSString).length)) else { return nil }
            let first = text.first.map { Match(Self.tabLine, $0).map { Int($0[1] ?? "") ?? -1 } ?? start } ?? start
            guard let lines = numbered(text, Self.tabLine, from: first) else { return nil }
            return FileReadExcerpt(path: path ?? name, startLine: !lines.isEmpty && (first > 1 || closed == nil || note != nil) ? first : nil,
                                   lines: lines, note: note?[1])
        }
        guard let path else { return nil }

        let eof = Match(Self.endOfFile, raw)
        let continuation = Match(Self.continuation, raw)
        let footer = eof?[2]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = continuation?[1] ?? (footer?.isEmpty == false ? footer : nil)
        let ns = raw as NSString
        guard let text = split(ns.substring(to: eof?.start ?? continuation?.start ?? ns.length)) else { return nil }
        let openCodeRead = item["nativeItemRef"]?["driver"]?.stringValue == "opencode" && item.toolName == "read"
            && input?["filePath"]?.stringValue != nil
        let colon = eof != nil || continuation?[3] != nil || openCodeRead
            || ["Path", "AbsolutePath", "absolute_path"].contains { input?[$0]?.stringValue != nil }
        let prefix = colon ? Self.colonLine
            : item.toolName == "Read" && input?["file_path"]?.stringValue != nil ? Self.tabLine : nil
        let lead = prefix.flatMap { p in text.first.flatMap { Match(p, $0) } }
        let first = lead.map { Int($0[1] ?? "") ?? -1 } ?? continuation?[2].flatMap { Int($0) } ?? start
        let lines = prefix.flatMap { numbered(text, $0, from: first) } ?? text
        let total = eof.map { Int($0[1] ?? "") ?? .max }
        let partial = !lines.isEmpty && (first > 1 || continuation != nil || (total.map { lines.count < $0 } ?? bounded))
        let fits = first >= 1 && !first.addingReportingOverflow(lines.count).overflow
        return FileReadExcerpt(path: path, startLine: partial && fits ? first : nil, lines: lines, note: note)
    }

    /// `numberedFileReadLines`: strips `N:` or `N<tab>` prefixes that count up from `start`, or nil when one doesn't.
    static func numbered(_ lines: [String], _ prefix: NSRegularExpression, from start: Int) -> [String]? {
        guard start >= 1, !start.addingReportingOverflow(lines.count).overflow else { return nil }
        var code: [String] = []
        for line in lines {
            guard let m = Match(prefix, line), Int(m[1] ?? "") == start + code.count else { return nil }
            code.append(m[2] ?? "")
        }
        return code
    }

    private static func regex(_ pattern: String, dotAll: Bool = false) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: dotAll ? [.dotMatchesLineSeparators] : [])
    }
    // `\z` stands in for JavaScript's `$`, which ICU would also match before a final newline.
    static let colonLine = regex(#"^ *(\d+): ?(.*)\z"#, dotAll: true)
    static let tabLine = regex(#"^ *(\d+) *\t(.*)\z"#, dotAll: true)
    static let fileEnvelope = regex(#"^<file name="([^"\r\n]+)"(?: language="[^"\r\n]+")?[ \t]*>\r?\n<content>\r?\n([\s\S]*)\r?\n</content>\r?\n</file>\r?\n?\z"#)
    static let readFileHeader = regex(#"^Read file (.+), lines (\d+)-(\d+)\r?\n"#)
    static let pathHeader = regex(#"^<path>([^\r\n]+)</path>\r?\n<content>\r?\n"#)
    static let contentClose = regex(#"(?:\r?\n)?</content>(?:\r?\n)?\z"#)
    static let showingNote = regex(#"(?:^|\r?\n)(\.\.\. \[showing [^\r\n]+\])\r?\n?\z"#)
    // Only a trailing footer, with at most a system reminder after it: a marker line inside the body stays (#58051).
    static let endOfFile = regex(#"\r?\n\r?\n\(End of file - total (\d+) lines\)(?:\r?\n\r?\n(<system-reminder>[\s\S]*</system-reminder>))?\r?\n?\z"#)
    static let continuation = regex(#"\r?\n\r?\n(\[(?:Showing lines (\d+)-\d+ of \d+(?: \([^)\r\n]*\))?\.|\d+ more lines in file\.) Use offset=\d+ to continue\.\]|\((?:Output capped at [^)\r\n]+\. )?Showing lines (\d+)-\d+(?: of \d+)?\. Use offset=\d+ to continue\.\)(?:\r?\n\r?\n<system-reminder>[\s\S]*</system-reminder>)?)\r?\n?\z"#)

    /// The first match of a pattern, with its groups as strings and its bounds in UTF-16 offsets.
    private struct Match {
        let text: NSString
        let result: NSTextCheckingResult
        init?(_ regex: NSRegularExpression, _ string: String) {
            text = string as NSString
            guard let r = regex.firstMatch(in: string, range: NSRange(location: 0, length: text.length)) else { return nil }
            result = r
        }
        subscript(_ group: Int) -> String? {
            let r = result.range(at: group)
            return r.location == NSNotFound ? nil : text.substring(with: r)
        }
        var start: Int { result.range.location }
        var end: Int { NSMaxRange(result.range) }
        var after: String { text.substring(from: end) }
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
