import AppKit
import AVFoundation
import T3Protocol

/// The words read aloud for a reply's Markdown (`readAloudSpeech`, 6316 packages/shared/src/readAloud.ts:301-443): each
/// line of a paragraph, heading or table row is a sentence, ending in a period when it has no stop of its own. Code blocks
/// are read only when `skipCodeBlocks` is off, and never a Mermaid diagram; images and HTML say nothing.
// ponytail: a line scan, not T3's Markdown tree; file paths, keys, emoji and math aren't put into words. Port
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

    private static let sentenceEnds = try! NSRegularExpression(pattern: #"[.!?]["'”’)\]]*\s+|[؟۔।॥]\s+|[。！？]["'”’）」』]?[”’）」』]*\s*|\n"#)

    /// `readAloudSentenceStart` (readAloud.ts:478 at 6360): the start of the sentence that holds `at`, unless more than
    /// 400 UTF-16 units of it come first. A period inside closing quotes or brackets still ends a sentence.
    static func sentenceStart(_ text: String, at: String.Index) -> String.Index {
        let prefix = NSRange(text.startIndex..<at, in: text)
        guard let last = sentenceEnds.matches(in: text, range: prefix).last,
              let end = Range(NSRange(location: last.range.upperBound, length: 0), in: text)?.lowerBound else {
            return prefix.length > 400 ? at : text.startIndex
        }
        return text.utf16.distance(from: end, to: at) > 400 ? at : end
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
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(([^)]*)\)"#)
    private static let autolink = try! NSRegularExpression(pattern: #"<(https?://[^>\s]+)>"#, options: .caseInsensitive)
    /// A GFM bare address, without the punctuation that ends its sentence.
    private static let bareURL = try! NSRegularExpression(pattern: #"(?<![\w/`(\[<])https?://[^\s<>`]*[^\s<>`.,;:!?*_~'")\]]"#,
                                                          options: .caseInsensitive)
    private static let html = try! NSRegularExpression(pattern: #"</?[A-Za-z][^>]*>"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(\*\*|__|~~|\*|_)(?=\S)(.+?)(?<=\S)\1"#)
    /// `WEB_URL` (readAloud.ts:258 at 6360): an IPv6 host keeps its brackets, and an empty port is allowed.
    private static let webURL = try! NSRegularExpression(
        pattern: #"^https?://(?:[^@/?#]*@)?(\[[0-9a-f.]*:[0-9a-f:.]*\]|[^/?#:\[\]]+)(?::\d*)?(/[^?#]*)?([?#].*)?$"#,
        options: .caseInsensitive)

    /// `spokenUrl`: a place on a code host, a host with one short path segment, or else the host.
    static func spokenURL(_ href: String) -> String {
        let ns = href as NSString
        guard let m = webURL.firstMatch(in: href, range: NSRange(location: 0, length: ns.length)) else { return href }
        func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        var host = (group(1) ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = (group(2) ?? "").split(separator: "/").map(String.init)
        let short = ([host] + path).joined(separator: "/")
        if let place = sourceControlPlace(host: host, path: path) { return place }
        return group(3) == nil && path.count <= 1 && short.count <= 32 ? short : host
    }

    private static func sourceControlPlace(host: String, path: [String]) -> String? {
        let site = host == "github.com" ? "GitHub" : host == "gitlab.com" ? "GitLab" : nil
        guard let site, !path.isEmpty else { return nil }
        // GitLab nests groups, and puts `-` between a project and its pages.
        let dash = site == "GitLab" ? (path.firstIndex(of: "-") ?? -1) : -1
        let project = dash > 0 ? Array(path[..<dash]) : site == "GitLab" ? path : Array(path.prefix(2))
        let tail = dash > 0 ? Array(path[(dash + 1)...]) : Array(path.dropFirst(project.count))
        let repo = project.last ?? ""
        let kind = tail.first, id = tail.count > 1 ? tail[1] : nil, rest = tail.dropFirst(2)
        if let id {
            switch kind {
            case "pull": return "\(repo) pull request \(id)"
            case "merge_requests": return "\(repo) merge request \(id)"
            case "issues": return "\(repo) issue \(id)"
            case "commit": return "\(repo) commit \(id.prefix(7))"
            case "blob" where !rest.isEmpty: return "\(rest.last!) in \(repo)"
            default: break
            }
        }
        return "\(repo) on \(site)"
    }

    /// Link labels stay and their addresses go, except a bare web address, which is read as `spokenURL`; code,
    /// emphasis and strike marks say nothing.
    static func inline(_ text: String) -> String {
        var s = text
        func replace(_ regex: NSRegularExpression, _ template: String) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        func replace(_ regex: NSRegularExpression, _ words: (NSTextCheckingResult, NSString) -> String) {
            let ns = s as NSString
            var out = "", from = 0
            for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: from, length: m.range.location - from)) + words(m, ns)
                from = m.range.location + m.range.length
            }
            s = out + ns.substring(from: from)
        }
        replace(image, "")
        replace(link) { m, ns in
            let label = ns.substring(with: m.range(at: 1)), url = ns.substring(with: m.range(at: 2))
            let bare = [label, "http://" + label, "https://" + label].contains(url)
                && webURL.firstMatch(in: url, range: NSRange(location: 0, length: (url as NSString).length)) != nil
            return bare ? spokenURL(url) : label
        }
        replace(autolink) { m, ns in spokenURL(ns.substring(with: m.range(at: 1))) }
        replace(bareURL) { m, ns in spokenURL(ns.substring(with: m.range)) }
        replace(html, "")
        s = s.replacingOccurrences(of: "`", with: "")
        replace(emphasis, "$2")
        replace(emphasis, "$2")
        return s.trimmingCharacters(in: .whitespaces)
    }
}

