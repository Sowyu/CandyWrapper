import Foundation

// A port of packages/client-runtime/src/work-log/commandLabel.ts at 6360: the program a shell command runs, for
// labels like "Ran git", and the script inside a plain `sh -c` wrapper, for the command box. The scanners work on
// Unicode scalars, so an index means the same thing in every function here. Commands come from agents and can be
// huge: each scan is linear, nesting stops at depth 8 and 64 statements, and labels read at most `labelScanLimit`.

/// The program a command runs, or nil when the label should stay generic (`commandProgramName`, commandLabel.ts:2107).
/// `windowsHost` reads a bare `a\b` as a Windows path, as T3 does when the thread's server runs on Windows.
public func commandProgramName(_ command: String, windowsHost: Bool = false) -> String? {
    // ponytail: labels read the first 8K scalars, so a later statement past them can't name the program; raise
    // it if a real command needs more.
    let scalars = command.unicodeScalars
    let text = scalars.count > CommandLabel.labelScanLimit
        ? String(String.UnicodeScalarView(scalars.prefix(CommandLabel.labelScanLimit))) : command
    let parser = CommandLabel()
    parser.payloadShell = windowsHost ? .windows : nil
    guard case .name(let program)? = parser.programName(text, depth: 0, context: .shell) else { return nil }
    return program
}

/// `commandDisplayText` (commandLabel.ts:2123): drops a plain `sh -c` style wrapper and shows control characters as
/// control pictures.
public func commandDisplayText(_ command: String) -> String {
    withVisibleControlCharacters(CommandLabel().withoutShellWrapper(command))
}

/// `withVisibleControlCharacters` (commandLabel.ts:2127). Tab, LF and CR stay.
func withVisibleControlCharacters(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x7F: scalars.append("\u{2421}")
        case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F: scalars.append(Unicode.Scalar(0x2400 + scalar.value)!)
        default: scalars.append(scalar)
        }
    }
    return String(scalars)
}

/// `powerShellParameter` (commandLabel.ts:70): the full name of a PowerShell launcher parameter, from any prefix
/// at least as long as its shortest form.
func powerShellParameter(_ token: String) -> String? {
    guard token.hasPrefix("-") else { return nil }
    let key = token.dropFirst().lowercased()
    for (name, shortest, aliases) in CommandLabel.powerShellParameters {
        if aliases.contains(key) { return name }
        if key.count >= shortest.count && name.hasPrefix(key) { return name }
    }
    return nil
}

private typealias Scalars = [Unicode.Scalar]

private extension Array where Element == Unicode.Scalar {
    /// `text[i]` as JS reads it: undefined past either end.
    subscript(js index: Int) -> Unicode.Scalar? { index >= 0 && index < count ? self[index] : nil }
    func string(_ range: Range<Int>) -> String {
        let r = Swift.max(0, Swift.min(range.lowerBound, count))..<Swift.max(0, Swift.min(range.upperBound, count))
        return String(String.UnicodeScalarView(self[r.lowerBound..<Swift.max(r.lowerBound, r.upperBound)]))
    }
    func string(from start: Int) -> String { string(start..<count) }
    func index(of scalar: Unicode.Scalar, from start: Int) -> Int? {
        var i = Swift.max(0, start)
        while i < count { if self[i] == scalar { return i }; i += 1 }
        return nil
    }
}

private func scalars(_ s: String) -> Scalars { Array(s.unicodeScalars) }
private func string(_ s: Scalars) -> String { String(String.UnicodeScalarView(s)) }

/// JS `\s`: WhiteSpace and LineTerminator.
private func jsSpace(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
    default: false
    }
}
private func isAsciiLetter(_ c: Unicode.Scalar?) -> Bool { c.map { ("a"..."z").contains($0) || ("A"..."Z").contains($0) } ?? false }
private func isDigit(_ c: Unicode.Scalar?) -> Bool { c.map { ("0"..."9").contains($0) } ?? false }
private func isNameStart(_ c: Unicode.Scalar?) -> Bool { isAsciiLetter(c) || c == "_" }
private func isNameChar(_ c: Unicode.Scalar?) -> Bool { isNameStart(c) || isDigit(c) }
private func isHex(_ c: Unicode.Scalar?) -> Int? { c.flatMap { Int(String($0), radix: 16) } }
private func isOctal(_ c: Unicode.Scalar?) -> Int? { c.flatMap { ("0"..."7").contains($0) ? Int($0.value - 48) : nil } }

/// JS `trim`, `trimStart`.
private func jsTrim(_ s: String) -> String {
    let u = scalars(s)
    var a = 0, b = u.count
    while a < b, jsSpace(u[a]) { a += 1 }
    while b > a, jsSpace(u[b - 1]) { b -= 1 }
    return a == 0 && b == u.count ? s : u.string(a..<b)
}
private func jsTrimStart(_ s: String) -> String {
    let u = scalars(s)
    var a = 0
    while a < u.count, jsSpace(u[a]) { a += 1 }
    return a == 0 ? s : u.string(from: a)
}

/// `value.split(/[\\/]/).at(-1)`: empty when the value ends in a separator.
private func lastPathPiece(_ value: String) -> String {
    guard let cut = value.unicodeScalars.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return value }
    return String(value.unicodeScalars[value.unicodeScalars.index(after: cut)...])
}

/// `/^[A-Za-z_][A-Za-z0-9_]*\+?=/`.
private func startsWithAssignment(_ token: String) -> Bool {
    let u = scalars(token)
    guard isNameStart(u[js: 0]) else { return false }
    var i = 1
    while isNameChar(u[js: i]) { i += 1 }
    if u[js: i] == "+" { i += 1 }
    return u[js: i] == "="
}

/// A JS regular expression through ICU. Patterns end in `\z`, not `$`, and spell `\d` and `\w` as ASCII classes, so
/// they match as V8 does.
private final class JSRegExp: @unchecked Sendable {
    let regex: NSRegularExpression
    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        regex = try! NSRegularExpression(pattern: pattern, options: options)
    }
    func test(_ s: String) -> Bool { exec(s) != nil }
    func exec(_ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }
}

private enum RX {
    static let shellOptionBundleWithValue = JSRegExp(#"^[-+][a-zA-Z]*[oO]\z"#)
    static let timeoutOption = JSRegExp(#"^(?:-(?:[fpv]+|[fpv]*[ks].+)|--(?:foreground|preserve-status|verbose)|--(?:kill-after|signal)=.+)\z"#)
    static let timeoutOptionWithValue = JSRegExp(#"^(?:-[fpv]*[ks]|--(?:kill-after|signal))\z"#)
    static let timeoutDuration = JSRegExp(#"^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)[smhd]?\z"#)
    static let redirectionOperator = JSRegExp(
        #"^((?:(?:[0-9]+|\*|\{[A-Za-z_][A-Za-z0-9_]*\})?(?:<<<|<<-|<<|<>|>>|>\||<&|>&|<|>))|&>>|&>)(.*)\z"#, .dotMatchesLineSeparators)
    static let scriptCommandOption = JSRegExp(#"^(?:-[adefkpqr]*c|--command)\z"#)
    static let scriptAttachedCommand = JSRegExp(#"^-[adefkpqr]*c(.+)\z"#, .dotMatchesLineSeparators)
    static let scriptFlag = JSRegExp(#"^(?:-[adefkpqr]+|--(?:append|flush|force|quiet|return))\z"#)
    static let niceNumber = JSRegExp(#"^[+-]?[0-9]+\z"#)
    static let niceAttached = JSRegExp(#"^(?:(?:-n|--adjustment=)[+-]?|--?)[0-9]+\z"#)
    static let archFlag = JSRegExp(#"^-(?:arm64|arm64e|i386|x86_64)\z"#)
    static let urlScheme = JSRegExp(#"^[A-Za-z][A-Za-z0-9+.-]*:(?![\\/])"#)
    static let firstNonSpaceRun = JSRegExp(#"^\S+"#)
    static let powerShellStop = JSRegExp(#"[;|&'"`$({‘’‚‛“”„]"#)
    static let callOperator = JSRegExp(#"^\s*&(?:\s+|(?=["']))([\s\S]*)\z"#)
    static let powerShellAssignment = JSRegExp(#"^\s*\$(?:(env|global|local|script):)?[A-Za-z_][A-Za-z0-9_]*\s*=\s*([\s\S]*)\z"#, .caseInsensitive)
    static let powerShellCollection = JSRegExp(#"^(?:\[ordered\]\s*)?@\s*[{(]"#, .caseInsensitive)
    static let directCommand = JSRegExp(
        #"^(?:@?\(\s*)?([A-Za-z][A-Za-z0-9_.-]*)(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"#)
    static let literalAssignment = JSRegExp(#"^([A-Za-z_][A-Za-z0-9_]*)=(.*)\z"#, .dotMatchesLineSeparators)
    static let aliasReference = JSRegExp(#"^\$(?:([A-Za-z_][A-Za-z0-9_]*)|\{([A-Za-z_][A-Za-z0-9_]*)(?:\[@\])?\})\z"#)
    static let commandLookupOptions = JSRegExp(#"^-[pvV]+\z"#)
    static let execNamedOption = JSRegExp(#"^-[cl]*a\z"#)
    static let execOption = JSRegExp(#"^(?:-[cl]*a.+|-[cl]+)\z"#)
    static let powerShellBlock = JSRegExp(#"^(?:catch|finally|for|foreach|function|if|param|switch|try|while)\s*[{(]"#, .caseInsensitive)
    static let shellFunction = JSRegExp(#"^[A-Za-z_][A-Za-z0-9_]*\s*\(\s*\)\s*\{"#)
    static let negated = JSRegExp(#"^\s*!\s+(\S[\s\S]*)\z"#)
    static let hereString = JSRegExp(#"^@["'](?:\r?\n)"#)
    static let windowsPath = JSRegExp(#"^\s*((?:\.{1,2}|%[A-Za-z_][A-Za-z0-9_]*%|\$env:[A-Za-z_][A-Za-z0-9_]*)\\\S+)"#, .caseInsensitive)
    static let bareWindowsPath = JSRegExp(#"^\s*([A-Za-z0-9_.-]+(?:\\[A-Za-z0-9_.-]+)+)(?![^\s;|&<>])"#)
    static let quotedFirstWord = JSRegExp(#"^\$?["']"#)
    static let wrapperShortBundle = JSRegExp(#"^-[A-Za-z].+"#)
    static let declaration = JSRegExp(#"^(?:declare|export|local|readonly|typeset)\z"#)
    static let functionDefinitionWord = JSRegExp(#"^[A-Za-z_][A-Za-z0-9_]*\(\)\{\z"#)
}

/// One command-label parse. `posixWordRules` and `payloadShell` are commandLabel.ts's module state: they change
/// while a shell's payload is read and come back after.
final class CommandLabel {
    static let labelScanLimit = 8_192
    static let maxSegments = 64

    enum PayloadShell { case posix, fish, windows }
    enum Context { case exec, shell }
    /// `CommandProgram`: a name, a label that must stay generic through outer wrappers, or nil to allow alias lookup.
    enum Program: Equatable { case name(String), generic }

    var posixWordRules = false
    var payloadShell: PayloadShell?

    static let shellPrograms: Set<String> = ["sh", "bash", "zsh", "dash", "ash", "ksh", "fish"]
    static let windowsShellPrograms: Set<String> = ["cmd", "cmd.exe", "powershell", "powershell.exe", "pwsh", "pwsh.exe"]
    static let shellOptionsWithValue: Set<String> = ["-o", "-O", "--rcfile", "--init-file"]
    static let fishLongOptionsWithValue: Set<String> = ["--init-command", "--debug", "--debug-stack-frames", "--debug-output",
                                                        "--profile", "--profile-startup", "--features"]
    static let shellCommandWrappers: Set<String> = ["builtin", "command", "exec"]
    static let shellPrecommandModifiers: Set<String> = ["nocorrect", "noglob", "time"]
    static let powerShellSetupPrograms: Set<String> = ["pop-location", "push-location", "set-location"]
    static let powerShellParameters: [(String, String, [String])] = [
        ("command", "c", []), ("configurationname", "config", []), ("configurationfile", "configurationfile", []),
        ("custompipename", "custompipename", []), ("encodedcommand", "e", ["ec"]), ("executionpolicy", "ex", ["ep"]),
        ("file", "f", []), ("inputformat", "inp", ["if"]), ("mta", "mta", []), ("nologo", "nol", []),
        ("noninteractive", "noni", []), ("noprofile", "nop", []), ("outputformat", "o", ["of"]),
        ("settingsfile", "settingsfile", ["settings"]), ("sta", "sta", []), ("version", "v", []), ("windowstyle", "w", []),
        ("workingdirectory", "wo", ["wd"]),
    ]
    static let powerShellFlags: Set<String> = ["mta", "nologo", "noninteractive", "noprofile", "sta"]
    static let powerShellOptionsWithValue: Set<String> = [
        "configurationfile", "configurationname", "custompipename", "executionpolicy", "inputformat", "outputformat",
        "settingsfile", "version", "windowstyle", "workingdirectory",
    ]
    static let startProcessFlags: Set<String> = ["-confirm", "-debug", "-loaduserprofile", "-nonewwindow", "-passthru",
                                                 "-usenewenvironment", "-verbose", "-wait", "-whatif"]
    static let startProcessOptionsWithValue: Set<String> = [
        "-argumentlist", "-credential", "-environment", "-erroraction", "-errorvariable", "-informationaction",
        "-informationvariable", "-outbuffer", "-outvariable", "-pipelinevariable", "-progressaction",
        "-redirectstandarderror", "-redirectstandardinput", "-redirectstandardoutput", "-verb", "-warningaction",
        "-warningvariable", "-windowstyle", "-workingdirectory",
    ]
    static let skippableSudoProbes: Set<String> = ["[", "[[", "test", "true"]
    static let nonProgramPrefix = Set("<>(){}[];|&$`#!%@:".unicodeScalars)
    static let nonProgramSuffix = Set("){]}`".unicodeScalars)
    static let nonDescriptiveShellPrograms: Set<String> = [
        "!", "#", ".", ":", "[", "[[", "alias", "and", "autoload", "begin", "bg", "bind", "bindkey", "break", "builtin",
        "caller", "case", "catch", "cd", "command", "compgen", "complete", "compopt", "continue", "coproc", "declare",
        "dirs", "disown", "do", "done", "elif", "else", "enable", "end", "esac", "eval", "exec", "exit", "export",
        "false", "fc", "fg", "fi", "finally", "for", "foreach", "function", "getopts", "history", "if", "in", "jobs",
        "let", "local", "logout", "mapfile", "nocorrect", "noglob", "not", "or", "popd", "pushd", "read", "readarray",
        "readonly", "repeat", "return", "select", "set", "setopt", "shift", "shopt", "source", "switch", "suspend",
        "test", "then", "time", "times", "trap", "try", "true", "type", "typeset", "ulimit", "umask", "unalias",
        "until", "unset", "unsetopt", "wait", "while",
    ]
    static let terminalShellPrograms: Set<String> = [
        "and", "begin", "break", "case", "catch", "continue", "coproc", "do", "done", "elif", "else", "end", "esac",
        "exec", "exit", "false", "fi", "finally", "for", "foreach", "function", "if", "in", "not", "or", "repeat",
        "return", "select", "switch", "then", "try", "until", "while",
    ]
    static let wrapperOptionsWithValue: [String: Set<String>] = [
        "env": ["-a", "--argv0", "-C", "--chdir", "-S", "--split-string", "-u", "--unset"],
        "sudo": ["-C", "--close-from", "-D", "--chdir", "-g", "--group", "-h", "--host", "-p", "--prompt", "-R", "--chroot",
                 "-r", "--role", "-T", "--command-timeout", "-t", "--type", "-u", "--user"],
    ]
    static let wrapperFlags: [String: Set<String>] = [
        "env": ["-", "-0", "--null", "-i", "--ignore-environment", "--debug", "-v"],
        "sudo": ["-A", "--askpass", "-B", "--bell", "-b", "--background", "-E", "-H", "--set-home", "-i", "--login", "-k",
                 "--reset-timestamp", "-N", "--no-update", "-n", "--non-interactive", "-P", "--preserve-groups", "-S",
                 "--stdin", "-s", "--shell"],
    ]
    static let ansiCEscapes: [Unicode.Scalar: Unicode.Scalar] = [
        "a": "\u{07}", "b": "\u{08}", "e": "\u{1B}", "E": "\u{1B}", "f": "\u{0C}", "n": "\n", "r": "\r", "t": "\t",
        "v": "\u{0B}", "\\": "\\", "'": "'", "\"": "\"", "?": "?",
    ]

    // MARK: Word rules

    /// Unlike PowerShell and fish, POSIX shells keep Unicode spaces such as U+00A0 in words.
    func isWordSeparator(_ c: Unicode.Scalar) -> Bool {
        posixWordRules ? (c == " " || ("\t"..."\r").contains(c)) : jsSpace(c)
    }
    func hasWordSeparator(_ s: String) -> Bool { s.unicodeScalars.contains(where: isWordSeparator) }

    // MARK: Shell launchers

    enum ShellArgument { case index(Int), attached(Int, String) }

    /// `shellCommandArgument` (commandLabel.ts:250): where a shell launcher's script is.
    static func shellCommandArgument(_ shell: String, _ tokens: [String], _ start: Int) -> ShellArgument? {
        // Bash reads every option before taking the script, so `-c` only marks command mode.
        var commandMode = false
        var index = start
        while index < tokens.count {
            defer { index += 1 }
            let option = tokens[index]
            if option == "--" || option == "-" { return commandMode ? .index(index + 1) : nil }
            guard option.hasPrefix("-") || option.hasPrefix("+") else { return commandMode ? .index(index) : nil }
            let u = scalars(option)
            if shell == "fish" {
                // fish takes the next token as the script even when it is `--`.
                if option == "--command" { return .index(index + 1) }
                if option.hasPrefix("--command=") { return .attached(index, String(option.dropFirst("--command=".count))) }
                // A short value option ends the bundle; its value is attached (`-dcomplete`) or the next token.
                var letter: Unicode.Scalar?, attached = ""
                if u[0] == "-" {
                    var i = 1
                    while let c = u[js: i], "hilnNPv".unicodeScalars.contains(c) { i += 1 }
                    if let c = u[js: i], "cCdDopf".unicodeScalars.contains(c) { letter = c; attached = u.string(from: i + 1) }
                }
                if letter == "c" { return attached.isEmpty ? .index(index + 1) : .attached(index, attached) }
                if (letter != nil && attached.isEmpty) || fishLongOptionsWithValue.contains(option) { index += 1 }
                continue
            }
            // zsh and ksh attach `-o` names (`-onoclobber`), which end the bundle.
            let attachesName = shell == "zsh" || shell == "ksh"
            let letters = u.dropFirst().allSatisfy(isAsciiLetter)
            let takesValue = attachesName
                ? u.count > 1 && letters && u.firstIndex(of: "o") == u.count - 1
                : RX.shellOptionBundleWithValue.test(option)
            let flags = attachesName ? Array(u.prefix(while: { $0 != "o" })) : u
            let flagLetters = flags.count > 1 && flags.dropFirst().allSatisfy(isAsciiLetter)
            // zsh honors `c` in `+` bundles too (`zsh +bc 'git status'`).
            let hasShortCommand = flagLetters && (flags[0] == "-" || (shell == "zsh" && flags[0] == "+")) && flags.dropFirst().contains("c")
            if shell == "zsh" && flagLetters && flags.dropFirst().contains("b") {
                return commandMode || hasShortCommand ? .index(index + 1 + (takesValue ? 1 : 0)) : nil
            }
            if hasShortCommand {
                index += attachesName ? (takesValue ? 1 : 0) : flags.filter { $0 == "o" || $0 == "O" }.count
                commandMode = true
                continue
            }
            // zsh's `-O` is the CORRECT_ALL flag, not Bash's shopt `-O name`.
            let isZshFlag = shell == "zsh" && option == "-O"
            if (shellOptionsWithValue.contains(option) && !isZshFlag) || takesValue || (shell == "zsh" && option == "--emulate") {
                index += 1
                continue
            }
            if option == "--command" { return .index(index + (index + 1 < tokens.count && tokens[index + 1] == "--" ? 2 : 1)) }
        }
        return commandMode ? .index(tokens.count) : nil
    }

    func shellPayloadProgram(_ shell: PayloadShell, _ script: String, depth: Int, segments: Int) -> Program? {
        let previous = (posixWordRules, payloadShell)
        posixWordRules = shell == .posix
        payloadShell = shell
        defer { (posixWordRules, payloadShell) = previous }
        return programName(script, depth: depth + 1, context: .shell, segments: segments)
    }

    // MARK: Quotes and expansions

    enum Quote: Equatable {
        case double, single, ansiC
        var closer: Unicode.Scalar { self == .double ? "\"" : "'" }
    }

    final class Syntax {
        var redirections: [Int: Bool] = [:]
        var tokenEnds: [Int]?
        var hasCommandSubstitution = false
        init(tokenEnds: Bool = false) { self.tokenEnds = tokenEnds ? [] : nil }
    }

    fileprivate struct Heredoc { let delimiter: Scalars; let stripTabs: Bool; let quoted: Bool }

    private enum Frame: Equatable {
        case commandSubstitution, paren, wordParen, arithmetic, arithmeticInner, brace, quotedParam, double, single, ansiC
        var closer: Unicode.Scalar {
            switch self {
            case .commandSubstitution, .paren, .wordParen, .arithmetic, .arithmeticInner: ")"
            case .brace, .quotedParam: "}"
            case .double: "\""
            case .single, .ansiC: "'"
            }
        }
    }

    /// `quotedParamFrame` (commandLabel.ts:408): `${x:-…}` inside double quotes keeps reading quotes as quotes.
    private static func quotedParamFrame(_ text: Scalars, _ braceIndex: Int) -> Frame {
        // QUOTED_DEFAULT_PARAM: (?:[A-Za-z_]\w*(?:\[[^\]${]*\])?|\d+|[*@#?$!-]):?[-=+?]
        var j = braceIndex + 1
        if isNameStart(text[js: j]) {
            j += 1
            while isNameChar(text[js: j]) { j += 1 }
            if text[js: j] == "[" {
                var k = j + 1
                while let c = text[js: k], c != "]", c != "$", c != "{" { k += 1 }
                if text[js: k] == "]" { j = k + 1 }
            }
        } else if isDigit(text[js: j]) {
            while isDigit(text[js: j]) { j += 1 }
        } else if let c = text[js: j], "*@#?$!-".unicodeScalars.contains(c) {
            j += 1
        } else {
            return .brace
        }
        if text[js: j] == ":" { j += 1 }
        guard let op = text[js: j], "-=+?".unicodeScalars.contains(op) else { return .brace }
        return .quotedParam
    }

    /// `quotedExpansionEnd` (commandLabel.ts:423): the last index of a `$(…)` or `${…}` that opens inside double
    /// quotes. Like bash, `$((`/`((` is arithmetic only when its first inner `)` is directly followed by `)`; each
    /// opening is decided once, so the scan stays linear.
    private func quotedExpansionEnd(_ text: Scalars, _ start: Int, _ quote: Quote?, _ syntax: Syntax?) -> Int {
        let open: Unicode.Scalar? = quote == .double && text[js: start] == "$" ? text[js: start + 1] : nil
        guard open == "(" || open == "{" else { return open == "$" ? start + 1 : start }
        var stack: [Frame] = [], opens: [Int] = [], heredocFrames: [[Heredoc]] = [], arithmetic: [Bool] = []
        var settledEnd: [Int: Int] = [:]
        func push(_ frame: Frame, _ at: Int = -1) {
            if frame == .commandSubstitution { syntax?.hasCommandSubstitution = true }
            stack.append(frame)
            opens.append(at)
            if frame == .commandSubstitution || frame == .wordParen { heredocFrames.append([]) }
        }
        func pushArithmetic(_ at: Int) {
            push(.arithmetic, at)
            push(.arithmeticInner)
            arithmetic.append(false)
        }
        if open == "(" && text[js: start + 2] == "(" { pushArithmetic(start) } else {
            push(open == "(" ? .commandSubstitution : Self.quotedParamFrame(text, start + 1))
        }
        var i = start + stack.count
        var wordStart = true
        while true {
            i += 1
            guard i < text.count, let top = stack.last else { break }
            let ch = text[i]
            let inCommand = top == .commandSubstitution || top == .paren || top == .wordParen
            let inArithmetic = top == .arithmeticInner || top == .arithmetic
            let allowSingle = inCommand || top == .brace || inArithmetic
            let pair: Unicode.Scalar? = ch == "$" && top != .single && top != .ansiC ? text[js: i + 1] : nil
            if inArithmetic && (ch == "#" || (ch == "<" && text[js: i + 1] == "<")), !arithmetic.isEmpty {
                arithmetic[arithmetic.count - 1] = true
            }
            if (ch == "\\" && top != .single) || pair == "$" {
                i += 1
            } else if ch == top.closer {
                stack.removeLast()
                let at = opens.removeLast()
                if top == .commandSubstitution || top == .wordParen { heredocFrames.removeLast() }
                if top == .arithmetic { arithmetic.removeLast() } else if at >= 0 { settledEnd[at] = i }
                if top == .arithmeticInner && stack.last == .arithmetic && text[js: i + 1] != ")" {
                    let opening = opens.last!
                    let dollar = text[opening] == "$"
                    stack.removeLast()
                    opens.removeLast()
                    push(dollar ? .commandSubstitution : .paren, opening)
                    if arithmetic.removeLast() { i = opening + (dollar ? 1 : 0) }
                    wordStart = true
                    continue
                }
            } else if pair == "(" || pair == "{" || (pair == "'" && allowSingle) {
                if let settled = settledEnd[i] {
                    i = settled
                    wordStart = false
                    continue
                }
                if pair == "(" && text[js: i + 2] == "(" {
                    pushArithmetic(i)
                    i += 2
                } else {
                    push(pair == "(" ? .commandSubstitution
                        : pair == "{" ? (top == .double || top == .quotedParam ? Self.quotedParamFrame(text, i + 1) : .brace)
                        : .ansiC)
                    i += 1
                }
            } else if ch == "\"" && (allowSingle || top == .quotedParam) {
                push(.double)
            } else if ch == "'" && allowSingle {
                push(.single)
            } else if ch == "(" && inCommand && wordStart && text[js: i + 1] == "(" {
                if let settled = settledEnd[i] {
                    i = settled
                    continue
                }
                pushArithmetic(i)
                i += 1
            } else if ch == "(" && (inCommand || inArithmetic) {
                push(inArithmetic ? .arithmeticInner : wordStart ? .paren : .wordParen)
            } else if ch == "<" && text[js: i + 1] == "<" && inCommand {
                if text[js: i + 2] == "<" { i += 2 } else {
                    let stripTabs = text[js: i + 2] == "-"
                    if let delimiter = readHeredocDelimiter(text, i + (stripTabs ? 3 : 2), stripTabs), !heredocFrames.isEmpty {
                        heredocFrames[heredocFrames.count - 1].append(delimiter.heredoc)
                        i = delimiter.end - 1
                    } else {
                        i += 1
                    }
                }
            } else if ch == "\n" && inCommand, let heredocs = heredocFrames.last, !heredocs.isEmpty {
                guard let end = Self.heredocBodyEnd(text, i + 1, heredocs) else { return text.count }
                heredocFrames[heredocFrames.count - 1] = []
                i = end - 1
            } else if ch == "#" && inCommand && wordStart {
                guard let newline = text.index(of: "\n", from: i + 1) else { return text.count }
                i = newline - 1
            }
            if stack.isEmpty { return i }
            if ch != "#" && !(ch == "\\" && text[js: i] == "\n") {
                wordStart = pair == "(" || (ch == ")" && top == .paren)
                    || (inCommand && (isWordSeparator(ch) || ";&|(".unicodeScalars.contains(ch)))
            }
        }
        return text.count
    }

    /// `REDIRECTION_TOKEN_PREFIX`: `^(?:(?:\d+|\*|\{name\})?[<>]*|&>?)$`.
    private static func isRedirectionPrefix(_ s: Scalars) -> Bool {
        if s == ["&"] || s == ["&", ">"] { return true }
        var i = 0
        if isDigit(s[js: 0]) {
            while isDigit(s[js: i]) { i += 1 }
        } else if s[js: 0] == "*" {
            i = 1
        } else if s[js: 0] == "{", isNameStart(s[js: 1]) {
            var k = 2
            while isNameChar(s[js: k]) { k += 1 }
            if s[js: k] == "}" { i = k + 1 }
        }
        while let c = s[js: i], c == "<" || c == ">" { i += 1 }
        return i == s.count
    }

    /// `/^(?:[A-Za-z]:|\.{1,2})(?:\\[^\s]*)?$/`.
    private static func looksLikeWindowsPathStart(_ s: Scalars) -> Bool {
        var i: Int
        if isAsciiLetter(s[js: 0]) && s[js: 1] == ":" { i = 2 } else if s[js: 0] == "." { i = s[js: 1] == "." ? 2 : 1 } else { return false }
        if i == s.count { return true }
        guard s[i] == "\\" else { return false }
        i += 1
        return !s[i...].contains(where: jsSpace)
    }

    /// `tokenizeShellCommand` (commandLabel.ts:543): POSIX-ish words, keeping `$()`, `${}` and backticks whole and
    /// decoding `$'…'`. Nil when quoting doesn't balance.
    func tokenize(_ command: String, _ syntax: Syntax? = nil) -> [String]? {
        let input = scalars(jsTrim(command))
        var tokens: [String] = []
        var current: Scalars = []
        var quote: Quote?
        var escaping = false, inBackticks = false, tokenStarted = false, tokenHasQuotes = false
        var substitutionDepth = 0
        var parameterDepths: [Int] = []
        func pushToken(_ end: Int) {
            if tokenHasQuotes, syntax?.redirections[tokens.count] != nil { syntax?.redirections[tokens.count] = true }
            tokens.append(string(current))
            syntax?.tokenEnds?.append(end)
        }
        var index = -1
        while true {
            index += 1
            guard index < input.count else { break }
            let character = input[index]
            if escaping {
                current.append(character)
                escaping = false
                tokenStarted = true
                tokenHasQuotes = true
                continue
            }
            if character == "\\" && quote == .ansiC {
                // A run of \xHH and \ooo escapes is UTF-8 bytes.
                var j = index
                var bytes: [UInt8] = []
                while input[js: j] == "\\" {
                    if input[js: j + 1] == "x", let high = isHex(input[js: j + 2]) {
                        if let low = isHex(input[js: j + 3]) { bytes.append(UInt8((high * 16 + low) & 0xFF)); j += 4 } else { bytes.append(UInt8(high)); j += 3 }
                    } else if var value = isOctal(input[js: j + 1]) {
                        var length = 2
                        while length < 4, let digit = isOctal(input[js: j + length]) { value = value * 8 + digit; length += 1 }
                        bytes.append(UInt8(value & 0xFF))
                        j += length
                    } else {
                        break
                    }
                }
                if !bytes.isEmpty {
                    current.append(contentsOf: String(decoding: bytes, as: UTF8.self).unicodeScalars)
                    index = j - 1
                    continue
                }
                let marker = input[js: index + 1]
                if marker == "u" || marker == "U" {
                    var k = index + 2, value: UInt32 = 0
                    while k - index - 2 < (marker == "u" ? 4 : 8), let digit = isHex(input[js: k]) { value = value &* 16 &+ UInt32(digit); k += 1 }
                    // Surrogates and values past U+10FFFF have no character to show; keep them as written.
                    if k > index + 2, let scalar = Unicode.Scalar(value) {
                        current.append(scalar)
                        index = k - 1
                        continue
                    }
                }
                guard let next = input[js: index + 1] else { return nil }
                if let decoded = Self.ansiCEscapes[next] { current.append(decoded) } else { current.append(contentsOf: ["\\", next]) }
                index += 1
                continue
            }
            if character == "\\" && quote != .single {
                let next = input[js: index + 1]
                let isWindowsPath = quote == nil && (
                    payloadShell == .windows || Self.looksLikeWindowsPathStart(current)
                        // A launcher's arguments are its payload, but `\ ` stays a POSIX escape.
                        || (!isWordSeparator(next ?? " ") && Self.windowsShellPrograms.contains(lastPathPiece(tokens.first ?? "").lowercased()))
                )
                if quote == .double || isWindowsPath, let next, !["\"", "\\", "$", "`", "\n"].contains(next) {
                    current.append(character)
                    tokenStarted = true
                    continue
                }
                escaping = true
                tokenStarted = true
                continue
            }
            if inBackticks {
                current.append(character)
                if character == "`" { inBackticks = false }
                tokenStarted = true
                continue
            }
            if let syntax, character == "`", quote == nil || quote == .double { syntax.hasCommandSubstitution = true }
            if let q = quote {
                if character == q.closer {
                    quote = nil
                } else {
                    let end = quotedExpansionEnd(input, index, q, syntax)
                    if end == index { current.append(character) } else { current.append(contentsOf: input[index...min(end, input.count - 1)]) }
                    index = end
                }
                tokenStarted = true
                continue
            }
            if character == "`" {
                current.append(character)
                inBackticks = true
                tokenStarted = true
                continue
            }
            let next = input[js: index + 1]
            let inParameterWord = parameterDepths.last == substitutionDepth
            if character == "$" && next == "{" {
                current.append(contentsOf: ["$", "{"])
                parameterDepths.append(substitutionDepth)
                tokenStarted = true
                index += 1
                continue
            }
            if character == "{" && inParameterWord {
                current.append(character)
                parameterDepths.append(substitutionDepth)
                tokenStarted = true
                continue
            }
            if character == "}" && inParameterWord {
                current.append(character)
                parameterDepths.removeLast()
                tokenStarted = true
                continue
            }
            if (character == "$" || (inParameterWord && (character == "<" || character == ">"))) && next == "(" {
                if let syntax, character == "$", input[js: index + 2] != "(" { syntax.hasCommandSubstitution = true }
                current.append(contentsOf: [character, "("])
                substitutionDepth += 1
                tokenStarted = true
                index += 1
                continue
            }
            if character == "(" && !inParameterWord {
                current.append(character)
                substitutionDepth += 1
                tokenStarted = true
                continue
            }
            if character == ")" && !inParameterWord && substitutionDepth > 0 {
                current.append(character)
                substitutionDepth -= 1
                tokenStarted = true
                continue
            }
            if character == "$" && next == "$" {
                current.append(contentsOf: ["$", "$"])
                tokenStarted = true
                index += 1
                continue
            }
            if character == "$" && (next == "'" || next == "\"") {
                quote = next == "'" ? .ansiC : .double
                tokenStarted = true
                tokenHasQuotes = true
                index += 1
                continue
            }
            if character == "\"" || character == "'" {
                quote = character == "\"" ? .double : .single
                tokenStarted = true
                tokenHasQuotes = true
                continue
            }
            let topLevel = substitutionDepth == 0 && parameterDepths.isEmpty
            if topLevel && tokenStarted && (((character == "<" || character == ">") && (tokenHasQuotes || !Self.isRedirectionPrefix(current)))
                || (character == "&" && next == ">")) {
                pushToken(index)
                current = []
                tokenHasQuotes = false
            }
            if let syntax, character == "<" || character == ">", topLevel, !tokenHasQuotes, Self.isRedirectionPrefix(current) {
                syntax.redirections[tokens.count] = false
            }
            if isWordSeparator(character) {
                if !topLevel {
                    current.append(character)
                    tokenStarted = true
                    continue
                }
                if tokenStarted {
                    pushToken(index)
                    current = []
                    tokenStarted = false
                    tokenHasQuotes = false
                }
                continue
            }
            current.append(character)
            tokenStarted = true
        }
        if quote != nil || escaping || inBackticks || substitutionDepth > 0 || !parameterDepths.isEmpty { return nil }
        if tokenStarted { pushToken(input.count) }
        return tokens
    }

    // MARK: Statements and heredocs

    struct Split { let firstCommand: String; let remainingCommand: String?; let separator: String? }

    /// `readHeredocDelimiter` (commandLabel.ts:805).
    private func readHeredocDelimiter(_ command: Scalars, _ start: Int, _ stripTabs: Bool) -> (heredoc: Heredoc, end: Int)? {
        var index = start
        while command[js: index] == " " || command[js: index] == "\t" { index += 1 }
        let wordStart = index
        var delimiter: Scalars = []
        var quote: Unicode.Scalar?
        var escaping = false, quoted = false
        index -= 1
        while true {
            index += 1
            guard index < command.count else { break }
            let character = command[index]
            if escaping {
                if quote == "\"" && !"$`\"\\\n".unicodeScalars.contains(character) { delimiter.append("\\") }
                delimiter.append(character)
                escaping = false
                continue
            }
            if character == "\\" && quote != "'" {
                escaping = true
                quoted = true
                continue
            }
            if let q = quote {
                if character == q { quote = nil } else { delimiter.append(character) }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                quoted = true
                continue
            }
            if character == "$" && command[js: index + 1] == "$" {
                delimiter.append(contentsOf: ["$", "$"])
                index += 1
                continue
            }
            if character == "$" && command[js: index + 1] == "'" {
                // ANSI_C_QUOTED: \$'(?:[^'\\]|\\[\s\S])*'
                var j = index + 2
                var close: Int?
                while j < command.count {
                    if command[j] == "'" { close = j; break }
                    if command[j] == "\\" { if j + 1 >= command.count { break }; j += 2; continue }
                    j += 1
                }
                guard let close else { return nil }
                delimiter.append(contentsOf: (tokenize(command.string(index..<(close + 1)))?.first ?? "").unicodeScalars)
                quoted = true
                index = close
                continue
            }
            if jsSpace(character) || ";&|<>()".unicodeScalars.contains(character) { break }
            delimiter.append(character)
        }
        if index == wordStart || quote != nil || escaping { return nil }
        return (Heredoc(delimiter: delimiter, stripTabs: stripTabs, quoted: quoted), index)
    }

    /// `heredocBodyEnd` (commandLabel.ts:863): the index after the last heredoc body, or nil when a body doesn't end.
    private static func heredocBodyEnd(_ command: Scalars, _ start: Int, _ heredocs: [Heredoc]) -> Int? {
        var cursor = start
        for heredoc in heredocs {
            var foundDelimiter = false
            // Shells drop a backslash-newline in an unquoted body, so a physical line alone does not end it. bash and
            // zsh match the joined line and dash does not, so a delimiter formed across a continuation leaves the body
            // end unknown. A joined line longer than the delimiter can't match, so it isn't kept, which keeps this linear.
            var continued: Scalars = []
            var continuedTooLong = false
            while cursor <= command.count {
                let newline = command.index(of: "\n", from: cursor)
                let lineEnd = newline ?? command.count
                var raw = command[min(cursor, lineEnd)..<lineEnd]
                let endsInContinuation = !heredoc.quoted && trailingBackslashesAreOdd(raw)
                if raw.last == "\r" { raw = raw.dropLast() }
                cursor = newline.map { $0 + 1 } ?? command.count
                let wasContinued = continuedTooLong || !continued.isEmpty
                var line: Scalars = []
                if !continuedTooLong {
                    line = continued + raw
                    if heredoc.stripTabs, let first = line.firstIndex(where: { $0 != "\t" }) { line.removeFirst(first) } else if heredoc.stripTabs, line.allSatisfy({ $0 == "\t" }) { line = [] }
                    if line == heredoc.delimiter {
                        if wasContinued { return nil }
                        foundDelimiter = true
                        break
                    }
                }
                if endsInContinuation {
                    if continuedTooLong || line.count > heredoc.delimiter.count + 1 {
                        continuedTooLong = true
                        continued = []
                    } else {
                        continued = Array((continued + raw).dropLast())
                    }
                } else {
                    continued = []
                    continuedTooLong = false
                }
                if newline == nil { break }
            }
            if !foundDelimiter { return nil }
        }
        return cursor
    }

    /// `/(?<!\\)(?:\\\\)*\\$/`: the line ends in an odd run of backslashes.
    private static func trailingBackslashesAreOdd(_ line: ArraySlice<Unicode.Scalar>) -> Bool {
        var count = 0
        var i = line.endIndex
        while i > line.startIndex, line[i - 1] == "\\" { count += 1; i -= 1 }
        return count % 2 == 1
    }

    /// `commandWithoutShellComments` (commandLabel.ts:788).
    private static func withoutComments(_ command: Scalars, _ end: Int, _ comments: [Range<Int>]) -> String {
        var result: Scalars = []
        var cursor = 0
        for comment in comments {
            if comment.lowerBound >= end { break }
            if cursor < comment.lowerBound { result.append(contentsOf: command[cursor..<comment.lowerBound]) }
            cursor = min(comment.upperBound, end)
        }
        if cursor < end { result.append(contentsOf: command[cursor..<min(end, command.count)]) }
        return string(result)
    }

    /// `splitFirstShellCommand` (commandLabel.ts:905): the first top-level statement, the separator after it and the
    /// rest, past any heredoc bodies and PowerShell here-strings.
    func splitFirst(_ text: String) -> Split {
        let command = scalars(text)
        var quote: Quote?
        var hereStringQuote: Unicode.Scalar?
        var escaping = false, inBackticks = false, inComment = false
        var substitutionDepth = 0
        var parameterDepths: [Int] = []
        var heredocs: [Heredoc] = []
        var comments: [Range<Int>] = []
        var commentStart = 0
        var separatorBeforeHeredocs: (index: Int, length: Int)?
        var index = -1
        while true {
            index += 1
            guard index < command.count else { break }
            let character = command[index]
            let next = command[js: index + 1]
            if let q = hereStringQuote {
                if character == q && next == "@" && (index == 0 || command[index - 1] == "\n") {
                    hereStringQuote = nil
                    index += 1
                }
                continue
            }
            if inComment {
                if character != "\n" { continue }
                inComment = false
                comments.append(commentStart..<index)
            }
            if escaping {
                escaping = false
                continue
            }
            if character == "\\" && quote != .single {
                escaping = true
                continue
            }
            if inBackticks {
                if character == "`" { inBackticks = false }
                continue
            }
            if let q = quote {
                index = quotedExpansionEnd(command, index, q, nil)
                if character == q.closer { quote = nil }
                continue
            }
            if character == "$" && (next == "$" || next == "'") {
                if next == "'" { quote = .ansiC }
                index += 1
                continue
            }
            if character == "@" && (next == "\"" || next == "'")
                && (command[js: index + 2] == "\n" || (command[js: index + 2] == "\r" && command[js: index + 3] == "\n")) {
                hereStringQuote = next
                index += 1
                continue
            }
            if character == "\"" || character == "'" {
                quote = character == "\"" ? .double : .single
                continue
            }
            if character == "`" {
                inBackticks = true
                continue
            }
            let inParameterWord = parameterDepths.last == substitutionDepth
            if character == "#" && !inParameterWord
                && (index == 0 || isWordSeparator(command[index - 1]) || ";&|(".unicodeScalars.contains(command[index - 1])) {
                inComment = true
                commentStart = index
                continue
            }
            if character == "$" && next == "{" {
                parameterDepths.append(substitutionDepth)
                index += 1
                continue
            }
            if character == "{" && inParameterWord {
                parameterDepths.append(substitutionDepth)
                continue
            }
            if character == "}" && inParameterWord {
                parameterDepths.removeLast()
                continue
            }
            if (character == "$" || character == "<" || character == ">") && next == "(" {
                substitutionDepth += 1
                index += 1
                continue
            }
            if character == "(" && !inParameterWord {
                substitutionDepth += 1
                continue
            }
            if character == ")" && !inParameterWord && substitutionDepth > 0 {
                substitutionDepth -= 1
                continue
            }
            if substitutionDepth > 0 || !parameterDepths.isEmpty { continue }

            if character == "<" && next == "<" {
                if command[js: index + 2] == "<" {
                    index += 2
                    continue
                }
                let stripTabs = command[js: index + 2] == "-"
                guard let delimiter = readHeredocDelimiter(command, index + (stripTabs ? 3 : 2), stripTabs) else {
                    return Split(firstCommand: jsTrim(text), remainingCommand: nil, separator: nil)
                }
                heredocs.append(delimiter.heredoc)
                index = delimiter.end - 1
                continue
            }
            if character == ">" && next == "|" {
                index += 1
                continue
            }
            let isDoubleOperator = (character == "&" && next == "&") || (character == "|" && (next == "|" || next == "&"))
            let previous = command[js: index - 1]
            let isRedirectionAmpersand = character == "&" && (previous == ">" || previous == "<" || next == ">")
            if (!isDoubleOperator && !";&|\n".unicodeScalars.contains(character)) || isRedirectionAmpersand { continue }

            if character == "\n" && !heredocs.isEmpty {
                let separator = separatorBeforeHeredocs
                let firstCommand = jsTrimStart(Self.withoutComments(command, separator?.index ?? index, comments))
                let beforeHeredocs = separator.map { jsTrim(command.string(($0.index + $0.length)..<index)) } ?? ""
                let followingHeredocs = Self.heredocBodyEnd(command, index + 1, heredocs).flatMap { jsTrim(command.string(from: $0)).nonEmpty }
                let remaining = [beforeHeredocs, followingHeredocs ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
                return Split(firstCommand: firstCommand, remainingCommand: remaining.nonEmpty,
                             separator: separator.map { command.string($0.index..<($0.index + $0.length)) } ?? "\n")
            }
            if !heredocs.isEmpty {
                if separatorBeforeHeredocs == nil { separatorBeforeHeredocs = (index, isDoubleOperator ? 2 : 1) }
                if isDoubleOperator { index += 1 }
                continue
            }
            let firstCommand = jsTrimStart(Self.withoutComments(command, index, comments))
            var nextCommandIndex = index + (isDoubleOperator ? 2 : 1)
            while let c = command[js: nextCommandIndex], jsSpace(c) { nextCommandIndex += 1 }
            return Split(firstCommand: firstCommand, remainingCommand: jsTrim(command.string(from: nextCommandIndex)).nonEmpty,
                         separator: isDoubleOperator ? command.string(index..<(index + 2)) : String(Character(character)))
        }
        if inComment { comments.append(commentStart..<command.count) }
        return Split(firstCommand: jsTrim(Self.withoutComments(command, command.count, comments)), remainingCommand: nil, separator: nil)
    }

    /// `commandWithoutLeadingShellComments` (commandLabel.ts:1094).
    static func withoutLeadingComments(_ command: String) -> String? {
        let u = scalars(command)
        var i = 0
        while true {
            while let c = u[js: i], jsSpace(c) { i += 1 }
            guard u[js: i] == "#" else { break }
            guard let newline = u.index(of: "\n", from: i) else { return nil }
            i = newline + 1
        }
        return i >= u.count ? nil : (i == 0 ? command : u.string(from: i))
    }

    /// `withoutShellLineContinuations` (commandLabel.ts:1106). Bash keeps a backslash before CR, so only labels, not
    /// the displayed script, treat backslash-CRLF as a continuation.
    static func withoutLineContinuations(_ text: String, joinCrlf: Bool = true) -> String {
        let command = scalars(text)
        var normalized: Scalars = []
        normalized.reserveCapacity(command.count)
        var quote: Quote?
        var escaping = false
        var index = -1
        while true {
            index += 1
            guard index < command.count else { break }
            let character = command[index]
            if escaping {
                normalized.append(character)
                escaping = false
                continue
            }
            if character == "\\" && quote != .single {
                if quote != .ansiC && command[js: index + 1] == "\n" {
                    index += 1
                    continue
                }
                if joinCrlf && quote != .ansiC && command[js: index + 1] == "\r" && command[js: index + 2] == "\n" {
                    index += 2
                    continue
                }
                normalized.append(character)
                escaping = true
                continue
            }
            if let q = quote {
                if character == q.closer { quote = nil }
            } else if character == "$" && (command[js: index + 1] == "$" || command[js: index + 1] == "'") {
                if command[js: index + 1] == "'" { quote = .ansiC }
                normalized.append(contentsOf: [character, command[index + 1]])
                index += 1
                continue
            } else if character == "\"" || character == "'" {
                quote = character == "\"" ? .double : .single
            }
            normalized.append(character)
        }
        return string(normalized)
    }

    // MARK: Redirections and wrappers

    /// `indexAfterShellRedirection` (commandLabel.ts:1155).
    static func indexAfterRedirection(_ tokens: [String], _ index: Int, _ redirections: [Int: Bool]) -> Int? {
        guard let quotedOperand = redirections[index], index < tokens.count else { return nil }
        let token = tokens[index]
        if token.isEmpty || token.hasPrefix("<(") || token.hasPrefix(">(") { return nil }
        guard let match = RX.redirectionOperator.exec(token) else { return nil }
        if !(match[2] ?? "").isEmpty || quotedOperand { return index + 1 }
        return index + 1 >= tokens.count ? tokens.count + 1 : index + 2
    }

    static func quoteShellWord(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// `serializeShellTokens` (commandLabel.ts:1176). Redirection operators stay unquoted so re-tokenizing the result
    /// keeps them apart from literal words such as a quoted '>out'.
    static func serialize(_ tokens: [String], _ start: Int, _ redirections: [Int: Bool]) -> String {
        guard start < tokens.count else { return "" }
        return tokens[start...].enumerated().map { offset, token in
            let quotedOperand = redirections[start + offset]
            guard let quotedOperand, !token.hasPrefix("<("), !token.hasPrefix(">("),
                  let match = RX.redirectionOperator.exec(token) else { return quoteShellWord(token) }
            let operand = match[2] ?? ""
            return (match[1] ?? "") + (!operand.isEmpty || quotedOperand ? quoteShellWord(operand) : "")
        }.joined(separator: " ")
    }

    enum ScriptTarget { case text(String), index(Int) }

    /// `scriptWrappedCommand` (commandLabel.ts:1199): util-linux `script [file] -c CMD` runs CMD in the shell; BSD
    /// `script -q file command` runs the command at the returned index. An option must come before the file.
    static func scriptWrappedCommand(_ tokens: [String], _ index: Int) -> ScriptTarget? {
        var fileIndex = 0
        var i = index + 1
        while i < tokens.count {
            defer { i += 1 }
            let token = tokens[i]
            if token.hasPrefix("--command=") { return .text(String(token.dropFirst("--command=".count))) }
            if RX.scriptCommandOption.test(token) { return i + 1 < tokens.count ? .text(tokens[i + 1]) : nil }
            if let attached = RX.scriptAttachedCommand.exec(token) { return .text(attached[1] ?? "") }
            if RX.scriptFlag.test(token) { continue }
            if token.hasPrefix("-") || RX.redirectionOperator.test(token) { return nil }
            if fileIndex != 0 { return fileIndex > index + 1 ? .index(i) : nil }
            fileIndex = i
        }
        return nil
    }

    /// `transparentWrapperCommandIndex` (commandLabel.ts:1214): where the command behind `nohup`, `nice`, `timeout`,
    /// `arch`, `script` or `bundle exec` starts.
    static func transparentWrapperCommandIndex(_ wrapper: String, _ tokens: [String], _ index: Int) -> Int? {
        func token(_ i: Int) -> String? { i >= 0 && i < tokens.count ? tokens[i] : nil }
        switch wrapper {
        case "bundle":
            return token(index + 1) == "exec" && token(index + 2) != nil ? index + 2 : nil
        case "nohup":
            var target = index + 1
            if token(target) == "--" { target += 1 }
            guard let value = token(target), !value.isEmpty, !value.hasPrefix("-") else { return nil }
            return target
        case "nice":
            var target = index + 1
            while true {
                let option = token(target)
                if option == "--" { return (token(target + 1) ?? "").isEmpty ? nil : target + 1 }
                guard let option, option.hasPrefix("-") else { return (option ?? "").isEmpty ? nil : target }
                if option == "-n" || option == "--adjustment" {
                    guard RX.niceNumber.test(token(target + 1) ?? "") else { return nil }
                    target += 2
                } else if RX.niceAttached.test(option) {
                    target += 1
                } else {
                    return nil
                }
            }
        case "script":
            if case .index(let target)? = scriptWrappedCommand(tokens, index) { return target }
            return nil
        case "arch":
            if RX.archFlag.test(token(index + 1) ?? "") { return token(index + 2) != nil ? index + 2 : nil }
            return token(index + 1) == "-arch" && token(index + 3) != nil ? index + 3 : nil
        case "timeout", "gtimeout":
            var target = index + 1
            while true {
                let option = token(target)
                if option == "--" {
                    target += 1
                    break
                }
                guard let option, option.hasPrefix("-") else { break }
                if RX.timeoutOptionWithValue.test(option) { target += 2 } else if RX.timeoutOption.test(option) { target += 1 } else { return nil }
            }
            return RX.timeoutDuration.test(token(target) ?? "") && token(target + 1) != nil ? target + 1 : nil
        default:
            return nil
        }
    }

    /// `staticProgramName` (commandLabel.ts:1278): the last path piece of a literal program, or nil for a URL, an
    /// empty value or shell syntax.
    static func staticProgramName(_ value: String) -> String? {
        let trimmed = jsTrim(value)
        if trimmed.isEmpty || RX.urlScheme.test(trimmed) { return nil }
        let program = lastPathPiece(trimmed)
        guard let first = program.unicodeScalars.first, let last = program.unicodeScalars.last else { return nil }
        let hasSeparator = trimmed.unicodeScalars.contains { $0 == "/" || $0 == "\\" }
        if (program.unicodeScalars.contains(where: jsSpace) && !hasSeparator) || nonProgramPrefix.contains(first) || nonProgramSuffix.contains(last) {
            return nil
        }
        return program
    }

    // MARK: PowerShell and cmd

    /// `leadingPowerShellLiteral` (commandLabel.ts:1293).
    static func leadingPowerShellLiteral(_ command: String) -> String? {
        let input = scalars(jsTrimStart(command))
        let quote = input.first
        guard quote == "\"" || quote == "'" else {
            let token = RX.firstNonSpaceRun.exec(string(input))?[0] ?? ""
            // Quotes (including PowerShell's typographic ones), escapes and subexpressions can hide a delimiter, so
            // only cut at a delimiter that comes before any of them.
            let ns = token as NSString
            let stop = RX.powerShellStop.regex.firstMatch(in: token, range: NSRange(location: 0, length: ns.length))
            if let stop, ";|&".contains(ns.substring(with: stop.range)) {
                return staticProgramName(ns.substring(to: stop.range.location))
            }
            return staticProgramName(token)
        }
        var value: Scalars = []
        var index = 1
        while index < input.count {
            defer { index += 1 }
            let character = input[index]
            if quote == "\"" && character == "`", let next = input[js: index + 1] {
                value.append(next)
                index += 1
                continue
            }
            if character == quote {
                if quote == "'" && input[js: index + 1] == "'" {
                    value.append("'")
                    index += 1
                    continue
                }
                return staticProgramName(string(value))
            }
            value.append(character)
        }
        return nil
    }

    /// `powerShellCallOperatorProgramName` (commandLabel.ts:1325): `.some(program)` for `& …`, nil when there's no
    /// call operator.
    static func callOperatorProgramName(_ command: String) -> Program?? {
        guard let match = RX.callOperator.exec(command) else { return nil }
        return .some(leadingPowerShellLiteral(match[1] ?? "").map(Program.name))
    }

    /// `powerShellAssignmentProgramName` (commandLabel.ts:1335): nil when the statement isn't a `$x = …` assignment.
    func powerShellAssignmentProgramName(_ command: String, depth: Int, remaining: String?, segments: Int) -> Step? {
        guard let assignment = RX.powerShellAssignment.exec(command) else { return nil }
        let rest = Step.next(remaining, .shell, segments - 1, false)
        if assignment[1]?.lowercased() == "env" { return rest }
        let value = jsTrim(assignment[2] ?? "")
        // The POSIX-oriented splitter does not balance PowerShell arrays or hashtables. Do not mistake a key after an
        // internal semicolon for a command.
        if RX.powerShellCollection.test(value) { return .done(nil) }
        if let called = Self.callOperatorProgramName(value) { return .done(called) }
        if let direct = RX.directCommand.exec(value)?[1], !direct.isEmpty, !Self.nonDescriptiveShellPrograms.contains(direct.lowercased()) {
            return .done(programName(value, depth: depth + 1, context: .shell, segments: segments) ?? .name(direct))
        }
        return rest
    }

    /// `cmdDoubleQuotedCommandLine` (commandLabel.ts:1386): cmd drops the first and last quote of a payload that opens
    /// with a doubled quote, so the inner quotes still hold a spaced program path together.
    static func cmdDoubleQuotedCommandLine(_ payload: String) -> String? {
        let u = scalars(payload)
        guard u.count >= 2, u[0] == "\"", u[1] == "\"", let lastQuote = u.lastIndex(of: "\""), lastQuote > 1 else { return nil }
        return u.string(1..<lastQuote) + u.string(from: lastQuote + 1)
    }

    /// `windowsShellPayloadProgramName` (commandLabel.ts:1393): nil when the launcher has no payload option.
    func windowsShellPayloadProgramName(_ shell: String, _ tokens: [String], _ redirections: [Int: Bool],
                                        textAfterToken: (Int) -> String, start: Int, depth: Int, remaining: String?,
                                        separator: String?, segments: Int) -> Program?? {
        func parseScript(_ script: String) -> Program? {
            let full = remaining != nil && separator != nil ? "\(script) \(separator!) \(remaining!)" : script
            return shellPayloadProgram(.windows, full, depth: depth, segments: segments)
        }
        func parsePayload(_ startIndex: Int, _ firstToken: String? = nil) -> Program? {
            guard let first = firstToken ?? (startIndex < tokens.count ? tokens[startIndex] : nil), !first.isEmpty else { return nil }
            return parseScript(startIndex + 1 < tokens.count && !hasWordSeparator(first)
                ? "\(first) \(Self.serialize(tokens, startIndex + 1, redirections))" : first)
        }
        if shell == "cmd" || shell == "cmd.exe" {
            for index in tokens.indices where index >= start {
                let option = tokens[index].lowercased()
                if option.count > 2 && (option.hasPrefix("/c") || option.hasPrefix("/k")) {
                    let line = Self.cmdDoubleQuotedCommandLine(String(textAfterToken(index - 1).unicodeScalars.dropFirst(2)))
                    return .some(line.flatMap(parseScript) ?? parsePayload(index, String(tokens[index].unicodeScalars.dropFirst(2))))
                }
                guard option == "/c" || option == "/k" else { continue }
                let line = Self.cmdDoubleQuotedCommandLine(textAfterToken(index))
                return .some(line.flatMap(parseScript) ?? parsePayload(index + 1))
            }
            return nil
        }
        var index = start
        while index < tokens.count {
            defer { index += 1 }
            let option = tokens[index]
            let parameter = powerShellParameter(option)
            if parameter == "command" { return .some(index + 1 < tokens.count && tokens[index + 1] == "-" ? nil : parsePayload(index + 1)) }
            if parameter == "file" {
                let file = index + 1 < tokens.count ? tokens[index + 1] : ""
                return .some(file == "-" ? nil : Self.staticProgramName(file).map(Program.name))
            }
            if parameter == "encodedcommand" || (parameter == "version" && shell.hasPrefix("pwsh")) { return .some(nil) }
            if let parameter, Self.powerShellOptionsWithValue.contains(parameter) {
                index += 1
                continue
            }
            if let parameter, Self.powerShellFlags.contains(parameter) { continue }
            if !option.hasPrefix("-") { return .some(Self.staticProgramName(option).map(Program.name)) }
        }
        return nil
    }

    /// `startProcessProgramName` (commandLabel.ts:1471).
    static func startProcessProgramName(_ tokens: [String], _ start: Int) -> String? {
        var index = start
        while index < tokens.count {
            defer { index += 1 }
            let token = tokens[index]
            let option = token.lowercased()
            if option == "-filepath" { return staticProgramName(index + 1 < tokens.count ? tokens[index + 1] : "") }
            if startProcessFlags.contains(option) { continue }
            if startProcessOptionsWithValue.contains(option) {
                if index + 1 >= tokens.count { return nil }
                index += 1
                continue
            }
            if token.hasPrefix("-") { return nil }
            return staticProgramName(token)
        }
        return nil
    }

    // MARK: Aliases

    /// `literalAssignmentProgram` (commandLabel.ts:1488).
    func literalAssignmentProgram(_ token: String) -> (name: String, program: String?)? {
        guard let assignment = RX.literalAssignment.exec(token), let name = assignment[1] else { return nil }
        var value = jsTrim(assignment[2] ?? "")
        if value.isEmpty || value.contains("$") || value.contains("`") { return (name, nil) }
        let hasSeparator = value.contains("/") || value.contains("\\")
        if value.hasPrefix("(") && value.hasSuffix(")") && value.unicodeScalars.count >= 2 {
            let u = scalars(value)
            value = tokenize(u.string(1..<(u.count - 1)))?.first ?? ""
        } else if value.unicodeScalars.contains(where: jsSpace) && !hasSeparator {
            return (name, nil)
        }
        return (name, Self.staticProgramName(value))
    }

    /// `referencedCommandAlias` (commandLabel.ts:1507): `$name`, `${name}` or `${name[@]}`.
    static func referencedCommandAlias(_ token: String) -> String? {
        guard let reference = RX.aliasReference.exec(token) else { return nil }
        return reference[1] ?? reference[2]
    }

    /// `programForSegment` (commandLabel.ts:1514): `sleep` before more work is a delay, not the work.
    static func programForSegment(_ program: Program?, _ remaining: String?) -> Program? {
        program == .name("sleep") && remaining.flatMap(withoutLeadingComments) != nil ? .generic : program
    }

    /// `literalCommandAliasProgramName` (commandLabel.ts:1525): `GIT=/usr/bin/git; $GIT status` runs git.
    func literalCommandAliasProgramName(_ command: String) -> Program? {
        // Only a `$NAME` word can run an alias, so a command without `$` has none, and the scan below is skipped.
        guard command.contains("$") else { return nil }
        var aliases: [String: String] = [:]
        var remaining: String? = command
        var controlFlowDepth = 0
        var segmentCount = 0
        while let current = remaining, !current.isEmpty, segmentCount < Self.maxSegments {
            segmentCount += 1
            guard let withoutComments = Self.withoutLeadingComments(current) else { return nil }
            let split = splitFirst(withoutComments)
            let syntax = Syntax()
            guard let tokens = tokenize(Self.withoutLineContinuations(split.firstCommand), syntax) else { return nil }
            var commandIndex = tokens.first == "do" || tokens.first == "then" ? 1 : 0
            while commandIndex < tokens.count {
                if let after = Self.indexAfterRedirection(tokens, commandIndex, syntax.redirections), after <= tokens.count {
                    commandIndex = after
                    continue
                }
                if startsWithAssignment(tokens[commandIndex]) {
                    commandIndex += 1
                    continue
                }
                break
            }
            if let aliasName = Self.referencedCommandAlias(commandIndex < tokens.count ? tokens[commandIndex] : ""),
               let aliased = aliases[aliasName], !aliased.isEmpty {
                return Self.programForSegment(.name(aliased), split.remainingCommand)
            }
            if syntax.hasCommandSubstitution { return nil }
            let leading = tokens.first
            if leading == "fi" || leading == "done" || leading == "esac" { controlFlowDepth = max(0, controlFlowDepth - 1) }
            if ["if", "for", "while", "until", "select", "case"].contains(leading) { controlFlowDepth += 1 }
            if controlFlowDepth == 0 && leading == "unset" { for name in tokens.dropFirst() { aliases[name] = nil } }
            let assignments = tokens.dropFirst(tokens.first == "export" ? 1 : 0).map(literalAssignmentProgram)
            if controlFlowDepth == 0 && !assignments.isEmpty && assignments.allSatisfy({ $0 != nil }) {
                for case let assignment? in assignments { aliases[assignment.name] = assignment.program }
            }
            remaining = split.remainingCommand
        }
        return nil
    }

    static func isOrGuardExit(_ program: String, _ separator: String?, _ afterOrGuard: Bool) -> Bool {
        afterOrGuard && (program == "exit" || program == "return") && !(separator?.hasPrefix("|") ?? false)
    }

    /// `wrappedShellCommandProgramName` (commandLabel.ts:1603): the program behind `command`, `builtin` or `exec`.
    func wrappedShellCommandProgramName(_ wrapper: String, _ tokens: [String], _ redirections: [Int: Bool], start: Int,
                                        depth: Int, remaining: String?, separator: String?, segments: Int,
                                        afterOrGuard: Bool) -> Step {
        var index = start
        func skipRedirections(_ from: Int) -> Int? {
            var next = from
            while next < tokens.count {
                guard let after = Self.indexAfterRedirection(tokens, next, redirections) else { break }
                if after > tokens.count { return nil }
                next = after
            }
            return next
        }
        if wrapper == "command" {
            var isLookup = false
            while index < tokens.count {
                guard let after = skipRedirections(index) else { return .done(nil) }
                index = after
                guard index < tokens.count else { break }
                let option = tokens[index]
                if option == "--" {
                    index += 1
                    break
                }
                if !option.hasPrefix("-") || option == "-" { break }
                if !RX.commandLookupOptions.test(option) { return .done(nil) }
                if option.contains("v") || option.contains("V") { isLookup = true }
                index += 1
            }
            if isLookup {
                if skipRedirections(index) == nil { return .done(nil) }
                return .next(remaining, .shell, segments - 1, separator == "||")
            }
        } else if wrapper == "builtin" {
            guard let after = skipRedirections(index) else { return .done(nil) }
            index = after
            if index < tokens.count && tokens[index] == "--" { index += 1 } else if index < tokens.count && tokens[index].hasPrefix("-") { return .done(nil) }
        } else if wrapper == "exec" {
            var needsName = false
            while index < tokens.count {
                if let after = Self.indexAfterRedirection(tokens, index, redirections) {
                    if after > tokens.count { return .done(nil) }
                    index = after
                    continue
                }
                if needsName {
                    needsName = false
                    index += 1
                    continue
                }
                let option = tokens[index]
                if option == "--" {
                    index += 1
                    break
                }
                if RX.execNamedOption.test(option) {
                    needsName = true
                    index += 1
                    continue
                }
                if RX.execOption.test(option) {
                    index += 1
                    continue
                }
                if option.hasPrefix("-") && option != "-" { return .done(nil) }
                break
            }
        }
        guard let targetIndex = skipRedirections(index), targetIndex < tokens.count else { return .done(nil) }
        let target = tokens[targetIndex]
        if startsWithAssignment(target) { return .done(nil) }
        let wrapped = programName(Self.serialize(tokens, targetIndex, redirections), depth: depth + 1,
                                  context: wrapper == "exec" ? .exec : .shell, segments: segments)
        if wrapped != nil { return .done(Self.programForSegment(wrapped, remaining)) }
        if wrapper != "exec", !target.isEmpty, target == target.lowercased(), Self.nonDescriptiveShellPrograms.contains(target),
           !Self.terminalShellPrograms.contains(target) || Self.isOrGuardExit(target, separator, afterOrGuard),
           !((target == "true" || target == ":") && separator == "||"), remaining != nil {
            return .next(remaining, .shell, segments - 1, separator == "||")
        }
        return .done(nil)
    }

    // MARK: Program name

    /// What one statement settles: a program, or "read the next statement" (T3's tail call on the remaining command).
    /// `programName` loops over `.next`, so 64 statements cost one stack frame, not 64.
    enum Step {
        case done(Program?)
        case next(String?, Context, Int, Bool)
    }

    /// `parseCommandProgramName` (commandLabel.ts:1728).
    func parseProgramName(_ command: String, depth: Int, context: Context, segments: Int, afterOrGuard: Bool) -> Step {
        if depth >= 8 || segments <= 0 { return .done(nil) }
        guard let commandWithoutComments = Self.withoutLeadingComments(command) else { return .done(nil) }
        if RX.powerShellBlock.test(commandWithoutComments) || RX.shellFunction.test(commandWithoutComments) { return .done(nil) }
        // `&&` and `||` inside a `[[ ... ]]` expression are not top-level separators. Stay generic instead of scanning it.
        if commandWithoutComments.hasPrefix("[[") { return .done(nil) }
        let split = splitFirst(commandWithoutComments)
        let remaining = split.remainingCommand, separator = split.separator
        func rest(_ context: Context = .shell, orGuard: Bool = false) -> Step {
            .next(remaining, context, segments - 1, orGuard)
        }
        // An unquoted leading `!` negates the pipeline, flipping which `&&`/`||` branch runs next, so label only the
        // negated command and never a later one.
        if context == .shell, let negated = RX.negated.exec(split.firstCommand)?[1], !negated.isEmpty {
            return .done(programName(negated, depth: depth + 1, context: .shell, segments: 1))
        }
        if RX.hereString.test(jsTrimStart(split.firstCommand)) { return rest() }
        if let assignment = powerShellAssignmentProgramName(split.firstCommand, depth: depth, remaining: remaining, segments: segments) {
            return assignment
        }
        let windowsPath = RX.windowsPath.exec(split.firstCommand)?[1]
            ?? (payloadShell == .windows ? RX.bareWindowsPath.exec(split.firstCommand)?[1] : nil)
        if let windowsPath, !windowsPath.isEmpty { return .done(Self.staticProgramName(windowsPath).map(Program.name)) }
        let commandText = scalars(jsTrim(Self.withoutLineContinuations(split.firstCommand)))
        let syntax = Syntax(tokenEnds: true)
        guard let tokens = tokenize(string(commandText), syntax) else { return .done(nil) }
        if tokens.count == 1, RX.quotedFirstWord.test(jsTrimStart(split.firstCommand)),
           tokens[0].contains(where: { "()=".contains($0) }) || hasWordSeparator(tokens[0]),
           !tokens[0].contains("/"), !tokens[0].contains("\\") {
            return rest(context)
        }
        var index = 0
        var wrapper: String?
        var executionContext = context
        var sawAssignment = false, sawRedirection = false

        while index < tokens.count {
            let token = tokens[index]
            if token.isEmpty { return .done(nil) }
            if let after = Self.indexAfterRedirection(tokens, index, syntax.redirections) {
                if after > tokens.count { return .done(nil) }
                sawRedirection = true
                index = after
                continue
            }
            if startsWithAssignment(token) {
                sawAssignment = true
                index += 1
                continue
            }
            if executionContext == .shell && token == ":" {
                return separator != "||" ? rest(executionContext) : .done(nil)
            }
            if Self.nonProgramPrefix.contains(token.unicodeScalars.first!) && !(token.hasPrefix("$") && token.contains("/")) {
                let canSkipBracketProbe = (executionContext == .shell && token.hasPrefix("["))
                    || (wrapper == "sudo" && Self.skippableSudoProbes.contains(token)
                        && (token != "[[" || tokens[(index + 1)...].contains("]]")))
                return canSkipBracketProbe ? rest(orGuard: separator == "||") : .done(nil)
            }
            let tokenProgram = lastPathPiece(token)
            let isUnqualified = token == tokenProgram
            if tokenProgram == "env" || tokenProgram == "sudo" {
                wrapper = tokenProgram
                executionContext = .exec
                index += 1
                continue
            }
            if wrapper != nil && token == "--" {
                wrapper = nil
                index += 1
                continue
            }
            if let wrapper, token.hasPrefix("-") {
                let next = index + 1 < tokens.count ? tokens[index + 1] : nil
                if wrapper == "env" && (token == "-S" || token == "--split-string") {
                    guard let next, !next.isEmpty else { return .done(nil) }
                    return .done(programName(next, depth: depth + 1, context: executionContext, segments: segments))
                }
                if wrapper == "env" && token.hasPrefix("--split-string=") {
                    return .done(programName(String(token.dropFirst("--split-string=".count)), depth: depth + 1, context: executionContext, segments: segments))
                }
                if wrapper == "sudo" && (token == "--preserve-env" || token.hasPrefix("--preserve-env=")) {
                    index += 1
                    continue
                }
                let withValue = Self.wrapperOptionsWithValue[wrapper]!, flags = Self.wrapperFlags[wrapper]!
                if withValue.contains(token) {
                    if next == nil { return .done(nil) }
                    index += 2
                    continue
                }
                if flags.contains(token) {
                    index += 1
                    continue
                }
                let u = scalars(token)
                if token.hasPrefix("--"), let equals = u.firstIndex(of: "="), equals > 2 {
                    if !withValue.contains(u.string(0..<equals)) { return .done(nil) }
                    index += 1
                    continue
                }
                if RX.wrapperShortBundle.test(token) && !token.hasPrefix("--") {
                    var consumesNextToken = false
                    for (optionIndex, option) in u.dropFirst().enumerated() {
                        let shortOption = "-" + String(option)
                        if wrapper == "env" && shortOption == "-S" {
                            if optionIndex == u.count - 2 {
                                guard let next, !next.isEmpty else { return .done(nil) }
                                return .done(programName(next, depth: depth + 1, context: executionContext, segments: segments))
                            }
                            // An attached payload such as -S"FOO=1" can be followed by the program itself.
                            if let payload = programName(u.string(from: optionIndex + 2), depth: depth + 1, context: executionContext, segments: segments) {
                                return .done(payload)
                            }
                            break
                        }
                        if withValue.contains(shortOption) {
                            consumesNextToken = optionIndex == u.count - 2
                            break
                        }
                        if !flags.contains(shortOption) { return .done(nil) }
                    }
                    if consumesNextToken && next == nil { return .done(nil) }
                    index += consumesNextToken ? 2 : 1
                    continue
                }
                return .done(nil)
            }
            let lowerProgram = tokenProgram.lowercased()
            let shellProgram = lowerProgram.hasSuffix(".exe") ? String(lowerProgram.dropLast(4)) : lowerProgram
            if Self.shellPrograms.contains(shellProgram), let argument = Self.shellCommandArgument(shellProgram, tokens, index + 1) {
                let script: String? = switch argument {
                case .index(let i): i < tokens.count ? tokens[i] : nil
                case .attached(_, let text): text
                }
                guard let script, !script.isEmpty else { return .done(nil) }
                let program = shellPayloadProgram(shellProgram == "fish" ? .fish : .posix, script, depth: depth, segments: segments)
                return .done(Self.programForSegment(program, remaining))
            }
            if Self.windowsShellPrograms.contains(lowerProgram), let payload = windowsShellPayloadProgramName(
                lowerProgram, tokens, syntax.redirections,
                textAfterToken: { i in
                    let end = i >= 0 && i < (syntax.tokenEnds?.count ?? 0) ? syntax.tokenEnds![i] : 0
                    return jsTrim(commandText.string(from: end))
                },
                start: index + 1, depth: depth, remaining: remaining, separator: separator, segments: segments) {
                return .done(payload)
            }
            if lowerProgram == "start-process", let started = Self.startProcessProgramName(tokens, index + 1) {
                return .done(.name(started))
            }
            if executionContext == .shell && isUnqualified && Self.shellPrecommandModifiers.contains(tokenProgram) {
                index += 1
                if tokenProgram == "time" && index < tokens.count && tokens[index] == "-p" { index += 1 }
                if tokenProgram == "time" && index < tokens.count && tokens[index] == "--" { index += 1 }
                if index < tokens.count && tokens[index].hasPrefix("-") { return .done(nil) }
                continue
            }
            if isUnqualified && tokenProgram == "script", case .text(let payload)? = Self.scriptWrappedCommand(tokens, index),
               let program = shellPayloadProgram(.posix, payload, depth: depth, segments: segments) {
                return .done(Self.programForSegment(program, remaining))
            }
            if isUnqualified && !tokenProgram.isEmpty, let target = Self.transparentWrapperCommandIndex(tokenProgram, tokens, index),
               let wrapped = programName(Self.serialize(tokens, target, syntax.redirections), depth: depth + 1, context: .exec, segments: segments) {
                return .done(Self.programForSegment(wrapped, remaining))
            }
            if isUnqualified && Self.shellCommandWrappers.contains(tokenProgram) {
                return wrappedShellCommandProgramName(tokenProgram, tokens, syntax.redirections, start: index + 1, depth: depth,
                                                      remaining: remaining, separator: separator, segments: segments,
                                                      afterOrGuard: afterOrGuard)
            }
            if executionContext == .shell || (wrapper == "sudo" && Self.skippableSudoProbes.contains(tokenProgram)),
               isUnqualified, Self.nonDescriptiveShellPrograms.contains(tokenProgram),
               !Self.terminalShellPrograms.contains(tokenProgram) || (tokenProgram == "false" && separator != "&&")
                || Self.isOrGuardExit(tokenProgram, separator, afterOrGuard),
               !(executionContext == .shell && tokenProgram == "true" && separator == "||"),
               remaining != nil {
                if syntax.hasCommandSubstitution && RX.declaration.test(tokenProgram) { return .done(.generic) }
                return rest(orGuard: tokenProgram != "false" && separator == "||")
            }
            if executionContext == .shell && isUnqualified && Self.powerShellSetupPrograms.contains(lowerProgram) && remaining != nil {
                return rest()
            }
            guard let first = tokenProgram.unicodeScalars.first, let last = tokenProgram.unicodeScalars.last,
                  !(isUnqualified && Self.nonDescriptiveShellPrograms.contains(tokenProgram)),
                  !Self.nonProgramPrefix.contains(first), !Self.nonProgramSuffix.contains(last),
                  !tokenProgram.hasSuffix("()"), !RX.functionDefinitionWord.test(tokenProgram) else { return .done(nil) }
            return .done(Self.programForSegment(.name(tokenProgram), remaining))
        }
        if (sawAssignment || sawRedirection) && wrapper == nil && remaining != nil {
            if sawAssignment && syntax.hasCommandSubstitution { return .done(.generic) }
            return rest(executionContext, orGuard: executionContext == .shell && separator == "||")
        }
        return .done(nil)
    }

    /// `commandProgramNameInternal` (commandLabel.ts:2091).
    func programName(_ command: String, depth: Int, context: Context, segments: Int = CommandLabel.maxSegments,
                     afterOrGuard: Bool = false) -> Program? {
        // Each statement T3 recursed into keeps its alias fallback: `parse(c0) ?? alias(c0)` with `parse(c0)` the
        // next statement's whole answer, so the deepest answer comes first, then the aliases from the inside out.
        var fallbacks: [String] = []
        var current: (command: String?, context: Context, segments: Int, orGuard: Bool) = (command, context, segments, afterOrGuard)
        var result: Program?
        while let command = current.command, current.segments > 0 {
            if let called = Self.callOperatorProgramName(command) {
                result = called
                break
            }
            if current.context == .shell { fallbacks.append(command) }
            switch parseProgramName(command, depth: depth, context: current.context, segments: current.segments, afterOrGuard: current.orGuard) {
            case .done(let program): result = program
            case .next(let next, let context, let segments, let orGuard):
                current = (next, context, segments, orGuard)
                continue
            }
            break
        }
        while result == nil, let command = fallbacks.popLast() { result = literalCommandAliasProgramName(command) }
        return result
    }

    // MARK: Display text

    /// `withoutShellWrapper` (commandLabel.ts:2136). A wrapper whose quoting does not balance is kept: the script's end
    /// can't be known, which happens when Codex's secret redaction removes the backslash of an escaped quote.
    func withoutShellWrapper(_ command: String) -> String {
        let trimmed = jsTrim(command)
        // ponytail: a huge command shows as it is; the unwrap only saves a few characters at its start.
        guard trimmed.unicodeScalars.count <= Self.labelScanLimit * 8 else { return trimmed }
        let split = splitFirst(trimmed)
        if split.remainingCommand != nil || split.separator != nil { return trimmed }
        let joined = trimmed.contains("\\\n") ? Self.withoutLineContinuations(trimmed, joinCrlf: false) : trimmed
        guard var tokens = tokenize(joined), let first = tokens.first else { return trimmed }
        let executable = lastPathPiece(first).lowercased()
        let program = executable.hasSuffix(".exe") ? String(executable.dropLast(4)) : executable
        if executable.isEmpty || program.isEmpty { return trimmed }
        if joined != trimmed && Self.windowsShellPrograms.contains(executable) {
            guard let raw = tokenize(trimmed), lastPathPiece(raw.first ?? "").lowercased() == executable else { return trimmed }
            tokens = raw
        }
        if program == "cmd", let index = tokens.indices.first(where: { $0 > 0 && (!tokens[$0].hasPrefix("/") || tokens[$0].lowercased().hasPrefix("/c")) }) {
            let option = tokens[index]
            if option.lowercased().hasPrefix("/c") && option.unicodeScalars.count > 2 {
                tokens = Array(tokens[..<index]) + ["/c", String(option.unicodeScalars.dropFirst(2))] + Array(tokens[(index + 1)...])
            }
        }
        let argument: ShellArgument? = Self.shellPrograms.contains(program) ? Self.shellCommandArgument(program, tokens, 1)
            : Self.windowsShellPrograms.contains(executable) ? Self.windowsShellScriptIndex(program, tokens).map(ShellArgument.index) : nil
        let (index, script): (Int?, String?) = switch argument {
        case .index(let i)?: (i, i < tokens.count ? tokens[i] : nil)
        case .attached(let i, let text)?: (i, text)
        case nil: (nil, nil)
        }
        // Positional arguments can change what the script does; keep those invocations whole.
        guard index == tokens.count - 1 else { return trimmed }
        return script.map(jsTrim)?.nonEmpty ?? trimmed
    }

    /// `windowsShellScriptIndex` (commandLabel.ts:2169): the script after `cmd /c` or PowerShell's `-Command`.
    static func windowsShellScriptIndex(_ shell: String, _ tokens: [String]) -> Int? {
        var index = 1
        while index < tokens.count {
            defer { index += 1 }
            let option = tokens[index].lowercased()
            if shell == "cmd" {
                if option == "/c" { return index + 1 }
                if !option.hasPrefix("/") { return nil }
                continue
            }
            let parameter = powerShellParameter(option)
            if parameter == "command" { return index + 1 < tokens.count && tokens[index + 1] == "-" ? nil : index + 1 }
            if parameter == "version" && shell.hasPrefix("pwsh") { return nil }
            if let parameter, powerShellOptionsWithValue.contains(parameter) {
                index += 1
                continue
            }
            guard let parameter, powerShellFlags.contains(parameter) else { return nil }
        }
        return nil
    }
}
