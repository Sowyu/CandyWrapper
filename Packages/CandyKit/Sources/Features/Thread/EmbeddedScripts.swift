import AppKit

/// Scripts inside a shell command, colored in their own language (6360 client-runtime/work-log/embeddedScripts.ts,
/// ShellCommandBlock.tsx, HighlightedTokens.tsx; #58054, #53613): `python3 - <<EOF` bodies, `node -e '…'`,
/// `bash -c "…"` (nested up to four deep), `psql -c`, here-strings, heredocs named after a language and `cat > a.py`.
/// Each character of a script knows the UTF-16 span of the command that spells it, escapes included.
// ponytail: a small shell scanner, not unbash; compound commands read their keywords as words and `case` patterns
// aren't understood. Ruby, Perl, AppleScript and PowerShell bodies are skipped because CodeHighlighter has no lexer
// for them. Port more of unbash if a command shows wrong colors.
public enum EmbeddedScripts {
    public struct Script: Equatable, Sendable {
        public var language: String
        public var text: String
        /// `starts[i]..<ends[i]`: the UTF-16 span of the command that spells `text`'s i-th UTF-16 unit.
        public var starts: [Int]
        public var ends: [Int]
    }

    /// Longer commands keep plain shell colors, as `CodeHighlighter.highlightedPrefix` cuts code blocks.
    static let limit = 30_000
    static let maxDepth = 4

    /// Returns nothing for commands that don't scan cleanly.
    public static func scripts(_ command: String) -> [Script] {
        let units = Array(command.utf16)
        guard units.count <= limit else { return [] }
        // Parse CRLF as LF; each LF spans its CRLF.
        guard units.contains(13) else { return scriptsIn(units, starts: nil, ends: nil, depth: 0) }
        var text: [UInt16] = [], starts: [Int] = [], ends: [Int] = []
        for (i, u) in units.enumerated() {
            if u == 13, i + 1 < units.count, units[i + 1] == 10 { continue }
            text.append(u)
            starts.append(u == 10 && i > 0 && units[i - 1] == 13 ? i - 1 : i)
            ends.append(i + 1)
        }
        return scriptsIn(text, starts: starts, ends: ends, depth: 0)
    }

    private static func scriptsIn(_ text: [UInt16], starts: [Int]?, ends: [Int]?, depth: Int) -> [Script] {
        var scanner = Scanner(u: text)
        guard let commands = scanner.commands(), !scanner.failed else { return [] }
        var found: [Script] = []
        for command in commands {
            for (language, mapped) in commandScripts(command, text) {
                guard mapped.text.contains(where: { !isSpace($0) }) else { continue }
                let script = Script(language: language, text: String(decoding: mapped.text, as: UTF16.self),
                                    starts: starts.map { s in mapped.starts.map { s[$0] } } ?? mapped.starts,
                                    ends: ends.map { e in mapped.ends.map { e[$0 - 1] } } ?? mapped.ends)
                found.append(script)
                if language == "shellscript", depth + 1 < maxDepth {
                    found += scriptsIn(mapped.text, starts: script.starts, ends: script.ends, depth: depth + 1)
                }
            }
        }
        return found
    }

    static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }

    // MARK: Colors

    /// `withEmbeddedScripts`: each script's span takes its own language's colors over the shell's.
    static func color(_ string: NSMutableAttributedString, plain: NSColor) {
        let length = string.length
        for script in scripts(string.string) where CodeHighlighter.supports(script.language) {
            guard let first = script.starts.first, let last = script.ends.last, first < last, last <= length else { continue }
            string.addAttribute(.foregroundColor, value: plain, range: NSRange(location: first, length: last - first))
            for token in CodeHighlighter.tokens(script.text, language: script.language) where token.range.length > 0 {
                let a = token.range.location, b = token.range.location + token.range.length - 1
                guard b < script.starts.count else { continue }
                let start = script.starts[a], end = script.ends[b]
                if start < end, end <= length {
                    string.addAttribute(.foregroundColor, value: token.kind.color, range: NSRange(location: start, length: end - start))
                }
            }
        }
    }

    // MARK: Interpreters

    struct Interpreter {
        var language: String
        var inline: (String) -> Bool = { _ in false }
        var optionalInline: Set<String> = []
        var shortFlags: Regex<Substring>?
        var valueOptions: Set<String> = []
        var scriptFileOptions: Set<String> = []
        var stdinScriptFile = false
        enum Stdin { case always, withoutScriptFile, never }
        var stdin: Stdin
        var positionalScript: Int?
        var repeatable = false
        var subcommand: String?
        var isShell = false
    }

    nonisolated(unsafe) private static let shellInline = /^-[a-zA-Z]*c[a-zA-Z]*$/
    private static func flagIn(_ flags: String...) -> (String) -> Bool { { flags.contains($0) } }

    nonisolated(unsafe) private static let shell = Interpreter(language: "shellscript", inline: { $0.wholeMatch(of: shellInline) != nil },
                                                               valueOptions: ["-o", "-O", "--rcfile", "--init-file"], stdin: .withoutScriptFile, isShell: true)
    nonisolated(unsafe) private static let python = Interpreter(language: "python", inline: flagIn("-c"), shortFlags: /^-(?!-)[bBdEiIOPqRsStuvx]*/,
                                                                valueOptions: ["-W", "-X", "--check-hash-based-pycs"], scriptFileOptions: ["-m"], stdin: .withoutScriptFile)
    private static let sqlValueOptions: Set<String> = ["-d", "-h", "-u", "-U", "--dbname", "--host", "--user", "--username", "-separator", "-newline", "-nullvalue", "-init"]

    nonisolated(unsafe) private static let interpreters: [String: Interpreter] = {
        var table: [String: Interpreter] = [:]
        for name in ["sh", "bash", "zsh", "dash", "ash", "ksh"] { table[name] = shell }
        table["fish"] = Interpreter(language: "fish", inline: flagIn("-c", "--command"), shortFlags: /^-(?!-)[hilnNPv]*/,
                                    valueOptions: ["-C", "--init-command", "-d", "--debug", "-D", "--debug-stack-frames", "-o", "--debug-output",
                                                   "-p", "--profile", "--profile-startup", "-f", "--features"], stdin: .withoutScriptFile)
        table["node"] = Interpreter(language: "javascript", inline: flagIn("-e", "--eval", "-pe"), optionalInline: ["-p", "--print"],
                                    valueOptions: ["-r", "--require", "--import", "--loader", "-C", "--conditions", "--input-type", "--env-file",
                                                   "--env-file-if-exists", "--experimental-loader", "--title", "--inspect-port", "--dns-result-order",
                                                   "--heapsnapshot-signal", "--icu-data-dir", "--test-name-pattern", "--test-reporter",
                                                   "--trace-event-file-pattern", "--v8-pool-size", "--disable-warning", "--unhandled-rejections",
                                                   "--redirect-warnings"], stdin: .withoutScriptFile)
        table["bun"] = Interpreter(language: "typescript", inline: flagIn("-e", "--eval", "-p", "--print"),
                                   valueOptions: ["-r", "--preload", "--require", "--import", "-c", "--config", "--cwd", "--env-file", "--conditions",
                                                  "--port", "--install", "--shell", "--title", "--fetch-preconnect", "--max-http-header-size",
                                                  "--dns-result-order", "--unhandled-rejections", "--console-depth", "--user-agent", "--elide-lines",
                                                  "--cpu-prof-name", "--cpu-prof-dir", "--cpu-prof-interval", "--heap-prof-name", "--heap-prof-dir",
                                                  "--cron-title", "--cron-period", "-d", "--define", "-l", "--loader", "--tsconfig-override",
                                                  "--main-fields", "--extension-order", "--drop", "--feature", "--jsx-factory", "--jsx-fragment",
                                                  "--jsx-import-source", "--jsx-runtime"], stdin: .never)
        table["deno"] = Interpreter(language: "typescript", valueOptions: ["-c", "--config", "--import-map", "--ext"], stdin: .never, subcommand: "eval")
        table["osascript"] = Interpreter(language: "applescript", inline: flagIn("-e"), valueOptions: ["-l", "-s"], stdin: .withoutScriptFile, repeatable: true)
        table["psql"] = Interpreter(language: "sql", inline: flagIn("-c", "--command"), shortFlags: /^-(?!-)[aAbeEHlnqsStwWxXz01]*/,
                                    valueOptions: sqlValueOptions, scriptFileOptions: ["-f", "--file"], stdinScriptFile: true, stdin: .always, repeatable: true)
        table["mysql"] = Interpreter(language: "sql", inline: flagIn("-e", "--execute"), shortFlags: /^-(?!-)[AbBcCEfGHinNoqrstUvVwWX]*/,
                                     valueOptions: sqlValueOptions, stdin: .always, repeatable: true)
        table["mariadb"] = table["mysql"]
        table["sqlite3"] = Interpreter(language: "sql", inline: flagIn("-cmd"), valueOptions: sqlValueOptions, stdin: .always, positionalScript: 1, repeatable: true)
        table["duckdb"] = Interpreter(language: "sql", inline: flagIn("-c", "-cmd", "-s"), valueOptions: sqlValueOptions, scriptFileOptions: ["-f"],
                                      stdin: .always, positionalScript: 1, repeatable: true)
        return table
    }()

    private static let programWrappers: [String: Set<String>] = [
        "env": ["-a", "--argv0", "-u", "--unset", "-C", "--chdir"],
        "sudo": ["-u", "--user", "-g", "--group", "-C", "--close-from", "-D", "--chdir", "-p", "--prompt", "-h", "--host", "-r", "--role",
                 "-t", "--type", "-T", "--command-timeout", "-R", "--chroot"],
        "nice": ["-n", "--adjustment"], "nohup": [], "exec": ["-a"], "command": [], "builtin": [],
        "timeout": ["-k", "--kill-after", "-s", "--signal"], "gtimeout": ["-k", "--kill-after", "-s", "--signal"], "arch": ["-arch", "-d", "-e"],
    ]

    private static let delimiterLanguages: [String: String] = [
        "py": "python", "python": "python", "js": "javascript", "javascript": "javascript", "ts": "typescript", "typescript": "typescript",
        "sql": "sql", "json": "json", "yaml": "yaml", "yml": "yaml", "toml": "toml", "sh": "shellscript", "bash": "shellscript",
        "shell": "shellscript", "rb": "ruby", "ruby": "ruby", "html": "html", "css": "css", "md": "markdown", "markdown": "markdown",
        "xml": "xml", "diff": "diff", "patch": "diff",
    ]

    nonisolated(unsafe) private static let pythonName = /^python(?:\d+(?:\.\d+)?)?$|^pypy3?$|^py$/
    nonisolated(unsafe) private static let assignment = /^[A-Za-z_]\w*=/

    private static func programName(_ word: Word, _ u: [UInt16]) -> String {
        // Bash reads `C:\Python312\python.exe` unquoted as escapes; Windows meant a path.
        let raw = String(decoding: u[word.start..<word.end], as: UTF16.self)
        let path = raw.contains("\\") ? raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) : word.value
        var name = (path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "").lowercased()
        if name.hasSuffix(".exe") { name.removeLast(4) }
        return name
    }

    private static func interpreter(_ name: String) -> Interpreter? {
        name.wholeMatch(of: pythonName) != nil ? python : interpreters[name]
    }

    private static func programIndex(_ words: [Word], _ u: [UInt16]) -> Int {
        var index = 0
        while index < words.count {
            let name = programName(words[index], u)
            guard let valueOptions = programWrappers[name] else { return index }
            let isTimeout = name == "timeout" || name == "gtimeout"
            index += 1
            var optionsEnded = false
            while index < words.count {
                let value = words[index].value
                let isOption = !optionsEnded && value.hasPrefix("-")
                if isOption, value == "--" { optionsEnded = true }
                guard isOption || value.prefixMatch(of: assignment) != nil else { break }
                let takesValue = isOption && (valueOptions.contains(value)
                    || (isTimeout && value.wholeMatch(of: /-[fpv]*[ks]/) != nil)
                    || (name == "env" && value.wholeMatch(of: /-[i0v]+[auC]/) != nil)
                    || (name == "sudo" && value.wholeMatch(of: /-[ABEHKNPSVbiklnsv]+[ugCDprtTR]/) != nil))
                index += takesValue ? 2 : 1
            }
            if isTimeout { index += 1 }
        }
        return index
    }

    private static func commandScripts(_ command: Command, _ u: [UInt16]) -> [(String, Mapped)] {
        let words = command.words
        let index = programIndex(words, u)
        guard index < words.count else { return [] }
        let name = programName(words[index], u)
        let args = Array(words[(index + 1)...])
        var interp = interpreter(name)
        if name == "osascript" {
            interp = isJXA(args) ? Interpreter(language: "javascript", inline: flagIn("-e"), valueOptions: ["-l", "-s"], stdin: .withoutScriptFile, repeatable: true) : nil
        }
        var scripts: [(String, Mapped)] = []
        var readsStdinScript = false
        if let interp {
            let found = interpreterArgs(interp, args, program: name)
            for script in found.scripts {
                guard let mapped = wordText(script.word, u) else { continue }
                scripts.append((interp.language, mapped.dropping(script.start)))
            }
            readsStdinScript = interp.stdin != .never && (found.useStdin || (found.scripts.isEmpty && !found.scriptFromFile))
        }
        let stdinLanguage = readsStdinScript ? interp?.language : nil
        let written = writtenFileLanguage(name, command, args)
        for redirect in command.redirects {
            let toStdin = redirect.fd == nil || redirect.fd == 0
            switch redirect.kind {
            case .hereString(let target):
                if toStdin, let stdinLanguage, let mapped = wordText(target, u) { scripts.append((stdinLanguage, mapped)) }
            case .hereDoc(let delimiter, let body):
                if let language = (toStdin ? (stdinLanguage ?? written) : nil) ?? delimiterLanguages[delimiter.lowercased()] {
                    scripts.append((language, Mapped(text: Array(u[body]), starts: Array(body), ends: body.map { $0 + 1 })))
                }
            case .file:
                break
            }
        }
        return scripts
    }

    /// `osascript -l JavaScript` runs JXA; the last `-l` wins, and the name is case-sensitive.
    private static func isJXA(_ args: [Word]) -> Bool {
        var language = "AppleScript", i = 0
        while i < args.count {
            let value = args[i].value
            if value == "-l" { i += 1; language = i < args.count ? args[i].value : language }
            else if value.hasPrefix("-l") { language = String(value.dropFirst(2)) }
            else if value == "-e" || value == "-s" { i += 1 }
            else if !value.hasPrefix("-") || value == "-" || value == "--" { break }
            i += 1
        }
        return language == "JavaScript"
    }

    private static func interpreterArgs(_ interp: Interpreter, _ args: [Word], program: String) -> (scripts: [(word: Word, start: Int)], scriptFromFile: Bool, useStdin: Bool) {
        var positionals: [Word] = []
        var scripts: [(word: Word, start: Int)] = []
        var optionsEnded = false, scriptFromFile = false, shellInline = false, useStdin = false
        var index = 0
        while index < args.count {
            defer { index += 1 }
            let arg = args[index]
            let flag = arg.value
            if !optionsEnded, flag == "--" || (shellInline && flag == "-") { optionsEnded = true; continue }
            if !optionsEnded, flag.hasPrefix("-") || (interp.isShell && flag.hasPrefix("+")), flag != "-" {
                var name = flag, value: String?
                if flag.hasPrefix("--"), let eq = flag.firstIndex(of: "=") { name = String(flag[..<eq]); value = String(flag[flag.index(after: eq)...]) }
                if let short = interp.shortFlags, let match = flag.prefixMatch(of: short) {
                    let at = match.output.count
                    if at > 0, at < flag.count {
                        let i = flag.index(flag.startIndex, offsetBy: at)
                        name = "-\(flag[i])"
                        let rest = String(flag[flag.index(after: i)...])
                        value = rest.isEmpty ? nil : rest
                    }
                }
                if interp.scriptFileOptions.contains(name) {
                    if !interp.repeatable { return (scripts, true, false) }
                    let file = value ?? (index + 1 < args.count ? args[index + 1].value : nil)
                    guard let file else { return (scripts, true, false) }
                    if interp.stdinScriptFile, file == "-" { useStdin = true }
                    scriptFromFile = true
                    if value == nil { index += 1 }
                    continue
                }
                if interp.isShell {
                    // bash, dash and sh take `--long` options only before `-c` or `-s`.
                    if shellInline || useStdin, name.hasPrefix("--"), ["bash", "dash", "sh"].contains(program) { return (scripts, true, false) }
                    // zsh and ksh attach `-o` names (`-oshwordsplit`).
                    let opts = program == "zsh" || program == "ksh" ? String(flag.split(separator: "o", maxSplits: 1, omittingEmptySubsequences: false)[0]) : flag
                    if program == "zsh" ? opts.wholeMatch(of: /[+-][a-zA-Z]*c[a-zA-Z]*/) != nil : interp.inline(opts) { shellInline = true }
                    // `-s` reads the script from stdin even with operands.
                    if opts.wholeMatch(of: /[+-][a-zA-Z]*s[a-zA-Z]*/) != nil { useStdin = opts.hasPrefix("-") }
                    if value == nil { index += shellOptionValues(program, flag) }
                    if program == "zsh", opts.wholeMatch(of: /[+-][a-zA-Z]*b[a-zA-Z]*/) != nil { optionsEnded = true }
                    continue
                }
                let optional = interp.optionalInline.contains(name)
                if optional || interp.inline(name) {
                    let next = index + 1 < args.count ? args[index + 1] : nil
                    if optional, value == nil, next == nil || next!.value.hasPrefix("-") { continue }
                    if let value { scripts.append((arg, flag.utf16.count - value.utf16.count)) }
                    else if let next { scripts.append((next, 0)) }
                    else { return (scripts, true, false) }
                    if !interp.repeatable { return (scripts, scriptFromFile, false) }
                    if value == nil { index += 1 }
                    continue
                }
                if value == nil, interp.valueOptions.contains(name) { index += 1 }
                continue
            }
            if shellInline { return ([(arg, 0)], false, false) }
            positionals.append(arg)
            if interp.stdin != .always, interp.subcommand == nil { break }
        }
        if shellInline { return (scripts, true, false) }
        if let sub = interp.subcommand {
            guard positionals.first?.value == sub else { return (scripts, true, false) }
            return (positionals.dropFirst().prefix(1).map { ($0, 0) }, false, false)
        }
        if let n = interp.positionalScript { scripts += positionals.dropFirst(n).map { ($0, 0) } }
        if interp.stdin == .always || useStdin { return (scripts, scriptFromFile, useStdin) }
        let first = positionals.first
        return (scripts, first != nil && first!.value != "-", false)
    }

    /// How many following words a shell option takes as values.
    private static func shellOptionValues(_ program: String, _ flag: String) -> Int {
        if flag.hasPrefix("--") {
            if program == "zsh" { return flag == "--emulate" ? 1 : 0 }
            return (program == "bash" || program == "sh") && shell.valueOptions.contains(flag) ? 1 : 0
        }
        guard flag.wholeMatch(of: /[-+][a-zA-Z]+/) != nil else { return 0 }
        if program == "zsh" || program == "ksh" { return flag.firstIndex(of: "o") == flag.index(before: flag.endIndex) ? 1 : 0 }
        return flag.filter { $0 == "o" || $0 == "O" }.count
    }

    private static func writtenFileLanguage(_ name: String, _ command: Command, _ args: [Word]) -> String? {
        var path: String?
        if name == "cat" {
            for redirect in command.redirects {
                if case .file(let op, let target) = redirect.kind, [">", ">>", ">|", "&>", "&>>"].contains(op), redirect.fd == nil || redirect.fd == 1 {
                    path = target.value
                }
            }
        } else if name == "tee" {
            path = args.first { !$0.value.hasPrefix("-") }?.value
        }
        guard let path else { return nil }
        let language = UnifiedDiff.language(forPath: path)
        return language == "text" ? nil : language
    }

    // MARK: Mapped text

    struct Mapped {
        var text: [UInt16] = []
        var starts: [Int] = []
        var ends: [Int] = []
        mutating func push(_ c: UInt16, _ start: Int, _ length: Int) { text.append(c); starts.append(start); ends.append(start + length) }
        func dropping(_ n: Int) -> Mapped { n == 0 ? self : Mapped(text: Array(text.dropFirst(n)), starts: Array(starts.dropFirst(n)), ends: Array(ends.dropFirst(n))) }
    }

    /// `wordText`: a word's value with each unit's spelling; nil for spellings that don't map one to one.
    private static func wordText(_ word: Word, _ u: [UInt16]) -> Mapped? {
        var m = Mapped()
        func escaped(_ range: Range<Int>, doubleQuoted: Bool) {
            var i = range.lowerBound
            while i < range.upperBound {
                if u[i] == 92, i + 1 < range.upperBound, !doubleQuoted || [36, 96, 34, 92, 10].contains(u[i + 1]) {
                    if u[i + 1] != 10 { m.push(u[i + 1], i, 2) }
                    i += 2
                } else {
                    m.push(u[i], i, 1); i += 1
                }
            }
        }
        func raw(_ range: Range<Int>) { for i in range { m.push(u[i], i, 1) } }
        for part in word.parts {
            switch part {
            case .literal(let r): escaped(r, doubleQuoted: false)
            case .single(let r): raw(r)
            case .double(let children):
                for child in children {
                    if case .literal(let r) = child { escaped(r, doubleQuoted: true) } else if case .raw(let r) = child { raw(r) }
                }
            case .ansiC(let r):
                // `$'…'` escapes such as \x41 don't map character for character.
                if u[r].contains(92) { return nil }
                raw(r)
            case .raw(let r): raw(r)
            }
        }
        return m
    }

    // MARK: Scanner

    enum Part {
        case literal(Range<Int>)
        case single(Range<Int>)
        case double([Part])
        case ansiC(Range<Int>)
        /// An expansion as written.
        case raw(Range<Int>)
    }

    struct Word {
        var start: Int
        var end: Int
        var parts: [Part]
        /// The word with its quotes and escapes resolved, expansions as written.
        var value: String
    }

    struct Redirect {
        enum Kind { case file(String, Word), hereString(Word), hereDoc(delimiter: String, body: Range<Int>) }
        var fd: Int?
        var kind: Kind
    }

    struct Command {
        var words: [Word] = []
        var redirects: [Redirect] = []
    }

    private static let reserved: Set<String> = ["if", "then", "else", "elif", "fi", "do", "done", "while", "until", "for", "in", "case", "esac",
                                                "function", "!", "time", "select", "{", "}"]

    struct Scanner {
        let u: [UInt16]
        var i = 0
        var failed = false
        var out: [Command] = []
        var current = Command()
        /// Heredocs whose bodies start after the next newline: their command's index in `out`, redirect index, delimiter.
        var pendingHereDocs: [(command: Int, redirect: Int, delimiter: String, strip: Bool)] = []
        let end: Int

        /// How deep in substitutions this scanner is. Each one is scanned on its own stack frame, so a command past
        /// `maxSubstitutions` counts as one that doesn't parse.
        var depth = 0
        static let maxSubstitutions = 32

        init(u: [UInt16], start: Int = 0, end: Int? = nil) { self.u = u; i = start; self.end = end ?? u.count }

        mutating func commands() -> [Command]? {
            while i < end, !failed {
                let c = u[i]
                if c == 32 || c == 9 || c == 13 { i += 1; continue }
                if c == 92, i + 1 < end, u[i + 1] == 10 { i += 2; continue }
                if c == 10 { finish(); i += 1; readHereDocs(); continue }
                if c == 35, current.words.isEmpty || i == 0 || EmbeddedScripts.isSpace(u[i - 1]) {
                    while i < end, u[i] != 10 { i += 1 }
                    continue
                }
                if c == 59 || c == 38 || c == 124 || c == 40 || c == 41 {
                    // `&>` and `&>>` redirect; `(` after `=` is an array, read as part of the word.
                    if c == 38, i + 1 < end, u[i + 1] == 62 { redirect(fd: nil); continue }
                    // A pipe or list that `;` or `)` ends before its next command doesn't parse.
                    if c == 59 || c == 41, expectsCommand { failed = true }
                    if c == 124 || (c == 38 && i + 1 < end && u[i + 1] == 38) { expectsCommand = true }
                    finish(); i += 1; continue
                }
                if let fdEnd = fdBeforeRedirect() {
                    let fd = Int(String(decoding: u[i..<fdEnd], as: UTF16.self))
                    i = fdEnd
                    redirect(fd: fd); continue
                }
                if c == 60 || c == 62 {
                    if (c == 60 || c == 62), i + 1 < end, u[i + 1] == 40 { if let w = word() { add(w) }; continue }
                    redirect(fd: nil); continue
                }
                if let w = word() { add(w) }
            }
            finish()
            readHereDocs()
            if expectsCommand { failed = true }
            return failed ? nil : out + nestedCommands
        }
        var expectsCommand = false

        private mutating func add(_ w: Word) {
            expectsCommand = false
            // Reserved words that open a compound command leave the next word as its program.
            if current.words.isEmpty, EmbeddedScripts.reserved.contains(w.value) { return }
            // Assignments before the program set variables; their substitutions were already read.
            if current.words.isEmpty, w.value.prefixMatch(of: EmbeddedScripts.assignment) != nil { return }
            current.words.append(w)
        }

        private mutating func finish() {
            if !current.words.isEmpty || !current.redirects.isEmpty { out.append(current) }
            current = Command()
        }

        /// Digits right before `<` or `>`.
        private func fdBeforeRedirect() -> Int? {
            var j = i
            while j < end, u[j] >= 48, u[j] <= 57 { j += 1 }
            return j > i && j < end && (u[j] == 60 || u[j] == 62) ? j : nil
        }

        private mutating func redirect(fd: Int?) {
            var op = ""
            while i < end, [60, 62, 38, 124, 45].contains(u[i]), op.count < 3 {
                let s = String(UnicodeScalar(UInt8(u[i])))
                // `-` belongs only to `<<-`; `&` and `|` only after the first character.
                if s == "-" && op != "<<" { break }
                if (s == "&" || s == "|") && op.isEmpty { op += s; i += 1; continue }
                if (s == "&" || s == "|"), !(op == ">" || op == "<") { break }
                op += s; i += 1
                if op == "<<<" || op == "<<-" { break }
            }
            while i < end, u[i] == 32 || u[i] == 9 { i += 1 }
            // `>&2` and the like name a descriptor.
            if op.hasSuffix("&"), i < end, (u[i] >= 48 && u[i] <= 57) || u[i] == 45 {
                while i < end, (u[i] >= 48 && u[i] <= 57) || u[i] == 45 { i += 1 }
                return
            }
            guard let target = word() else { failed = true; return }
            switch op {
            case "<<<": current.redirects.append(Redirect(fd: fd, kind: .hereString(target)))
            case "<<", "<<-":
                current.redirects.append(Redirect(fd: fd, kind: .hereDoc(delimiter: target.value, body: 0..<0)))
                // `current` joins `out` at index `out.count` once it ends.
                pendingHereDocs.append((out.count, current.redirects.count - 1, target.value, op == "<<-"))
            default: current.redirects.append(Redirect(fd: fd, kind: .file(op, target)))
            }
        }

        /// After a newline: each pending heredoc's body runs to its delimiter line.
        private mutating func readHereDocs() {
            guard !pendingHereDocs.isEmpty else { return }
            for doc in pendingHereDocs {
                let bodyStart = i
                var found = false
                while i < end {
                    let lineEnd = u[i..<end].firstIndex(of: 10) ?? end
                    var j = i
                    if doc.strip { while j < lineEnd, u[j] == 9 { j += 1 } }
                    var lineText = u[j..<lineEnd]
                    if lineText.last == 13 { lineText = lineText.dropLast() }
                    if String(decoding: lineText, as: UTF16.self) == doc.delimiter {
                        setBody(doc.command, doc.redirect, bodyStart..<i)
                        i = min(end, lineEnd + 1); found = true; break
                    }
                    i = min(end, lineEnd + 1)
                }
                if !found { setBody(doc.command, doc.redirect, bodyStart..<end) }
            }
            pendingHereDocs = []
        }

        private mutating func setBody(_ command: Int, _ redirect: Int, _ body: Range<Int>) {
            guard command < out.count, redirect < out[command].redirects.count,
                  case .hereDoc(let delimiter, _) = out[command].redirects[redirect].kind else { return }
            out[command].redirects[redirect].kind = .hereDoc(delimiter: delimiter, body: body)
        }

        // MARK: Words

        private func isBreak(_ c: UInt16) -> Bool {
            EmbeddedScripts.isSpace(c) || c == 59 || c == 38 || c == 124 || c == 60 || c == 62 || c == 40 || c == 41
        }

        private mutating func word() -> Word? {
            let start = i
            var parts: [Part] = []
            var value: [UInt16] = []
            var literalStart: Int?
            func flush(_ to: Int) { if let s = literalStart, s < to { parts.append(.literal(s..<to)) }; literalStart = nil }
            while i < end, !failed {
                let c = u[i]
                // `<(…)` and `>(…)` at the start of a word are process substitutions.
                if (c == 60 || c == 62), i == start, i + 1 < end, u[i + 1] == 40 {
                    let open = i
                    guard let close = substitution(from: i + 2, closing: 41) else { failed = true; return nil }
                    parts.append(.raw(open..<close)); value += u[open..<close]; i = close; continue
                }
                // `name=(a b)` arrays.
                if c == 40, i > start, u[i - 1] == 61 {
                    flush(i)
                    guard let close = substitution(from: i + 1, closing: 41) else { failed = true; return nil }
                    parts.append(.raw(i..<close)); value += u[i..<close]; i = close; continue
                }
                if isBreak(c) { break }
                switch c {
                case 92:
                    if literalStart == nil { literalStart = i }
                    if i + 1 < end { if u[i + 1] != 10 { value.append(u[i + 1]) }; i += 2 } else { value.append(c); i += 1 }
                case 39:
                    flush(i)
                    guard let close = u[(i + 1)..<end].firstIndex(of: 39) else { failed = true; return nil }
                    parts.append(.single((i + 1)..<close)); value += u[(i + 1)..<close]; i = close + 1
                case 34:
                    flush(i)
                    guard let (children, close, v) = doubleQuoted(from: i + 1) else { failed = true; return nil }
                    parts.append(.double(children)); value += v; i = close + 1
                case 36 where i + 1 < end && u[i + 1] == 39:
                    flush(i)
                    var j = i + 2
                    while j < end, u[j] != 39 { j += u[j] == 92 ? 2 : 1 }
                    guard j < end else { failed = true; return nil }
                    parts.append(.ansiC((i + 2)..<j)); value += u[(i + 2)..<j]; i = j + 1
                case 36, 96:
                    flush(i)
                    guard let close = expansion(at: i) else { failed = true; return nil }
                    parts.append(.raw(i..<close)); value += u[i..<close]; i = close
                default:
                    if literalStart == nil { literalStart = i }
                    value.append(c); i += 1
                }
            }
            flush(i)
            guard i > start, !failed else { return nil }
            return Word(start: start, end: i, parts: parts, value: String(decoding: value, as: UTF16.self))
        }

        /// The children of a `"…"` body from `from`, the closing quote's index and the value.
        private mutating func doubleQuoted(from: Int) -> ([Part], Int, [UInt16])? {
            var children: [Part] = [], value: [UInt16] = []
            var j = from, literal: Int?
            while j < end {
                let c = u[j]
                if c == 34 { if let s = literal { children.append(.literal(s..<j)) }; return (children, j, value) }
                if c == 92, j + 1 < end {
                    if literal == nil { literal = j }
                    if [36, 96, 34, 92, 10].contains(u[j + 1]) { if u[j + 1] != 10 { value.append(u[j + 1]) } } else { value += [c, u[j + 1]] }
                    j += 2; continue
                }
                if c == 36 || c == 96 {
                    if let s = literal { children.append(.literal(s..<j)) }
                    literal = nil
                    guard let close = expansion(at: j) else { return nil }
                    children.append(.raw(j..<close)); value += u[j..<close]; j = close; continue
                }
                if literal == nil { literal = j }
                value.append(c); j += 1
            }
            return nil
        }

        /// The end of the expansion at `at` (`$name`, `${…}`, `$(…)`, `$((…))`, `` `…` ``). Commands inside run too.
        private mutating func expansion(at: Int) -> Int? {
            guard depth < Self.maxSubstitutions else { return nil }
            depth += 1
            defer { depth -= 1 }
            if u[at] == 96 {
                var j = at + 1
                while j < end, u[j] != 96 { j += u[j] == 92 ? 2 : 1 }
                guard j < end else { return nil }
                nested(at + 1, j)
                return j + 1
            }
            guard at + 1 < end else { return at + 1 }
            let next = u[at + 1]
            if next == 40 {
                if at + 2 < end, u[at + 2] == 40 {
                    // Arithmetic: substitutions inside it still run (#53613).
                    guard let close = substitution(from: at + 3, closing: 41, arithmetic: true) else { return nil }
                    return close
                }
                return substitution(from: at + 2, closing: 41)
            }
            if next == 123 { return substitution(from: at + 2, closing: 125, scan: false) }
            var j = at + 1
            if j < end, (u[j] >= 48 && u[j] <= 57) || [64, 42, 35, 63, 45, 36, 33].contains(u[j]) { return j + 1 }
            while j < end, (u[j] >= 48 && u[j] <= 57) || (u[j] >= 65 && u[j] <= 90) || (u[j] >= 97 && u[j] <= 122) || u[j] == 95 { j += 1 }
            return j
        }

        /// The index after the `closing` that ends a group opened before `from`, skipping quotes and nested groups.
        /// Its commands run as their own, unless `scan` is off.
        private mutating func substitution(from: Int, closing: UInt16, scan: Bool = true, arithmetic: Bool = false) -> Int? {
            let opening: UInt16 = closing == 41 ? 40 : 123
            var depth = 1, j = from
            while j < end {
                let c = u[j]
                if c == 92 { j += 2; continue }
                if c == 39, !arithmetic {
                    guard let close = u[(j + 1)..<end].firstIndex(of: 39) else { return nil }
                    j = close + 1; continue
                }
                if c == 34 {
                    var k = j + 1
                    while k < end, u[k] != 34 { k += u[k] == 92 ? 2 : 1 }
                    guard k < end else { return nil }
                    j = k + 1; continue
                }
                if c == opening { depth += 1 } else if c == closing {
                    depth -= 1
                    if depth == 0 {
                        if arithmetic {
                            // `))` closes it; scan the inside for `$(…)` and backticks.
                            guard j + 1 < end, u[j + 1] == 41 else { return nil }
                            var k = from
                            while k < j {
                                if u[k] == 36 || u[k] == 96, let close = expansion(at: k), close <= j { k = max(close, k + 1) } else { k += 1 }
                            }
                            return j + 2
                        }
                        if scan { nested(from, j) }
                        return j + 1
                    }
                }
                j += 1
            }
            return nil
        }

        private mutating func nested(_ from: Int, _ to: Int) {
            guard depth < Self.maxSubstitutions else { failed = true; return }
            var inner = Scanner(u: u, start: from, end: to)
            inner.depth = depth + 1
            if let commands = inner.commands(), !inner.failed { nestedCommands += commands } else { failed = true }
        }
        var nestedCommands: [Command] = []
    }
}
