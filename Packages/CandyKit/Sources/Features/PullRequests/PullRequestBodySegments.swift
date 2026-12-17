import Foundation

/// A pull request body split around the media it embeds (`splitPullRequestBody`, 6360
/// client-runtime pullRequestMarkdown.ts:398-622): prose runs stay Markdown, and a line that is only a link to a
/// video, an image or a host upload, or a `<video>` tag, becomes its own attachment.
/// ponytail: no media `<table>` grids and no CommonMark flow parse for list-nested fences or code spans opened on
/// an earlier line; such bodies keep those lines as prose. Port `mediaTableAt` and `markdownFlowLineLookup` if
/// before/after tables show up as text.
public enum PullRequestBodySegments {
    public enum Media: String, Sendable { case video, image, unknown }

    public enum Segment: Equatable, Sendable {
        case markdown(String)
        case attachment(url: String, media: Media, label: String?)
    }

    /// More lifted media than this and the rest stay links, so one body cannot start hundreds of reads.
    static let maxAttachments = 64
    /// `VIDEO_TAG_MAX_LINES`.
    static let videoTagMaxLines = 8

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }
    private static let fence = re(#"^\s{0,3}(?:(?:[-+*]|\d{1,9}[.)]) {1,4})?(`{3,}(?!`)|~{3,}(?!~))(.*?)\r?$"#)
    private static let listItem = re(#"^\s{0,3}(?:[-+*]|(\d{1,9})[.)]) "#)
    private static let indentedCode = re(#"^(?: {4}| {0,3}\t)"#)
    private static let commentStart = re(#"^ {0,3}<!--"#)
    private static let preStart = re(#"^ {0,3}<pre(?=[ \t>]|\r?$)"#, .caseInsensitive)
    private static let preEnd = re(#"</pre>"#, .caseInsensitive)
    private static let bareURL = re(#"^<?(https?://\S+?)>?$"#)
    private static let imageExtension = re(#"\.(?:png|jpe?g|gif|webp|avif|heic|heif|svg)$"#, .caseInsensitive)
    private static let videoExtension = re(#"\.(?:mp4|webm|mov|m4v|ogv)$"#, .caseInsensitive)
    private static let videoStart = re(#"^\s*<video\b"#, .caseInsensitive)
    private static let videoEnd = re(#"</video>\s*$"#, .caseInsensitive)
    private static let videoClose = re(#"</video>"#, .caseInsensitive)
    private static let videoSourceTag = re(#"<!--.*?(?:-->|$)|<(?:video|source)(?=[\s/>])((?:[^<>"']|"[^"]*"|'[^']*')*)>"#,
                                           [.caseInsensitive, .dotMatchesLineSeparators])
    private static let htmlAttribute = re(#"([^\s"'=<>/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>`]+)))?"#)
    private static let htmlAmpersand = re(#"&(?:amp|AMP|#0*38|#[xX]0*26);"#)
    /// `[label](url)` filling the line, with no character references in the destination.
    private static let markdownLink = re(#"^\[((?:[^\[\]\\]|\\.)*)\]\(<?(https?://[^\s)<>]+)>?\)$"#)
    private static let definition = re(#"^ {0,3}\[[^\]]+\]:[ \t]*\S.*$"#, .anchorsMatchLines)

    private static func match(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }
    private static func test(_ r: NSRegularExpression, _ s: String) -> Bool { match(r, s) != nil }
    private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
        Range(m.range(at: i), in: s).map { String(s[$0]) }
    }

    /// `webUrl`: only http(s) addresses.
    static func webURL(_ s: String) -> URL? {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host != nil else { return nil }
        return u
    }

    /// `attachmentFromLine`: a line that is only a link to media. Only the path names the file.
    static func attachment(_ line: String) -> Segment? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") || trimmed.hasPrefix("<") || trimmed.hasPrefix("http") else { return nil }
        var url: String?
        var label: String?
        if let m = match(markdownLink, trimmed) {
            url = group(m, 2, trimmed)
            label = group(m, 1, trimmed)?.trimmingCharacters(in: .whitespaces)
        } else if let m = match(bareURL, trimmed) {
            url = group(m, 1, trimmed)
        }
        guard let url, let path = webURL(url)?.path else { return nil }
        let media: Media? = test(videoExtension, path) ? .video : test(imageExtension, path) ? .image : GitHubMedia.url(url)?.kind
        guard let media else { return nil }
        return .attachment(url: url, media: media, label: label?.isEmpty == false ? label : nil)
    }

    /// `videoTagSource`: the first `src` of the `<video>` or a live `<source>`.
    static func videoSource(_ html: String) -> String? {
        guard html.utf16.count <= videoTagMaxUTF16 else { return nil }
        for tag in videoSourceTag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let attrs = group(tag, 1, html) else { continue }
            for a in htmlAttribute.matches(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)) {
                guard group(a, 1, attrs)?.lowercased() == "src" else { continue }
                if let v = group(a, 2, attrs) ?? group(a, 3, attrs) ?? group(a, 4, attrs), !v.isEmpty {
                    return htmlAmpersand.stringByReplacingMatches(in: v, range: NSRange(v.startIndex..., in: v), withTemplate: "&")
                }
            }
        }
        return nil
    }

    /// Spaces and tabs by scalar, so a combining mark on the first space does not hide the indent.
    private static func indentColumns(_ line: String) -> Int {
        var column = 0
        for c in line.unicodeScalars { if c == " " { column += 1 } else if c == "\t" { column += 4 - column % 4 } else { break } }
        return column
    }
    private static let backtick = unichar(UInt8(ascii: "`"))
    /// A `<video>` block longer than this stays prose: quoted values may hold `<video`, so the tag pattern can
    /// rescan to the end from every start, and real embeds are a few hundred bytes.
    static let videoTagMaxUTF16 = 8 * 1024

    public static func split(_ body: String) -> [Segment] {
        var segments: [Segment] = []
        var markdown: [String] = []
        var attachments = 0
        struct Fence { let char: unichar; let length: Int; let flushLeft: Bool; let itemIndent: Int }
        var openFence: Fence?
        var openComment = false
        var openPre = false
        func flush() {
            let text = markdown.joined(separator: "\n")
            markdown.removeAll()
            let trimmed = String(text.drop { $0.isNewline })
            guard !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            var end = trimmed.endIndex
            while end > trimmed.startIndex, trimmed[trimmed.index(before: end)].isWhitespace { end = trimmed.index(before: end) }
            segments.append(.markdown(String(trimmed[..<end])))
        }
        let lines = body.replacingOccurrences(of: "\r\n", with: "\u{1}").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{1}", with: "\r\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            defer { index += 1 }
            let line = lines[index]
            if openPre { openPre = !test(preEnd, line); markdown.append(line); continue }
            if openComment { if line.contains("-->") { openComment = false }; markdown.append(line); continue }
            if let f = openFence, f.itemIndent > 0, !line.trimmingCharacters(in: .whitespaces).isEmpty, indentColumns(line) < f.itemIndent {
                openFence = nil
            }
            // Marker positions and lengths are UTF-16 offsets from the match, as T3's `indexOf` and `length` are, so a
            // combining mark after the backticks can never put them out of step with the line.
            let fm = match(fence, line)
            let markerRange = fm?.range(at: 1)
            let markerChar = markerRange.map { (line as NSString).character(at: $0.location) }
            let info = fm.flatMap { group($0, 2, line) } ?? ""
            // A backtick fence's info string cannot hold a backtick, so ```` ```npm test``` ```` is text.
            // Only a list starting at 1 can interrupt a paragraph, so `2. ~~~` right under prose is text too (#45776).
            let number = match(listItem, line).flatMap { group($0, 1, line) }.flatMap { Int($0) }
            let previous = index > 0 ? lines[index - 1] : ""
            let underProse = !previous.trimmingCharacters(in: .whitespaces).isEmpty && !test(listItem, previous) && !test(fence, previous)
            let isText = openFence == nil && (markerChar == Self.backtick && info.contains("`") || (number ?? 1) != 1 && underProse)
            if let markerRange, let markerChar, !isText {
                if let f = openFence {
                    let closes = markerChar == f.char && markerRange.length >= f.length
                        && info.trimmingCharacters(in: .whitespaces).isEmpty && !test(listItem, line)
                        && !(test(indentedCode, line) && f.flushLeft)
                        && !(f.itemIndent > 0 && indentColumns(line) > f.itemIndent + 3)
                    if closes { openFence = nil }
                } else if !test(indentedCode, line) {
                    openFence = Fence(char: markerChar, length: markerRange.length, flushLeft: markerRange.location == 0,
                                      itemIndent: test(listItem, line) ? markerRange.location : 0)
                }
                markdown.append(line)
                continue
            }
            if openFence != nil || test(indentedCode, line) { markdown.append(line); continue }
            if test(commentStart, line) { openComment = !line.contains("-->"); markdown.append(line); continue }
            let bare = index == 0 && line.hasPrefix("\u{FEFF}") ? String(line.dropFirst()) : line
            if test(preStart, bare) { openPre = !test(preEnd, line); markdown.append(line); continue }
            guard attachments < maxAttachments else { markdown.append(line); continue }
            if let a = attachment(line) {
                flush(); segments.append(a); attachments += 1
                continue
            }
            guard test(videoStart, line) else { markdown.append(line); continue }
            let last = min(index + videoTagMaxLines, lines.count) - 1
            var cursor = index
            while cursor < last, !test(videoClose, lines[cursor]) { cursor += 1 }
            if test(videoEnd, lines[cursor]), let src = videoSource(lines[index...cursor].joined(separator: "\n")), webURL(src) != nil {
                flush(); segments.append(.attachment(url: src, media: .video, label: nil)); attachments += 1
                index = cursor
            } else {
                markdown.append(line)
            }
        }
        flush()
        return withDefinitions(segments, body: body)
    }

    /// Reference definitions lead each prose run that may use them (`withDefinitions`), so `[x][1]` still resolves
    /// once media splits the body. Past 256 KiB added the body stays one document.
    private static func withDefinitions(_ segments: [Segment], body: String) -> [Segment] {
        guard segments.count > 1, body.contains("]:") else { return segments }
        let defs = definition.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { group($0, 0, body) }
        guard !defs.isEmpty else { return segments }
        let leading = defs.joined(separator: "\n") + "\n\n"
        let users = segments.filter { if case .markdown(let t) = $0 { t.contains("[") } else { false } }.count
        if leading.utf8.count * users > 256 * 1024 { return [.markdown(body.trimmingCharacters(in: .whitespacesAndNewlines))] }
        return segments.map { s in
            if case .markdown(let t) = s, t.contains("[") { return .markdown(leading + t) }
            return s
        }
    }
}

/// `gitHubMediaUrl` (6360 source-control-github shared/gitHubMedia.ts): GitHub media only a credential opens, and
/// the address the server reads it from with the host's credential (`github-media` assets).
public enum GitHubMedia {
    public struct Media: Equatable, Sendable {
        public let fetchURL: String
        /// Set when the URL alone says what it is; an upload needs a content type check.
        public let kind: PullRequestBodySegments.Media?
    }

    private static let attachmentPath = try! NSRegularExpression(pattern: #"^/user-attachments/assets/[\w-]+$"#)
    private static let legacyAttachmentPath = try! NSRegularExpression(pattern: #"^/[^/]+/[^/]+/assets/\d+/[\w-]+$"#)
    private static let repositoryFile = try! NSRegularExpression(pattern: #"^/([^/]+)/([^/]+)/(?:raw|blob)/(.*[^/])$"#)

    public static func url(_ value: String) -> Media? {
        guard let c = URLComponents(string: value), c.scheme?.lowercased() == "https", let host = c.host?.lowercased() else { return nil }
        let path = c.percentEncodedPath
        let query = c.percentEncodedQuery.map { "?" + $0 } ?? ""
        let range = NSRange(path.startIndex..., in: path)
        switch host {
        case "raw.githubusercontent.com", "media.githubusercontent.com":
            return Media(fetchURL: "https://\(host)\(path)\(query)", kind: nil)
        case "github.com", "www.github.com":
            if attachmentPath.firstMatch(in: path, range: range) != nil {
                return Media(fetchURL: "https://github.com\(path)", kind: .unknown)
            }
            if legacyAttachmentPath.firstMatch(in: path, range: range) != nil { return Media(fetchURL: "https://github.com\(path)", kind: nil) }
            guard let m = repositoryFile.firstMatch(in: path, range: range),
                  let owner = Range(m.range(at: 1), in: path), let repo = Range(m.range(at: 2), in: path), let rest = Range(m.range(at: 3), in: path)
            else { return nil }
            return Media(fetchURL: "https://raw.githubusercontent.com/\(path[owner])/\(path[repo])/\(path[rest])", kind: nil)
        default:
            return nil
        }
    }
}
