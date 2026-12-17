import AppKit
import DesignSystem

/// Token classes with pierre-light and pierre-dark colors, the Shiki themes T3 uses for chat code
/// blocks and diffs (`@pierre/diffs`, read from the installed app's app.asar, research note H section 5).
/// Each class is the color a representative TextMate scope resolves to in both theme files.
public enum CodeTokenKind: UInt8, Sendable, CaseIterable {
    case plain           // editor.foreground
    case comment         // comment
    case string          // string
    case constant        // constant.numeric, constant.language
    case keyword         // keyword.control, storage.modifier
    case storage         // storage.type, entity.name.type
    case function        // entity.name.function, support.function
    case variable        // variable.other.readwrite, variable.other.property
    case constantName    // variable.other.constant, variable.language (self, this)
    case parameter       // variable.parameter (Python), markup.bold, constant.other.color
    case parameterPlain  // variable.parameter (the generic rule)
    case `operator`      // keyword.operator.assignment, arithmetic, comparison; support.type.python
    case punctuation     // punctuation, keyword.operator (plain)
    case decorator       // entity.name.function.decorator
    case escape          // constant.character.escape
    case regex           // string.regexp
    case tag             // entity.name.tag, JSON and YAML keys, markup.heading
    case attribute       // entity.other.attribute-name
    case emphasis        // markup.italic, drawn italic

    /// sRGB hex per theme, from pierre-light.json and pierre-dark.json.
    var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .plain: (0x0a0a0a, 0xfafafa)
        case .comment: (0x737373, 0x737373)
        case .string: (0x199f43, 0x5ecc71)
        case .constant: (0x1ca1c7, 0x68cdf2)
        case .keyword, .emphasis: (0xd32a61, 0xff678d)
        case .storage: (0xa631be, 0xd568ea)
        case .function: (0x693acf, 0x9d6afb)
        case .variable: (0xd47628, 0xffa359)
        case .constantName: (0xd5901c, 0xffab16)
        case .parameter: (0xd5a910, 0xffd452)
        case .parameterPlain: (0x636363, 0xa3a3a3)
        case .operator: (0x08c0ef, 0x08c0ef)
        case .punctuation: (0x636363, 0x636363)
        case .decorator: (0x1a85d4, 0x69b1ff)
        case .escape: (0x16a994, 0x61d5c0)
        case .regex: (0x17a5af, 0x64d1db)
        case .tag: (0xd5512f, 0xff855e)
        case .attribute: (0x18a46c, 0x60d199)
        }
    }

    /// Redesign light (CandyWrapper's own): pierre-light darkened in each hue until it keeps 4.5:1 on a code block
    /// over the art (#f1f1f1). Pierre-light's own reach 2.1 to 4.2 there.
    var redesignLight: UInt32 {
        switch self {
        case .plain: 0x0a0a0a
        case .comment: 0x6c6c6c
        case .string: 0x117d33
        case .constant: 0x117592
        case .keyword, .emphasis: 0xcc285e
        case .storage: 0xa631be
        case .function: 0x693acf
        case .variable: 0xa2591c
        case .constantName: 0x936210
        case .parameter: 0x856806
        case .parameterPlain, .punctuation: 0x636363
        case .operator: 0x037593
        case .decorator: 0x1470b4
        case .escape: 0x0d7a6a
        case .regex: 0x0e7880
        case .tag: 0xbb4628
        case .attribute: 0x0f7c50
        }
    }

    /// The Highlights token type an imported theme's `syntax` names this kind by (6360 vscodeThemeImport.ts `SYNTAX_SCOPES`).
    var syntaxType: String {
        switch self {
        case .plain: "foreground"
        case .comment: "comment"
        case .string: "string"
        case .constant: "number"
        case .keyword: "keyword"
        case .storage: "keyword.declaration"
        case .function, .decorator: "function"
        case .variable: "variable"
        case .constantName: "constant"
        case .parameter, .parameterPlain: "variable.parameter"
        case .operator: "operator"
        case .punctuation: "punctuation"
        case .escape: "string.escape"
        case .regex: "string.regex"
        case .tag: "tag"
        case .attribute: "attribute"
        case .emphasis: "emphasis"
        }
    }

    /// A color that follows the drawing appearance, so one layout serves both themes.
    public var color: NSColor { Self.colors[Int(rawValue)] }

    /// Chat code follows 3824's t3-light palette; other code surfaces keep their own styling.
    var markdownColor: NSColor { Self.markdownColors[Int(rawValue)] }

    private static let markdownColors = allCases.map { makeColor($0, markdown: true) }

    /// readableSyntaxTheme.ts:6-50: preserve hue while meeting 4.5:1 on the darkest light code surface;
    /// numbers, punctuation and decorators have a 6:1 floor to keep their order against the lighter colors.
    private static func readableLight(_ value: UInt32) -> UInt32 {
        var rgb = [Int(value >> 16 & 0xff), Int(value >> 8 & 0xff), Int(value & 0xff)]
        let minimum: Double = [0x1ca1c7, 0x636363, 0x1a85d4].contains(value) ? 6 : 4.5
        func channel(_ c: Int) -> Double {
            let v = Double(c) / 255
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        while 0.74 / (0.2126 * channel(rgb[0]) + 0.7152 * channel(rgb[1]) + 0.0722 * channel(rgb[2]) + 0.05) < minimum {
            rgb = rgb.map { Int(floor(Double($0) * 0.96)) }
        }
        return UInt32(rgb[0] << 16 | rgb[1] << 8 | rgb[2])
    }

    private static let colors = allCases.map { makeColor($0, markdown: false) }

    private static func makeColor(_ kind: Self, markdown: Bool) -> NSColor {
        func c(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
        }
        let light = c(kind.hex.light), dark = c(kind.hex.dark), redesign = c(kind.redesignLight)
        let readable = markdown ? c(readableLight(kind.hex.light)) : light
        let type = kind.syntaxType
        return NSColor(name: nil) { appearance in
            // An imported VS Code theme colors code with its own syntax colors (#46111), everywhere code is colored.
            if let own = ThemeRuntime.syntaxColor(type, dark: appearance.isDark) { return own }
            if appearance.isDark { return dark }
            if ThemeRuntime.isDither(dark: false) { return redesign }
            return markdown && ThreadDesign.uses3814(dark: false) ? readable : light
        }
    }

}

public struct CodeToken: Sendable, Equatable {
    /// UTF-16 range in the code string.
    public var range: NSRange
    public var kind: CodeTokenKind
}

/// A small native tokenizer per language family that approximates T3's Shiki grammars with the
/// pierre themes. Unknown languages render as plain text, as T3 does when a grammar fails to load.
// ponytail: hand-written lexers, not TextMate grammars; context-dependent scopes (TS parameters, Python
// f-string fields, embedded languages) differ from Shiki. Port a TextMate engine if users notice.
public enum CodeHighlighter {
    public static func tokens(_ code: String, language: String) -> [CodeToken] { lex(code, language: language).tokens }

    /// The tokens and how many times a lexer loop failed to advance and the guard in `Lexer.next` skipped a unit.
    /// The fuzz tests require `stalls` to stay 0.
    static func lex(_ code: String, language: String) -> (tokens: [CodeToken], stalls: Int) {
        guard let profile = Profile.named(language.lowercased()) else { return ([], 0) }
        var lexer = Lexer(Array(code.utf16), profile)
        lexer.run()
        return (lexer.tokens, lexer.stalls)
    }

    /// One language id per lexer profile, for the fuzz tests.
    static var profileLanguages: [String] { Profile.table.map { $0.ids[0] } }

    /// The part of a chat code block that gets token colors. Lexing and coloring cost about 0.11 µs per UTF-16 unit in a
    /// release build on an M2 Pro, so a block colored in full on the main thread could hold it for 0.1 s and more.
    // ponytail: blocks over 30,000 UTF-16 units (about 3 ms) color only up to the first line break after that, the rest
    // plain. Color the rest off the main thread and swap it in if users notice long blocks going plain.
    static func highlightedPrefix(_ code: String, limit: Int = 30_000) -> String {
        let units = code.utf16
        guard units.count > limit else { return code }
        var end = units.index(units.startIndex, offsetBy: limit)
        end = units[end...].firstIndex(of: 0x0a) ?? end
        return String(code[..<end])
    }

    /// Whether `language` gets token colors.
    public static func supports(_ language: String) -> Bool { Profile.named(language.lowercased()) != nil }
}

// MARK: - Language profiles

private struct Profile {
    enum Family { case cLike, python, shell, json, yaml, toml, css, markup, diff, sql, markdown }
    var family: Family
    var lineComments: [String] = ["//"]
    var blockComment: (String, String)? = ("/*", "*/")
    var quotes: Set<UInt16> = [0x22, 0x27] // " '
    var keywords: Set<String> = []
    var storage: Set<String> = []
    var constants: Set<String> = ["true", "false", "null"]
    var constantNames: Set<String> = ["this", "self", "super"]
    /// Built-in type names and their color.
    var builtins: [String: CodeTokenKind] = [:]
    /// Color of identifiers that are not keywords, types or calls.
    var identifier: CodeTokenKind = .plain
    /// Color of `=`, `+`, `<` and friends.
    var operators: CodeTokenKind = .operator
    var punctuation: CodeTokenKind = .punctuation
    /// `@name`: decorator color (Python, TS) or keyword (Swift attributes).
    var at: CodeTokenKind? = nil
    var caseInsensitive = false

    /// One row per profile, with every language id that picks it.
    static let table: [(ids: [String], profile: Profile)] = [
        (["ts", "typescript", "tsx", "js", "javascript", "jsx", "mjs", "cjs", "mts", "cts"], .typescript),
        (["swift"], .swift),
        (["rust", "rs"], .rust),
        (["go", "golang"], .go),
        // CUDA `.cu` `.cuh` (highlightingExtensions.ts at 6347, #51146).
        (["java", "kotlin", "kt", "c", "cpp", "c++", "h", "hpp", "cs", "csharp", "dart", "scala", "groovy", "cuda", "cu", "cuh"], .genericC),
        (["python", "py", "python3"], .python),
        (["bash", "sh", "zsh", "shell", "shellscript", "console", "fish"], Profile(family: .shell, lineComments: ["#"], blockComment: nil)),
        (["json", "jsonc", "json5", "jsonl"], Profile(family: .json, constants: ["true", "false"])),
        (["yaml", "yml"], Profile(family: .yaml, lineComments: ["#"], blockComment: nil)),
        (["toml", "ini", "gitignore"], Profile(family: .toml, lineComments: ["#", ";"], blockComment: nil)),
        (["css", "scss", "less"], Profile(family: .css, lineComments: [])),
        (["html", "xml", "svg", "vue", "svelte", "handlebars"], Profile(family: .markup, lineComments: [], blockComment: ("<!--", "-->"))),
        (["diff", "patch"], Profile(family: .diff, lineComments: [], blockComment: nil)),
        (["sql", "postgres", "postgresql", "mysql", "sqlite"], .sql),
        (["markdown", "md", "mdx"], Profile(family: .markdown, lineComments: [], blockComment: nil)),
        // #29261 (composer-code-languages.ts:40-46 at 5258): Verilog `.v` `.vh`, SystemVerilog `.sv` `.svh`, VHDL `.vhd` `.vhdl`.
        (["verilog", "v", "vh", "systemverilog", "system-verilog", "sv", "svh"], .verilog),
        (["vhdl", "vhd"], .vhdl),
    ]
    private static let byID = Dictionary(table.flatMap { row in row.ids.map { ($0, row.profile) } }, uniquingKeysWith: { a, _ in a })

    static func named(_ id: String) -> Profile? { byID[id] }

    static let typescript = Profile(
        family: .cLike, quotes: [0x22, 0x27, 0x60],
        keywords: ["import", "export", "from", "default", "return", "if", "else", "for", "while", "do", "switch", "case", "break",
                   "continue", "throw", "try", "catch", "finally", "await", "yield", "as", "satisfies", "in", "of", "new", "delete",
                   "typeof", "instanceof", "void", "async", "static", "private", "public", "protected", "readonly", "extends",
                   "implements", "declare", "abstract", "override", "keyof", "is"],
        storage: ["const", "let", "var", "function", "class", "interface", "type", "enum", "namespace", "module", "get", "set", "constructor"],
        constants: ["true", "false", "null", "undefined", "NaN", "Infinity"],
        builtins: ["string": .storage, "number": .storage, "boolean": .storage, "any": .storage, "unknown": .storage,
                   "never": .storage, "object": .storage, "bigint": .storage, "symbol": .storage],
        identifier: .variable, at: .decorator)

    static let swift = Profile(
        family: .cLike, quotes: [0x22],
        keywords: ["import", "return", "if", "else", "guard", "for", "while", "repeat", "switch", "case", "default", "break",
                   "continue", "throw", "throws", "rethrows", "try", "catch", "do", "await", "async", "in", "where", "as", "is",
                   "public", "private", "fileprivate", "internal", "open", "final", "static", "override", "mutating", "lazy",
                   "weak", "unowned", "let", "var", "defer", "inout", "some", "any", "nonisolated", "isolated", "convenience", "required"],
        storage: ["func", "class", "struct", "enum", "protocol", "extension", "init", "deinit", "typealias", "actor", "subscript", "associatedtype"],
        constants: ["true", "false", "nil"],
        builtins: ["Int": .constantName, "Double": .constantName, "Float": .constantName, "Bool": .constantName,
                   "String": .constantName, "Character": .constantName, "UInt": .constantName, "Void": .constantName],
        operators: .punctuation, at: .keyword)

    static let rust = Profile(
        family: .cLike, quotes: [0x22],
        keywords: ["use", "pub", "fn", "return", "if", "else", "for", "while", "loop", "match", "break", "continue", "in", "as",
                   "mut", "ref", "move", "dyn", "impl", "where", "crate", "mod", "async", "await", "unsafe", "extern", "const", "static"],
        storage: ["let", "struct", "enum", "trait", "type", "union"],
        constants: ["true", "false"],
        builtins: ["i8": .storage, "i16": .storage, "i32": .storage, "i64": .storage, "i128": .storage, "isize": .storage,
                   "u8": .storage, "u16": .storage, "u32": .storage, "u64": .storage, "u128": .storage, "usize": .storage,
                   "f32": .storage, "f64": .storage, "bool": .storage, "char": .storage, "str": .storage, "self": .constantName,
                   "Self": .storage, "std": .constantName],
        identifier: .variable)

    static let go = Profile(
        family: .cLike, quotes: [0x22, 0x27, 0x60],
        keywords: ["package", "import", "func", "return", "if", "else", "for", "range", "switch", "case", "default", "break",
                   "continue", "go", "defer", "select", "chan", "map", "struct", "interface", "type", "var", "const", "fallthrough", "goto"],
        constants: ["true", "false", "nil", "iota"],
        builtins: ["int": .storage, "int8": .storage, "int16": .storage, "int32": .storage, "int64": .storage, "uint": .storage,
                   "uint8": .storage, "uint16": .storage, "uint32": .storage, "uint64": .storage, "float32": .storage,
                   "float64": .storage, "string": .storage, "bool": .storage, "byte": .storage, "rune": .storage, "error": .storage,
                   "any": .storage],
        identifier: .variable)

    static let genericC = Profile(
        family: .cLike,
        keywords: ["import", "package", "return", "if", "else", "for", "while", "do", "switch", "case", "default", "break",
                   "continue", "throw", "throws", "try", "catch", "finally", "new", "public", "private", "protected", "static",
                   "final", "abstract", "override", "const", "extern", "inline", "virtual", "namespace", "using", "include",
                   "define", "val", "var", "fun", "when", "is", "as", "in", "sealed", "data", "object", "companion"],
        storage: ["class", "struct", "enum", "interface", "typedef", "union", "void", "int", "long", "short", "char", "float",
                  "double", "bool", "boolean", "byte", "auto", "unsigned", "signed"],
        constants: ["true", "false", "null", "nullptr", "NULL"],
        identifier: .variable, at: .decorator)

    static let python = Profile(
        family: .python, lineComments: ["#"], blockComment: nil,
        keywords: ["import", "from", "as", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "is",
                   "try", "except", "finally", "raise", "with", "yield", "await", "async", "pass", "break", "continue",
                   "global", "nonlocal", "del", "assert", "match", "case"],
        storage: ["def", "class", "lambda"],
        constants: ["True", "False", "None"],
        constantNames: ["self", "cls"],
        builtins: ["str": .operator, "int": .operator, "float": .operator, "bool": .operator, "list": .operator,
                   "dict": .operator, "tuple": .operator, "set": .operator, "bytes": .operator, "object": .operator,
                   "print": .function, "len": .function, "range": .function, "open": .function, "isinstance": .function,
                   "enumerate": .function, "zip": .function, "sorted": .function, "super": .function, "type": .function],
        at: .decorator)

    static let sql = Profile(
        family: .sql, lineComments: ["--"],
        keywords: ["select", "from", "where", "and", "or", "not", "as", "group", "by", "order", "having", "limit", "offset",
                   "insert", "into", "values", "update", "set", "delete", "create", "table", "drop", "alter", "add", "join",
                   "left", "right", "inner", "outer", "on", "union", "all", "distinct", "like", "in", "is", "null", "case",
                   "when", "then", "else", "end", "primary", "key", "foreign", "references", "index", "default", "asc", "desc",
                   "with", "returning", "exists", "between", "name"],
        constants: ["true", "false"],
        punctuation: .plain, caseInsensitive: true)

    static let verilog = Profile(
        family: .cLike, quotes: [0x22],
        keywords: ["module", "endmodule", "input", "output", "inout", "begin", "end", "if", "else", "case", "casez", "casex",
                   "endcase", "default", "for", "while", "repeat", "forever", "always", "always_ff", "always_comb", "always_latch",
                   "initial", "assign", "posedge", "negedge", "or", "and", "not", "function", "endfunction", "task", "endtask",
                   "generate", "endgenerate", "genvar", "parameter", "localparam", "package", "endpackage", "import", "interface",
                   "endinterface", "modport", "class", "endclass", "extends", "return", "typedef", "struct", "enum", "union",
                   "packed", "unique", "priority", "automatic", "virtual", "fork", "join", "wait", "disable"],
        storage: ["wire", "reg", "logic", "bit", "byte", "int", "integer", "shortint", "longint", "real", "time", "signed",
                  "unsigned", "tri", "supply0", "supply1", "string", "void"],
        constants: [])

    static let vhdl = Profile(
        family: .cLike, lineComments: ["--"], blockComment: ("/*", "*/"), quotes: [0x22],
        keywords: ["entity", "architecture", "of", "is", "begin", "end", "port", "map", "generic", "in", "out", "inout", "buffer",
                   "signal", "variable", "constant", "process", "if", "then", "elsif", "else", "case", "when", "others", "for",
                   "loop", "while", "generate", "component", "library", "use", "all", "package", "body", "function", "procedure",
                   "return", "type", "subtype", "range", "to", "downto", "and", "or", "not", "xor", "nand", "nor", "after", "wait",
                   "until", "with", "select", "rising_edge", "falling_edge", "array", "record", "null", "open"],
        storage: ["std_logic", "std_logic_vector", "std_ulogic", "std_ulogic_vector", "signed", "unsigned", "integer", "natural",
                  "positive", "boolean", "bit", "bit_vector", "string", "real", "time"],
        constants: ["true", "false"], caseInsensitive: true)
}

// MARK: - Lexer

private struct Lexer {
    let s: [UInt16]
    let p: Profile
    var i = 0
    var tokens: [CodeToken] = []
    /// Iterations the guard in `next` had to advance.
    var stalls = 0
    /// Template literal fields lexed inside fields.
    var depth = 0

    init(_ s: [UInt16], _ p: Profile) { self.s = s; self.p = p }

    mutating func run() {
        switch p.family {
        case .cLike, .python, .sql: code()
        case .shell: shell()
        case .json: json()
        case .yaml, .toml: keyValue()
        case .css: css()
        case .markup: markup()
        case .diff: diff()
        case .markdown: markdown()
        }
    }

    // MARK: Helpers

    /// The head of every lexer loop, `while next(&mark)` with `mark` starting at `i - 1`. An iteration that leaves `i`
    /// where it found it loops forever: json() did that on the "-" in `0-100` and froze the app on launch. This skips
    /// one unit instead and counts it in `stalls`. One compare per iteration.
    mutating func next(_ mark: inout Int) -> Bool {
        if i <= mark { i = mark + 1; stalls += 1 }
        mark = i
        return i < s.count
    }

    func at(_ k: Int = 0) -> UInt16 { i + k < s.count ? s[i + k] : 0 }
    func starts(_ str: String, at pos: Int? = nil) -> Bool {
        let pos = pos ?? i
        var j = pos
        for u in str.utf16 { guard j < s.count, s[j] == u else { return false }; j += 1 }
        return true
    }
    static func isIdentStart(_ c: UInt16) -> Bool { c == 0x5f || c == 0x24 || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c > 0x7f }
    static func isIdent(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 0x30 && c <= 0x39) }
    static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
    static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d }
    static let operatorChars: Set<UInt16> = Set("=+-*/%<>!&|^~?".utf16)
    static let punctuationChars: Set<UInt16> = Set("()[]{},;:.".utf16)
    // Character sets the lexer tests per character. A string literal's `.utf16.contains` walks the literal on every call.
    static let tomlValueEnd: Set<UInt16> = Set(",]}".utf16)
    static let shellRedirectTail: Set<UInt16> = Set("<>&12".utf16)
    static let shellBrackets: Set<UInt16> = Set("<>()[]{}".utf16)
    static let regexPrefix: Set<UInt16> = Set("=(,:[!&|?{};".utf16)
    static let attributeNameEnd: Set<UInt16> = Set("=>/\"'".utf16)
    static let shellSpecialVariable: Set<UInt16> = Set("?#@*!".utf16)
    static let yamlFlowChars: Set<UInt16> = Set("[]{},".utf16)
    static let pythonStringPrefix: Set<UInt16> = Set("fFrRbBuU".utf16)
    static let shellSeparators: Set<UInt16> = Set("|&;".utf16)
    static let shellWordEnd: Set<UInt16> = Set("|&;<>()$\"'".utf16)

    mutating func emit(_ start: Int, _ end: Int, _ kind: CodeTokenKind) {
        guard end > start, kind != .plain else { return }
        if let last = tokens.last, last.kind == kind, last.range.upperBound == start {
            tokens[tokens.count - 1].range.length += end - start
        } else {
            tokens.append(CodeToken(range: NSRange(location: start, length: end - start), kind: kind))
        }
    }
    func word(_ a: Int, _ b: Int) -> String { String(decoding: s[a..<b], as: UTF16.self) }
    mutating func skipToLineEnd() { while i < s.count, s[i] != 0x0a { i += 1 } }
    mutating func identifier() -> (Int, Int) { let a = i; while i < s.count, Self.isIdent(s[i]) { i += 1 }; return (a, i) }

    /// A quoted string from `i`, with escapes, ending at the closing quote or the line end.
    /// Template and f-string fields are left inside the string.
    mutating func string(quote: UInt16, multiline: Bool = false, triple: Bool = false, fields: Bool = false) {
        let a = i
        i += triple ? 3 : 1
        var segment = a
        var mark = i - 1
        while next(&mark) {
            let c = s[i]
            if quote == 0x60, c == 0x24, at(1) == 0x7b { // template literal field: ${ and } as keywords, the expression lexed
                emit(segment, i, .string)
                emit(i, i + 2, .keyword)
                i += 2
                let b = i
                while i < s.count, s[i] != 0x7d { i += 1 }
                // ponytail: fields nested 8 deep are left plain. Without a cap, "`${" repeated with no "}" copied and lexed
                // the rest of the block once per level: quadratic, and one stack frame per level. Lex fields in place if
                // real code ever nests deeper.
                if depth < 8 {
                    var inner = Lexer(Array(s[b..<i]), p)
                    inner.depth = depth + 1
                    inner.code()
                    stalls += inner.stalls
                    for t in inner.tokens { emit(b + t.range.location, b + t.range.upperBound, t.kind) }
                }
                if at() == 0x7d { emit(i, i + 1, .keyword); i += 1 }
                segment = i
                continue
            }
            if fields, c == 0x7b { // f-string field: braces in the placeholder color, the expression plain
                if at(1) == 0x7b { i += 2; continue }
                emit(segment, i, .string)
                emit(i, i + 1, .parameter)
                i += 1
                while i < s.count, s[i] != 0x7d, s[i] != quote, s[i] != 0x0a { i += 1 }
                if at() == 0x7d { emit(i, i + 1, .parameter); i += 1 }
                segment = i
                continue
            }
            if c == 0x5c, i + 1 < s.count { // backslash
                emit(segment, i, .string)
                emit(i, i + 2, .escape)
                i += 2; segment = i
                continue
            }
            if triple ? (c == quote && at(1) == quote && at(2) == quote) : c == quote { i += triple ? 3 : 1; break }
            if c == 0x0a && !multiline && !triple { break }
            i += 1
        }
        emit(segment, i, .string)
    }

    mutating func number() {
        let a = i
        // json() sends a minus sign here. Without consuming it, a "-" not followed by an identifier character, as in
        // `0-100` or `- 1`, never advanced `i`, and json() looped forever on the main thread.
        if at() == 0x2d { i += 1 }
        if at() == 0x30, at(1) == 0x78 || at(1) == 0x58 { i += 2 } // 0x
        while i < s.count, Self.isIdent(s[i]) || s[i] == 0x2e && Self.isDigit(at(1)) { i += 1 }
        emit(a, i, .constant)
    }

    // MARK: C-like, Python, SQL

    mutating func code() {
        var lastWord = ""
        var fString = false
        // Parameter lists of a definition (`def f(`, `function f(`, `func f(`, `fn f(`).
        var paramsPending = false
        var paramDepth = 0
        var genericDepth = 0
        var lastSignificant: UInt16 = 0
        var mark = i - 1
        while next(&mark) {
            let c = s[i]
            if Self.isSpace(c) { i += 1; continue }
            if let comment = p.lineComments.first(where: { starts($0) }) {
                _ = comment
                let a = i; skipToLineEnd(); emit(a, i, .comment); continue
            }
            if let (open, close) = p.blockComment, starts(open) {
                let a = i; i += open.utf16.count
                while i < s.count, !starts(close) { i += 1 }
                i = min(s.count, i + close.utf16.count)
                emit(a, i, .comment); continue
            }
            if p.quotes.contains(c) {
                // Rust lifetimes ('a) are not strings.
                if c == 0x27, p.storage.contains("trait"), !starts("'\\"), at(2) != 0x27 {
                    i += 1; continue
                }
                if p.family == .python, (c == 0x22 || c == 0x27), at(1) == c, at(2) == c {
                    string(quote: c, triple: true, fields: fString); fString = false; lastSignificant = c; continue
                }
                let a = i
                string(quote: c, multiline: c == 0x60, fields: fString); fString = false; lastSignificant = c
                if c == 0x60 { // template literal: the backticks are punctuation
                    replace(a, a + 1, with: .punctuation)
                    if i > a + 1, s[i - 1] == 0x60 { replace(i - 1, i, with: .punctuation) }
                }
                continue
            }
            if Self.isDigit(c) { number(); continue }
            if c == 0x40, let kind = p.at, Self.isIdentStart(at(1)) { // @decorator
                let a = i; i += 1; _ = identifier()
                while at() == 0x2e, Self.isIdentStart(at(1)) { i += 1; _ = identifier() }
                emit(a, i, kind); continue
            }
            if Self.isIdentStart(c) {
                // Python string prefixes: f"...", r'...', b"..."
                if p.family == .python, p.quotes.contains(at(1)), Self.pythonStringPrefix.contains(c) {
                    fString = c == 0x66 || c == 0x46
                    emit(i, i + 1, .storage); i += 1; continue
                }
                let (a, b) = identifier()
                var name = word(a, b)
                if p.caseInsensitive { name = name.lowercased() }
                let next = nextNonSpace()
                let afterDot = a > 0 && s[a - 1] == 0x2e
                let kind: CodeTokenKind
                if !afterDot && p.keywords.contains(name) { kind = .keyword }
                else if !afterDot && p.storage.contains(name) { kind = .storage }
                else if p.constants.contains(name) { kind = .constant }
                else if p.constantNames.contains(name) { kind = .constantName }
                else if let builtin = p.builtins[name] { kind = builtin }
                else if next == 0x28 || (next == 0x21 && p.storage.contains("trait")) { // call, or a Rust macro
                    if next == 0x21 { i += 1 }
                    kind = lastWord == "class" ? .storage : .function
                }
                else if p.family == .sql { kind = .plain }
                else if lastWord == "class" || lastWord == "struct" || lastWord == "interface" || lastWord == "enum" || lastWord == "type"
                            || lastWord == "protocol" || lastWord == "extends" || lastWord == "implements" || lastWord == "trait" { kind = .storage }
                else if let first = name.utf16.first, first >= 0x41, first <= 0x5a, p.family != .python || lastWord != "import" {
                    // Capitalized: a type. All-caps names (JSON, HTTP) read as constants in TS.
                    kind = name.count > 1 && name.uppercased() == name && p.identifier == .variable ? .constantName : .storage
                }
                else if lastWord == "const" { kind = .constantName }
                else if p.family == .python && (lastWord == "def") { kind = .function }
                else if paramDepth == 1, lastSignificant == 0x28 || lastSignificant == 0x2c { kind = p.family == .python ? .parameter : .parameterPlain }
                else { kind = p.identifier }
                if kind == .function, ["def", "function", "func", "fn"].contains(lastWord) { paramsPending = true }
                emit(a, i, kind)
                lastWord = name
                lastSignificant = s[i - 1]
                continue
            }
            if c == 0x2f, p.family == .cLike, p.quotes.contains(0x60), regexAllowed() { regex(); continue }
            if c == 0x3c, i > 0, Self.isIdent(s[i - 1]), Self.isIdentStart(at(1)) || at(1) == 0x5b || at(1) == 0x7b || at(1) == 0x28 {
                genericDepth += 1; emit(i, i + 1, .punctuation); i += 1; lastSignificant = c; continue // a type argument list
            }
            if c == 0x3e, genericDepth > 0, at(1) != 0x3d {
                genericDepth -= 1; emit(i, i + 1, .punctuation); i += 1; lastSignificant = c; continue
            }
            if Self.operatorChars.contains(c) {
                lastSignificant = c
                let a = i
                while i < s.count, Self.operatorChars.contains(s[i]) { i += 1 }
                let op = word(a, i)
                // Arrows and annotations are punctuation in the grammars.
                let plain = op == "->" || op == "=>" && p.family != .cLike || p.family == .python && paramDepth > 0
                emit(a, i, plain ? .punctuation : p.operators)
                continue
            }
            if Self.punctuationChars.contains(c) {
                if c == 0x28 { if paramsPending { paramsPending = false; paramDepth = 1 } else if paramDepth > 0 { paramDepth += 1 } }
                if c == 0x29, paramDepth > 0 { paramDepth -= 1 }
                lastSignificant = c
                emit(i, i + 1, p.punctuation); i += 1; continue
            }
            i += 1
        }
    }

    func nextNonSpace() -> UInt16 {
        var j = i
        while j < s.count, s[j] == 0x20 { j += 1 }
        return j < s.count ? s[j] : 0
    }

    /// A slash starts a regex after an operator, an opening bracket or a comma, never after a value.
    func regexAllowed() -> Bool {
        var j = i - 1
        while j >= 0, Self.isSpace(s[j]) { j -= 1 }
        guard j >= 0 else { return true }
        return Self.regexPrefix.contains(s[j])
    }

    mutating func regex() {
        let a = i
        i += 1
        var inClass = false
        while i < s.count, s[i] != 0x0a {
            // A backslash as the last unit stepped past the end, and the closing token ran outside the text.
            if s[i] == 0x5c { i = min(s.count, i + 2); continue }
            if s[i] == 0x5b { inClass = true } else if s[i] == 0x5d { inClass = false }
            else if s[i] == 0x2f, !inClass { i += 1; break }
            i += 1
        }
        emit(a, a + 1, .string)
        emit(a + 1, max(a + 1, i - 1), .regex)
        emit(max(a + 1, i - 1), i, .string)
        let f = i; while i < s.count, Self.isIdent(s[i]) { i += 1 }
        emit(f, i, .keyword)
    }

    // MARK: Shell

    mutating func shell() {
        var commandPosition = true
        let keywords: Set<String> = ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case",
                                     "esac", "function", "export", "local", "return", "select", "time"]
        var mark = i - 1
        while next(&mark) {
            let c = s[i]
            if c == 0x0a { commandPosition = true; i += 1; continue }
            if Self.isSpace(c) { i += 1; continue }
            if c == 0x23 { let a = i; skipToLineEnd(); emit(a, i, .comment); continue } // #
            if c == 0x22 { shellString(); commandPosition = false; continue }
            if c == 0x27 { string(quote: c, multiline: true); commandPosition = false; continue }
            if c == 0x24 { variable(); commandPosition = false; continue } // $
            if Self.shellSeparators.contains(c) {
                let a = i; while i < s.count, Self.shellSeparators.contains(s[i]) { i += 1 }
                emit(a, i, .punctuation); commandPosition = true; continue
            }
            if Self.shellBrackets.contains(c) || (c == 0x32 && at(1) == 0x3e) {
                if c == 0x5b { commandPosition = false }
                let a = i; i += 1
                while i < s.count, Self.shellRedirectTail.contains(s[i]) { i += 1 }
                emit(a, i, .punctuation); continue
            }
            let a = i
            while i < s.count, !Self.isSpace(s[i]), !Self.shellWordEnd.contains(s[i]) { i += 1 }
            if i == a { i += 1; continue }
            let w = word(a, i)
            if s[a] == 0x3d || w.contains("=") && commandPosition, let eq = s[a..<i].firstIndex(of: 0x3d) { // NAME=value
                // A UTF-16 offset: counting Characters put the colors off by one per combining mark before the "=".
                let n = eq - a
                emit(a, a + n, .variable); emit(a + n, a + n + 1, .operator); emit(a + n + 1, i, .string)
            } else if keywords.contains(w) {
                emit(a, i, .keyword)
                if w == "for" { // the loop variable
                    while i < s.count, s[i] == 0x20 { i += 1 }
                    let v = i; while i < s.count, Self.isIdent(s[i]) { i += 1 }
                    emit(v, i, .variable)
                    continue
                }
                commandPosition = w != "export" && w != "local" && w != "in" ? true : commandPosition
                if w == "export" || w == "local" || w == "for" { commandPosition = true }
                continue
            } else if commandPosition {
                emit(a, i, .function); commandPosition = false
            } else if s[a] == 0x2d { // -flag
                emit(a, i, w.count == 2 && p.family == .shell && previousIsTest(a) ? .operator : .parameter)
            } else {
                emit(a, i, .string)
            }
        }
    }

    func previousIsTest(_ a: Int) -> Bool {
        var j = a - 1
        while j >= 0, s[j] == 0x20 { j -= 1 }
        return j >= 0 && s[j] == 0x5b
    }

    mutating func variable() {
        let a = i
        if at(1) == 0x7b { // ${name}
            emit(i, i + 2, .punctuation); i += 2
            let b = i; while i < s.count, s[i] != 0x7d, s[i] != 0x0a { i += 1 }
            emit(b, i, .variable)
            if at() == 0x7d { emit(i, i + 1, .punctuation); i += 1 }
            return
        }
        i += 1
        while i < s.count, Self.isIdent(s[i]) || Self.shellSpecialVariable.contains(s[i]) && i == a + 1 { i += 1 }
        emit(a, i, .variable)
    }

    mutating func shellString() {
        var segment = i
        i += 1
        var mark = i - 1
        while next(&mark) {
            if s[i] == 0x5c { i += 2; continue }
            if s[i] == 0x22 { i += 1; break }
            if s[i] == 0x24 { emit(segment, i, .string); variable(); segment = i; continue }
            i += 1
        }
        emit(segment, min(i, s.count), .string)
    }

    // MARK: JSON, YAML, TOML

    mutating func json() {
        var mark = i - 1
        while next(&mark) {
            let c = s[i]
            if Self.isSpace(c) { i += 1; continue }
            if starts("//") { let a = i; skipToLineEnd(); emit(a, i, .comment); continue }
            if c == 0x22 {
                let a = i
                string(quote: c)
                if nextNonSpace() == 0x3a { replace(a, i, with: .tag) } // a key
                continue
            }
            if Self.isDigit(c) || c == 0x2d { number(); continue }
            if Self.isIdentStart(c) {
                let (a, b) = identifier()
                let w = word(a, b)
                emit(a, b, w == "null" ? .operator : p.constants.contains(w) ? .constant : .plain)
                continue
            }
            emit(i, i + 1, .punctuation); i += 1
        }
    }

    /// Re-colors a..<b, splitting the tokens it overlaps (a JSON key first lexed as a string, a backtick).
    /// Only rewrites the tokens from the first one ending after `a`: every caller re-colors text it just lexed, so
    /// that is a short tail. Rebuilding the whole array made a JSON block quadratic in its keys, and a large one
    /// held the main thread at 100% on every layout.
    mutating func replace(_ a: Int, _ b: Int, with kind: CodeTokenKind) {
        var k = tokens.count
        while k > 0, tokens[k - 1].range.upperBound > a { k -= 1 }
        // A copy, not a slice: a live slice would make the mutation below copy the whole array again.
        let tail = Array(tokens[k...])
        tokens.removeSubrange(k...)
        var out: [CodeToken] = []
        for t in tail {
            let lo = t.range.location, hi = t.range.upperBound
            if hi <= a || lo >= b { out.append(t); continue }
            if lo < a { out.append(CodeToken(range: NSRange(location: lo, length: a - lo), kind: t.kind)) }
            if hi > b { out.append(CodeToken(range: NSRange(location: b, length: hi - b), kind: t.kind)) }
        }
        if kind != .plain { out.append(CodeToken(range: NSRange(location: a, length: b - a), kind: kind)) }
        tokens.append(contentsOf: out.sorted { $0.range.location < $1.range.location })
    }

    mutating func keyValue() {
        let yaml = p.family == .yaml
        var lineStart = true
        // Whether a "[" or "{" sits between the last line break and `a`. It scanned back to the line start for every
        // scalar, quadratic on one long flow line like `[a, b, c, ...]`. Scalar starts only grow, so this scans
        // forward once per line instead.
        var flowScan = 0, flowOpen = false
        func flowContext(_ a: Int) -> Bool {
            if a < flowScan { flowScan = 0; flowOpen = false }
            while flowScan < a {
                let c = s[flowScan]
                if c == 0x0a { flowOpen = false } else if c == 0x5b || c == 0x7b { flowOpen = true }
                flowScan += 1
            }
            return flowOpen
        }
        var mark = i - 1
        while next(&mark) {
            let c = s[i]
            if c == 0x0a { lineStart = true; i += 1; continue }
            if Self.isSpace(c) { i += 1; continue }
            if p.lineComments.contains(where: { starts($0) }) { let a = i; skipToLineEnd(); emit(a, i, .comment); continue }
            if lineStart, c == 0x5b, !yaml { // [table]
                emit(i, i + 1, .punctuation); i += 1
                let a = i; while i < s.count, s[i] != 0x5d, s[i] != 0x0a { i += 1 }
                var j = a
                for k in a..<i where s[k] == 0x2e { emit(j, k, .function); j = k + 1 }
                emit(j, i, .function)
                if at() == 0x5d { emit(i, i + 1, .punctuation); i += 1 }
                lineStart = false; continue
            }
            if lineStart, c == 0x2d, at(1) == 0x20 { emit(i, i + 1, .punctuation); i += 1; continue } // list dash
            if lineStart {
                // key: value / key = value
                var j = i
                while j < s.count, s[j] != 0x0a, s[j] != (yaml ? 0x3a : 0x3d) { j += 1 }
                if j < s.count, s[j] != 0x0a, yaml ? (j + 1 >= s.count || Self.isSpace(s[j + 1])) : true {
                    var end = j; while end > i, s[end - 1] == 0x20 { end -= 1 }
                    let key = word(i, end)
                    emit(i, end, yaml ? (key == "on" || key == "true" || key == "false" ? .constant : .tag) : .variable)
                    emit(j, j + 1, yaml ? .punctuation : .punctuation)
                    i = j + 1; lineStart = false; continue
                }
                lineStart = false
            }
            if c == 0x22 || c == 0x27 { string(quote: c); continue }
            if Self.yamlFlowChars.contains(c) { emit(i, i + 1, .punctuation); i += 1; continue }
            // A scalar up to the line end, a comma or a bracket.
            let a = i
            while i < s.count, s[i] != 0x0a, !(yaml && Self.yamlFlowChars.contains(s[i]) && flowContext(a)), !(s[i] == 0x23 && i > a && s[i - 1] == 0x20) { i += 1 }
            if !yaml { while i < s.count, s[i] != 0x0a, !Self.tomlValueEnd.contains(s[i]) { i += 1 } }
            var end = i; while end > a, s[end - 1] == 0x20 { end -= 1 }
            let w = word(a, end)
            if ["true", "false", "null", "~"].contains(w) || Double(w) != nil { emit(a, end, .constant) }
            else { emit(a, end, yaml ? .string : .plain) }
        }
    }

    // MARK: CSS

    mutating func css() {
        var depth = 0
        var inValue = false
        // `name:` before the next `;` or `}` inside a rule body (not `a:hover` in a nested selector). Every position
        // inside one run of name characters gets the same answer, so the run is scanned once: `{` and a long run of
        // digits or dashes, which go out one unit at a time, rescanned the rest of the run per unit.
        var runStart = -1, runEnd = -1, runColon = false
        func isDeclarationAhead() -> Bool {
            if i > runStart, i < runEnd { return runColon }
            var j = i
            while j < s.count, Self.isIdent(s[j]) || s[j] == 0x2d { j += 1 }
            runStart = i; runEnd = j
            while j < s.count, s[j] == 0x20 { j += 1 }
            runColon = j < s.count && s[j] == 0x3a
            return j > i && runColon
        }
        var mark = i - 1
        while next(&mark) {
            let c = s[i]
            if Self.isSpace(c) { i += 1; continue }
            if starts("/*") { let a = i; while i < s.count, !starts("*/") { i += 1 }; i = min(s.count, i + 2); emit(a, i, .comment); continue }
            if c == 0x22 || c == 0x27 { string(quote: c); continue }
            if c == 0x7b { depth += 1; inValue = false; emit(i, i + 1, .punctuation); i += 1; continue }
            if c == 0x7d { depth = max(0, depth - 1); inValue = false; emit(i, i + 1, .punctuation); i += 1; continue }
            if c == 0x3b { inValue = false; emit(i, i + 1, .punctuation); i += 1; continue }
            if c == 0x40 { // @media
                emit(i, i + 1, .punctuation); i += 1
                let (a, b) = identifier(); emit(a, b, .keyword); continue
            }
            let declaration = depth > 0 && !inValue && isDeclarationAhead()
            if declaration {
                let a = i; while i < s.count, s[i] != 0x3a { i += 1 }
                emit(a, i, .operator); emit(i, i + 1, .punctuation); i += 1; inValue = true; continue
            }
            if inValue {
                if c == 0x23 { let a = i; i += 1; _ = identifier(); emit(a, i, .parameter); continue } // #hex
                if Self.isDigit(c) || c == 0x2e && Self.isDigit(at(1)) || c == 0x2d && Self.isDigit(at(1)) {
                    let a = i; i += 1
                    while i < s.count, Self.isDigit(s[i]) || s[i] == 0x2e { i += 1 }
                    emit(a, i, .constant)
                    let u = i; while i < s.count, Self.isIdentStart(s[i]) || s[i] == 0x25 { i += 1 }
                    emit(u, i, .tag); continue
                }
                if c == 0x21 { let a = i; i += 1; _ = identifier(); emit(a, i, .keyword); continue } // !important
                if c == 0x2d, at(1) == 0x2d { let a = i; while i < s.count, Self.isIdent(s[i]) || s[i] == 0x2d { i += 1 }; emit(a, i, .variable); continue }
                if Self.isIdentStart(c) {
                    let a = i; while i < s.count, Self.isIdent(s[i]) || s[i] == 0x2d { i += 1 }
                    emit(a, i, at() == 0x28 ? .function : .parameter); continue
                }
                emit(i, i + 1, .punctuation); i += 1; continue
            }
            // Selectors.
            if c == 0x2e || c == 0x23 || c == 0x3a { // .class #id :pseudo
                let kind: CodeTokenKind = c == 0x2e ? .attribute : c == 0x23 ? .function : .operator
                emit(i, i + 1, .punctuation); i += 1
                if c == 0x3a, at() == 0x3a { emit(i, i + 1, .punctuation); i += 1 }
                let a = i; while i < s.count, Self.isIdent(s[i]) || s[i] == 0x2d { i += 1 }
                emit(a, i, kind); continue
            }
            if Self.isIdentStart(c) { let a = i; while i < s.count, Self.isIdent(s[i]) || s[i] == 0x2d { i += 1 }; emit(a, i, .tag); continue }
            emit(i, i + 1, .punctuation); i += 1
        }
    }

    // MARK: HTML and XML

    mutating func markup() {
        var mark = i - 1
        while next(&mark) {
            if starts("<!--") {
                let a = i; while i < s.count, !starts("-->") { i += 1 }; i = min(s.count, i + 3); emit(a, i, .comment); continue
            }
            if s[i] == 0x3c, at(1) == 0x2f || at(1) == 0x21 || Self.isIdentStart(at(1)) {
                let a = i; i += at(1) == 0x2f || at(1) == 0x21 ? 2 : 1
                emit(a, i, .punctuation)
                let n = i; while i < s.count, Self.isIdent(s[i]) || s[i] == 0x2d || s[i] == 0x3a { i += 1 }
                emit(n, i, .tag)
                var attributeMark = i - 1
                while next(&attributeMark), s[i] != 0x3e {
                    if Self.isSpace(s[i]) { i += 1; continue }
                    if s[i] == 0x22 || s[i] == 0x27 { string(quote: s[i], multiline: true); continue }
                    if s[i] == 0x3d || s[i] == 0x2f { emit(i, i + 1, .punctuation); i += 1; continue }
                    let b = i; while i < s.count, !Self.isSpace(s[i]), !Self.attributeNameEnd.contains(s[i]) { i += 1 }
                    if i == b { i += 1 }
                    emit(b, i, .attribute)
                }
                if i < s.count { emit(i, i + 1, .punctuation); i += 1 }
                continue
            }
            if s[i] == 0x26 { // &amp;
                let a = i; i += 1
                emit(a, i, .punctuation)
                let b = i; while i < s.count, Self.isIdent(s[i]) || s[i] == 0x23 { i += 1 }
                emit(b, i, .tag)
                if at() == 0x3b { emit(i, i + 1, .punctuation); i += 1 }
                continue
            }
            i += 1
        }
    }

    // MARK: Diff and Markdown

    mutating func diff() {
        var mark = i - 1
        while next(&mark) {
            let a = i
            skipToLineEnd()
            // UTF-16 prefixes, not String ones: a combining mark after "+" made a different Character, and finding the
            // second "@@" in a String force-unwrapped an index conversion.
            if starts("+++", at: a) || starts("---", at: a) { emit(a, i, .function) }
            else if starts("@@", at: a) {
                emit(a, a + 2, .punctuation)
                var j = a + 2
                while j + 1 < i, !starts("@@", at: j) { j += 1 }
                if j + 1 < i { emit(j, j + 2, .punctuation) }
            }
            else if a < i, s[a] == 0x2b { emit(a, a + 1, .punctuation); emit(a + 1, i, .string) }
            else if a < i, s[a] == 0x2d { emit(a, a + 1, .punctuation); emit(a + 1, i, .tag) }
            i += 1
        }
    }

    mutating func markdown() {
        var inFence = false
        var mark = i - 1
        while next(&mark) {
            let a = i
            skipToLineEnd()
            let line = word(a, i)
            let trimmed = line.drop(while: { $0 == " " })
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle(); emit(a, i, .punctuation); i += 1; continue }
            if inFence { emit(a, i, .string); i += 1; continue }
            if trimmed.hasPrefix("#") { emit(a, i, .tag); i += 1; continue }
            if trimmed.hasPrefix(">") { emit(a, a + 1, .punctuation); emit(a + 1, i, .comment); i += 1; continue }
            var j = a
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                j = a + line.utf16.count - trimmed.utf16.count
                emit(j, j + 1, .tag); j += 1
            }
            inline(from: j, to: i)
            i += 1
        }
    }

    mutating func inline(from start: Int, to end: Int) {
        var k = start
        // The last answer per needle: the first match at or after `from`, or nil for none before `end`. Every `[`
        // on a line with no `](` scanned to the line end, quadratic on a long line; later searches start further
        // right, so a remembered answer covers them until they pass it.
        var found: [String: (from: Int, at: Int?)] = [:]
        func find(_ str: String, from: Int) -> Int? {
            if let hit = found[str], from >= hit.from, hit.at.map({ from <= $0 }) ?? true { return hit.at }
            var j = from
            while j < end, !starts(str, at: j) { j += 1 }
            let at: Int? = j < end ? j : nil
            found[str] = (from, at)
            return at
        }
        while k < end {
            if starts("**", at: k), let close = find("**", from: k + 2) { emit(k, close + 2, .parameter); k = close + 2; continue }
            if s[k] == 0x2a || s[k] == 0x5f, k + 1 < end, !Self.isSpace(s[k + 1]), let close = find(String(UnicodeScalar(UInt8(s[k]))), from: k + 1) {
                emit(k, close + 1, .emphasis); k = close + 1; continue
            }
            if s[k] == 0x60, let close = find("`", from: k + 1) {
                emit(k, k + 1, .punctuation); emit(k + 1, close, .string); emit(close, close + 1, .punctuation); k = close + 1; continue
            }
            if s[k] == 0x5b, let close = find("](", from: k + 1), let paren = find(")", from: close + 2) {
                emit(k, k + 1, .punctuation); emit(k + 1, close, .function); emit(close, close + 1, .punctuation)
                emit(close + 1, close + 2, .tag); emit(close + 2, paren, .keyword); emit(paren, paren + 1, .tag)
                k = paren + 1; continue
            }
            k += 1
        }
    }
}
