import Foundation

/// Bare absolute file paths in prose become file links (`absoluteFilePathMatches` and `bareFilePath`,
/// packages/shared/src/markdownLinks.ts:1283-1395 at 6360; `remarkLinkAbsoluteFilePaths`, markdownPipeline.ts:401-432).
/// A bare path needs a filesystem root or a position, so `/api/users.json` stays a route, and a file-shaped last
/// segment. The scan is one regex pass plus work linear in each candidate (#52923 tries at most nine dashes).
// ponytail: drive paths (`C:\x`) stay text, as T3 keeps them on a host that cannot open them; link them when a
// Windows server is in use.
enum BareFilePaths {
    /// `SCRIPT_PUNCTUATION`: CJK and fullwidth punctuation and symbols, and the Arabic-script comma, semicolon,
    /// question mark and full stop.
    static let scriptPunctuation = #"(?=[\x{3000}-\x{303F}\x{FF00}-\x{FFEF}\x{060C}\x{061B}\x{061F}\x{06D4}])[\p{P}\p{S}]"#
    static let quotes = "“”‘’‚‛«»„‟‹›"
    static let separator = #"[,;]|"# + scriptPunctuation
    /// `BARE_ABSOLUTE_PATH`: a POSIX path after a start, a space, an opening bracket or quote, or a separator; a
    /// separator right before `/` starts the next path.
    nonisolated(unsafe) static let pattern = try! NSRegularExpression(
        pattern: #"(^|[\s(\["'"# + quotes + #"]|"# + separator + #")(\/(?:(?!(?:"# + separator + #")(?:\/))[^\s<>"'"# + quotes + "`" + #"])+)"#,
        options: [.anchorsMatchLines])
    nonisolated(unsafe) static let scriptMark = try! NSRegularExpression(pattern: "^" + scriptPunctuation)
    nonisolated(unsafe) static let hashPosition = try! NSRegularExpression(pattern: #"#L\d+(?:C\d+)?(?:-L?\d+(?:C\d+)?)?$"#, options: .caseInsensitive)
    nonisolated(unsafe) static let positionSuffix = try! NSRegularExpression(pattern: #":\d+(?::\d+|-\d+)?$"#)
    nonisolated(unsafe) static let fileExtension = try! NSRegularExpression(pattern: #"\.[A-Za-z0-9_-]+$"#)

    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    static func isScriptPunctuation(_ c: Character) -> Bool { matches(scriptMark, String(c)) }

    /// `scriptPunctuationAfterAscii`: where ASCII text runs into such a mark, as a UTF-16 offset, or nil.
    static func scriptPunctuationAfterAscii(_ text: String) -> Int? {
        let ns = text as NSString
        for i in 0..<ns.length {
            let u = ns.character(at: i)
            if u >= 0x21, u <= 0x7E { continue }
            guard i > 0, let scalar = Unicode.Scalar(u), isScriptPunctuation(Character(scalar)) else { return nil }
            return i
        }
        return nil
    }

    /// `bareFilePath`: the candidate cut to the path it names, or nil.
    static func bareFilePath(_ source: String) -> String? {
        var parentheses = 0, brackets = 0
        for c in source {
            if c == "(" { parentheses += 1 } else if c == ")" { parentheses -= 1 }
            if c == "[" { brackets += 1 } else if c == "]" { brackets -= 1 }
        }
        var chars = Array(source)
        var end = chars.count
        while end > 0 {
            let c = chars[end - 1]
            if c == ")", parentheses < 0 { parentheses += 1 }
            else if c == "]", brackets < 0 { brackets += 1 }
            else if !".,;!?:…".contains(c), !isScriptPunctuation(c) { break }
            end -= 1
        }
        let path = String(chars[..<end])
        // Trimming `/tmp/a/....` to `/tmp/a/` would hide its elided segment.
        if path.hasSuffix("/"), chars[end...].starts(with: ["." , ".", "."]) { return nil }
        chars = []
        let hasPosition = matches(positionSuffix, path)
        guard FileLinks.posixRoots.contains(where: { path.hasPrefix($0) }) || hasPosition else { return nil }
        // Prose ends a path at whitespace, so `/Users/me/Library/Application Support/...` must not link.
        let ns = path as NSString
        let hash = hashPosition.firstMatch(in: path, range: NSRange(location: 0, length: ns.length))
        let filePath = hash.map { ns.substring(to: $0.range.location) } ?? path
        let basename = filePath.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? filePath
        guard hasPosition || matches(fileExtension, basename) || FileLinks.extensionlessNames.contains(basename) else { return nil }
        guard !filePath.contains("?"), !filePath.contains("#") else { return nil }
        guard let parsed = FileLinks.parseLink(path), hash == nil || parsed.line != nil else { return nil }
        return path
    }

    /// `absoluteFilePathMatches` without drive paths: each bare path's UTF-16 offset in `text` and the path.
    static func matches(in text: String) -> [(index: Int, path: String)] {
        guard text.contains("/") else { return [] }
        let ns = text as NSString
        var out: [(Int, String)] = []
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var source = ns.substring(with: m.range(at: 2))
            if let cut = scriptPunctuationAfterAscii(source) { source = (source as NSString).substring(to: cut) }
            // A file name may hold a dash (`a.md—b.md`), so only a candidate that is not a file ends where prose runs a
            // dash into the next word (`/src/a.ts—the handler`), at the last dash that leaves a file
            // (`/tmp/draft—final.md—the latest`). Only the last eight dashes and the first are tried.
            var path = bareFilePath(source)
            if path == nil {
                let s = source as NSString
                let start = s.range(of: "/", options: .backwards).location + 1
                var dashes: [Int] = []
                for i in start..<s.length where s.character(at: i) == 0x2013 || s.character(at: i) == 0x2014 { dashes.append(i) }
                let tries = dashes.count > 8 ? [dashes[0]] + dashes.suffix(8) : dashes
                for at in tries.reversed() where path == nil { path = bareFilePath(s.substring(to: at)) }
            }
            if let path { out.append((m.range(at: 2).location, path)) }
        }
        return out
    }

    /// Splits plain prose runs at bare paths, each path a link run to itself. Code, links, images, math and raw HTML
    /// stay as they are.
    static func linking(_ runs: [InlineRun]) -> [InlineRun] {
        guard runs.contains(where: { $0.link == nil && !$0.code && $0.text.contains("/") }) else { return runs }
        var out: [InlineRun] = []
        out.reserveCapacity(runs.count)
        for run in runs {
            guard run.link == nil, run.image == nil, !run.code, run.math == nil, !run.html, run.extras?.inAnchor != true, run.text.contains("/") else { out.append(run); continue }
            let found = matches(in: run.text)
            guard !found.isEmpty else { out.append(run); continue }
            let ns = run.text as NSString
            var offset = 0
            for (index, path) in found {
                guard let url = URL(string: path) ?? path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap(URL.init(string:)) else { continue }
                if index > offset { var before = run; before.text = ns.substring(with: NSRange(location: offset, length: index - offset)); out.append(before) }
                var link = run
                link.text = path
                link.link = url
                out.append(link)
                offset = index + (path as NSString).length
            }
            if offset < ns.length { var rest = run; rest.text = ns.substring(from: offset); out.append(rest) }
        }
        return out
    }
}
