import Foundation

/// `extractTerminalLinks` (apps/web/src/terminal-links.ts at 6316): the URLs and file paths in one logical
/// terminal line, with the compiler and runtime error formats, quoted paths with spaces, grep and ripgrep
/// output, emphasis marks and CJK punctuation T3 reads. Offsets are UTF-16, as in T3. Runs only when the
/// pointer moves over the terminal or clicks it.
public enum TerminalLinks {
    public enum Kind: Sendable, Equatable { case url, path }

    public struct Match: Sendable, Equatable {
        public var kind: Kind
        public var text: String
        public var start: Int
        public var end: Int
        /// `text` cut after its position, or with a closing `(line,col)`, `:[line,col]` or `:line N` read as one.
        /// T3 asks the filesystem whether `text` is a file and opens this when it is not.
        public var fallback: Fallback?
        /// The paths inside a quoted candidate that reads as prose, like `"Bad config, config/app.yaml:12"`.
        public var inner: [Match]?
        public struct Fallback: Sendable, Equatable { public var text: String; public var end: Int }

        public init(kind: Kind, text: String, start: Int, end: Int, fallback: Fallback? = nil, inner: [Match]? = nil) {
            self.kind = kind; self.text = text; self.start = start; self.end = end; self.fallback = fallback; self.inner = inner
        }
    }

    private static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    // Typographic quotes delimit links, except for ’ between letters or digits.
    static let linkChar = #"(?:[^\s"'`<>“”‘’«»„‟‹›]|(?<=[\p{L}\p{N}])’(?=[\p{L}\p{N}]))"#
    private static let urlPattern = re(#"https?://"# + linkChar + "+", [.caseInsensitive])
    private static let powerShellPrompt = re(#"^PS ((?:[A-Za-z]:[\\/]|\\\\|/)[^>\r\n]*)>"#)
    // The zero width (non-)joiner a word may hold between letters, as Persian `گزارش‌ها` does.
    static let joiner = #"(?<=[\p{L}\p{M}])[‌‍](?=[\p{L}\p{M}])"#
    static let bareChar = #"(?:[\p{L}\p{M}\p{N}._$+@-]|(?<=[\p{L}\p{N}])’(?=[\p{L}\p{N}])|"# + joiner + ")"
    static let ext = #"\.\p{L}[\p{L}\p{M}\p{N}_-]*"#
    static let makeFile = "(?:GNUmakefile|[Mm]akefile|" + bareChar + #"+\.mk):\d+"#
    // A failed recipe names it in brackets, `make: *** [Makefile:2: all] Error 1` (#57482). A sub-make's `make[1]:`
    // names a makefile in the folder it entered, so it stays unlinked.
    static let make = "(?:^" + makeFile + #"(?=: \*{3} )|(?<=^g?make: (?:\*{3} )?\[)"# + makeFile + "(?=: ))"
    // `[error] bad.js: SyntaxError: Unexpected token (2:11)` (#57865).
    static let prettier = #"(?<=^\[error\] )"# + bareChar + "+" + ext + "(?=: SyntaxError: )"
    // gcc and clang name each including file, `In file included from main.c:1:` and gcc's `from main.c:1:` under it (#57512).
    private static let includeLocation = re(#"(?<=^(?:In file included | {17})from )"# + bareChar + "+" + ext + #":\d+(?=[:,]$)"#)
    // gdb names a frame's source after its arguments, `#0  f (p=0x0) at m.c:3` (#57711).
    private static let gdbFrameLocation = re(#"(?<=\) at )"# + bareChar + "+" + ext + #":\d+$"#)
    // `psql:setup.sql:2: ERROR:  syntax error` (#57844).
    private static let psqlLocation = re(#"(?<=^psql:)"# + bareChar + "+" + ext + #":\d+(?=: )"#)
    // `bad.xml:3: parser error : Opening and ending tag` (#57954).
    private static let xmllintLocation = re("^" + bareChar + "+" + ext
        + #":\d+(?=: (?:element [^:]+: )?(?:parser|namespace|(?:Schemas )?validity) error : )"#)
    // `go.mod:4: unknown directive: x` (#57867).
    private static let goConfigLocation = re(#"^go\.(?:mod|work):\d+(?=: )"#)
    // D's `(12,5): Error:`, Free Pascal's `(12,5) Error:` and Nim's `(12, 5) Error:` after a path (#57284, #57433).
    static let dPascalSeverity = #":? (?:Error|Warning|Deprecation|Fatal|Hint|Note): "#
    static let perl = #"(?<=\bat )"# + bareChar + #"+\.(?:p[lm]|t)(?= line \d+[.,])"#
    static let sed = #"(?<=^sed: file )"# + bareChar + "+" + ext + #"(?= line \d+:)"#
    static let awk = #"(?<=^[gm]?awk: )"# + bareChar + "+" + ext + #"(?::\d+(?=: )|(?=: line \d+:))"#
    // ponytail: ICU needs a bounded lookbehind, so the program name before a glibc assert stops at 200 characters
    static let glibcAssert = #"(?<=^[^\s:]{1,200}: )"# + bareChar + "+" + ext + #":\d+(?=: (?:[^\x60]+: )?Assertion \x60.+' failed\.$)"#
    static let runtimeErrorFile = #"(?<=[,:] file )"# + bareChar + "+" + ext
    static let macAssert = runtimeErrorFile + #"(?=, line \d+\.)"#
    private static let swiftErrorFile = re(runtimeErrorFile + #"(?=, line \d+$)"#)
    // CA, IDE and StyleCop SA are .NET analyzers (#57684).
    static let compilerCodes = #"(?:(?:fatal )?error|warning) (?:TS|CS|FS|BC|CA|IDE|SA|C)\d+:"#
    // A bare `name.ext` needs a location after it that a compiler, runtime or linter prints; see terminal-links.ts:109.
    static let bareNameTail = #"(?=:\d+:\d|:\(\d+,\d+\)-\(\d|\(\d+(?:,\d+)?\):\s+"# + compilerCodes
        + #"|\(\d+(?:, ?\d+)?\)"# + dPascalSeverity
        + #"|(?<=\.s[ac]ss) \d+:\d+ {2}|(?<=\.(?:ac|am|asm|(?:ba|z)?sh|[cC][bB][lL]|[cC][oO][bB]|go|hx|java|ll?|lua|m4|pot?|pyi?|rake|rb|[sS])):\d+: "#
        + #"|(?<=\.(?:rake|rb)):\d+:in |(?<=CMakeLists\.txt|\.cmake):\d+ \(|(?<=\.(?:md|markdown)):\d+ (?:(?:error|warning) )?MD\d+/)"#
    // A leading Expo group like `(home,search)` needs a location after the path (#57582). Inside a path, the
    // separator after the group tells it from a compiler location like `(2,9)`.
    static let routeGroup = #"\([\p{L}\p{M}\p{N}.,_-]+\)(?=[\\/])"#
    static let pathSegments = #"(?:[\\/](?:\(\.{1,3}\))*(?:"# + bareChar
        + #"|\[{1,2}[\p{L}\p{M}\p{N}._-]+(?:=[\p{L}\p{N}_]+)?\]{1,2}|(?<!\$)\{-?\$[\p{L}\p{M}\p{N}_]*\}|"# + routeGroup + ")+)+"
    static let pathLocation = #"(?:(?::\d+){1,2}|\(\d+(?:, ?\d+)?\)(?=:\s+"# + compilerCodes + "|" + dPascalSeverity + "))"
    // ponytail: the joiner inside this lookbehind is a bare [‌‍], since ICU nests no lookarounds there
    static let barePath = #"(?<![\p{L}\p{M}\p{N}._$+@-]|[\p{L}\p{N}]’|[‌‍])(?:"# + routeGroup + pathSegments + pathLocation
        + "|" + bareChar + "+(?:" + pathSegments + "|" + ext + bareNameTail + ")" + pathLocation + "?)"
    private static let filePathPattern = re([
        make, perl, sed, awk, prettier, glibcAssert, macAssert,
        // The D/Pascal lookahead can only match at `(`, so other characters skip it; a lookahead per character
        // made extract 2.3 times slower.
        #"(?:~[\\/]|\.{1,2}[\\/]|/|[A-Za-z]:[\\/]|\\\\)(?:[^(\s"'`<>“”‘’«»„‟‹›]|(?<=[\p{L}\p{N}])’(?=[\p{L}\p{N}])|\((?!\d+, \d+\)"#
            + dPascalSeverity + #"))+(?:\(\d+, \d+\)(?="# + dPascalSeverity + "))?",
        barePath,
        // Bash's `: line N:` and JSHint's `: line N,` (6360, #58110).
        "^" + bareChar + "+" + ext + #"(?=: line \d+[:,])"#,
        // ponytail: ICU needs a bounded lookbehind, so Terraform's box drawing before `on` stops at 40 columns
        #"(?<=^[│ ]{0,40}on )"# + bareChar + "+" + ext + #"(?= line \d+[,:])"#,
        #"(?<=^In )"# + bareChar + "+" + ext + #"(?= line \d+:)"#,
    ].joined(separator: "|"))
    static let quotedChar = #"(?:[\p{L}\p{M}\p{N}._ ,&!-]|(?<=[\p{L}\p{N}])['’](?=[\p{L}\p{N}])|"# + joiner + ")"
    static let quotedSuffix = #"(?:\([\p{L}\p{M}\p{N} _-]*\)|\[[\p{L}\p{M}\p{N} _-]*\])"#
    private static let quotedPathContent = re(#"^(?:(?:~[\\/]|\.{1,2}[\\/]|/|[A-Za-z]:[\\/]|\\\\|"# + quotedChar + "+" + quotedSuffix
        + #"?[\\/])[^\r\n]*|"# + quotedChar + "+(?:" + quotedSuffix + #"(?:\.[\p{L}\p{M}\p{N}_-]+)*)?\.[\p{L}\p{M}\p{N}_-]+(?::\d+){0,2})$"#)
    private static let quotedProse = re(#"^[^\\/]*[,&!]"#)
    private static let positionAfterQuote = re(#"\G(?::\d+){0,2}"#)
    private static let latinWordCharacter = re(#"^[\p{Script=Latin}\p{N}]$"#)
    private static let stringPrefix = re(#"(?<![\p{L}\p{N}_])[bfru]{1,2}$"#, [.caseInsensitive])
    private static let positionBeforeText = re(#"^.+?(?::\d+){1,2}(?=:)"#)
    private static let positionsOnly = re(#"^(?::\d+)+$"#)
    private static let nameBeforeText = re(#"^(?:[A-Za-z]:)?[^:]+?\.[\p{L}\p{N}_-]+(?=:(?:[^\d\\/]|/[/*]))"#)
    private static let parenthesizedPosition = re(#"(?<![\\/])\((\d+)(?:[,:] ?(\d+))?\)$"#)
    private static let contextLinePosition = re(#"^(.*?\.[\p{L}\p{N}_]+)-(\d+)-"#)
    private static let spanPosition = re(#"(?<![\\/]):\((\d+),(\d+)\)-\(\d+,\d+\)$"#)
    private static let spanAfterPath = re(#"^:\((\d+),\d+\)-\(\d+,\d+\)"#)
    private static let bracketedPosition = re(#"(?<![\\/]):\[(\d+)(?:,(\d+))?\]$"#)
    private static let lineWord = re(#"(?<![\\/]):line$"#)
    private static let numberAfterLineWord = re(#"^ (\d+)\b"#)
    private static let lineAfterQuote = re(#"^(?:",? line |' line: |': line )(\d+)\b"#)
    private static let lineAfterPath = re(#"^(?::| on|,)? line (\d+)\b"#)
    static let dashError = #": (\d+): (?:(?:Syntax error: |arithmetic expression: |set: Illegal option -|exit: Illegal number: |cd: can't cd to ).*\S|Bad substitution|(?:\.: )?cannot (?:open|create) [^:]+: (?:No such file|Directory nonexistent|Permission denied)|shift: can't shift that many|local: not in a function|read: arg count|[^:]+: (?:not found|Permission denied|parameter not set(?: or null)?|is read only))\s*$"#
    private static let dashLineAfterPath = re("^" + dashError)
    private static let dashScriptName = re("^" + bareChar + "+" + ext + "(?=" + dashError + ")")
    private static let positionBeforeFunction = re(#"^.+[^\\/]\(\d+\)(?=[\p{L}\p{M}\p{N}_]+\(\)-?$)"#)
    private static let babelPositionAfterPath = re(#"^: .*\((\d+):\d+\)\s*$"#)
    private static let babelPrefixBeforePath = re(#"(?:SyntaxError:|\[plugin:[\w:-]+\]) $"#)
    private static let prettierPositionAfterPath = re(#"^: .*\((\d+:\d+)\)\s*$"#)
    private static let webpackPositionAfterPath = re(#"^ (\d+):\d+(?:-\d+(?::\d+)?)?\s*$"#)
    private static let rollupPositionAfterPath = re(#"^ \((\d+):\d+\)(?=: |\s*$)"#)
    private static let positionBeforeMember = re(#"^ (\d+:\d+)(?= {2})"#)
    private static let fileBeforeDash = re(#"^(.+?(?:\.[\p{L}\p{N}_-]+|:\d+(?::\d+)?))[–—][^\\/]*$"#)
    private static let typeScriptLocation = re(#"^:\s+(?:error|warning) TS\d+:"#)
    private static let endsInPosition = re(#":\d+(?:-\d+)?$"#)
    private static let requestRoute = re(#"(?:^|[\s"'`])(?:GET|HEAD|POST|PUT|PATCH|DELETE|OPTIONS|CONNECT|TRACE|proxying)\s+["'`]?(?:/|[A-Za-z0-9_-]+/)[^\s?]*\?\S*"#)
    // A scheme never starts inside a path or file name, so `src/my_lib.rs:/// docs` from grep keeps its file.
    private static let schemeURL = re(#"(?<![A-Za-z\d_+.\\/-])[+-]?[A-Za-z][A-Za-z\d+.-]+://"# + linkChar + "+")
    private static let scpRemote = re(#"(?<![\w.@-])[\w.-]+@[\w.-]+:[^\s"'`<>]+"#)
    private static let scriptPunctuation = re(#"^(?=[　-〿＀-￯،؛؟۔])[\p{P}\p{S}]"#)
    private static let trailingPunctuation: Set<unichar> = Set(".,;:!?…".utf16)

    // MARK: Small helpers

    private static func first(_ pattern: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        pattern.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }
    private static func test(_ pattern: NSRegularExpression, _ s: String) -> Bool { first(pattern, s) != nil }
    private static func group(_ m: NSTextCheckingResult?, _ i: Int, in s: String) -> String? {
        guard let m, m.numberOfRanges > i, m.range(at: i).location != NSNotFound else { return nil }
        return (s as NSString).substring(with: m.range(at: i))
    }
    private static func slice(_ s: String, _ from: Int, _ to: Int? = nil) -> String {
        let ns = s as NSString
        let a = max(0, min(from, ns.length)), b = max(a, min(to ?? ns.length, ns.length))
        return ns.substring(with: NSRange(location: a, length: b - a))
    }
    private static func len(_ s: String) -> Int { (s as NSString).length }
    private static func char(_ s: String, _ i: Int) -> String {
        let ns = s as NSString
        return i >= 0 && i < ns.length ? ns.substring(with: NSRange(location: i, length: 1)) : ""
    }
    private static func isBlank(_ c: String) -> Bool { c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private static func overlaps(_ a: Range<Int>, _ b: Range<Int>) -> Bool { a.lowerBound < b.upperBound && b.lowerBound < a.upperBound }
    /// `replace(pattern, toPosition)`: `(12,5)` and the like become `:12:5`.
    private static func toPosition(_ s: String, _ pattern: NSRegularExpression) -> String {
        guard let m = first(pattern, s) else { return s }
        let row = group(m, 1, in: s) ?? "", col = group(m, 2, in: s)
        return (s as NSString).replacingCharacters(in: m.range, with: col.map { ":\(row):\($0)" } ?? ":\(row)")
    }

    /// `scriptPunctuationAfterAscii` (shared/src/markdownLinks.ts:1288-1291): where ASCII runs into a CJK or
    /// Arabic-script mark, or -1.
    static func scriptPunctuationAfterAscii(_ text: String) -> Int {
        let units = Array(text.utf16)
        guard let i = units.firstIndex(where: { $0 < 0x21 || $0 > 0x7e }), i > 0 else { return -1 }
        return test(scriptPunctuation, char(text, i)) ? i : -1
    }

    // MARK: Trimming

    /// `trimClosingDelimiters`: sentence punctuation, the emphasis marks that close the link, then closers
    /// that have no opener in it, peeled from the outside in.
    static func trimClosingDelimiters(_ raw: String, emphasis: String = "") -> String {
        let stop = scriptPunctuationAfterAscii(raw)
        let value = stop > 0 ? slice(raw, 0, stop) : raw
        let unpunctuated = dropTrailingPunctuation(value)
        let closesEmphasis = !emphasis.isEmpty && unpunctuated.hasSuffix(emphasis)
        let output = closesEmphasis ? dropTrailingPunctuation(slice(unpunctuated, 0, len(unpunctuated) - len(emphasis))) : unpunctuated
        let pairs: [unichar: unichar] = [0x29: 0x28, 0x5d: 0x5b, 0x7d: 0x7b]
        let units = Array(output.utf16)
        guard let last = units.last, pairs[last] != nil else { return output }
        var depth: [unichar: Int] = [:]
        var unmatched = Set<Int>()
        for (i, c) in units.enumerated() {
            if let open = pairs[c] {
                if depth[open, default: 0] > 0 { depth[open, default: 0] -= 1 } else { unmatched.insert(i) }
            } else if pairs.values.contains(c) { depth[c, default: 0] += 1 }
        }
        var end = units.count
        while end > 0, unmatched.contains(end - 1) || trailingPunctuation.contains(units[end - 1]) { end -= 1 }
        let peeled = slice(output, 0, end)
        return !closesEmphasis && end < units.count && !emphasis.isEmpty && peeled.hasSuffix(emphasis)
            ? trimClosingDelimiters(slice(peeled, 0, len(peeled) - len(emphasis)))
            : peeled
    }

    private static func dropTrailingPunctuation(_ s: String) -> String {
        var units = Array(s.utf16)
        while let last = units.last, trailingPunctuation.contains(last) { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }

    /// `openingEmphasisBefore`: the `*` run still open where a link starts. Code spans hold none.
    static func openingEmphasisBefore(_ line: String, _ start: Int) -> String {
        var text = slice(line, 0, start)
        let spans = re("`[^`]*`").matches(in: text, range: NSRange(location: 0, length: len(text)))
        for m in spans.reversed() { text = (text as NSString).replacingCharacters(in: m.range, with: String(repeating: " ", count: m.range.length)) }
        if text.contains("`"), (line as NSString).range(of: "`", range: NSRange(location: start, length: len(line) - start)).location != NSNotFound { return "" }
        var open: [String] = []
        for run in re(#"\*+"#).matches(in: text, range: NSRange(location: 0, length: len(text))) {
            let before = char(text, run.range.location - 1), after = char(text, NSMaxRange(run.range))
            let marks = (text as NSString).substring(with: run.range)
            if before.isEmpty || isBlank(before) || "([{".contains(before) {
                if !after.isEmpty, !isBlank(after) { open.append(marks) }
            } else if open.last == marks { open.removeLast() }
        }
        return open.last ?? ""
    }

    // MARK: Candidates

    struct Candidate { var full: String; var index: Int; var path: String? = nil; var position: String? = nil }

    private static func candidates(_ pattern: NSRegularExpression, in searched: String, line: String) -> [Candidate] {
        pattern.matches(in: searched, range: NSRange(location: 0, length: len(searched))).map {
            Candidate(full: (line as NSString).substring(with: $0.range), index: $0.range.location)
        }
    }

    /// `quotedPathCandidates`: pairs quotes as a reader does, so the quote that closes `"done"` opens nothing.
    static func quotedPathCandidates(_ line: String) -> [Candidate] {
        var openers: [String: (index: Int, escaped: Bool)] = [:]
        var out: [Candidate] = []
        let units = Array(line.utf16)
        for (index, unit) in units.enumerated() where unit == 0x22 || unit == 0x27 || unit == 0x60 {
            let quote = String(utf16CodeUnits: [unit], count: 1)
            var runStart = index
            while runStart > 0, units[runStart - 1] == 0x5c { runStart -= 1 }
            let escaped = (index - runStart) % 2 == 1
            let before = char(line, (escaped ? runStart : index) - 1)
            let after = char(line, index + 1)
            let opener = openers.removeValue(forKey: quote)
            if let opener, escaped || !opener.escaped, !isBlank(before) || isBlank(after) {
                let path = slice(line, opener.index + 1, escaped && opener.escaped ? index - 1 : index)
                if !test(quotedPathContent, path) { continue }
                let position = opener.escaped ? "" : positionAfterQuote.firstMatch(in: line, range: NSRange(location: index + 1, length: units.count - index - 1))
                    .map { (line as NSString).substring(with: $0.range) } ?? ""
                out.append(Candidate(full: quote + path + quote + position, index: opener.index, path: path, position: position))
                continue
            }
            let isApostrophe = quote == "'" && test(latinWordCharacter, before) && test(latinWordCharacter, after)
                && !test(stringPrefix, slice(line, max(0, runStart - 3), runStart))
            if !isApostrophe, !isBlank(after) || isBlank(before) { openers[quote] = (index, escaped) }
        }
        return out
    }

    /// `separateMarkdownLinkDestinations`: blanks the `](` that ends a Markdown label, keeping offsets.
    static func separateMarkdownLinkDestinations(_ line: String) -> String {
        guard line.contains("](") else { return line }
        var labelOpeners: [Bool] = []
        var inURL = false
        let ns = line as NSString
        var out = ""
        var cursor = 0
        for m in re(#"\\[\\\[\]]|\[|\]\(?|(?:https?|file)://|[\s"'`<>]+"#, [.caseInsensitive]).matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            var token = ns.substring(with: m.range)
            if token == "[" {
                labelOpeners.append(!inURL)
            } else if token.hasPrefix("]") {
                if labelOpeners.popLast() == true, token == "](" { inURL = false; token = "  " }
            } else if !token.hasPrefix("\\") {
                inURL = token.contains("://")
            }
            out += token
            cursor = NSMaxRange(m.range)
        }
        return out + ns.substring(from: cursor)
    }

    /// `toContextLineLocation`: `grep -C`'s `name-12-text` reads as `name:12`.
    static func toContextLineLocation(_ text: String) -> String {
        let drive = test(re("^[A-Za-z]:"), text) ? 2 : 0
        if (text as NSString).range(of: ":", range: NSRange(location: drive, length: len(text) - drive)).location != NSNotFound { return text }
        let comment = first(re(#"/[/*]"#), text)?.range.location
        var end = comment ?? len(text)
        while end > 0, ["/", "\\"].contains(char(text, end - 1)) { end -= 1 }
        let head = slice(text, 0, end)
        let ns = head as NSString
        let segment = max(ns.range(of: "/", options: .backwards).location == NSNotFound ? -1 : ns.range(of: "/", options: .backwards).location,
                          ns.range(of: "\\", options: .backwards).location == NSNotFound ? -1 : ns.range(of: "\\", options: .backwards).location) + 1
        let tail = slice(head, segment)
        guard let m = first(contextLinePosition, tail), let name = group(m, 1, in: tail), let row = group(m, 2, in: tail) else { return text }
        return slice(head, 0, segment) + name + ":" + row
    }

    /// `endAtMarkdownLabel`: a path ends at the `](` of a label opened before it.
    static func endAtMarkdownLabel(_ path: String, _ separated: String) -> String {
        var depth = 0
        for (i, u) in path.utf16.enumerated() where u == 0x5b || u == 0x5d {
            depth += u == 0x5b ? 1 : -1
            if depth < 0, slice(separated, i, i + 2) == "  " { return slice(path, 0, i) }
        }
        return path
    }

    /// `spacedFolderCandidates`: an unquoted path under the terminal's own folder, whose name has a space.
    static func spacedFolderCandidates(_ line: String, _ separated: String, folder: String) -> [Candidate] {
        let trimmedFolder = folder.replacingOccurrences(of: #"[\\/]+$"#, with: "", options: .regularExpression)
        let parts = trimmedFolder.components(separatedBy: CharacterSet(charactersIn: "\\/")).map(NSRegularExpression.escapedPattern(for:))
        var out: [Candidate] = []
        for m in re(parts.joined(separator: #"[\\/]"#)).matches(in: line, range: NSRange(location: 0, length: len(line))) {
            let index = m.range.location
            if index > 0, !test(re(#"^[\s"'`<>(=:\[{*]$"#), char(line, index - 1)) { continue }
            let root = (line as NSString).substring(with: m.range)
            let start = NSMaxRange(m.range)
            let after0 = slice(line, start)
            let tail = first(re(#"^(?:[\\/][^\s"'`<>]*)?"#), after0).map { (after0 as NSString).substring(with: $0.range) } ?? ""
            let unlabelled = endAtMarkdownLabel(tail, slice(separated, start, start + len(tail)))
            let stop = scriptPunctuationAfterAscii((root + unlabelled).replacingOccurrences(of: " ", with: "_"))
            let rest = stop > len(root) ? slice(unlabelled, 0, stop - len(root)) : unlabelled
            let after = slice(line, start + len(rest))
            if rest.isEmpty, !test(re(#"^(?:$|[\s"'`<>)\]}*]|[:,.;](?:$|\s))"#), after) { continue }
            out.append(Candidate(full: root + rest, index: index))
        }
        return out
    }

    // MARK: Matching

    static func collect(_ line: String, _ kind: Kind, _ candidates: [Candidate], existing: [Match], continues: Bool = false) -> [Match] {
        var matches: [Match] = []
        for c in candidates {
            let quoted = c.path
            let raw = quoted.map { $0 + (c.position ?? "") } ?? c.full
            let start = c.index + (quoted == nil ? 0 : 1)
            guard start >= 0, !raw.isEmpty else { continue }
            var emphasisStart = start
            while char(line, emphasisStart - 1) == "*" { emphasisStart -= 1 }
            let emphasis = slice(line, emphasisStart, start)
            let trimmed = quoted == nil
                ? trimClosingDelimiters(raw, emphasis: !emphasis.isEmpty ? emphasis : raw.contains("*") ? openingEmphasisBefore(line, start) : "")
                : raw
            guard !trimmed.isEmpty, !(kind == .path && isURL(trimmed)) else { continue }
            let bare = kind == .path && quoted == nil
            let cut = bare ? first(positionBeforeText, trimmed).map { (trimmed as NSString).substring(with: $0.range) } : nil
            let dash = bare ? group(first(fileBeforeDash, trimmed), 1, in: trimmed) : nil
            let fallbackText = dash ?? cut.flatMap { test(positionsOnly, slice(trimmed, len($0))) ? nil : $0 }
            let afterPath = slice(line, start + len(trimmed))
            let text = kind == .path && test(typeScriptLocation, afterPath)
                ? trimmed.replacingOccurrences(of: #"\((\d+),(\d+)\)$"#, with: ":$1:$2", options: .regularExpression) : trimmed
            var located = text
            if bare {
                var s = text
                if let m = first(spanPosition, s) {
                    s = (s as NSString).replacingCharacters(in: m.range, with: ":\(group(m, 1, in: s)!):\(group(m, 2, in: s)!)")
                }
                s = toContextLineLocation(toPosition(toPosition(s, parenthesizedPosition), bracketedPosition))
                if let m = first(lineWord, s), let row = group(first(numberAfterLineWord, afterPath), 1, in: afterPath) {
                    s = (s as NSString).replacingCharacters(in: m.range, with: ":\(row)")
                }
                located = s
            }
            let frame = bare ? first(positionBeforeFunction, text).map { (text as NSString).substring(with: $0.range) } : nil
            let name = bare ? first(nameBeforeText, text).map { (text as NSString).substring(with: $0.range) } : nil
            var lineAfter: String?
            if kind == .path, !test(endsInPosition, trimmed) {
                let before = slice(line, 0, start)
                var found: NSTextCheckingResult?
                if quoted != nil {
                    found = first(lineAfterQuote, afterPath)
                } else {
                    let tries: [(Bool, NSRegularExpression)] = [
                        (true, lineAfterPath),
                        (!continues, dashLineAfterPath),
                        (!continues && test(babelPrefixBeforePath, before), babelPositionAfterPath),
                        (!continues && before == "[error] ", prettierPositionAfterPath),
                        (!continues && (before == "ERROR in " || before == "WARNING in "), webpackPositionAfterPath),
                        (!continues, rollupPositionAfterPath),
                        (true, spanAfterPath),
                        (true, positionBeforeMember),
                    ]
                    for (applies, pattern) in tries where applies {
                        if let m = first(pattern, afterPath) { found = m; break }
                    }
                }
                lineAfter = group(found, 1, in: afterPath)
            }
            var candidate = Match(kind: kind, text: lineAfter.map { "\(text):\($0)" } ?? text, start: start,
                                  end: start + len(trimmed) + ((c.position ?? "").isEmpty ? 0 : 1))
            if let fallbackText {
                candidate.fallback = .init(text: fallbackText, end: start + len(fallbackText))
            } else if located != text {
                candidate.fallback = .init(text: located, end: start + len(trimmed))
            } else if let frame {
                candidate.fallback = .init(text: toPosition(frame, parenthesizedPosition), end: start + len(frame))
            } else if let name {
                candidate.fallback = .init(text: name, end: start + len(name))
            }
            if (existing + matches).contains(where: { overlaps($0.start..<$0.end, candidate.start..<candidate.end) }) { continue }
            matches.append(candidate)
        }
        return matches
    }

    /// `extractTerminalLinks`. `folder` is the terminal's working folder, read when its name has a space;
    /// `continues` says the line goes on past the text given, as a wrapped row cut off by the viewport does.
    public static func extract(_ line: String, folder: String? = nil, continues: Bool = false) -> [Match] {
        let all = NSRange(location: 0, length: len(line))
        let promptPath = group(first(powerShellPrompt, line), 1, in: line)
        let prompt = promptPath.map { [Match(kind: .path, text: $0, start: 3, end: 3 + len($0))] } ?? []
        let separated = separateMarkdownLinkDestinations(line)
        let schemes = schemeURL.matches(in: separated, range: all)
        let nonPath = (requestRoute.matches(in: line, range: all) + schemes).map { $0.range.location..<NSMaxRange($0.range) }
        let remoteTails = scpRemote.matches(in: line, range: all).map { m -> Range<Int> in
            let colon = ((line as NSString).substring(with: m.range) as NSString).range(of: ":").location
            return (m.range.location + colon + 1)..<NSMaxRange(m.range)
        }
        let fileMatches = schemes.compactMap { m -> Match? in fileURLMatch(line, (line as NSString).substring(with: m.range), m.range.location) }
        let urls = collect(line, .url, candidates(urlPattern, in: separated, line: line), existing: prompt)
        let isPath = { (m: Match) in
            !nonPath.contains { overlaps($0, m.start..<m.end) } && !remoteTails.contains { m.start >= $0.lowerBound && m.end <= $0.upperBound }
        }
        let isProse = { (m: Match) in test(quotedProse, m.text) }
        var quoted = collect(line, .path, quotedPathCandidates(line), existing: prompt + urls).filter { !isProse($0) || isPath($0) }
        let folderMatches = folder.map { f in
            f.rangeOfCharacter(from: .whitespaces) != nil
                ? collect(line, .path, spacedFolderCandidates(line, separated, folder: f), existing: prompt + urls, continues: continues) : []
        } ?? []
        var special: [Candidate] = []
        let ownPatterns = continues ? [goConfigLocation] : [goConfigLocation, dashScriptName, swiftErrorFile, includeLocation,
                                                            gdbFrameLocation, psqlLocation, xmllintLocation]
        for pattern in ownPatterns {
            if let m = first(pattern, separated) { special.append(Candidate(full: (line as NSString).substring(with: m.range), index: m.range.location)) }
        }
        let bare = collect(line, .path, special + candidates(filePathPattern, in: separated, line: line),
                           existing: prompt + urls + folderMatches, continues: continues)
        var unquoted: [Match] = []
        for m in folderMatches + bare {
            guard let qi = quoted.firstIndex(where: { overlaps($0.start..<$0.end, m.start..<m.end) }) else { unquoted.append(m); continue }
            if isProse(quoted[qi]), isPath(m) { quoted[qi].inner = (quoted[qi].inner ?? []) + [m] }
        }
        return (prompt + urls + quoted + unquoted)
            .filter { m in (m.kind == .url && !fileMatches.contains { overlaps($0.start..<$0.end, m.start..<m.end) }) || isPath(m) }
            .appending(contentsOf: fileMatches)
            .sorted { $0.start < $1.start }
    }

    /// A `file://` URI names its file; its `:line:col` becomes the `#L12C3` hash (terminal-links.ts:491-503).
    private static func fileURLMatch(_ line: String, _ scheme: String, _ index: Int) -> Match? {
        // A git diff line's `+` or `-` sits before the URL (6360 terminal-links.ts:526, #58086).
        let signed = scheme.hasPrefix("+") || scheme.hasPrefix("-")
        let raw = signed ? String(scheme.dropFirst()) : scheme, start = signed ? index + 1 : index
        guard test(re(#"^file://(?:localhost)?/(?![\\/])"#, [.caseInsensitive]), raw) else { return nil }
        let emphasis = raw.contains("*")
            ? (first(re(#"(?<!\*)\*+$"#), slice(line, 0, start)).map { (slice(line, 0, start) as NSString).substring(with: $0.range) } ?? openingEmphasisBefore(line, start))
            : ""
        let text = trimClosingDelimiters(raw, emphasis: emphasis)
        guard let uri = URLComponents(string: text) else { return nil }
        let tail = uri.percentEncodedPath + (uri.percentEncodedQuery.map { "?" + $0 } ?? "") + (uri.percentEncodedFragment.map { "#" + $0 } ?? "")
        let position = first(re(#":(\d+)(?::(\d+))?$"#), tail)
        var filename = slice(uri.percentEncodedPath, 0, position.map { min($0.range.location, len(uri.percentEncodedPath)) } ?? len(uri.percentEncodedPath))
        filename = filename.replacingOccurrences(of: #"^/([a-z])%3a/"#, with: "/$1:/", options: [.regularExpression, .caseInsensitive])
        if filename == "/" || test(re(#"%00|^/(?:/|%2f|%5c)"#, [.caseInsensitive]), filename) { return nil }
        let hash = position.map { m in "#L\(group(m, 1, in: tail)!)" + (group(m, 2, in: tail).map { "C\($0)" } ?? "") }
            ?? (uri.percentEncodedFragment.map { "#" + $0 } ?? "")
        return Match(kind: .path, text: "file://\(filename)\(hash)", start: start, end: start + len(text))
    }

    public static func isURL(_ value: String) -> Bool {
        value.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The spans and texts SwiftTerm's hover lookup takes (`Terminal.implicitLinkDetector`). T3 asks the
    /// filesystem whether a candidate's whole text is a file before it falls back; here the fallback wins
    /// and a quoted run of prose gives way to the paths inside it.
    // ponytail: no filesystem check, so a file literally named `a.js:1:function` opens as `a.js:1`; ask the server if one shows up
    public static func detector(_ line: String, folder: String? = nil) -> [(range: Range<Int>, text: String)] {
        extract(line, folder: folder).flatMap { m -> [(range: Range<Int>, text: String)] in
            if let inner = m.inner, !inner.isEmpty { return inner.map { ($0.start..<$0.end, $0.fallback?.text ?? $0.text) } }
            return [(m.start..<m.end, m.fallback?.text ?? m.text)]
        }
    }
}

private extension Array {
    func appending(contentsOf other: [Element]) -> [Element] { self + other }
}
