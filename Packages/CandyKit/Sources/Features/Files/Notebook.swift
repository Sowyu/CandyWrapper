import Foundation
import ImageIO

/// A Jupyter notebook as T3 shows it: `openNotebook` (apps/web/src/components/files/extendedDocumentPreview.ts:741-815
/// at 6347). Only saved outputs; nothing in the file runs.
public struct Notebook: Equatable, Sendable {
    public enum CellKind: String, Equatable, Sendable { case markdown, code, raw }
    public enum Output: Equatable, Sendable {
        case text(String)
        /// PNG, JPEG, GIF or WebP bytes whose header said they fit.
        case image(Data)
    }
    public struct Cell: Equatable, Sendable {
        public var kind: CellKind
        public var source: String
        public var outputs: [Output]
    }
    public var language: String
    public var cells: [Cell]

    /// `previewFailureMessages.ts` at 6347.
    public enum Failure: Error, Equatable {
        case tooLarge, parse, unsupported, cellTooLarge, tooManyOutputs
        public var message: String {
            switch self {
            case .tooLarge: "This file is too large to preview."
            case .parse: "Could not parse this file."
            case .unsupported: "Preview supports version 4 notebooks with up to 500 cells."
            case .cellTooLarge: "A notebook cell is too large to preview."
            case .tooManyOutputs: "A notebook cell has too many outputs to preview."
            }
        }
    }

    /// `officePreviewMaxBytes("ipynb")` (officePreviewProtocol.ts:8).
    public static let maxBytes = 8 * 1024 * 1024

    public static func open(_ data: Data) throws(Failure) -> Notebook {
        guard data.count <= maxBytes else { throw .tooLarge }
        guard String(data: data, encoding: .utf8) != nil,
              let root = try? JSONSerialization.jsonObject(with: data) else { throw .parse }
        let notebook = record(root)
        guard let format = notebook["nbformat"] as? NSNumber, CFGetTypeID(format) != CFBooleanGetTypeID(), format.doubleValue == 4,
              let cells = notebook["cells"] as? [Any], cells.count <= 500 else { throw .unsupported }
        let metadata = record(notebook["metadata"])
        let kernelspec = record(metadata["kernelspec"])
        let explicit = [record(metadata["language_info"])["name"], kernelspec["language"]]
            .lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
        let kernel = (kernelspec["name"] as? String)?.lowercased() ?? ""
        // ipykernel names its kernel "python3"; IJulia writes "julia-<spec>-<debug>-<major>.<minor>".
        let named = explicit ?? (kernel == "python3" ? "python" : kernel == "julia" || kernel.hasPrefix("julia-") ? "julia" : "")
        let kept = String(named.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "+#-".unicodeScalars.contains($0)) }
            .prefix(40).map(Character.init))
        var parsed: [Cell] = []
        for value in cells {
            let cell = record(value)
            let groups = try outputGroups(cell["outputs"] as? [Any] ?? [])
            guard groups.count <= 100 else { throw .tooManyOutputs }
            let kind: CellKind = switch cell["cell_type"] as? String { case "markdown": .markdown; case "code": .code; default: .raw }
            var outputs: [Output] = []
            for group in groups {
                let output = try self.output(group)
                if case .text(let text) = output, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                outputs.append(output)
            }
            parsed.append(Cell(kind: kind, source: try text(cell["source"]), outputs: outputs))
        }
        return Notebook(language: kept.isEmpty ? "text" : kept, cells: parsed)
    }

    private enum Group { case stream(String), output([String: Any]) }

    /// `notebookOutputGroups` (packages/shared/src/notebookOutput.ts): consecutive stream records of one name join.
    private static func outputGroups(_ outputs: [Any]) throws(Failure) -> [Group] {
        var groups: [Group] = []
        var name: String?
        var chunks = ""
        for value in outputs {
            let output = value as? [String: Any]
            var stream: (name: String, text: Any)?
            if let output, output["output_type"] as? String == "stream", let n = output["name"] as? String, n == "stdout" || n == "stderr",
               let t = output["text"], t is String || t is [Any], output["data"] == nil {
                stream = (n, t)
            }
            if name != nil, name != stream?.name {
                groups.append(.stream(chunks))
                chunks = ""
            }
            name = stream?.name
            if let stream { chunks += try text(stream.text) } else { groups.append(.output(output ?? [:])) }
        }
        if name != nil { groups.append(.stream(chunks)) }
        return groups
    }

    private static func output(_ group: Group) throws(Failure) -> Output {
        let output: [String: Any]
        switch group {
        case .stream(let text): return .text(streamText(text))
        case .output(let o): output = o
        }
        let data = record(output["data"])
        for mime in ["image/png", "image/jpeg", "image/gif", "image/webp"] {
            guard let value = present(data[mime]), truthy(value) else { continue }
            let base64 = try text(value, limit: 4 * 1024 * 1024).filter { !$0.isWhitespace }
            if let bytes = Data(base64Encoded: base64), imageFits(bytes) { return .image(bytes) }
        }
        // Jupyter writes an empty or control-only text/plain beside the Markdown it renders.
        let plain = plainText(try text(data["text/plain"]))
        let plainIsBlank = plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let type = output["output_type"] as? String
        // ponytail: T3 draws text/html outputs in a sandboxed frame; this shows their text/plain, or the HTML's text
        // with tags removed. Draw HTML tables natively if notebooks with DataFrames need them.
        let html = try text(data["text/html"])
        if !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, plainIsBlank { return .text(htmlText(html)) }
        if !plainIsBlank, present(output["text"]) == nil, type != "stream" { return .text(plain) }
        let raw = try text(present(output["text"]) ?? (plainIsBlank ? nil : present(data["text/plain"])) ?? present(data["text/markdown"])
            ?? tracebackLines(output["traceback"]))
        let shown = type == "stream" ? streamText(raw) : plainText(raw)
        if !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || type != "error" { return .text(shown) }
        var parts: [String] = []
        for part in [output["ename"], output["evalue"]] {
            guard let part = part as? String else { continue }
            let p = plainText(try self.text(part))
            if !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(p) }
        }
        return .text(parts.joined(separator: ": "))
    }

    // MARK: JSON helpers

    private static func record(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
    /// JS `??` skips null and undefined.
    private static func present(_ value: Any?) -> Any? { value is NSNull ? nil : value }
    private static func truthy(_ value: Any) -> Bool {
        if let s = value as? String { return !s.isEmpty }
        if let n = value as? NSNumber { return n.doubleValue != 0 }
        return true
    }

    /// `notebookText`: a string, or the strings of an array joined, at most 256,000 UTF-16 units.
    static func text(_ value: Any?, limit: Int = 256_000) throws(Failure) -> String {
        let result = if let s = value as? String { s } else if let a = value as? [Any] { a.compactMap { $0 as? String }.joined() } else { "" }
        guard result.utf16.count <= limit else { throw .cellTooLarge }
        return result
    }

    /// IPython traceback frames carry ANSI SGR colors and may omit a final newline.
    private static func tracebackLines(_ value: Any?) -> Any? {
        guard let array = value as? [Any] else { return value }
        let frames = array.compactMap { $0 as? String }.map(plainText)
        return frames.indices.map { i in i > 0 && !frames[i - 1].hasSuffix("\n") ? "\n" + frames[i] : frames[i] }
    }

    /// `base64ImageFits`: the header names a size of at most 16,777,216 pixels (`previewImageSize`).
    static func imageFits(_ bytes: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return false }
        return w <= 16_777_216 / h
    }

    // MARK: Terminal text

    // Window-title (OSC) controls, ended by BEL or 7- or 8-bit ST (NOTEBOOK_OSC_PATTERN).
    private static let osc = try! NSRegularExpression(pattern: #"(?:\x{1B}\]|\x{9D})[^\x{07}\x{1B}\x{9C}\x{9D}]*(?:\x{07}|\x{1B}\\|\x{9C})"#)
    // PLAIN_TEXT_ESCAPES (packages/shared/src/terminalOutput.ts:1300).
    private static let escapes = try! NSRegularExpression(pattern: #"\x{1B}(?:\[[0-?]*[ -/]*[@-~]|[ -/]+[0-~]|[78=>])"#)
    private static let tags = try! NSRegularExpression(pattern: #"<(?:script|style)\b[\s\S]*?</(?:script|style)\s*>|<[^<>]*>"#, options: .caseInsensitive)

    /// `notebookPlainText`: OSC sequences, colors and cursor controls removed.
    static func plainText(_ text: String) -> String {
        guard text.contains("\u{1B}") || text.contains("\u{9D}") else { return text }
        let noOSC = osc.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        return escapes.stringByReplacingMatches(in: noOSC, range: NSRange(noOSC.startIndex..., in: noOSC), withTemplate: "")
    }

    /// `notebookStreamText`: backspaces edit their line, then each carriage-return redraw keeps what the last frames leave.
    // ponytail: T3 also replays cursor moves and erases inside a line (terminalOutputReplayLineEdits) and measures
    // frames in terminal cells; this strips those controls and counts characters. Port the replay if progress bars garble.
    static func streamText(_ text: String) -> String {
        var lines = plainText(text).components(separatedBy: "\n")
        for i in lines.indices where lines[i].contains("\u{8}") {
            var out: [Character] = []
            for c in lines[i] { if c == "\u{8}" { if !out.isEmpty { out.removeLast() } } else { out.append(c) } }
            lines[i] = String(out)
        }
        return collapseRedraws(lines.joined(separator: "\n"))
    }

    /// `terminalOutputCollapseRedraws`: a line redrawn after `\r` shows its last frame over the longer earlier ones.
    static func collapseRedraws(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.contains("\r") else { return normalized == text ? text : normalized }
        return normalized.components(separatedBy: "\n").map { line in
            guard line.contains("\r") else { return line }
            var frames = line.components(separatedBy: "\r")
            var row = frames.removeLast()
            var width = cells(row)
            for frame in frames.reversed() {
                let frameWidth = cells(frame)
                guard frameWidth > width else { continue }
                // What shows of an earlier frame past the row; a wide glyph cut in half leaves spaces.
                var x = 0
                for c in frame {
                    let w = cells(c)
                    if x >= width { row.append(c) } else if x + w > width { row += String(repeating: " ", count: x + w - width) }
                    x += w
                }
                width = frameWidth
            }
            return row
        }.joined(separator: "\n")
    }

    private static func cells(_ text: String) -> Int { text.reduce(0) { $0 + cells($1) } }
    /// Terminal cells: 2 for emoji and East Asian wide glyphs, else 1.
    // ponytail: approximate wide ranges and no zero-width marks; use a full East Asian Width table if CJK progress bars misalign.
    private static func cells(_ c: Character) -> Int {
        guard let s = c.unicodeScalars.first else { return 0 }
        if s.properties.isEmojiPresentation || c.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
        switch s.value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x20000...0x3FFFD: return 2
        default: return 1
        }
    }

    /// An HTML output's text: tags, scripts and styles removed, common entities decoded.
    static func htmlText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: #"<br\s*/?>|</(?:p|div|tr|li|h\d)>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"</t[dh]>"#, with: "\t", options: [.regularExpression, .caseInsensitive])
        text = tags.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension MarkdownDocument {
    /// A notebook cell's Markdown made inert, as `makeInert` does (6347 wordsHast.ts:1480-1505): links keep their
    /// text, images become their alt text, inline code becomes plain text and Mermaid fences stay code.
    var inert: MarkdownDocument {
        func runs(_ runs: [InlineRun]) -> [InlineRun] {
            runs.map { run in
                var run = run
                if run.image != nil { run = InlineRun(text: run.text) }
                run.link = nil
                run.code = false
                return run
            }
        }
        func block(_ original: MarkdownBlock) -> MarkdownBlock {
            switch original {
            case .paragraph(let r): return .paragraph(runs(r))
            case .heading(let level, let r): return .heading(level: level, runs(r))
            case .list(var list):
                list.items = list.items.map { var item = $0; item.blocks = item.blocks.map(block); return item }
                return .list(list)
            case .blockquote(let blocks): return .blockquote(blocks.map(block))
            case .alert(let kind, let blocks): return .alert(kind, blocks.map(block))
            case .code(let language, let title, let code):
                return .code(language: language.lowercased() == "mermaid" ? "text" : language, title: title, code: code)
            case .table(var table):
                table.header = table.header.map(runs)
                table.rows = table.rows.map { $0.map(runs) }
                return .table(table)
            case .image(let alt, _): return .paragraph([InlineRun(text: alt)])
            case .container(let original):
                var container = original.mapping(runs: runs, blocks: block)
                // The kind names the picture's light and dark files; its alt text is all that stays.
                if case .image = container.kind { container.kind = .plain }
                return .container(container)
            case .rule, .math: return original
            }
        }
        return MarkdownDocument(blocks: blocks.map(block))
    }
}
