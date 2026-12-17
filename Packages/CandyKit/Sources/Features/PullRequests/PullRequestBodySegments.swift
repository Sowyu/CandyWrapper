import Foundation

/// A pull request body split around the media it embeds (`splitPullRequestBody`, 6360
/// client-runtime pullRequestMarkdown.ts:398-622): prose runs stay Markdown, and a line that is only a link to a
/// video, an image or a host upload, or a `<video>` tag, becomes its own attachment. A `<table>` of only rows and
/// cells with media in a cell stays one table, each cell split on its own (`mediaTableAt`, #25988). Where a line
/// scan cannot tell a fence nested in a list or a code span opened on an earlier line, `markdownFlowLineLookup` asks
/// the CommonMark block scan. Prose that cites footnotes keeps the whole body's numbers, and the notes follow in one
/// last segment (`splitPullRequestBody`, 6360 web pullRequestMarkdown.logic.ts:30-122).
public enum PullRequestBodySegments {
    public enum Media: String, Sendable { case video, image, unknown }

    public struct Cell: Equatable, Sendable {
        public let header: Bool
        public let segments: [Segment]
    }

    public enum Segment: Equatable, Sendable {
        case markdown(String)
        case attachment(url: String, media: Media, label: String?)
        /// Rows of cells. Cells never hold a table, so this nests one level at most.
        case table([[Cell]])
        /// Prose that shows the body's footnotes this way, once media splits the body.
        case footnoted(String, MarkdownFootnotes.Mode)
    }

    /// Where a prose run starts in the body, in UTF-16 units.
    private struct Run { let offset: Int; let inCell: Bool }

    /// More lifted media than this and the rest stay links, so one body cannot start hundreds of reads.
    static let maxAttachments = 64
    /// `VIDEO_TAG_MAX_LINES`.
    static let videoTagMaxLines = 8
    /// `TABLE_MAX_LINES`: room for a before/after table with several rows.
    static let tableMaxLines = 64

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
    private static let indentedFenceClose = re(#"^[ \t]{4,}(?:`{3,}|~{3,})[ \t]*\r?$"#)
    private static let tagWithBacktick = re(#"<[A-Za-z/!?][^<>`]*`[^<>]*>"#)
    /// `CODE_SPAN_MAX_LINES`: how far a code span is followed back and ahead of a media line.
    static let codeSpanMaxLines = 16
    private static let tableStart = re(#"^\s*<table\b"#, .caseInsensitive)
    private static let tableEnd = re(#"</table>\s*$"#, .caseInsensitive)
    private static let tableOpen = re(#"<table\b"#, .caseInsensitive)
    private static let tableClose = re(#"</table\s*>"#, .caseInsensitive)
    /// Quoted values may hold `>`. The alternatives start on disjoint characters and an unquoted run stops at the next
    /// `<`, so a run of unterminated tags stays linear.
    private static let tableTag = re(#"<(/?)(table|thead|tbody|tfoot|tr|td|th)\b((?:[^<>"']|"[^"]*"|'[^']*')*)>"#,
                                     .caseInsensitive)
    /// Rows are laid out on their own, so a spanning cell would shift the cells after it.
    private static let cellSpan = re(#"\b(?:col|row)span\b"#, .caseInsensitive)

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
        var attachments = 0
        var runs: [Run] = []
        let segments = split(body, base: 0, attachments: &attachments, runs: &runs, inCell: false)
        return withFootnotes(withDefinitions(segments, body: body), runs: runs, body: body)
    }

    /// `splitBodyAt`. `attachments` counts across the table cells too; a cell never looks for a table, which is the
    /// depth limit, and matches T3, whose `tableRows` gives up on any table tag inside a cell. `base` is where `body`
    /// starts in the whole body, and `runs` gets one entry per prose segment, in reading order.
    private static func split(_ body: String, base: Int, attachments: inout Int, runs: inout [Run], inCell: Bool) -> [Segment] {
        var segments: [Segment] = []
        var markdown: [String] = []
        var markdownStart = base
        var tableScannedThrough = -1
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
            runs.append(Run(offset: markdownStart + text.utf16.count - trimmed.utf16.count, inCell: inCell))
        }
        // A lone `\r` ends a line as `\n` does and keeps its length, so offsets still match the body.
        let lines = body.replacingOccurrences(of: "\r\n", with: "\u{1}").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{1}", with: "\r\n").components(separatedBy: "\n")
        // The CommonMark flow of the body, parsed once on first need and only where a line scan cannot tell.
        var lookup: ((Int) -> MarkdownChunks.FlowLineKind?)?
        func flow(_ line: Int) -> MarkdownChunks.FlowLineKind? {
            if lookup == nil { lookup = MarkdownChunks.flowLineLookup(body) }
            return lookup!(line)
        }
        var starts: [Int] = []
        starts.reserveCapacity(lines.count)
        var at = base
        for line in lines { starts.append(at); at += line.utf16.count + 1 }
        var index = 0
        while index < lines.count {
            defer { index += 1 }
            let line = lines[index]
            if markdown.isEmpty { markdownStart = starts[index] }
            if openPre { openPre = !test(preEnd, line); markdown.append(line); continue }
            if openComment { if line.contains("-->") { openComment = false }; markdown.append(line); continue }
            if let f = openFence, f.itemIndent > 0, !line.trimmingCharacters(in: .whitespaces).isEmpty, indentColumns(line) < f.itemIndent {
                openFence = nil
            }
            // In a list item a closer may sit four or more columns in; only the parse can tell.
            if let f = openFence, !f.flushLeft, test(indentedFenceClose, line), flow(index + 1) == .codeEnd { openFence = nil }
            // Marker positions and lengths are UTF-16 offsets from the match, as T3's `indexOf` and `length` are, so a
            // combining mark after the backticks can never put them out of step with the line.
            let fm = match(fence, line)
            let markerRange = fm?.range(at: 1)
            let markerChar = markerRange.map { (line as NSString).character(at: $0.location) }
            let info = fm.flatMap { group($0, 2, line) } ?? ""
            let bare = index == 0 && line.hasPrefix("\u{FEFF}") ? String(line.dropFirst()) : line
            if openFence == nil, let markerRange {
                // Only a list starting at 1 interrupts a paragraph (#45776), indented code is no fence, and a nested
                // opener the parse ends on its own line holds nothing after it.
                let ordered = match(listItem, line).flatMap { group($0, 1, line) }
                let canBeProse = ordered != nil && ordered != "1"
                let canBeIndentedCode = test(indentedCode, bare)
                if canBeProse || canBeIndentedCode || markerRange.location != 0 {
                    let kind = flow(index + 1)
                    if canBeProse && (kind == .paragraph || kind == .inlineCode) || canBeIndentedCode && kind == .indentedCode || kind == .codeEnd {
                        markdown.append(line)
                        continue
                    }
                }
            }
            // A backtick fence's info string cannot hold a backtick, so ```` ```npm test``` ```` is text.
            let isText = openFence == nil && markerChar == Self.backtick && info.contains("`")
            if let markerRange, let markerChar, !isText {
                if let f = openFence {
                    // An indented line the parse marks as inner code is content, like a tab-indented ``` under a fence.
                    let closes = markerChar == f.char && markerRange.length >= f.length
                        && info.trimmingCharacters(in: .whitespaces).isEmpty && !test(listItem, line)
                        && !(test(indentedCode, line) && (f.flushLeft || flow(index + 1) == .indentedCode))
                        && !(f.itemIndent > 0 && indentColumns(line) > f.itemIndent + 3)
                    if closes { openFence = nil }
                } else {
                    openFence = Fence(char: markerChar, length: markerRange.length, flushLeft: markerRange.location == 0,
                                      itemIndent: test(listItem, line) ? markerRange.location : 0)
                }
                markdown.append(line)
                continue
            }
            if openFence != nil || test(indentedCode, line) { markdown.append(line); continue }
            if test(commentStart, line) { openComment = !line.contains("-->"); markdown.append(line); continue }
            if test(preStart, bare) { openPre = !test(preEnd, line); markdown.append(line); continue }
            if !inCell, index > tableScannedThrough, test(tableStart, line) {
                let table = mediaTable(lines, at: index, offset: starts[index], attachments: &attachments, runs: &runs)
                // Never read again, so a table inside an unusable one is not tried on its own.
                tableScannedThrough = table.end
                if let rows = table.rows {
                    // The prose above the table is read before its cells.
                    let cells = runs[table.firstRun...]
                    runs.removeSubrange(table.firstRun...)
                    flush(); segments.append(.table(rows))
                    runs += cells
                    index = table.end
                    continue
                }
            }
            guard attachments < maxAttachments else { markdown.append(line); continue }
            let lifted = attachment(line)
            let isVideoTag = test(videoStart, line)
            // Media inside a code span opened on an earlier line is part of the example. Past its budget the parse
            // says nothing and the line lifts as before.
            if lifted != nil || isVideoTag, mayStartInCodeSpan(lines, index - markdown.count, index), flow(index + 1) == .inlineCode {
                markdown.append(line)
                continue
            }
            if let a = lifted {
                flush(); segments.append(a); attachments += 1
                continue
            }
            guard isVideoTag else { markdown.append(line); continue }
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
        return segments
    }

    /// `mayStartInCodeSpan`: whether a backtick run on an earlier line of `lines[index]`'s paragraph closes after
    /// that line starts. `first` is the earliest line still pending as Markdown. Runs pair as Markdown pairs them, so a
    /// paragraph whose code spans all closed costs no parse. Each side looks at most `codeSpanMaxLines` lines.
    private static func mayStartInCodeSpan(_ lines: [String], _ first: Int, _ index: Int) -> Bool {
        func isBlank(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" } }
        var start = index
        let earliest = max(first, index - codeSpanMaxLines)
        while start > earliest, !isBlank(lines[start - 1]) { start -= 1 }
        let before = lines[start..<index].joined(separator: "\n")
        guard before.contains("`") else { return false }
        // Raw HTML, autolinks and link destinations or titles consume their backticks, which the pairing cannot see.
        if test(tagWithBacktick, before) { return true }
        let tick = UInt16(UInt8(ascii: "`"))
        let b = Array(before.utf16)
        let destination = MarkdownChunks.LinkDestinationScanner(b[...])
        for i in b.indices.dropLast() where b[i] == UInt16(UInt8(ascii: "]")) && b[i + 1] == UInt16(UInt8(ascii: "(")) {
            if let link = destination.scan(i + 1), b[(i + 1)..<min(link.end, b.count)].contains(tick) { return true }
        }
        var end = index + 1
        let latest = min(lines.count, end + codeSpanMaxLines)
        while end < latest, !isBlank(lines[end]) { end += 1 }
        let text = Array((before + "\n" + lines[index..<end].joined(separator: "\n")).utf16)
        var runs: [(start: Int, end: Int)] = []
        var at = 0
        while at < text.count {
            guard text[at] == tick else { at += 1; continue }
            var runEnd = at + 1
            while runEnd < text.count, text[runEnd] == tick { runEnd += 1 }
            runs.append((at, runEnd))
            at = runEnd
        }
        // The run closing each: the next of its length, or one shorter when a backslash escapes its first backtick.
        var closers = [Int?](repeating: nil, count: runs.count)
        var nearest: [Int: Int] = [:]
        for run in runs.indices.reversed() {
            let (s, e) = runs[run]
            var slashes = 0
            while s - 1 - slashes >= 0, text[s - 1 - slashes] == UInt16(UInt8(ascii: "\\")) { slashes += 1 }
            closers[run] = nearest[e - s - slashes % 2]
            nearest[e - s] = run
        }
        var run = 0
        while run < runs.count, runs[run].start < b.count {
            guard let closer = closers[run] else { run += 1; continue }
            if runs[closer].start > b.count { return true }
            run = closer + 1
        }
        return false
    }

    /// `mediaTableAt`: the table opening at `start`, through its matching close. `end` is the last line looked at even
    /// when the table is not usable. Lifting attachments out of a table's cells would tear it apart, so `rows` is set
    /// only when a cell holds media.
    private static func mediaTable(_ lines: [String], at start: Int, offset: Int, attachments: inout Int, runs: inout [Run])
        -> (end: Int, rows: [[Cell]]?, firstRun: Int) {
        let last = min(start + tableMaxLines, lines.count) - 1
        var depth = 0
        var end = start
        while true {
            let l = lines[end], r = NSRange(l.startIndex..., in: l)
            depth += tableOpen.numberOfMatches(in: l, range: r) - tableClose.numberOfMatches(in: l, range: r)
            if depth <= 0 || end == last { break }
            end += 1
        }
        let before = attachments, firstRun = runs.count
        guard depth == 0, test(tableEnd, lines[end]) else { return (end, nil, firstRun) }
        guard let rows = tableRows(lines[start...end].joined(separator: "\n"), offset: offset, attachments: &attachments, runs: &runs),
              rows.contains(where: { $0.contains { $0.segments.contains { if case .attachment = $0 { true } else { false } } } })
        else { attachments = before; runs.removeSubrange(firstRun...); return (end, nil, firstRun) }
        return (end, rows, firstRun)
    }

    /// `tableRows`: cells of a table made only of rows and cells, or nil when anything else is in it, like a caption,
    /// text between cells or a nested table.
    private static func tableRows(_ html: String, offset: Int, attachments: inout Int, runs: inout [Run]) -> [[Cell]]? {
        let ns = html as NSString
        func blank(_ r: NSRange) -> Bool { ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var rows: [[Cell]] = []
        var row: [Cell]?
        var cell: (tag: String, contentStart: Int)?
        var opened = false, closed = false
        var cursor = 0
        for m in tableTag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let closing = m.range(at: 1).length > 0
            let tag = ns.substring(with: m.range(at: 2)).lowercased()
            if let open = cell {
                guard closing, tag == open.tag else { return nil }
                let content = ns.substring(with: NSRange(location: open.contentStart, length: m.range.location - open.contentStart))
                // Indented HTML would turn into a code block once the cell is Markdown on its own.
                if content.components(separatedBy: "\n").contains(where: {
                    test(indentedCode, $0) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) { return nil }
                let segments = split(content, base: offset + open.contentStart, attachments: &attachments, runs: &runs, inCell: true)
                row?.append(Cell(header: tag == "th", segments: segments))
                cell = nil
            } else {
                guard blank(NSRange(location: cursor, length: m.range.location - cursor)) else { return nil }
                let inTable = opened && !closed
                switch tag {
                case "table":
                    if closing ? (!inTable || row != nil) : opened { return nil }
                    opened = true
                    closed = closing
                case "tr":
                    guard inTable, closing != (row == nil) else { return nil }
                    if closing, let r = row { rows.append(r) }
                    row = closing ? nil : []
                case "td", "th":
                    guard !closing, row != nil, !test(cellSpan, ns.substring(with: m.range(at: 3))) else { return nil }
                    cell = (tag, m.range.location + m.range.length)
                default:
                    guard inTable, row == nil else { return nil }
                }
            }
            cursor = m.range.location + m.range.length
        }
        guard closed, blank(NSRange(location: cursor, length: ns.length - cursor)) else { return nil }
        return rows.filter { !$0.isEmpty }
    }

    /// Reference definitions lead each prose run that may use them (`withDefinitions`), so `[x][1]` still resolves
    /// once media splits the body. Past 256 KiB added the body stays one document.
    private static func withDefinitions(_ segments: [Segment], body: String) -> [Segment] {
        let whole = segments.count == 1 && { if case .markdown = segments[0] { true } else { false } }()
        guard !whole, !segments.isEmpty, body.contains("]:") else { return segments }
        // The first definition of each label on one line, out of any quote or list it sits in, a label wrapped across
        // quoted lines included (`markdownReferenceDefinitions`, 63c11eaa96), as the file chunker shares them.
        let defs = MarkdownChunks.split(body, targetChars: body.utf16.count + 1).definitions
        guard !defs.isEmpty else { return segments }
        let leading = defs + "\n\n"
        // Tables hold cells of plain segments only, so both walks below go one level deep.
        func users(_ s: [Segment]) -> Int {
            s.reduce(0) { n, s in
                switch s {
                case .markdown(let t): n + (t.contains("[") ? 1 : 0)
                case .table(let rows): n + rows.joined().reduce(0) { $0 + users($1.segments) }
                case .attachment, .footnoted: n
                }
            }
        }
        if leading.utf8.count * users(segments) > 256 * 1024 { return [.markdown(body.trimmingCharacters(in: .whitespacesAndNewlines))] }
        func lead(_ s: Segment) -> Segment {
            switch s {
            case .markdown(let t) where t.contains("["): .markdown(leading + t)
            case .table(let rows): .table(rows.map { $0.map { Cell(header: $0.header, segments: $0.segments.map(lead)) } })
            default: s
            }
        }
        return segments.map(lead)
    }

    /// `FOOTNOTE_PREFIX_MAX_ADDED_LENGTH`.
    static let footnotePrefixMaxUTF16 = 256 * 1024

    /// Each run that cites a note leads with one-line stubs of every note and the calls before it, so numbers and ids
    /// match the whole body, and one last segment shows the notes. Past the budget the body stays one document.
    private static func withFootnotes(_ segments: [Segment], runs: [Run], body: String) -> [Segment] {
        guard segments.count > 1, body.contains("[^") else { return segments }
        let labels = MarkdownFootnotes.labels(body)
        guard let probe = labels.first else { return segments }
        let stubs = labels.map { "[^\($0)]: ." }.joined(separator: "\n")
        let u = Array(body.utf16)
        let tables = tableOpen.matches(in: body, range: NSRange(location: 0, length: u.count)).map(\.range.location)
        var lineIsMarkdown: [Int: Bool] = [:]
        // A cell's text is raw HTML until a blank line ends the table's HTML block, even across lifted media, so the
        // block a call there would sit in, read from the table's start, tells which.
        func readAsMarkdown(_ start: Int) -> Bool {
            var lineStart = start
            while lineStart > 0, u[lineStart - 1] != 10, u[lineStart - 1] != 13 { lineStart -= 1 }
            if let known = lineIsMarkdown[lineStart] { return known }
            let lines = MD.lines(Array(u[(tables.last { $0 < start } ?? 0)..<start]) + Array("[^\(probe)]".utf16)).lines
            let last = lines.count - 1
            let isMarkdown = !MarkdownBlockScan.scan(lines).leaves.contains { $0.kind == .html && $0.first <= last && last <= $0.last }
            lineIsMarkdown[lineStart] = isMarkdown
            return isMarkdown
        }
        var cited: [String] = []
        var next = 0, added = 0
        func cite(_ segment: Segment) -> Segment {
            switch segment {
            case .table(let rows):
                return .table(rows.map { $0.map { Cell(header: $0.header, segments: $0.segments.map(cite)) } })
            case .markdown(let text):
                let run = runs[next]
                next += 1
                guard text.contains("[^"), !run.inCell || readAsMarkdown(run.offset) else { return segment }
                let citations = MarkdownFootnotes.citations(text, labels: labels)
                guard !citations.isEmpty else { return segment }
                // The comment closes the last stub, so a run that opens with indented code stays code.
                let seed = cited.isEmpty ? "<!-- -->" : cited.map { "[^\($0)]" }.joined(separator: " ")
                let prefix = "\(stubs)\n\n\(seed)\n\n"
                added += prefix.utf16.count
                let mode: MarkdownFootnotes.Mode = cited.isEmpty ? .omit : .omitSeeded
                if added <= footnotePrefixMaxUTF16 { cited += citations }
                return .footnoted(prefix + (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text), mode)
            case .attachment, .footnoted: return segment
            }
        }
        let stubbed = segments.map(cite)
        if added > footnotePrefixMaxUTF16 { return [.markdown(body.trimmingCharacters(in: .whitespacesAndNewlines))] }
        return cited.isEmpty ? segments : stubbed + [.footnoted(body, .only)]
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
