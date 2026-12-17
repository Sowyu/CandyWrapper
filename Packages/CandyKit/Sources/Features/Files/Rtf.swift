import Foundation

/// The pages a document preview shows (`OfficeWorkerResult` "document", 6360 officePreviewProtocol.ts): each page's
/// HTML goes through `DocumentHTML.sanitize` in the frame.
struct DocumentPages: Sendable, Equatable {
    enum Navigation: Sendable { case page, slide }
    var navigation: Navigation
    var pages: [(title: String?, html: String)]

    static func == (a: Self, b: Self) -> Bool {
        a.navigation == b.navigation && a.pages.count == b.pages.count
            && zip(a.pages, b.pages).allSatisfy { $0.title == $1.title && $0.html == $1.html }
    }
}

/// `openRtf` (6360 apps/web/src/components/files/extendedDocumentPreview.ts:816-1287): T3's own RTF reader. It keeps
/// text, bold, italic, underline, strike, super and subscript, line breaks, table rows as tab-separated lines,
/// footnotes after the page, text boxes, MACROBUTTON placeholders and list bullets, and splits pages at `\page` and
/// `\pagebb`. The scan is linear and keeps its group stack in an array, at most 100 deep.
enum Rtf {
    enum Failure: Error, Equatable {
        case invalid, tooManyPages, tooMuchContent, tooDeep, damaged, byteEscape, binaryData, codePage

        /// previewFailureMessages.ts at 6360.
        var message: String {
            switch self {
            case .invalid: "This is not a valid rich text document."
            case .tooManyPages: "Rich text preview limited to 500 pages."
            case .tooMuchContent: "This rich text document has too much content to preview."
            case .tooDeep: "This rich text document is nested too deeply."
            case .damaged: "This rich text document is damaged."
            case .byteEscape: "Invalid rich text byte escape."
            case .binaryData: "Invalid rich text binary data."
            case .codePage: "This rich text code page is not supported."
            }
        }
    }

    /// `officePreviewDownloadLimit("rtf")`.
    static let maxBytes = 8 * 1024 * 1024
    private static let maxContent = 8 * 1024 * 1024

    /// A text decoder. Mac Cyrillic is told apart because Microsoft's CP10007 differs from it at three bytes.
    struct Codec: Equatable {
        let encoding: String.Encoding
        var macCyrillic: Bool { encoding == Self.cf(CFStringEncoding(CFStringEncodings.macCyrillic.rawValue)).encoding }

        static func cf(_ value: CFStringEncoding) -> Codec { Codec(encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(value))) }
        static func windows(_ page: UInt32) -> Codec { cf(CFStringConvertWindowsCodepageToEncoding(page)) }
        static func iana(_ name: String) -> Codec { cf(CFStringConvertIANACharSetNameToEncoding(name as CFString)) }
        static let utf8 = Codec(encoding: .utf8)
        static let windows1252 = windows(1252)
        static let mac = Codec(encoding: .macOSRoman)
        static let macCyrillicCodec = cf(CFStringEncoding(CFStringEncodings.macCyrillic.rawValue))

        /// `TextDecoder.decode` with `ignoreBOM`: a malformed byte reads as U+FFFD, a UTF-8 U+FEFF stays.
        func decode(_ bytes: ArraySlice<UInt8>) -> String {
            if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
            if let text = String(bytes: bytes, encoding: encoding) { return text }
            // ponytail: byte by byte after a malformed sequence, so a multibyte code page loses the run's pairs; decode
            // up to the bad byte if real files hit it.
            return bytes.map { byte in
                String(bytes: [byte], encoding: encoding) ?? (self == .windows1252 ? String(UnicodeScalar(byte)) : "\u{FFFD}")
            }.joined()
        }
    }

    /// `rtfCodePageLabel`, limited to the labels a browser's TextDecoder knows.
    static func codePage(_ page: Int) -> Codec? {
        switch page {
        case 0, 28591: .windows1252
        case 65001: .utf8
        case 866, 932, 936, 949, 950, 874: .windows(UInt32(page))
        case 10000: .mac
        case 10007: .macCyrillicCodec
        case 20866: .iana("koi8-r")
        case 21866: .iana("koi8-u")
        case 28599: .windows(1254)
        case 28592...28598, 28603, 28605: .iana("iso-8859-\(page - 28590)")
        case 54936: .cf(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        case 1250...1258: .windows(UInt32(page))
        default: nil
        }
    }

    /// `\fcharset` labels.
    static func charset(_ value: Int) -> Codec? {
        switch value {
        case 0: .windows1252
        case 77: .mac
        case 89: .macCyrillicCodec
        case 128: .windows(932)
        case 129: .windows(949)
        case 134: .windows(936)
        case 136: .windows(950)
        case 161: .windows(1253)
        case 162: .windows(1254)
        case 163: .windows(1258)
        case 177: .windows(1255)
        case 178: .windows(1256)
        case 186: .windows(1257)
        case 204: .windows(1251)
        case 222: .windows(874)
        case 238: .windows(1250)
        case 255: .windows(866)
        default: nil
        }
    }

    /// Characters RTF writes as control symbols (`\~`) and control words (`\emspace`).
    static let characters: [String: String] = [
        "~": "\u{a0}", "_": "\u{2011}", "-": "\u{ad}", "tab": "\t", "endash": "–", "emdash": "\u{2014}", "bullet": "•",
        "lquote": "‘", "rquote": "’", "ldblquote": "“", "rdblquote": "”", "enspace": "\u{2002}", "emspace": "\u{2003}",
        "qmspace": "\u{2005}", "zwbo": "\u{200b}", "zwnbo": "\u{2060}", "zwnj": "\u{200c}", "zwj": "\u{200d}",
        "ltrmark": "\u{200e}", "rtlmark": "\u{200f}",
    ]
    /// LibreOffice's and Word's Symbol and Wingdings list bullets, which no system font draws.
    static let listBullets: [Int: String] = [0xf0b7: "\u{2022}", 0xf0a7: "\u{25aa}"]
    static let underlineWords: Set<String> = [
        "ul", "uld", "uldash", "uldashd", "uldashdd", "uldb", "ulhair", "ulhwave", "ulldash", "ulth", "ulthd", "ulthdash",
        "ulthdashd", "ulthdashdd", "ulthldash", "ululdbwave", "ulw", "ulwave",
    ]
    static let skippedDestinations: Set<String> = [
        "colortbl", "stylesheet", "info", "pict", "object", "sp", "shprslt", "nonesttables", "header", "headerl", "headerr",
        "headerf", "footer", "footerl", "footerr", "footerf", "filetbl", "datastore", "themedata",
    ]

    private struct State {
        var skip = false, nestedTableProperties = false, deleted = false, hiddenText = false, inTable = false
        var pageBreakBefore = false, strong = false, italic = false, underline = false, strike = false
        var script: String?
        var uc = 1, font = 0
        var fontTable = false, fontFile = false, listText = false
        var decoder = Codec.windows1252
    }

    static func open(_ data: Data) throws(Failure) -> DocumentPages {
        let s = [UInt8](data)
        let n = s.count
        guard s.starts(with: Array(#"{\rtf"#.utf8)) else { throw .invalid }
        var state = State()
        var fontCharsets: [Int: Codec] = [:], fontCodePages: [Int: Codec] = [:]
        var symbolFonts = Set<Int>()
        var defaultFont = 0
        var stack: [State] = []
        var html: [UInt16] = [], run: [UInt16] = [], notes: [UInt16] = [], noteParent: [UInt16] = []
        var pages: [(title: String?, html: String)] = []
        var completedLength = 0, noteCount = 0, nestedRowEnd = -1, fallback = 0
        var noteDepth: Int?
        var paragraphStarted = false
        var encoded: [UInt8] = []
        let br = Array("<br>".utf16)
        func u(_ text: String) -> [UInt16] { Array(text.utf16) }

        func finishPage() throws(Failure) {
            guard pages.count < 500 else { throw .tooManyPages }
            let page = u("<p data-rtf-whitespace>") + html + u("</p>") + (notes.isEmpty ? [] : u("<hr>") + notes)
            pages.append((nil, String(decoding: page, as: UTF16.self)))
            completedLength += html.count
            html = []; notes = []
            nestedRowEnd = -1
        }
        func startParagraph() throws(Failure) {
            guard !paragraphStarted, noteDepth == nil else { return }
            paragraphStarted = true
            if !html.isEmpty, state.pageBreakBefore { try finishPage() }
        }
        func endParagraph() { if noteDepth == nil { paragraphStarted = false } }
        func hidden() -> Bool { state.skip || state.deleted || state.hiddenText }
        // A table cell's lines share its column, so the row stays on one line.
        func lineBreak() -> [UInt16] { state.inTable ? [32] : br }
        func escaped(_ text: String) -> [UInt16] {
            var out: [UInt16] = []
            out.reserveCapacity(text.utf16.count)
            for c in text.utf16 {
                switch c {
                case 38: out += u("&amp;")
                case 60: out += u("&lt;")
                case 62: out += u("&gt;")
                case 34: out += u("&quot;")
                default: out.append(c)
                }
            }
            return out
        }
        func decodeBytes() {
            guard !encoded.isEmpty else { return }
            let decoder = fontCodePages[state.font] ?? fontCharsets[state.font] ?? state.decoder
            var text = decoder.decode(encoded[...])
            // Microsoft CP10007 and the browser's Mac Cyrillic decoder differ at three byte values.
            if decoder.macCyrillic {
                text = text.replacingOccurrences(of: "Ґ", with: "¢").replacingOccurrences(of: "ґ", with: "∂")
                    .replacingOccurrences(of: "€", with: "¤")
            }
            run += escaped(text)
            encoded.removeAll(keepingCapacity: true)
        }
        func flush() throws(Failure) {
            decodeBytes()
            guard completedLength + html.count + run.count <= maxContent else { throw .tooMuchContent }
            guard !run.isEmpty else { return }
            var span = run
            func wrap(_ tag: String) { span = u("<\(tag)>") + span + u("</\(tag)>") }
            if state.strong { wrap("strong") }
            if state.italic { wrap("em") }
            if state.underline { wrap("u") }
            if state.strike { wrap("s") }
            if let script = state.script { wrap(script) }
            html += span
            run = []
        }
        func emit(_ value: String, skip: Bool? = nil) throws(Failure) {
            if fallback > 0 { fallback -= 1; return }
            if skip ?? hidden() { return }
            try startParagraph()
            decodeBytes()
            run += escaped(value)
            guard completedLength + html.count + run.count <= maxContent else { throw .tooMuchContent }
        }
        func emitByte(_ value: UInt8) throws(Failure) {
            if state.listText, symbolFonts.contains(state.font), let bullet = listBullets[0xf000 + Int(value)] { try emit(bullet) }
            else if fallback > 0 { fallback -= 1 }
            else if !hidden() {
                try startParagraph()
                encoded.append(value)
            }
        }
        func at(_ i: Int) -> UInt8? { i < n ? s[i] : nil }
        func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        func skipLineBreaks(_ i: inout Int) { while let c = at(i), c == 13 || c == 10 { i += 1 } }
        func word(_ text: String, at i: Int) -> Bool {
            let w = Array(text.utf8)
            guard i + w.count <= n, Array(s[i..<(i + w.count)]) == w else { return false }
            return !(at(i + w.count).map(isLetter) ?? false)
        }
        /// `[\r\n]*\\\*[\r\n]*\\nesttableprops(?![A-Za-z])` at i.
        func nestedTablePropertiesHeader(_ start: Int) -> Bool {
            var i = start
            skipLineBreaks(&i)
            guard at(i) == 92, at(i + 1) == 42 else { return false }
            i += 2
            skipLineBreaks(&i)
            guard at(i) == 92 else { return false }
            return word("nesttableprops", at: i + 1)
        }
        /// `\*[\r\n]*\\(?:shpinst|footnote)(?![A-Za-z])` at i, which holds the `*`.
        func keptOptionalDestination(_ start: Int) -> Bool {
            var i = start + 1
            skipLineBreaks(&i)
            guard at(i) == 92 else { return false }
            return word("shpinst", at: i + 1) || word("footnote", at: i + 1)
        }
        /// A control word's number, saturated so a long run of digits can't overflow.
        func number(_ i: inout Int) -> Int? {
            let negative = at(i) == 45
            let start = negative ? i + 1 : i
            guard let c = at(start), isDigit(c) else { return nil }
            var j = start, value = 0
            while let d = at(j), isDigit(d) {
                if value < 1 << 53 { value = value * 10 + Int(d - 48) }
                j += 1
            }
            i = j
            return negative ? -value : value
        }
        /// `\upr` pairs an ANSI group with a `{\*\ud}` Unicode group: where the Unicode text starts, or nil.
        func unicodeBody(_ start: Int) -> Int? {
            var i = start, depth = 0
            while i < n {
                let c = s[i]
                // Like a global regex, the scan steps over text to the next brace or backslash.
                if c != 123, c != 125, c != 92 { i += 1; continue }
                if depth == 0, c != 123 { return nil }
                if c == 123 { depth += 1; i += 1 }
                else if c == 125 {
                    i += 1
                    guard depth > 0 else { return nil }
                    depth -= 1
                    if depth == 0 {
                        // `[\r\n]*\{[\r\n]*\\\*[\r\n]*\\ud(?![A-Za-z]|-?\d) ?`
                        var j = i
                        skipLineBreaks(&j)
                        guard at(j) == 123 else { return nil }
                        j += 1; skipLineBreaks(&j)
                        guard at(j) == 92, at(j + 1) == 42 else { return nil }
                        j += 2; skipLineBreaks(&j)
                        guard at(j) == 92, at(j + 1) == 117, at(j + 2) == 100 else { return nil }
                        j += 3
                        if let c = at(j), isLetter(c) || isDigit(c) { return nil }
                        if at(j) == 45, let d = at(j + 1), isDigit(d) { return nil }
                        if at(j) == 32 { j += 1 }
                        return j
                    }
                } else if c == 92 {
                    // `\bin(\d+) ?` skips its data; any other escape takes one character.
                    if at(i + 1) == 98, at(i + 2) == 105, at(i + 3) == 110, let d = at(i + 4), isDigit(d) {
                        var j = i + 4
                        let count = number(&j) ?? 0
                        if at(j) == 32 { j += 1 }
                        guard count <= n - j else { return nil }
                        i = j + count
                    } else {
                        guard i + 1 < n else { return nil }
                        i += 2
                    }
                }
            }
            return nil
        }
        /// `^ *MACROBUTTON +[^\s\\{}]+ [ \r\n]*(?![ \r\n])(?=(?:[^\\{}]|\\[^])*\}\})` over the next 4,096 bytes: the
        /// header's length, or nil.
        func macroButtonHeader(_ start: Int) -> Int? {
            let end = min(n, start + 4096)
            func isSpace(_ c: UInt8) -> Bool { c == 32 || (c >= 9 && c <= 13) || c == 0xa0 }
            var i = start
            while i < end, s[i] == 32 { i += 1 }
            let name = Array("MACROBUTTON".utf8)
            guard i + name.count <= end, Array(s[i..<(i + name.count)]) == name else { return nil }
            i += name.count
            guard i < end, s[i] == 32 else { return nil }
            while i < end, s[i] == 32 { i += 1 }
            let macro = i
            while i < end, !isSpace(s[i]), s[i] != 92, s[i] != 123, s[i] != 125 { i += 1 }
            guard i > macro, i < end, s[i] == 32 else { return nil }
            i += 1
            while i < end, s[i] == 32 || s[i] == 13 || s[i] == 10 { i += 1 }
            var j = i
            while j < end {
                let c = s[j]
                if c == 125 { return j + 1 < end && s[j + 1] == 125 ? i - start : nil }
                if c == 123 { return nil }
                if c == 92 { guard j + 1 < end else { return nil }; j += 2 } else { j += 1 }
            }
            return nil
        }
        func enterGroup() throws(Failure) {
            guard stack.count <= 100 else { throw .tooDeep }
            stack.append(state)
        }

        var i = 0
        while i < n {
            let char = s[i]
            i += 1
            if char == 123 {
                try flush()
                fallback = 0
                try enterGroup()
                // Only this destination's own row marker can render while its contents are skipped.
                state.nestedTableProperties = !state.skip && nestedTablePropertiesHeader(i)
            } else if char == 125 {
                try flush()
                fallback = 0
                if noteDepth == stack.count {
                    notes += u("<p data-rtf-whitespace>") + html + u("</p>")
                    completedLength += html.count
                    html = noteParent
                    noteDepth = nil
                }
                guard let parent = stack.popLast() else { throw .damaged }
                state = parent
            } else if char == 92 {
                let next = at(i)
                if next == 39 /* ' */ {
                    func hex(_ c: UInt8?) -> UInt8? {
                        guard let c else { return nil }
                        switch c {
                        case 48...57: return c - 48
                        case 65...70: return c - 55
                        case 97...102: return c - 87
                        default: return nil
                        }
                    }
                    guard let high = hex(at(i + 1)), let low = hex(at(i + 2)) else { throw .byteEscape }
                    i += 3
                    try emitByte(high << 4 | low)
                    continue
                }
                // \u, \uc and skipped fallbacks change no formatting, so a character written as two \u words stays in
                // one run: `/^uc?-?\d/`.
                var unicodeWord = false
                if next == 117 {
                    var j = i + 1
                    if at(j) == 99 { j += 1 }
                    if at(j) == 45 { j += 1 }
                    unicodeWord = at(j).map(isDigit) ?? false
                }
                if fallback == 0, !unicodeWord { try flush() }
                if next == 92 || next == 123 || next == 125 {
                    i += 1
                    try emit(String(UnicodeScalar(next!)))
                    continue
                }
                if next == 42 /* * */ {
                    // Shape instructions are an optional destination, but a text box keeps its text there.
                    if !keptOptionalDestination(i) { state.skip = true }
                    i += 1
                    continue
                }
                guard let first = next, isLetter(first) else {
                    if let next, let character = characters[String(UnicodeScalar(next))] { try emit(character) }
                    // A backslash before a line break is \par; TextEdit ends paragraphs this way.
                    else if next == 10 || next == 13 {
                        if fallback > 0 { fallback -= 1 }
                        else if !hidden() {
                            try startParagraph()
                            html += lineBreak()
                            endParagraph()
                        }
                    }
                    i += 1
                    continue
                }
                var j = i
                while let c = at(j), isLetter(c) { j += 1 }
                let word = String(decoding: s[i..<j], as: UTF8.self)
                let parsed = number(&j)
                if at(j) == 32 { j += 1 }
                i = j
                let arg = parsed ?? 1
                if word == "bin" {
                    guard arg >= 0, arg <= n - i else { throw .binaryData }
                    i += arg
                }
                if fallback > 0 { fallback -= 1; continue }
                switch word {
                case "fonttbl":
                    state.fontTable = true
                    state.skip = true
                case "deff":
                    defaultFont = arg
                    state.font = arg
                case "f":
                    state.font = arg
                    if state.fontTable {
                        fontCharsets[arg] = nil
                        fontCodePages[arg] = nil
                        symbolFonts.remove(arg)
                    }
                case "fcharset" where state.fontTable:
                    if let codec = charset(arg) { fontCharsets[state.font] = codec }
                    else if arg == 1 { fontCharsets[state.font] = nil }
                    else if arg == 2 { symbolFonts.insert(state.font) }
                case "fontfile":
                    state.fontFile = true
                case "upr":
                    // Skip the ANSI group and enter the Unicode group as if its header were read.
                    if let body = unicodeBody(i) {
                        try enterGroup()
                        i = body
                    }
                case "cpg" where state.fontTable && !state.fontFile:
                    // An unknown font code page leaves the font on its \fcharset.
                    if let codec = codePage(arg) { fontCodePages[state.font] = codec }
                case "fldinst":
                    state.skip = true
                    // LibreOffice saves a placeholder as a MACROBUTTON field with no result; Word and LibreOffice show its text.
                    if let header = macroButtonHeader(i), let field = stack.last, !field.skip, !field.deleted, !field.hiddenText {
                        try startParagraph()
                        decodeBytes()
                        state.skip = false
                        i += header
                    }
                case _ where skippedDestinations.contains(word):
                    state.skip = true
                case "mac":
                    state.decoder = .mac
                case "ansicpg":
                    guard let codec = codePage(arg) else { throw .codePage }
                    state.decoder = codec
                case "b": state.strong = arg != 0
                case "i": state.italic = arg != 0
                case _ where underlineWords.contains(word): state.underline = arg != 0
                case "ulnone": state.underline = false
                case "strike", "striked": state.strike = arg != 0
                case "super": state.script = "sup"
                case "sub": state.script = "sub"
                case "nosupersub": state.script = nil
                // \up and \dn raise or lower by half-points; LibreOffice writes them for x² and H₂O.
                case "up", "dn": state.script = arg == 0 ? nil : word == "up" ? "sup" : "sub"
                case "deleted": state.deleted = arg != 0
                case "v": state.hiddenText = arg != 0
                // \intbl is a paragraph property, so it lasts until \pard resets the paragraph.
                case "intbl", "pard":
                    state.inTable = word == "intbl"
                    if word == "pard" { state.pageBreakBefore = false }
                case "plain":
                    state.deleted = false; state.hiddenText = false; state.strong = false; state.italic = false
                    state.underline = false; state.strike = false; state.script = nil; state.font = defaultFont
                case "uc": state.uc = max(0, arg)
                // WordPad and older Word versions write list markers as \pntext.
                case "listtext", "pntext": state.listText = true
                case "u":
                    fallback = 0
                    let code = (arg < 0 ? arg + 65536 : arg) & 0xffff
                    // Chromium does not break lines at Unicode line and paragraph separators.
                    if code != 0x2028, code != 0x2029 {
                        if state.listText, let bullet = listBullets[code] { try emit(bullet) }
                        else if fallback > 0 { fallback -= 1 }
                        else if !hidden() {
                            // A lone surrogate joins its pair in the run, as String.fromCharCode does.
                            try startParagraph()
                            decodeBytes()
                            if let scalar = UnicodeScalar(UInt32(code)) { run += escaped(String(scalar)) } else { run.append(UInt16(code)) }
                            guard completedLength + html.count + run.count <= maxContent else { throw .tooMuchContent }
                        }
                    } else if !hidden() {
                        try flush()
                        try startParagraph()
                        html += lineBreak()
                        if arg == 0x2029 { endParagraph() }
                    }
                    fallback = state.uc
                case "footnote":
                    if hidden() || noteDepth != nil { state.skip = true }
                    else {
                        noteDepth = stack.count
                        noteParent = html
                        html = []
                        state.inTable = false
                    }
                case "chftn" where !hidden():
                    try startParagraph()
                    if noteDepth == nil { noteCount += 1 }
                    html += u("<sup>\(noteCount)</sup>")
                case "page" where !hidden() && noteDepth == nil:
                    try finishPage()
                // \pagebb starts the paragraph on a new page when its first output arrives, so a group that closes first
                // leaves the page alone; inside a footnote html holds the note, not the page.
                case "pagebb" where noteDepth == nil:
                    state.pageBreakBefore = arg != 0
                case "cell", "nestcell":
                    try emit("\t", skip: state.skip)
                case "nestrow" where !state.skip || state.nestedTableProperties:
                    html += br
                    nestedRowEnd = html.count
                case "row" where !state.skip:
                    // A cell holding only a nested table ends after the nested row's break; skip its empty line.
                    if nestedRowEnd >= 0, nestedRowEnd <= html.count, html[nestedRowEnd...].allSatisfy({ $0 == 9 }) {
                        html.removeSubrange(nestedRowEnd...)
                    } else {
                        html += br
                    }
                    nestedRowEnd = -1
                    endParagraph()
                case "par" where !hidden(), "line" where !hidden():
                    try startParagraph()
                    html += lineBreak()
                    if word == "par" { endParagraph() }
                // Writers usually end the paragraph before these breaks; a second break would add a blank line. A
                // footnote has no page of its own, so its \page is one of these breaks.
                case "sect" where !hidden(), "column" where !hidden(), "page" where !hidden():
                    if !html.isEmpty, !html.ends(with: br) { html += br }
                    endParagraph()
                default:
                    if let character = characters[word] { try emit(character) }
                }
            } else if char != 13, char != 10 {
                try emitByte(char)
            }
        }
        guard stack.isEmpty else { throw .damaged }
        try flush()
        if !html.isEmpty || !notes.isEmpty || pages.isEmpty { try finishPage() }
        return DocumentPages(navigation: .page, pages: pages)
    }
}

private extension Array where Element: Equatable {
    func ends(with suffix: [Element]) -> Bool { count >= suffix.count && Array(self[(count - suffix.count)...]) == suffix }
}
