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
        /// A `text/html` output whose data URL images fit; it shows sanitized in a frame (`DocumentPages` output).
        case html(String)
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

    /// `allowLarge` is Load anyway: the 8 MB file limit goes, the per-cell and per-output limits stay.
    public static func open(_ data: Data, allowLarge: Bool = false) throws(Failure) -> Notebook {
        guard allowLarge || data.count <= maxBytes else { throw .tooLarge }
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
        let html = try text(data["text/html"])
        if !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, htmlImagesFit(html) { return .html(html) }
        // Jupyter writes an empty or control-only text/plain beside the Markdown it renders.
        let plain = plainText(try text(data["text/plain"]))
        let plainIsBlank = plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let type = output["output_type"] as? String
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

    /// `notebookPlainText`: OSC sequences, colors and cursor controls removed.
    static func plainText(_ text: String) -> String {
        guard text.contains("\u{1B}") || text.contains("\u{9D}") else { return text }
        let noOSC = osc.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        return escapes.stringByReplacingMatches(in: noOSC, range: NSRange(noOSC.startIndex..., in: noOSC), withTemplate: "")
    }

    // `LINE_EDIT` (notebookOutput.ts at 6360): a stream with one of these replays its lines' edits.
    private static let lineEdit = try! NSRegularExpression(pattern: "(?:\\x{1B}\\x{0}*\\[|\\x{9B})(?:[\\d;\\x{0}]*[@CDGKXZ`ab]|\\x{0}*[su])|\\x{1B}\\x{0}*[78]|\\x{8}")

    /// `notebookStreamText` (notebookOutput.ts at 6347): a stream whose lines move the cursor, erase or insert
    /// replays those edits per line (#45184, #57949, #57436); then each carriage-return redraw keeps what the last
    /// frames leave.
    static func streamText(_ text: String) -> String {
        guard lineEdit.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else {
            return collapseRedraws(plainText(text))
        }
        // Each line on its own, so a saved stream cannot overwrite earlier rows.
        // Split on scalars: `\r\n` is one Character.
        let lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { part -> String in
            var line = part
            let crlf = line.last == "\r"
            if crlf { line = line.dropLast() }
            let s = String(line)
            let edits = lineEdit.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
            return (edits ? replayLineEdits(s) ?? plainText(s) : plainText(s)) + (crlf ? "\r" : "")
        }
        return collapseRedraws(lines.joined(separator: "\n"))
    }

    private enum Column: Equatable { case blank, glyph(Character), wide }

    /// `terminalOutputReplayLineEdits`: replays one saved line's cursor moves (`CUF`, `CUB`, `CHA`, `HPA`, `HPR`,
    /// back tab, `\b`, `\r`, tabs, save and restore), erases (`EL`, `ECH`) and inserts (`ICH`) in columns. Moves stop
    /// at the line's own length, and nil when the edits would touch more than 4 columns per character, so hostile
    /// input stays linear.
    static func replayLineEdits(_ line: String) -> String? {
        let chars = Array(line)
        let limit = chars.count + chars.filter { $0 == "\t" }.count * 7
        var budget = 4 * max(1, limit)
        var cells: [Column] = []
        var col = 0
        var saved: Int?
        func blank(_ range: Range<Int>) {
            for i in range where i < cells.count {
                // Half a wide glyph goes with the other half.
                if case .glyph(let c) = cells[i], Notebook.cells(c) == 2, i + 1 < cells.count { cells[i + 1] = .blank }
                if cells[i] == .wide, i > 0 { cells[i - 1] = .blank }
                cells[i] = .blank
            }
        }
        func write(_ c: Character) {
            let w = max(1, Notebook.cells(c))
            if cells.count < col + w { cells += Array(repeating: .blank, count: col + w - cells.count) }
            blank(col..<(col + w))
            cells[col] = .glyph(c)
            if w == 2 { cells[col + 1] = .wide }
            col += w
        }
        // A short REP can draw a full-width rule, so repeats get their own budget (#58163).
        var repeatBudget = max(256, 4 * chars.count)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            i += 1
            switch c {
            case "\u{1B}", "\u{9B}":
                var csi = c == "\u{9B}"
                if !csi {
                    while i < chars.count, chars[i] == "\u{0}" { i += 1 }
                    guard i < chars.count else { break }
                    let next = chars[i]
                    i += 1
                    switch next {
                    case "[": csi = true
                    case "7": saved = col
                    case "8": if let saved { col = saved }
                    case "]", "P", "X", "^", "_":
                        // A string control runs to BEL or ST.
                        while i < chars.count, chars[i] != "\u{7}", chars[i] != "\u{9C}", chars[i] != "\u{1B}" { i += 1 }
                        if i < chars.count { i += chars[i] == "\u{1B}" ? 2 : 1 }
                    default:
                        // An intermediate (`ESC ( B`) takes its final byte with it.
                        if let a = next.asciiValue, (0x20...0x2F).contains(a) {
                            while i < chars.count, let b = chars[i].asciiValue, (0x20...0x2F).contains(b) { i += 1 }
                            if i < chars.count { i += 1 }
                        }
                    }
                }
                guard csi else { break }
                var params = "", intermediates = false
                while i < chars.count, let a = chars[i].asciiValue, (0x30...0x3F).contains(a) || a == 0 { if a != 0 { params.append(chars[i]) }; i += 1 }
                while i < chars.count, let a = chars[i].asciiValue, (0x20...0x2F).contains(a) || a == 0 { intermediates = true; i += 1 }
                guard i < chars.count, let final = chars[i].asciiValue, (0x40...0x7E).contains(final) else { break }
                i += 1
                guard !intermediates, params.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ";") }) else { break }
                // Clamped: a huge count in a file must not overflow the column sums below.
                let first = min(1 << 30, Int(params.split(separator: ";", omittingEmptySubsequences: false).first ?? "") ?? 0)
                let n = max(1, first)
                switch Character(UnicodeScalar(final)) {
                case "K":
                    guard (0...2).contains(first) else { break }
                    budget -= first == 1 ? col + 1 : cells.count
                    if budget < 0 { return nil }
                    if first == 0 {
                        // The cursor may sit past the line's end.
                        blank(min(col, cells.count)..<cells.count)
                        cells.removeLast(max(0, cells.count - col))
                    }
                    else if first == 1 { blank(0..<min(cells.count, col + 1)) }
                    else { cells.removeAll() }
                case "X":
                    budget -= n
                    if budget < 0 { return nil }
                    blank(min(col, cells.count)..<min(cells.count, col + n))
                case "@":
                    budget -= n
                    if budget < 0 { return nil }
                    if col < cells.count { cells.insert(contentsOf: Array(repeating: .blank, count: min(n, limit)), at: col) }
                case "P":
                    budget -= n
                    if budget < 0 { return nil }
                    if col < cells.count { cells.removeSubrange(col..<min(cells.count, col + n)) }
                case "C", "a": col = min(limit, col + n)
                case "D": col = max(0, col - n)
                case "G", "`": col = min(limit, n - 1)
                case "Z": for _ in 0..<min(n, limit) { col = col == 0 ? 0 : ((col - 1) / 8) * 8 }
                case "s": saved = col
                case "u": if let saved { col = saved }
                case "b":
                    // REP repeats the glyph before the cursor; an erased cell or a split wide glyph repeats a space.
                    let wide = col > 0 && col - 1 < cells.count && cells[col - 1] == .wide
                    let at = col - (wide ? 2 : 1)
                    guard at >= 0, at < cells.count else { break }
                    let split = col < cells.count && cells[col] == .wide
                    var repeated: Character = " "
                    if !split, case .glyph(let g) = cells[at] { repeated = g }
                    let cost = max(1, Notebook.cells(repeated))
                    let copies = min(n, repeatBudget / cost)
                    repeatBudget -= copies * cost
                    budget += copies * cost
                    for _ in 0..<copies { write(repeated) }
                default: break
                }
            case "\u{8}": col = max(0, col - 1)
            case "\r": col = 0
            case "\t": col = min(limit, (col / 8 + 1) * 8)
            default:
                if let a = c.asciiValue, a < 0x20 || a == 0x7F { break }
                write(c)
            }
        }
        var out = ""
        for cell in cells {
            switch cell {
            case .blank: out.append(" ")
            case .glyph(let c): out.append(c)
            case .wide: break
            }
        }
        return out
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

    // MARK: HTML outputs

    private static let dataImages = try! NSRegularExpression(pattern:
        #"(?<=[\t\n\f\r "'/])src[\t\n\f\r ]*=[\t\n\f\r ]*(["'])[\t\n\f\r ]*data:image/(?:png|jpe?g|gif|webp);base64,([a-z\d+/\t\n\f\r ]*(?:=[\t\n\f\r ]*){0,2})\1|data:image/(?:png|jpe?g|gif|webp);base64,([a-z\d+/]*={0,2})"#,
        options: .caseInsensitive)
    private static let entity = try! NSRegularExpression(pattern: #"&(#x[0-9a-f]+|#[0-9]+|[a-z]+);?"#, options: .caseInsensitive)

    /// `htmlImagesFit` (6360 extendedDocumentPreview.ts:50-57): every data URL image, entities decoded, has a size
    /// header that fits, so the sanitized frame never decodes a huge image.
    static func htmlImagesFit(_ html: String) -> Bool {
        let decoded = decodeEntities(html)
        let ns = decoded as NSString
        for match in dataImages.matches(in: decoded, range: NSRange(location: 0, length: ns.length)) {
            let wrapped = match.range(at: 2), bare = match.range(at: 3)
            let base64 = wrapped.location != NSNotFound
                ? ns.substring(with: wrapped).filter { !" \t\n\r\u{0C}".contains($0) } : ns.substring(with: bare)
            if !base64ImageFits(base64) { return false }
        }
        return true
    }

    /// `base64ImageFits`: canonical base64, optionally unpadded, whose image header fits.
    static func base64ImageFits(_ base64: String) -> Bool {
        guard base64.range(of: #"^[A-Za-z0-9+/]*={0,2}$"#, options: .regularExpression) != nil, base64.count % 4 != 1,
              !base64.hasSuffix("=") || base64.count % 4 == 0 else { return false }
        let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: padded).map(imageFits) ?? false
    }

    /// `decodeHTMLAttribute` for what can hide a data URL: numeric references and the common named ones.
    // ponytail: named references outside this table stay as written; add them if a notebook hides an image behind one
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "colon": ":", "sol": "/", "comma": ",",
                     "semi": ";", "equals": "=", "plus": "+", "tab": "\t", "newline": "\n", "nbsp": "\u{A0}"]
        let ns = text as NSString
        var out = "", last = 0
        for match in entity.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let name = ns.substring(with: match.range(at: 1))
            var value: String?
            if name.hasPrefix("#") {
                let hex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let digits = name.dropFirst(hex ? 2 : 1).prefix(8)
                if let code = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) { value = String(Character(scalar)) }
            } else { value = named[name.lowercased()] }
            out += value ?? ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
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
