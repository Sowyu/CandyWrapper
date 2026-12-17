import AppKit
import AVFoundation
import T3Protocol

/// The words read aloud for a reply's Markdown (`readAloudSpeech`, 6316 packages/shared/src/readAloud.ts:301-443): each
/// line of a paragraph, heading or table row is a sentence, ending in a period when it has no stop of its own. Code blocks
/// are read only when `skipCodeBlocks` is off, and never a Mermaid diagram; images and HTML say nothing.
// ponytail: a line scan, not T3's Markdown tree; file paths, URLs, keys, emoji and math aren't put into words. Port
// `sayAs`/`spokenFile`/`speakTex` if a reply reads badly.
public enum ReadAloudText {
    public static func speech(_ markdown: String, skipCodeBlocks: Bool) -> String {
        var sentences: [String] = []
        var fence: (marker: String, speaks: Bool)?
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if line.hasPrefix(open.marker), line.drop(while: { String($0) == String(open.marker.first!) }).allSatisfy(\.isWhitespace) {
                    fence = nil
                } else if open.speaks {
                    add(line, to: &sentences)
                }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let marker = String(line.prefix(while: { $0 == line.first }))
                let lang = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased()
                fence = (marker, !skipCodeBlocks && lang != "mermaid")
                continue
            }
            if isTableRule(line) { continue }
            if line.hasPrefix("|") || (line.contains(" | ") && line.hasSuffix("|")) {
                let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { inline(String($0)) }.filter { !$0.isEmpty }
                add(cells.joined(separator: ", "), to: &sentences)
                continue
            }
            add(inline(blockMarkers(line)), to: &sentences)
        }
        return sentences.joined(separator: "\n")
    }

    /// `SENTENCE_END` (readAloud.ts:21).
    static func endsSentence(_ s: String) -> Bool {
        let closers = Set("\"'”’)]）」』")
        guard let last = s.reversed().first(where: { !closers.contains($0) }) else { return false }
        return ".!?؟۔।॥…:;。！？：；".contains(last)
    }

    private static func add(_ text: String, to sentences: inout [String]) {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return }
        sentences.append(endsSentence(words) ? words : words + ".")
    }

    private static func isTableRule(_ line: String) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|-: ".contains($0) }
    }

    /// Headings, quotes, list bullets and task boxes say nothing.
    private static func blockMarkers(_ line: String) -> String {
        var s = Substring(line)
        while s.hasPrefix(">") { s = s.dropFirst().drop(while: \.isWhitespace) }
        if s.hasPrefix("#") {
            let hashes = s.prefix(while: { $0 == "#" })
            if hashes.count <= 6, s.dropFirst(hashes.count).first?.isWhitespace ?? true { s = s.dropFirst(hashes.count) }
        }
        if let first = s.first, "-*+".contains(first), s.dropFirst().first == " " { s = s.dropFirst(2) }
        else if let dot = s.firstIndex(where: { $0 == "." || $0 == ")" }), s[..<dot].allSatisfy(\.isNumber), !s[..<dot].isEmpty,
                s[s.index(after: dot)...].first == " " { s = s[s.index(after: dot)...] }
        s = s.drop(while: \.isWhitespace)
        for box in ["[ ] ", "[x] ", "[X] "] where s.hasPrefix(box) { s = s.dropFirst(box.count) }
        if s.allSatisfy({ "-*_ ".contains($0) }) { return "" } // a thematic break
        return String(s)
    }

    private static let image = try! NSRegularExpression(pattern: #"!\[[^\]]*\]\([^)]*\)"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\([^)]*\)"#)
    private static let html = try! NSRegularExpression(pattern: #"</?[A-Za-z][^>]*>"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(\*\*|__|~~|\*|_)(?=\S)(.+?)(?<=\S)\1"#)

    /// Link labels stay and their addresses go; code, emphasis and strike marks say nothing.
    static func inline(_ text: String) -> String {
        var s = text
        func replace(_ regex: NSRegularExpression, _ template: String) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        replace(image, "")
        replace(link, "$1")
        replace(html, "")
        s = s.replacingOccurrences(of: "`", with: "")
        replace(emphasis, "$2")
        replace(emphasis, "$2")
        return s.trimmingCharacters(in: .whitespaces)
    }
}

