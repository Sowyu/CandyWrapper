import Foundation
import T3Protocol
import T3Store

/// Port of T3's shared palette ranking, packages/shared/src/paletteSearch.ts at Nightly 6347. Text works in UTF-16
/// units like the JavaScript, so ranges index `NSString` offsets, and a JavaScript one-character string is a
/// `Unicode.Scalar?` whose nil stands for "" or for half of a surrogate pair, which no class below matches.
public enum PaletteScoring {
    /// Half-open UTF-16 range.
    public struct SearchRange: Equatable, Hashable, Sendable {
        public var start: Int
        public var end: Int
        public init(start: Int, end: Int) { self.start = start; self.end = end }
    }

    typealias Units = [UInt16]

    // MARK: Characters (paletteSearch.ts:8-224)

    static func isLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }
    static func isDigit(_ s: Unicode.Scalar) -> Bool {
        if s.value < 0x80 { return s.value >= 0x30 && s.value <= 0x39 }
        switch s.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }
    /// `ALPHANUMERIC`, `[\p{L}\p{N}]`.
    static func isAlnum(_ s: Unicode.Scalar) -> Bool {
        if s.value < 0x80 { return (s.value >= 0x30 && s.value <= 0x39) || ((s.value | 0x20) >= 0x61 && (s.value | 0x20) <= 0x7A) }
        return isLetter(s) || isDigit(s)
    }
    static func isLower(_ s: Unicode.Scalar) -> Bool { s.properties.generalCategory == .lowercaseLetter }
    static func isUpper(_ s: Unicode.Scalar) -> Bool { s.properties.generalCategory == .uppercaseLetter }
    static func isSymbol(_ s: Unicode.Scalar) -> Bool { s.value >= 0x80 && s.properties.generalCategory == .otherSymbol }
    static func isMark(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }
    /// `LETTER_MARK`: a vowel sign or accent; variation selectors follow emoji ("⚠️"), not letters.
    static func isLetterMark(_ s: Unicode.Scalar) -> Bool {
        if (0xFE00...0xFE0F).contains(s.value) || (0xE0100...0xE01EF).contains(s.value) { return false }
        switch s.properties.generalCategory {
        case .nonspacingMark, .spacingMark: return true
        default: return false
        }
    }
    /// `SPACELESS`: Thai, Lao, Myanmar and Khmer have no spaces, so a letter after a mark stays their only word start.
    static func isSpaceless(_ s: Unicode.Scalar) -> Bool {
        (0x0E00...0x0EFF).contains(s.value) || (0x1000...0x109F).contains(s.value) || (0x1780...0x17FF).contains(s.value)
    }
    static func isApostrophe(_ s: Unicode.Scalar) -> Bool { s == "'" || s == "\u{2019}" }
    /// `COMBINING_ACCENT`: a decomposed accent stays in folded text; a query is folded composed, without it.
    static func isCombiningAccent(_ u: UInt32) -> Bool {
        (0x0300...0x036F).contains(u) || (0x1AB0...0x1AFF).contains(u) || (0x1DC0...0x1DFF).contains(u) || (0xFE20...0xFE2F).contains(u)
    }
    static func isKanaVoicingMark(_ u: UInt16) -> Bool { u == 0x3099 || u == 0x309A }

    /// A JavaScript `text[i]`: one UTF-16 unit, nil past either end or for half of a surrogate pair.
    static func sc(_ text: Units, _ index: Int) -> Unicode.Scalar? {
        index >= 0 && index < text.count ? Unicode.Scalar(text[index]) : nil
    }
    static func unitIsAlnum(_ u: UInt16) -> Bool {
        if u < 0x80 { return (u >= 0x30 && u <= 0x39) || ((u | 0x20) >= 0x61 && (u | 0x20) <= 0x7A) }
        return Unicode.Scalar(u).map(isAlnum) ?? false
    }
    static func unitIsSymbol(_ u: UInt16) -> Bool { u >= 0x80 && (Unicode.Scalar(u).map(isSymbol) ?? false) }
    static func unitIsDigit(_ u: UInt16) -> Bool { Unicode.Scalar(u).map(isDigit) ?? false }
    static func alnumAt(_ text: Units, _ index: Int) -> Bool { index >= 0 && index < text.count && unitIsAlnum(text[index]) }
    static func accentAt(_ text: Units, _ index: Int) -> Bool {
        index >= 0 && index < text.count && isCombiningAccent(UInt32(text[index]))
    }

    static func isAsciiAlnumCode(_ code: UInt16) -> Bool { (code >= 97 && code <= 122) || (code >= 48 && code <= 57) }
    static func isAsciiAlnumAnyCase(_ code: UInt16) -> Bool {
        (code >= 97 && code <= 122) || (code >= 65 && code <= 90) || (code >= 48 && code <= 57)
    }
    static let allMaskBits = 0x7FFF_FFFF
    /// 31-bit mask: bits 0...25 for a-z, bits 26...30 for digit pairs 0-1 to 8-9.
    static func alnumBit(_ code: UInt16) -> Int {
        if code >= 97 && code <= 122 { return 1 << Int(code - 97) }
        if code >= 48 && code <= 57 { return 1 << (26 + Int(code - 48) >> 1) }
        return 0
    }
    static func bigramBit(_ code0: UInt16, _ code1: UInt16) -> Int {
        guard isAsciiAlnumCode(code0), isAsciiAlnumCode(code1) else { return 0 }
        return 1 << ((Int(code0) * 29 + Int(code1)) % 31)
    }
    static func textAlnumMask(_ text: Units) -> Int { text.reduce(0) { $0 | alnumBit($1) } }
    static func textBigramMask(_ text: Units) -> Int {
        var mask = 0
        var index = 0
        while index + 1 < text.count { mask |= bigramBit(text[index], text[index + 1]); index += 1 }
        return mask
    }

    /// Letters with a stroke or no dot do not decompose, so NFKD leaves them; each has one plain look-alike.
    static let strokeLetters: [Unicode.Scalar: String] = ["ł": "l", "ø": "o", "đ": "d", "ð": "d", "ħ": "h", "ı": "i"]

    static func foldCharacter(_ s: Unicode.Scalar) -> String {
        // A typed straight apostrophe finds a curly one: iOS keyboards type "’".
        let scalars = String(s).decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !isMark($0) }
        var folded = String(String.UnicodeScalarView(scalars)).lowercased()
        if let only = folded.unicodeScalars.first, folded.unicodeScalars.count == 1 {
            if only == "ς" { folded = "σ" } else if only == "\u{2018}" || only == "\u{2019}" { folded = "'" }
            else if let plain = strokeLetters[only] { folded = plain }
        }
        return folded
    }

    /// `foldInPlace`: case and accents folded one UTF-16 unit at a time, so offsets and word starts still read
    /// from the source. A letter that folds to more or less than one unit ("ß", "ﬁ") stays as it is.
    static func foldInPlace(_ text: String) -> Units {
        var out = Units()
        out.reserveCapacity(text.utf16.count)
        for s in text.unicodeScalars {
            if s.value < 0x80 {
                let v = UInt16(s.value)
                out.append(v >= 0x41 && v <= 0x5A ? v + 0x20 : v)
            } else if s.value <= 0xFFFF {
                let folded = Array(foldCharacter(s).utf16)
                var unit = folded.count == 1 ? folded[0] : UInt16(s.value)
                if let u = Unicode.Scalar(unit) {
                    let lower = Array(String(u).lowercased().utf16)
                    if lower.count == 1 { unit = lower[0] }
                }
                out.append(unit)
            } else {
                let original = Array(String(s).utf16)
                let lower = Array(String(s).lowercased().utf16)
                out.append(contentsOf: lower.count == original.count ? lower : original)
            }
        }
        return out
    }

    /// `stripCombiningAccents`: without U+0300 to U+036F, the accents NFC leaves when no composed form exists.
    static func stripCombiningAccents(_ word: Units) -> Units { word.filter { !($0 >= 0x300 && $0 <= 0x36F) } }

    /// Chinese and Japanese text has no spaces, so each ideograph or kana starts a word.
    static func isCjk(_ s: Unicode.Scalar) -> Bool {
        let c = s.value
        return (0x3040...0x30FF).contains(c) || (0x3400...0x4DBF).contains(c) || (0x4E00...0x9FFF).contains(c)
            || (0xF900...0xFAFF).contains(c)
    }

    /// Two Chinese, Japanese, or Korean characters already make a common word.
    static func hasCjkWord(_ token: String) -> Bool {
        token.unicodeScalars.contains { isCjk($0) || (0xAC00...0xD7AF).contains($0.value) }
    }

    /// `marksContinueWord`: "किताब" does not end a word in "किताबें" or "शक्" in "शक्\u{200D}ति": a vowel sign, or a
    /// joiner before a letter, continues the word. Decomposed accents are read as their letter.
    static func marksContinueWord(_ text: Units, _ end: Int) -> Bool {
        guard end >= 0, end < text.count else { return false }
        let unit = text[end]
        if let s = Unicode.Scalar(unit), isLetterMark(s), !isCombiningAccent(UInt32(unit)) { return true }
        return (unit == 0x200C || unit == 0x200D) && alnumAt(text, end + 1)
    }

    /// `continuesWord`: "ताब" is not a word in "किताब": the vowel sign continues the letter before it.
    static func continuesWord(_ previous: Unicode.Scalar, _ character: Unicode.Scalar) -> Bool {
        isAlnum(previous) || (isLetterMark(previous) && isAlnum(character) && !isSpaceless(character))
    }

    /// `isWordStart`: after a non-letter, at a camelCase or digit boundary, or at any Chinese or Japanese
    /// character. The one rule for titles and messages.
    static func isWordStart(_ beforePrevious: Unicode.Scalar?, _ previous: Unicode.Scalar?, _ character: Unicode.Scalar?,
                            _ next: Unicode.Scalar?) -> Bool {
        guard let character, isAlnum(character) || isSymbol(character) else { return false }
        // "Julius’s": a possessive or contraction does not start a word.
        if let previous, isApostrophe(previous), beforePrevious.map(isAlnum) == true { return false }
        guard let previous else { return true }
        return !continuesWord(previous, character)
            || (isLower(previous) && isUpper(character))
            // The last capital of an acronym starts the next word: "JSONSchema".
            || (isUpper(previous) && isUpper(character) && next.map(isLower) == true)
            || isDigit(previous) != isDigit(character)
            || isCjk(character)
    }

    /// `skipAccents`: the first position at or after `from` that is not a combining accent, so an acronym ends
    /// before "E\u{301}diteur" as it does before "Éditeur".
    static func skipAccents(_ text: Units, _ from: Int) -> Int {
        var position = from
        while position < text.count, isCombiningAccent(UInt32(text[position])) { position += 1 }
        return position
    }
    static func skipAccents(_ scalars: [Unicode.Scalar], _ from: Int) -> Int {
        var position = from
        while position < scalars.count, isCombiningAccent(scalars[position].value) { position += 1 }
        return position
    }

    /// Whether two units compose to one under NFC, as a kana and its voicing mark do.
    static func composesToOne(_ a: UInt16, _ b: UInt16) -> Bool {
        String(decoding: [a, b], as: UTF16.self).precomposedStringWithCanonicalMapping.utf16.count == 1
    }

    /// `letterEnd`: where the letter at `at` ends, past its decomposed accents and a kana voicing mark it composes
    /// with, which the query folds away: "\u{30CF}\u{309A}" reads as "\u{30CF}".
    static func letterEnd(_ text: Units, _ at: Int) -> Int {
        let end = skipAccents(text, at + 1)
        return end < text.count && isKanaVoicingMark(text[end]) && composesToOne(text[at], text[end]) ? end + 1 : end
    }

    final class SearchField {
        /// Case- and accent-folded text, one UTF-16 unit per source unit.
        let text: Units
        /// True where a word starts in `text`.
        let wordStarts: [Bool]
        /// Sorted indices where a word starts.
        let wordStartIndices: [Int]
        let accented: Bool
        let ascii: Bool
        /// 31-bit mask of ASCII a-z and 0-9 in `text`.
        let charMask: Int
        /// 31-bit mask of ASCII a-z and 0-9 at word starts.
        let wordStartMask: Int
        /// 31-bit Bloom mask of adjacent ASCII alnum bigrams, all ones when `accented`.
        let bigramMask: Int
        init(text: Units, wordStarts: [Bool], wordStartIndices: [Int], accented: Bool, ascii: Bool, charMask: Int,
             wordStartMask: Int, bigramMask: Int) {
            self.text = text; self.wordStarts = wordStarts; self.wordStartIndices = wordStartIndices; self.accented = accented
            self.ascii = ascii; self.charMask = charMask; self.wordStartMask = wordStartMask; self.bigramMask = bigramMask
        }
    }

    static func foldSearchField(_ source: String) -> SearchField {
        let units = Array(source.utf16)
        let length = units.count
        var wordStarts = [Bool](repeating: false, count: length)
        var wordStartIndices: [Int] = []
        if units.allSatisfy({ $0 < 0x80 }) {
            let text = units.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }
            var charMask = 0, wordStartMask = 0, bigramMask = 0
            var beforePrevCode: UInt16 = 0, prevCode: UInt16 = 0, prevLowerCode: UInt16 = 0
            for index in 0..<length {
                let code = units[index], lowerCode = text[index]
                let bit = alnumBit(lowerCode)
                charMask |= bit
                if bit != 0 {
                    if index > 0 && isAsciiAlnumCode(prevLowerCode) {
                        bigramMask |= 1 << ((Int(prevLowerCode) * 29 + Int(lowerCode)) % 31)
                    }
                    let afterApostrophe = prevCode == 39 && isAsciiAlnumAnyCase(beforePrevCode)
                    if !afterApostrophe {
                        var starts = false
                        if index == 0 || !isAsciiAlnumAnyCase(prevCode) {
                            starts = true
                        } else {
                            let prevDigit = prevCode >= 48 && prevCode <= 57
                            let currDigit = code >= 48 && code <= 57
                            if prevDigit != currDigit {
                                starts = true
                            } else if code >= 65 && code <= 90 {
                                if prevCode >= 97 && prevCode <= 122 {
                                    starts = true
                                } else if prevCode >= 65 && prevCode <= 90 && index + 1 < length {
                                    let nextCode = units[index + 1]
                                    if nextCode >= 97 && nextCode <= 122 { starts = true }
                                }
                            }
                        }
                        if starts {
                            wordStarts[index] = true
                            wordStartIndices.append(index)
                            wordStartMask |= bit
                        }
                    }
                }
                beforePrevCode = prevCode
                prevCode = code
                prevLowerCode = lowerCode
            }
            return SearchField(text: text, wordStarts: wordStarts, wordStartIndices: wordStartIndices, accented: false, ascii: true,
                               charMask: charMask, wordStartMask: wordStartMask, bigramMask: bigramMask)
        }
        let characters = Array(source.unicodeScalars)
        // A decomposed accent takes its letter's place, so "Cafe\u{301}Tools" splits as "CaféTools" does.
        var beforePrevious: Unicode.Scalar?
        var previous: Unicode.Scalar?
        var index = 0
        var nextPosition = 0
        for (position, character) in characters.enumerated() {
            // One cursor per accent run: rescanning it from every mark is quadratic.
            if nextPosition <= position { nextPosition = skipAccents(characters, position + 1) }
            let next = nextPosition < characters.count ? characters[nextPosition] : nil
            if isWordStart(beforePrevious, previous, character, next) {
                wordStarts[index] = true
                wordStartIndices.append(index)
            }
            if !isCombiningAccent(character.value) || previous == nil {
                beforePrevious = previous
                previous = character
            }
            index += character.utf16.count
        }
        let text = foldInPlace(source)
        let accented = units.contains { isCombiningAccent(UInt32($0)) || isKanaVoicingMark($0) }
        var wordStartMask = 0
        for start in wordStartIndices { wordStartMask |= alnumBit(text[start]) }
        return SearchField(text: text, wordStarts: wordStarts, wordStartIndices: wordStartIndices, accented: accented, ascii: false,
                           charMask: textAlnumMask(text), wordStartMask: wordStartMask,
                           bigramMask: accented ? allMaskBits : textBigramMask(text))
    }

    // Thread titles, branches, and project names repeat across keystrokes; folding them once keeps a keystroke
    // to plain scans. The limit holds every field a keystroke reads.
    // ponytail: cleared whole at the limit where T3 drops the oldest; LRU if a palette ever holds 100,000 fields
    @MainActor private static var fieldCache: [String: (source: String, field: SearchField)] = [:]
    private static let fieldCacheLimit = 100_000

    /// Swift's `==` treats "Café" and "Cafe\u{301}" as one string, but their offsets differ, so caches compare units
    /// as JS does.
    static func sameUnits(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

    @MainActor static func prepareSearchField(_ source: String) -> SearchField {
        if let cached = fieldCache[source], sameUnits(cached.source, source) { return cached.field }
        if fieldCache.count >= fieldCacheLimit { fieldCache.removeAll(keepingCapacity: true) }
        let field = foldSearchField(source)
        fieldCache[source] = (source, field)
        return field
    }

    // MARK: Query (paletteSearch.ts:339-385)

    /// JavaScript's `\s`, which ICU's and Swift's whitespace differ from: it holds U+FEFF and not U+0085.
    static let jsSpace = "[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]"
    static let jsNotSpace = "[^" + jsSpace.dropFirst()
    static let jsSpaces = CharacterSet(charactersIn: "\t\n\u{0B}\u{0C}\r \u{A0}\u{1680}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
        .union(CharacterSet(charactersIn: "\u{2000}"..."\u{200A}"))
    static func isJSSpace(_ s: Unicode.Scalar) -> Bool { jsSpaces.contains(s) }
    static func unitIsJSSpace(_ u: UInt16) -> Bool { Unicode.Scalar(u).map(isJSSpace) ?? false }

    static func replacing(_ regex: NSRegularExpression, in text: String, with template: String = "") -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    /// `regex.exec` from `from` with JavaScript's `lastIndex`: lookbehind sees the text before `from`, and `^`
    /// matches only at 0.
    static func exec(_ regex: NSRegularExpression, _ text: String, from: Int = 0) -> NSRange? {
        let length = (text as NSString).length
        guard from <= length else { return nil }
        return regex.firstMatch(in: text, options: [.withTransparentBounds, .withoutAnchoringBounds],
                                range: NSRange(location: from, length: length - from))?.range
    }
    static func test(_ regex: NSRegularExpression, _ text: String) -> Bool { exec(regex, text) != nil }

    static func string(_ units: some Collection<UInt16>) -> String { String(decoding: units, as: UTF16.self) }

    /// `split(/\s+/)` without the empty ends.
    static func splitWhitespace(_ text: String) -> [String] {
        text.unicodeScalars.split(whereSeparator: isJSSpace).map { String(String.UnicodeScalarView($0)) }
    }

    static func isQuoteOrSpace(_ s: Unicode.Scalar) -> Bool { "\"'`“”‘’".unicodeScalars.contains(s) || isJSSpace(s) }
    static func isDoubleQuote(_ s: Unicode.Scalar) -> Bool { s == "\"" || s == "“" || s == "”" }

    /// `unwrapQuery`: without the quotes and spaces around a query, so its words never start or end with a quote.
    static func unwrapQuery(_ query: String) -> String {
        let scalars = Array(query.unicodeScalars)
        var start = 0, end = scalars.count
        while start < end, isQuoteOrSpace(scalars[start]) { start += 1 }
        while end > start, isQuoteOrSpace(scalars[end - 1]) { end -= 1 }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    /// `isExactQuery`: double quotes around the whole query ask for its words together, as typed: "fix sidebar".
    static func isExactQuery(_ query: String) -> Bool {
        let trimmed = Array(query.trimmingCharacters(in: jsSpaces).utf16)
        guard trimmed.count > 2, let first = Unicode.Scalar(trimmed[0]), let last = Unicode.Scalar(trimmed[trimmed.count - 1]) else { return false }
        return isDoubleQuote(first) && isDoubleQuote(last)
    }

    /// `foldWords`: `text` folded like a query's words, with its quotes kept and whitespace collapsed.
    public static func foldWords(_ text: String) -> String {
        splitWhitespace(string(foldInPlace(text.precomposedStringWithCanonicalMapping))).joined(separator: " ")
    }

    static func foldQueryWords(_ query: String) -> String { foldWords(unwrapQuery(query)) }

    /// `foldSearchQuery`: folded, whitespace-collapsed query; empty when there is nothing to match. An exact query
    /// keeps straight double quotes around its words, so scoring sees it.
    public static func foldSearchQuery(_ query: String) -> String {
        let words = foldQueryWords(query)
        return !words.isEmpty && isExactQuery(query) ? "\"\(words)\"" : words
    }

    /// `threadTitleMatchesQuery` (6360 client-runtime threadSearch.ts:174-185, aebbc37bc2): folded like the server's
    /// search. An exact query ("fix sidebar") matches its words together; otherwise each word matches anywhere.
    public static func threadTitleMatches(_ title: String, query: String) -> Bool {
        let needle = foldSearchQuery(query)
        if needle.isEmpty { return true }
        let words = needle.hasPrefix("\"") ? [String(needle.dropFirst().dropLast())] : needle.split(separator: " ").map(String.init)
        let folded = foldWords(title)
        return words.allSatisfy { folded.contains($0) }
    }

    /// `exactPhrase`: the words of a folded exact query, nil when it is not exact.
    static func exactPhrase(_ normalized: String) -> String? {
        guard normalized.utf16.count > 2, normalized.hasPrefix("\""), normalized.hasSuffix("\"") else { return nil }
        return String(normalized.dropFirst().dropLast())
    }

    // MARK: Matching (paletteSearch.ts:387-1293)

    static func wordEnd(_ field: SearchField, _ index: Int) -> Int {
        let text = field.text, starts = field.wordStarts
        if field.ascii {
            var end = index + 1
            while end < text.count, !starts[end], isAsciiAlnumCode(text[end]) { end += 1 }
            return end
        }
        var end = field.accented ? skipAccents(text, index + 1) : index + 1
        while end < text.count, !starts[end], unitIsAlnum(text[end]) {
            end = field.accented ? skipAccents(text, end + 1) : end + 1
        }
        return end
    }

    static func equalSlice(_ left: Units, _ leftStart: Int, _ right: Units, _ rightStart: Int, _ length: Int) -> Bool {
        guard length > 0 else { return true }
        guard leftStart >= 0, rightStart >= 0, leftStart + length <= left.count, rightStart + length <= right.count else { return false }
        for offset in 0..<length where left[leftStart + offset] != right[rightStart + offset] { return false }
        return true
    }

    /// One substitution, insertion, deletion, or swap of neighbours; with `swapOnly`, only a swap.
    static func withinOneEditSlice(_ left: Units, _ right: Units, _ rightStart: Int, _ rightLength: Int, _ swapOnly: Bool) -> Bool {
        let leftLength = left.count
        let diff = leftLength - rightLength
        if swapOnly ? diff != 0 : diff < -1 || diff > 1 { return false }
        let at = { (i: Int) -> UInt16? in i < right.count ? right[i] : nil }
        let minLength = min(leftLength, rightLength)
        var index = 0
        while index < minLength, left[index] == at(rightStart + index) { index += 1 }
        if index == leftLength && index == rightLength { return !swapOnly }
        let swapped = diff == 0 && leftLength - index > 1
            && left[index] == at(rightStart + index + 1) && left[index + 1] == at(rightStart + index)
            && equalSlice(left, index + 2, right, rightStart + index + 2, leftLength - index - 2)
        if swapOnly { return swapped }
        if diff == 0 { return swapped || equalSlice(left, index + 1, right, rightStart + index + 1, leftLength - index - 1) }
        if diff == 1 { return equalSlice(left, index + 1, right, rightStart + index, rightLength - index) }
        return equalSlice(left, index, right, rightStart + index + 1, leftLength - index)
    }

    static let wholeWord = 1.0
    /// The bonus for a field equal to the whole query lifts a whole word to this.
    static let wholeName = 1.5
    static let midWord = 0.3
    static let typo = 0.45
    /// Whole words typed together are exact, so they rank with typos and above mid-word hits, though below a
    /// match at a word start.
    static let joinedWords = 0.6

    /// A token's score with where it matched, for the highlight; T3 keeps the place in module variables.
    struct TokenMatch {
        var score: Double
        var start: Int
        var end: Int
        /// Separate ranges, for words typed together.
        var letters: [SearchRange]? = nil
    }

    struct PreparedToken {
        let text: Units
        let string: String
        var length: Int { text.count }
        let firstChar: UInt16?
        let secondChar: UInt16?
        let charMask: Int
        let bigramMask: Int
        let firstWordBit: Int
        let typoStartMask: Int
        let hasLetter: Bool
        let ownBoundary: Bool
        let isFiller: Bool
    }

    static func prepareToken(_ token: String) -> PreparedToken {
        let text = Units(token.utf16)
        let first = text.first, second = text.count > 1 ? text[1] : nil
        let firstWordBit = alnumBit(first ?? 0), secondWordBit = alnumBit(second ?? 0)
        let typoStartMask = text.count <= 3 ? firstWordBit : firstWordBit != 0 && secondWordBit != 0 ? firstWordBit | secondWordBit : 0
        return PreparedToken(text: text, string: token, firstChar: first, secondChar: second, charMask: textAlnumMask(text),
                             bigramMask: textBigramMask(text), firstWordBit: firstWordBit, typoStartMask: typoStartMask,
                             hasLetter: token.unicodeScalars.contains(where: isLetter),
                             ownBoundary: first.map { !unitIsAlnum($0) && !unitIsSymbol($0) } ?? false,
                             isFiller: fillerWords.contains(token))
    }

    static func matchTokenTypo(_ field: SearchField, _ token: PreparedToken) -> TokenMatch? {
        let tokenText = token.text, tokenLen = token.length
        let short = tokenLen <= 4
        let text = field.text, textLen = text.count
        if field.ascii {
            let firstCode = token.firstChar ?? 0, secondCode = token.secondChar ?? 0
            for index in field.wordStartIndices {
                let charCode = text[index]
                let firstLetterKept = charCode == firstCode
                    || (tokenLen > 3 && charCode == secondCode && index + 1 < textLen && text[index + 1] == firstCode)
                guard firstLetterKept else { continue }
                var runEnd = index + 1
                while runEnd < textLen, isAsciiAlnumCode(text[runEnd]) { runEnd += 1 }
                let wordLen = runEnd - index
                // The same length first, so "githbu" highlights all of "GitHub".
                if tokenLen <= wordLen, withinOneEditSlice(tokenText, text, index, tokenLen, short) {
                    return TokenMatch(score: typo, start: index, end: index + tokenLen)
                }
                if !short, tokenLen - 1 <= wordLen, withinOneEditSlice(tokenText, text, index, tokenLen - 1, false) {
                    return TokenMatch(score: typo, start: index, end: index + tokenLen - 1)
                }
                if tokenLen + 1 <= wordLen, withinOneEditSlice(tokenText, text, index, tokenLen + 1, false) {
                    return TokenMatch(score: typo, start: index, end: index + tokenLen + 1)
                }
            }
            return nil
        }
        var letters: TypoLetters?
        for index in field.wordStartIndices {
            // People rarely mistype the first letter, so a typo keeps it, unless it swaps the first two of a
            // longer word ("ing" is not "nig…").
            let first = text[index]
            if first != token.firstChar && (tokenLen <= 3 || first != token.secondChar) { continue }
            if letters == nil { letters = typoLetters(field) }
            let l = letters!
            let start = l.at[index]
            if first != token.firstChar && (start + 1 < l.text.count ? l.text[start + 1] : nil) != token.firstChar { continue }
            // The whole run, across camelCase joins: "githbu" is "GitHub".
            let wordLen = l.runEnds[start] - start
            if tokenLen <= wordLen, withinOneEditSlice(tokenText, l.text, start, tokenLen, short) {
                return TokenMatch(score: typo, start: index, end: l.ends[start + tokenLen - 1])
            }
            if !short, tokenLen - 1 <= wordLen, withinOneEditSlice(tokenText, l.text, start, tokenLen - 1, false) {
                return TokenMatch(score: typo, start: index, end: l.ends[start + tokenLen - 2])
            }
            if tokenLen + 1 <= wordLen, withinOneEditSlice(tokenText, l.text, start, tokenLen + 1, false) {
                return TokenMatch(score: typo, start: index, end: l.ends[start + tokenLen])
            }
        }
        return nil
    }

    struct TypoLetters {
        /// The field's letters, each without its decomposed accents or composing voicing mark.
        let text: Units
        /// Source index of a letter to its index in `text`.
        let at: [Int]
        /// Letter index to its source end, after anything folded into it.
        let ends: [Int]
        /// Letter index to the first non-alphanumeric letter after it.
        let runEnds: [Int]
    }

    /// `typoLetters`: read once per token, so each word start compares slices and stops at its first mismatch:
    /// kana titles start a word at every letter.
    static func typoLetters(_ field: SearchField) -> TypoLetters {
        let source = field.text
        var at = [Int](repeating: 0, count: source.count)
        var ends: [Int] = []
        var text = Units()
        var index = 0
        while index < source.count {
            at[index] = text.count
            text.append(source[index])
            index = field.accented ? letterEnd(source, index) : index + 1
            ends.append(index)
        }
        var runEnds = [Int](repeating: 0, count: text.count)
        var runEnd = text.count
        var letter = text.count - 1
        while letter >= 0 {
            runEnds[letter] = runEnd
            if !unitIsAlnum(text[letter]) { runEnd = letter }
            letter -= 1
        }
        return TypoLetters(text: text, at: at, ends: ends, runEnds: runEnds)
    }

    static func indexOf(_ hay: Units, _ needle: Units, from: Int = 0) -> Int? {
        guard !needle.isEmpty else { return from <= hay.count ? max(0, from) : nil }
        guard needle.count <= hay.count else { return nil }
        var i = max(0, from)
        let first = needle[0], last = hay.count - needle.count
        while i <= last {
            if hay[i] == first {
                var j = 1
                while j < needle.count, hay[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return nil
    }

    static func starts(_ hay: Units, with needle: some Collection<UInt16>, at: Int) -> Bool {
        guard at >= 0, at + needle.count <= hay.count else { return false }
        return hay[at..<(at + needle.count)].elementsEqual(needle)
    }

    /// `matchToken`: mid-word hits need four or more characters and `midWord`, so "del" does not find "model".
    /// Typos keep the first letter except for swaps; short tokens allow fewer edits. Numbers never match with a
    /// typo, so different pull request numbers stay distinct.
    static func matchToken(_ field: SearchField, _ token: PreparedToken, typos: Bool, isPrimary: Bool, midWord allowMidWord: Bool) -> TokenMatch? {
        let tokenLen = token.length
        guard tokenLen > 0 else { return nil }
        let missing = token.charMask & ~field.charMask
        if missing != 0 {
            if !typos || tokenLen < 3 || !token.hasLetter || (missing & (missing - 1)) != 0
                || (token.typoStartMask != 0 && (field.wordStartMask & token.typoStartMask) == 0) {
                return nil
            }
            return matchTokenTypo(field, token)
        }
        var bestScore = 0.0, bestStart = -1, bestEnd = -1
        let text = field.text, textLen = text.count, wordStarts = field.wordStarts, tokenText = token.text
        if (field.bigramMask & token.bigramMask) == token.bigramMask {
            if field.ascii {
                var found = indexOf(text, tokenText)
                while let index = found {
                    defer { found = indexOf(text, tokenText, from: index + 1) }
                    let end = index + tokenLen
                    if wordStarts[index] || token.ownBoundary {
                        if end >= textLen || wordStarts[end] || !isAsciiAlnumCode(text[end]) {
                            return TokenMatch(score: wholeWord, start: index, end: end)
                        }
                        var runEnd = end
                        while runEnd < textLen, isAsciiAlnumCode(text[runEnd]) { runEnd += 1 }
                        let score = 0.7 + 0.2 * Double(tokenLen) / Double(runEnd - index)
                        if score > bestScore { bestScore = score; bestStart = index; bestEnd = end }
                    } else if allowMidWord, tokenLen >= 4, bestScore == 0 {
                        bestScore = midWord; bestStart = index; bestEnd = end
                    }
                }
            } else {
                let needle = field.accented ? [tokenText[0]] : tokenText
                var found = indexOf(text, needle)
                while let index = found {
                    defer { found = indexOf(text, needle, from: index + 1) }
                    let end = field.accented ? wordEndAt(text, tokenText, index) : index + tokenLen
                    if end == -1 { continue }
                    // A token that opens with punctuation (".ts") brings its own boundary, as in messages.
                    if wordStarts[index] || token.ownBoundary {
                        // Whole when the match ends where a word ends: "t3c" is a prefix of "t3code", ".ts" whole in
                        // "index.ts" but a prefix in "parser.tsx".
                        let whole = end >= textLen || (!marksContinueWord(text, end) && (wordStarts[end] || !unitIsAlnum(text[end])))
                        if whole { return TokenMatch(score: wholeWord, start: index, end: end) }
                        var runEnd = index + tokenLen
                        var at = end
                        while at < textLen, unitIsAlnum(text[at]) || marksContinueWord(text, at) {
                            at = field.accented ? skipAccents(text, at + 1) : at + 1
                            runEnd += 1
                        }
                        let score = 0.7 + 0.2 * Double(tokenLen) / Double(runEnd - index)
                        if score > bestScore { bestScore = score; bestStart = index; bestEnd = end }
                    } else if allowMidWord, tokenLen >= 4, bestScore == 0 {
                        bestScore = midWord; bestStart = index; bestEnd = end
                    }
                }
            }
        }
        let best = bestScore > 0 ? TokenMatch(score: bestScore, start: bestStart, end: bestEnd) : nil
        // Joined words are exact, so they count without the typo pass: a strong match elsewhere must not hide
        // "VS Code" for "vscode".
        if bestScore <= midWord, isPrimary, tokenLen >= 2,
           token.firstWordBit == 0 || (field.wordStartMask & token.firstWordBit) != 0,
           let joined = matchJoinedWords(field, token) {
            return joined
        }
        if bestScore > midWord || !typos || tokenLen < 3 || !token.hasLetter { return best }
        if token.typoStartMask == 0 || (field.wordStartMask & token.typoStartMask) != 0, let typoMatch = matchTokenTypo(field, token) {
            return typoMatch
        }
        return best
    }

    static func joinedPrefixEnd(_ field: SearchField, _ at: Int, _ end: Int, _ token: Units, _ restOffset: Int) -> Int {
        let restLen = token.count - restOffset
        // Skipped marks only lengthen a match, so a longer prefix cannot fit; checking first keeps a long query
        // from being walked against every word of a decomposed title.
        if restLen > end - at { return -1 }
        if !field.accented { return equalSlice(token, restOffset, field.text, at, restLen) ? at + restLen : -1 }
        let matchEnd = wordEndAt(field.text, Units(token[restOffset...]), at)
        return matchEnd != -1 && matchEnd <= end ? matchEnd : -1
    }

    static func plainWordLength(_ field: SearchField, _ start: Int, _ end: Int) -> Int {
        guard field.accented else { return end - start }
        return field.text[start..<end].filter { !isCombiningAccent(UInt32($0)) }.count
    }

    /// `matchJoinedWords`: short words followed by a short prefix are noise inside a title ("inth" in "in thread").
    /// Allowed at its start ("t3co"), before three letters ("gomod"), or as a whole word ("vscode").
    static func matchJoinedWords(_ field: SearchField, _ token: PreparedToken) -> TokenMatch? {
        let text = field.text, textLen = text.count, wordStarts = field.wordStarts
        let tokenText = token.text, tokenLen = token.length
        let firstWordStart = field.wordStartIndices.first ?? -1
        var cursor = indexOf(text, [tokenText[0]])
        while let start = cursor {
            defer { cursor = indexOf(text, [tokenText[0]], from: start + 1) }
            guard wordStarts[start] else { continue }
            var runs: [SearchRange]?
            var at = start
            var restOffset = 0
            while restOffset < tokenLen, at < textLen {
                if text[at] != tokenText[restOffset] { break }
                let end = wordEnd(field, at)
                let restLen = tokenLen - restOffset
                if !field.accented {
                    let wordLen = end - at
                    if restLen <= wordLen {
                        if equalSlice(tokenText, restOffset, text, at, restLen) {
                            if runs == nil { break }
                            runs!.append(SearchRange(start: at, end: at + restLen))
                            restOffset = tokenLen
                        }
                        break
                    }
                    if !equalSlice(tokenText, restOffset, text, at, wordLen) { break }
                    runs = (runs ?? []) + [SearchRange(start: at, end: end)]
                    restOffset += wordLen
                    at = end
                    let endsAfterApostrophe = at + 1 < textLen && text[at] == 39
                        && joinedPrefixEnd(field, at + 1, wordEnd(field, at + 1), tokenText, restOffset) != -1
                    if endsAfterApostrophe { at += 1 } else { while at < textLen, !wordStarts[at] { at += 1 } }
                } else {
                    let matchEnd = joinedPrefixEnd(field, at, end, tokenText, restOffset)
                    if matchEnd != -1 {
                        if runs == nil { break }
                        runs!.append(SearchRange(start: at, end: matchEnd))
                        restOffset = tokenLen
                        break
                    }
                    let word = text[at..<end].filter { !isCombiningAccent(UInt32($0)) }
                    if !starts(tokenText, with: word, at: restOffset) { break }
                    runs = (runs ?? []) + [SearchRange(start: at, end: end)]
                    restOffset += word.count
                    at = end
                    let endsAfterApostrophe = at < textLen && text[at] == 39 && at + 1 < textLen
                        && joinedPrefixEnd(field, at + 1, wordEnd(field, at + 1), tokenText, restOffset) != -1
                    if endsAfterApostrophe { at += 1 } else { while at < textLen, !wordStarts[at] { at += 1 } }
                }
            }
            guard restOffset >= tokenLen, let runs, runs.count >= 2, let last = runs.last else { continue }
            var qualified = last.end == wordEnd(field, last.start) || plainWordLength(field, last.start, last.end) >= 3
                || start == firstWordStart
            if !qualified { qualified = runs.dropLast().allSatisfy { plainWordLength(field, $0.start, $0.end) >= 3 } }
            if qualified { return TokenMatch(score: joinedWords, start: start, end: last.end, letters: runs) }
        }
        return nil
    }

    final class WeightedSearchField {
        let value: String
        let weight: Double
        /// Only a whole-word match counts, as for a short query against keywords.
        let wholeWords: Bool
        /// Only a match at a word start counts, without typos: hidden keywords that matched loosely would list
        /// results the user cannot see why for.
        let keyword: Bool
        /// Where the thread lives (project, environment): it helps a match, but a word start there does not make
        /// the match strong.
        let context: Bool
        /// A token of four or more letters may match inside a word here. Only thread titles allow it.
        let midWord: Bool
        /// `value` folded; set on first use, so fields kept across keystrokes fold once.
        var prepared: SearchField?
        init(value: String, weight: Double, wholeWords: Bool = false, keyword: Bool = false, context: Bool = false, midWord: Bool = false) {
            self.value = value; self.weight = weight; self.wholeWords = wholeWords; self.keyword = keyword
            self.context = context; self.midWord = midWord
        }
    }

    struct SearchFieldsMatch {
        /// Roughly 0.3 (inside a word) to 1.5 (exact title).
        var quality: Double
        /// Every non-filler token has three or more characters and matched a whole word at full weight.
        var wholeWords: Bool
        /// Every token matched at a word start, without a typo.
        var strong: Bool
        /// Source ranges matched in the first field, for highlighting.
        var primaryRanges: [SearchRange]
    }

    @MainActor static func preparedField(_ weighted: WeightedSearchField) -> SearchField {
        if let prepared = weighted.prepared { return prepared }
        let prepared = prepareSearchField(weighted.value)
        weighted.prepared = prepared
        return prepared
    }

    static let fillerWords: Set<String> = ["a", "an", "and", "for", "in", "of", "on", "the", "to", "with"]

    /// Sorted, with overlapping ranges joined.
    static func mergeRanges(_ ranges: [SearchRange]) -> [SearchRange] {
        var merged: [SearchRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, range.start <= last.end {
                merged[merged.count - 1] = SearchRange(start: last.start, end: max(last.end, range.end))
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// A keystroke scores every thread for one query, so its tokens are split once.
    struct PreparedQueryTokens {
        let query: String
        let tokens: [String]
        let preparedTokens: [PreparedToken]
        let fillerOptional: Bool
        let requiredCharMask: Int
        let requiredBigramMask: Int
        let phrase: String?
        let phraseWords: [Units]
        let phraseCharMask: Int
        let phraseBigramMask: Int
        let shortKeyword: Bool
    }

    @MainActor private static var lastQuery: PreparedQueryTokens?

    @MainActor static func queryTokens(_ normalizedQuery: String) -> PreparedQueryTokens {
        if let lastQuery, sameUnits(lastQuery.query, normalizedQuery) { return lastQuery }
        let phrase = exactPhrase(normalizedQuery)
        let wordsSource = phrase ?? normalizedQuery
        let tokens = wordsSource.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let prepared = tokens.map(prepareToken)
        // A phrase-style query ("fix the sidebar") carries filler words a name may leave out; they count where they
        // match but are not required.
        let fillerOptional = prepared.contains { !$0.isFiller }
        var requiredCharMask = 0, requiredBigramMask = 0, phraseCharMask = 0, phraseBigramMask = 0
        var meaningfulLength = 0, meaningfulCount = 0
        for token in prepared {
            phraseCharMask |= token.charMask
            phraseBigramMask |= token.bigramMask
            if !fillerOptional || !token.isFiller {
                requiredCharMask |= token.charMask
                requiredBigramMask |= token.bigramMask
            }
            if !token.isFiller {
                if meaningfulCount > 0 { meaningfulLength += 1 }
                meaningfulLength += token.length
                meaningfulCount += 1
            }
        }
        let shortKeyword = (meaningfulCount > 0 ? meaningfulLength : wordsSource.utf16.count) < keywordQueryMinLength
        let result = PreparedQueryTokens(query: normalizedQuery, tokens: tokens, preparedTokens: prepared, fillerOptional: fillerOptional,
                                         requiredCharMask: requiredCharMask, requiredBigramMask: requiredBigramMask, phrase: phrase,
                                         phraseWords: phrase != nil ? prepared.map(\.text) : [], phraseCharMask: phraseCharMask,
                                         phraseBigramMask: phraseBigramMask, shortKeyword: shortKeyword)
        lastQuery = result
        return result
    }

    /// `wordEndAt`: where `word` ends when it is at `at` in folded `text`, or -1. A separate accent inside the
    /// word is skipped: "resume" is at "re\u{301}sume\u{301}". Only marks the word does not hold are skipped, and
    /// only after a letter, so a run of marks is read once.
    static func wordEndAt(_ text: Units, _ word: Units, _ at: Int) -> Int {
        var end = at
        var afterLetter = false
        for index in word.indices {
            while afterLetter, end < text.count, word[index] != text[end], isCombiningAccent(UInt32(text[end])) { end += 1 }
            if end >= text.count || word[index] != text[end] { return -1 }
            if !isCombiningAccent(UInt32(text[end])) { afterLetter = unitIsAlnum(text[end]) }
            end += 1
            // The query composes "ト\u{3099}" to "ド" before folding. Consume the mark only for pairs that compose,
            // keeping the highlight in source offsets. A mark the query holds next is its own.
            if end < text.count, isKanaVoicingMark(text[end]), (index + 1 < word.count ? word[index + 1] : nil) != text[end],
               composesToOne(text[end - 1], text[end]) {
                end += 1
            }
        }
        return afterLetter ? skipAccents(text, end) : end
    }

    /// `findWholePhrase`: where `words` sit side by side in `field` as whole words, whatever whitespace is between.
    static func findWholePhrase(_ field: SearchField, _ words: [Units]) -> SearchRange? {
        let text = field.text, first = words[0]
        // A phrase that opens with punctuation ("#12 fix") brings its own boundary, as a token does.
        let ownBoundary = !unitIsAlnum(first[0]) && !unitIsSymbol(first[0])
        var cursor = indexOf(text, [first[0]])
        while let start = cursor {
            defer { cursor = indexOf(text, [first[0]], from: start + 1) }
            guard field.wordStarts[start] || ownBoundary else { continue }
            var end = wordEndAt(text, first, start)
            var word = 1
            while word < words.count, end != -1 {
                var separator = end
                while separator < text.count, isCombiningAccent(UInt32(text[separator])) { separator += 1 }
                var next = separator
                while next < text.count, unitIsJSSpace(text[next]) { next += 1 }
                end = next > separator ? wordEndAt(text, words[word], next) : -1
                word += 1
            }
            if end == -1 { continue }
            // A separate accent belongs to the last word: "cafe" does not end a word in "caféteria".
            while end < text.count, isCombiningAccent(UInt32(text[end])) { end += 1 }
            let endsWord = end >= text.count || (!marksContinueWord(text, end) && (field.wordStarts[end] || !unitIsAlnum(text[end])))
            if endsWord { return SearchRange(start: start, end: end) }
        }
        return nil
    }

    /// `matchExactPhrase`: one field must hold the words together as typed, as whole words. Typos, joined words,
    /// mid-word hits and optional filler do not count.
    @MainActor static func matchExactPhrase(_ words: [Units], _ phraseCharMask: Int, _ phraseBigramMask: Int,
                                            _ fields: [WeightedSearchField]) -> SearchFieldsMatch? {
        // An empty word would match everywhere.
        guard !words.isEmpty, !words.contains(where: \.isEmpty) else { return nil }
        var best = 0.0
        var primaryRange: SearchRange?
        for (position, weighted) in fields.enumerated() where !weighted.value.isEmpty {
            let field = preparedField(weighted)
            if (field.charMask & phraseCharMask) != phraseCharMask || (field.bigramMask & phraseBigramMask) != phraseBigramMask { continue }
            guard let range = findWholePhrase(field, words) else { continue }
            best = max(best, weighted.weight)
            if position == 0 { primaryRange = range }
        }
        guard best > 0 else { return nil }
        let wholeName = primaryRange?.start == 0 && primaryRange?.end == preparedField(fields[0]).text.count
        let bonus = wholeName ? Self.wholeName - wholeWord : primaryRange != nil && words.count > 1 ? 0.25 : 0
        return SearchFieldsMatch(quality: best + bonus, wholeWords: best >= wholeWord, strong: true,
                                 primaryRanges: primaryRange.map { [$0] } ?? [])
    }

    /// `matchSearchFields`: every query token must match some field. Quality is the mean of each token's best
    /// weighted match, plus a bonus when the first field holds the whole query as a phrase or equals it.
    @MainActor static func matchSearchFields(_ normalizedQuery: String, _ fields: [WeightedSearchField], typos allowTypos: Bool = false,
                                             prepared preparedQuery: PreparedQueryTokens? = nil) -> SearchFieldsMatch? {
        guard !normalizedQuery.isEmpty else { return nil }
        let queryInfo = preparedQuery ?? queryTokens(normalizedQuery)
        if queryInfo.phrase != nil {
            return matchExactPhrase(queryInfo.phraseWords, queryInfo.phraseCharMask, queryInfo.phraseBigramMask, fields)
        }
        let tokens = queryInfo.preparedTokens, fillerOptional = queryInfo.fillerOptional
        // An empty token would match everywhere.
        guard !tokens.isEmpty else { return nil }
        let primary = fields.first.flatMap { $0.value.isEmpty ? nil : preparedField($0) }
        var primaryRanges: [SearchRange] = []
        var total = 0.0, counted = 0
        var notWhole = false, strong = true
        for token in tokens {
            var best = 0.0
            var tokenPrimary: TokenMatch?
            var atWordStart = false
            for (fieldIndex, weighted) in fields.enumerated() where !weighted.value.isEmpty {
                let weight = weighted.weight
                if fieldIndex > 0 && best >= weight && atWordStart { continue }
                let field = preparedField(weighted)
                let isPrimary = fieldIndex == 0 || field === primary
                guard let match = matchToken(field, token, typos: allowTypos && !weighted.keyword, isPrimary: isPrimary, midWord: weighted.midWord),
                      match.score >= (weighted.wholeWords ? wholeWord : weighted.keyword ? 0.7 : 0) else { continue }
                if isPrimary { tokenPrimary = match }
                if match.score >= 0.7 && !weighted.context { atWordStart = true }
                best = max(best, match.score * weight)
            }
            if best == 0 {
                if fillerOptional && token.isFiller { continue }
                return nil
            }
            strong = strong && atWordStart
            if let tokenPrimary { primaryRanges += tokenPrimary.letters ?? [SearchRange(start: tokenPrimary.start, end: tokenPrimary.end)] }
            total += best
            counted += 1
            // Optional filler never decides the whole-word tier; a query of only filler never earns it.
            if token.isFiller { notWhole = notWhole || !fillerOptional }
            else { notWhole = notWhole || token.length < pickPrefixMinLength || best < wholeWord }
        }
        var quality = total / Double(counted)
        let query = Units(normalizedQuery.utf16)
        if let primary, primary.accented {
            let exact = wordEndAt(primary.text, query, 0) == primary.text.count
            var start = !exact && tokens.count > 1 ? indexOf(primary.text, [query[0]]) : nil
            while let s = start, wordEndAt(primary.text, query, s) == -1 { start = indexOf(primary.text, [query[0]], from: s + 1) }
            quality += exact ? wholeName - wholeWord : start != nil ? 0.25 : 0
        } else if let primary {
            if primary.text == query { quality += wholeName - wholeWord }
            else if tokens.count > 1, indexOf(primary.text, query) != nil { quality += 0.25 }
        }
        return SearchFieldsMatch(quality: quality, wholeWords: !notWhole, strong: strong, primaryRanges: mergeRanges(primaryRanges))
    }

    // MARK: Messages (paletteSearch.ts:1295-1874)

    /// A two-letter Latin substring of a message is noise rather than a match.
    static let messageTokenMinLength = 3
    static let curlyApostrophes = try! NSRegularExpression(pattern: "[\\u2018\\u2019]")

    public struct MessageSearchTokens: Equatable {
        public var long: [String]
        public var short: [String]
        /// Every token, in the order typed.
        public var words: [String]
        /// The query is in double quotes: only its words together, as typed, match.
        public var exact: Bool
    }

    /// `messageSearchTokens`: every `long` token must match, `short` ones only narrow hits. No long tokens means
    /// no search. Two CJK characters count as long. Accents stay, as the server index folds Latin accents.
    public static func messageSearchTokens(_ query: String) -> MessageSearchTokens {
        // The index stores apostrophes straight, as `indexedMessageText` writes them.
        let cleaned = replacing(curlyApostrophes, in: unwrapQuery(query), with: "'")
        let tokens = splitWhitespace(cleaned.precomposedStringWithCanonicalMapping.lowercased())
        let searchable = { (token: String) -> Bool in
            let length = token.unicodeScalars.count
            return length >= messageTokenMinLength || (length == 2 && hasCjkWord(token))
        }
        return MessageSearchTokens(long: tokens.filter(searchable), short: tokens.filter { !searchable($0) }, words: tokens,
                                   exact: isExactQuery(query))
    }

    /// `EXACT_PHRASE_GAP`: the most whitespace between two words of an exact query in a message, a line break and
    /// its indentation. The server's index reads only hits that close.
    public static let exactPhraseGap = 16
    /// The most decomposed accents on the last letter of a phrase's word: "ệ" is two.
    public static let phraseWordAccents = 3
    static let combiningAccentClass = "[\\u0300-\\u036f\\u1ab0-\\u1aff\\u1dc0-\\u1dff\\ufe20-\\ufe2f]"

    /// Decomposed accents stay in folded text. Only a letter takes them, so a run of marks is read once from where
    /// a word ends rather than from each mark in it.
    static func accents(_ most: String) -> String { "(?:(?<=[\\p{L}\\p{N}])\(combiningAccentClass){1,\(most)})?" }
    static let between = accents(String(phraseWordAccents))

    /// `INDEX_DROPPED_ACCENTS`: the separate accents the server's index (SQLite's `remove_diacritics 1`) drops.
    /// Search reads any run of them as part of the letter before it: "resume" in "résumé".
    public static let indexDroppedAccents =
        "\u{0300}\u{0301}\u{0302}\u{0303}\u{0304}\u{0306}\u{0307}\u{0308}\u{0309}\u{030a}\u{030b}\u{030c}\u{030f}\u{0311}\u{031b}\u{0323}\u{0324}\u{0325}\u{0326}\u{0327}\u{0328}\u{032d}\u{032e}\u{0330}\u{0331}"
    static let droppedAccentUnits = Set(indexDroppedAccents.utf16)
    static func hasDroppedAccent(_ text: Units) -> Bool { text.contains { droppedAccentUnits.contains($0) } }
    static let inside = "(?:(?<=[\\p{L}\\p{N}])[\(indexDroppedAccents)]+)?"
    static let regexSpecials = Set(".*+?^${}()|[]\\".unicodeScalars)

    /// `accentedWordPattern`: `word` as a pattern that also reads it with dropped accents on its letters, and with
    /// decomposed kana voicing marks when `voiced`. A mark belongs to a kana only when the pair composes.
    static func accentedWordPattern(_ word: String, voiced: Bool = false) -> String {
        word.unicodeScalars.map { character -> String in
            let escaped = regexSpecials.contains(character) ? "\\\(character)" : String(character)
            let marks = voiced ? ["\u{3099}", "\u{309A}"].filter { (String(character) + $0).precomposedStringWithCanonicalMapping.utf16.count == 1 } : []
            return marks.isEmpty ? escaped : "\(escaped)[\(marks.joined())]?"
        }.joined(separator: inside)
    }

    /// JavaScript's `[^\S\n]`: whitespace on one line.
    static let jsLineSpace = jsSpace.replacing("\\n", with: "")
    /// Whitespace without a blank line: find in thread searches each paragraph apart.
    static let withinParagraphGap = "(?=\(jsSpace))\(jsLineSpace)*(?:\\n\(jsLineSpace)*)?"
    static let noBlankLine = "(?!\(jsLineSpace)*\\n\(jsLineSpace)*\\n)"

    /// `wordsTogether`: an exact pattern leaves word boundaries to `findPhrase`.
    static func wordsTogether(_ words: [String], exact: Bool, voiced: Bool = false) -> NSRegularExpression? {
        // A word that folds to nothing would match anywhere.
        guard words.count > 1, !words.contains(where: \.isEmpty) else { return nil }
        let escaped = words.map { accentedWordPattern($0, voiced: voiced) }
        let pattern = exact
            ? escaped.joined(separator: "\(between)\(noBlankLine)\(jsSpace){1,\(exactPhraseGap)}") + accents("")
            : "(?<![\\p{L}\\p{N}])\(escaped.joined(separator: "\(between)\(withinParagraphGap)"))\(between)(?!\(combiningAccentClass)*[\\p{L}\\p{N}])"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// `messagePhraseFinder`: finds the query's words side by side as whole words, ignoring case and accents, given
    /// the text, it lowercased in place, and it folded in place; nil for a single word. An exact query allows
    /// `exactPhraseGap` of whitespace between two words.
    static func messagePhraseFinder(_ query: String) -> (Units, Units, () -> Units) -> SearchRange? {
        let tokens = messageSearchTokens(query)
        let phrase = wordsTogether(tokens.words, exact: tokens.exact)
        // Accents typed or left out still read as written together: "cafe open" in "Café open".
        let foldedPhrase = wordsTogether(tokens.words.map { string(stripCombiningAccents(foldInPlace($0))) }, exact: tokens.exact)
        let queryNonAscii = hasNonASCII(query)
        // Apostrophes are straight in the query, and straightening keeps offsets.
        let straight = { (u: Units) in string(u.map { $0 == 0x2018 || $0 == 0x2019 ? 0x27 : $0 }) }
        return { text, plain, folded in
            if let phrase, let found = findPhrase(text, straight(plain), phrase) { return found }
            guard let foldedPhrase, queryNonAscii || text.contains(where: { $0 >= 0x80 }) else { return nil }
            return findPhrase(text, straight(folded()), foldedPhrase)
        }
    }

    /// `lowerInPlace`: "İ" lowercases to two units, which would shift every offset after it.
    static func lowerInPlace(_ text: String) -> Units {
        let lower = Units(text.lowercased().utf16)
        return lower.count == text.utf16.count ? lower : foldInPlace(text)
    }

    /// `findMessagePhrase`: where the query's words are written together in `text`, as message search reads them.
    public static func findMessagePhrase(_ text: String, query: String) -> SearchRange? {
        messagePhraseFinder(query)(Units(text.utf16), lowerInPlace(text)) { foldInPlace(text) }
    }

    /// `isMessageWordAt`: whether `range` of `text` is a whole word, as message search ranks a hit.
    public static func isMessageWordAt(_ text: String, _ range: SearchRange) -> Bool {
        let units = Units(text.utf16)
        return startsWordAt(units, range.start) && makeWordEndCheck(units)(range.end)
    }

    /// `isMessageWordStartAt`: whether `range` of `text` starts a word, as message search ranks a prefix hit.
    public static func isMessageWordStartAt(_ text: String, _ range: SearchRange) -> Bool {
        startsWordAt(Units(text.utf16), range.start)
    }

    /// Words written together, as typed, rank above the same words apart; words near each other rank above
    /// words far apart.
    static let messagePhraseBonus = 0.25
    static let messageNearBonus = 0.1
    /// About what a result row shows.
    static let messageNearSpan = 60

    public static func isMessagePhraseMatch(_ quality: Double?) -> Bool { (quality ?? 0) >= 1 + messagePhraseBonus }

    /// A message token shorter than this must start a word: "fts" is not in "drafts".
    static let messageWordStartLength = 4
    static let messagePrefix = 0.8

    /// `skipAccentsBack`: the last position at or before `from` that is not a combining accent, keeping index 0
    /// for leading marks.
    static func skipAccentsBack(_ text: Units, _ from: Int) -> Int {
        var position = from
        while position > 0, accentAt(text, position) { position -= 1 }
        return position
    }

    static func startsWordAt(_ text: Units, _ index: Int) -> Bool {
        // A token that opens with punctuation (such as ".ts") brings its own boundary.
        guard let character = sc(text, index), isAlnum(character) || isSymbol(character) else { return true }
        let previousIndex = skipAccentsBack(text, index - 1)
        return isWordStart(sc(text, skipAccentsBack(text, previousIndex - 1)), sc(text, previousIndex), character,
                           sc(text, skipAccents(text, index + 1)))
    }

    /// `makeWordEndCheck`: whether a word ends right before an index of `text`. Decomposed accents there belong
    /// to the letter before them, so "cafe" ends a word in "Café" but not "Caféteria". The accent run around the
    /// last index is kept, so hits inside one run scan it once.
    static func makeWordEndCheck(_ text: Units) -> (Int) -> Bool {
        var run = (start: 0, end: -1)
        return { end in
            if !accentAt(text, end) && !accentAt(text, end - 1) {
                return end >= text.count || (!marksContinueWord(text, end) && (!unitIsAlnum(text[end]) || startsWordAt(text, end)))
            }
            if end < run.start || end > run.end {
                var start = end
                while accentAt(text, start - 1) { start -= 1 }
                var after = end
                while accentAt(text, after) { after += 1 }
                run = (start, after)
            }
            guard run.end < text.count else { return true }
            if marksContinueWord(text, run.end) { return false }
            guard let next = sc(text, run.end), isAlnum(next) else { return true }
            // As in `foldSearchField`, the accented letter stands before the next one: "CaféTools".
            return isWordStart(sc(text, run.start - 2), sc(text, run.start - 1), next, sc(text, run.end + 1))
        }
    }

    static let fenceLine = try! NSRegularExpression(pattern: "^ {0,3}(`{3,}|~{3,})")
    static let headingLine = try! NSRegularExpression(pattern: "^ {0,3}#{1,6}(?:\(jsSpace)|$)")

    /// `headingLineEnds`: where the Markdown headings outside fenced code end. A heading renders as its own block,
    /// so a phrase cannot run from it into the next line.
    static func headingLineEnds(_ text: Units) -> Set<Int> {
        var ends = Set<Int>()
        // The open fence's marker, empty outside fenced code.
        var fence: Units = []
        var start = 0
        for line in text.split(separator: 0x0A, omittingEmptySubsequences: false) {
            let s = string(line), range = NSRange(location: 0, length: line.count)
            let opener = fenceLine.firstMatch(in: s, range: range).map { Units((s as NSString).substring(with: $0.range(at: 1)).utf16) }
            if !fence.isEmpty {
                if let opener, opener[0] == fence[0], opener.count >= fence.count { fence = [] }
            } else if let opener {
                fence = opener
            } else if headingLine.firstMatch(in: s, range: range) != nil {
                ends.insert(start + line.count)
            }
            start += line.count + 1
        }
        return ends
    }

    /// `findPhrase`: where a phrase sits in `text` at or after `from` as whole words, by the rule single words
    /// follow, and not across the end of a heading. `searched` is `text` folded in place.
    static func findPhrase(_ text: Units, _ searched: String, _ pattern: NSRegularExpression, from: Int = 0) -> SearchRange? {
        let endsWordAt = makeWordEndCheck(text)
        var headingEnds: Set<Int>?
        func crossesHeading(_ start: Int, _ end: Int) -> Bool {
            var i = start
            while i < end {
                if text[i] == 0x0A {
                    if headingEnds == nil { headingEnds = headingLineEnds(text) }
                    if headingEnds!.contains(i) { return true }
                }
                i += 1
            }
            return false
        }
        var at = from
        while let match = exec(pattern, searched, from: at) {
            let start = match.location, end = NSMaxRange(match)
            if startsWordAt(text, start) && endsWordAt(end) && !crossesHeading(start, end) { return SearchRange(start: start, end: end) }
            // A whole character on: from an emoji's second half the pattern finds this match again.
            at = start + (start < text.count && UTF16.isLeadSurrogate(text[start]) ? 2 : 1)
        }
        return nil
    }

    /// A commit SHA or UUID part: seven or more hex characters with a digit.
    static func isHexId(_ run: ArraySlice<UInt16>) -> Bool {
        run.count >= 7 && run.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || (($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x66) }
            && run.contains { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// `makeInteriorHexHitCheck`: the letters-and-digits run around a hit is kept for later hits in it, since
    /// rescanning it per hit is quadratic in a long run.
    static func makeInteriorHexHitCheck(_ text: Units) -> (Int, Int) -> Bool {
        var run = (start: 0, end: -1, hex: false)
        return { index, hitEnd in
            if hitEnd > run.end {
                var start = index
                while start > 0, unitIsAlnum(text[start - 1]) { start -= 1 }
                var end = hitEnd
                while end < text.count, unitIsAlnum(text[end]) { end += 1 }
                run = (start, end, isHexId(text[start..<min(end, text.count)]))
            }
            return run.hex && run.start < index
        }
    }

    /// What `tokenHits` looks for: plain units, or a pattern that also finds a token with decomposed accents inside.
    enum Needle {
        case plain(Units)
        case pattern(NSRegularExpression)
    }

    /// `tokenHits`: every place the needle starts in `searched`, as `indexOf` finds them. `body` returns false
    /// to stop.
    static func tokenHits(_ searched: Units, _ needle: Needle, _ body: (Int, Int) -> Bool) {
        switch needle {
        case .plain(let token):
            guard !token.isEmpty else { return }
            var found = indexOf(searched, token)
            while let index = found {
                if !body(index, index + token.count) { return }
                found = indexOf(searched, token, from: index + 1)
            }
        case .pattern(let regex):
            let text = string(searched)
            var at = 0
            while let match = exec(regex, text, from: at) {
                if !body(match.location, NSMaxRange(match)) { return }
                at = match.location + (match.location < searched.count && UTF16.isLeadSurrogate(searched[match.location]) ? 2 : 1)
            }
        }
    }

    /// `findMessageToken`: where `token` best sits in `folded`, a fold of `text`: every place it is a whole word,
    /// else a word start, else inside a word. Hits past the start of a hex ID don't count ("cafe" in "7cafe52bb8"),
    /// though a pasted SHA prefix does.
    static func findMessageToken(_ text: Units, _ folded: Units, _ token: Needle, firstOnly: Bool) -> (at: [Int], quality: Double)? {
        var quality = 0.0
        var at: [Int] = []
        let isInteriorHexHit = makeInteriorHexHitCheck(text)
        let endsWordAt = makeWordEndCheck(text)
        tokenHits(folded, token) { index, end in
            if isInteriorHexHit(index, end) { return true }
            let found = !startsWordAt(text, index) ? midWord : endsWordAt(end) ? 1 : messagePrefix
            if found > quality {
                quality = found
                at = [index]
                if firstOnly && quality == 1 { return false }
            } else if !firstOnly && found == quality {
                at.append(index)
            }
            return true
        }
        return at.isEmpty ? nil : (at, quality)
    }

    public struct MessageMatch: Equatable, Sendable {
        /// 1 for whole words, 0.8 when one only starts a word, 0.3 inside words, plus the phrase or near bonus.
        public var quality: Double
        /// Where a snippet should start to show the match.
        public var offset: Int
    }

    static func hasNonASCII(_ text: String) -> Bool { text.utf16.contains { $0 >= 0x80 } }

    /// `messageMatcher`: grades messages against a query, so message hits rank like titles: nil when a token is
    /// missing or a short one never starts a word ("fts" in "drafts"). Case and accents are ignored, as in the
    /// server's index. The query is prepared once.
    public static func messageMatcher(_ query: String) -> (String) -> MessageMatch? {
        let split = messageSearchTokens(query)
        let tokens = (split.long + split.short).map { token in
            let folded = stripCombiningAccents(foldInPlace(token))
            return (token: Units(token.utf16), folded: folded,
                    accented: try? NSRegularExpression(pattern: accentedWordPattern(string(folded))),
                    nonAscii: hasNonASCII(token),
                    mustStartWord: token.unicodeScalars.count < messageWordStartLength,
                    // Too short to search, so it only narrows: grading by it would reorder results on each keystroke
                    // while the next word is typed ("nvme s").
                    grades: split.long.contains(token))
        }
        let findTogether = messagePhraseFinder(query)
        return { text in
            let source = Units(text.utf16)
            let plain = lowerInPlace(text)
            var folded: Units?
            var quality = 1.0
            var positions: [[Int]] = []
            var decomposed: Bool?
            for t in tokens {
                var found = findMessageToken(source, plain, .plain(t.token), firstOnly: tokens.count == 1)
                // Accents typed or left out: "cafe" finds "Café", also after "cafeteria".
                if found?.quality != 1, !t.folded.isEmpty, t.nonAscii || source.contains(where: { $0 >= 0x80 }) {
                    if folded == nil { folded = foldInPlace(text) }
                    if decomposed == nil { decomposed = hasDroppedAccent(source) }
                    let needle: Needle = decomposed! ? t.accented.map(Needle.pattern) ?? .plain(t.folded) : .plain(t.folded)
                    let foldedFound = findMessageToken(source, folded!, needle, firstOnly: tokens.count == 1)
                    if let foldedFound, found == nil || foldedFound.quality >= found!.quality { found = foldedFound }
                }
                guard let found else { return nil }
                if found.quality == midWord && t.mustStartWord { return nil }
                if t.grades { quality = min(quality, found.quality) }
                positions.append(found.at)
            }
            // Written together as typed: the snippet starts there.
            let together = findTogether(source, plain) {
                if folded == nil { folded = foldInPlace(text) }
                return folded!
            }
            if let together { return MessageMatch(quality: quality + messagePhraseBonus, offset: together.start) }
            // An exact query matches only written together; a single word must be whole.
            if split.exact && (split.words.count > 1 || quality < 1) { return nil }
            // Else the shortest stretch that holds every word, so the snippet shows them all. A short filter word
            // far from the rest would push the highlighted words out of the snippet, so then it starts at them.
            let near = shortestSpan(positions)
            return MessageMatch(
                quality: split.long.count > 1 && near.length <= Double(messageNearSpan) ? quality + messageNearBonus : quality,
                offset: !split.short.isEmpty && !split.long.isEmpty && near.length > Double(messageNearSpan)
                    ? shortestSpan(Array(positions.prefix(split.long.count))).start : near.start)
        }
    }

    /// The shortest stretch of text holding one place of each word, from each word's places in order.
    static func shortestSpan(_ places: [[Int]]) -> (start: Int, length: Double) {
        if !places.isEmpty, places.allSatisfy({ $0.count == 1 }) {
            let starts = places.map { $0[0] }
            return (starts.min()!, Double(starts.max()! - starts.min()!))
        }
        let hits = places.enumerated().flatMap { word, at in at.map { (index: $0, word: word) } }.sorted { $0.index < $1.index }
        var counts = [Int](repeating: 0, count: places.count)
        var covered = 0
        var best = (start: hits.first?.index ?? 0, length: Double.infinity)
        var left = 0
        for hit in hits {
            counts[hit.word] += 1
            if counts[hit.word] == 1 { covered += 1 }
            while covered == places.count {
                let first = hits[left]
                if Double(hit.index - first.index) < best.length { best = (first.index, Double(hit.index - first.index)) }
                counts[first.word] -= 1
                if counts[first.word] == 0 { covered -= 1 }
                left += 1
            }
        }
        return best
    }

    /// `findSearchTokenRanges`: ranges of `text` holding a long message search token, for message snippets,
    /// ignoring case and accents. A short long token only counts where it starts a word.
    public static func findSearchTokenRanges(_ text: String, query: String) -> [SearchRange] {
        let split = messageSearchTokens(query)
        let source = Units(text.utf16)
        // An exact query lights up only where its words are written together.
        if split.exact && split.words.count > 1 {
            let folded = split.words.map { string(foldInPlace($0)) }
            let bare = folded.map { string(stripCombiningAccents(Units($0.utf16))) }
            let searched = string(foldInPlace(text))
            let voiced = source.contains(where: isKanaVoicingMark)
            var ranges: [SearchRange] = []
            for phraseWords in bare.joined(separator: " ") == folded.joined(separator: " ") ? [folded] : [folded, bare] {
                guard let phrase = wordsTogether(phraseWords, exact: true, voiced: voiced) else { continue }
                var found = findPhrase(source, searched, phrase)
                while let range = found {
                    ranges.append(range)
                    found = findPhrase(source, searched, phrase, from: range.end)
                }
            }
            return separateExactRanges(ranges)
        }
        // Each folded token, and whether it must start a word; a spelling any token allows mid-word lights up
        // mid-word.
        var keys: [String] = []
        var needsStart: [String: Bool] = [:]
        for token in split.long {
            let short = token.unicodeScalars.count < messageWordStartLength
            let word = foldWords(token)
            for key in [word, string(stripCombiningAccents(Units(word.utf16)))] where !key.isEmpty {
                // Some tokens fold to nothing ("´´´"), which would match everywhere.
                if needsStart[key] == nil { keys.append(key) }
                needsStart[key] = short && (needsStart[key] ?? true)
            }
        }
        guard !keys.isEmpty else { return [] }
        let field = foldSearchField(text)
        // Titles match decomposed kana ("ト\u{3099}" for "ド"), so their highlights read through the mark.
        let voiced = source.contains(where: isKanaVoicingMark)
        let decomposed = voiced || hasDroppedAccent(source)
        var ranges: [SearchRange] = []
        for token in keys {
            let needsWordStart = needsStart[token]!
            let isInteriorHexHit = makeInteriorHexHitCheck(source)
            let endsWordAt = makeWordEndCheck(source)
            let units = Units(token.utf16)
            // A token that opens with punctuation brings its own boundary, as in scoring.
            let ownBoundary = !unitIsAlnum(units[0]) && !unitIsSymbol(units[0])
            var lit = 0
            let needle: Needle = decomposed
                ? (try? NSRegularExpression(pattern: accentedWordPattern(token, voiced: voiced))).map(Needle.pattern) ?? .plain(units)
                : .plain(units)
            tokenHits(field.text, needle) { start, end in
                if start < lit { return true }
                // Keep trailing decomposed accents inside the highlight so splitSearchText never detaches them.
                let matchEnd = end > start && alnumAt(source, end - 1) ? skipAccents(source, end) : end
                // An exact single word lights up only as a whole word, as it matches.
                let skipped = split.exact ? !startsWordAt(source, start) || !endsWordAt(matchEnd)
                    : needsWordStart && !ownBoundary && !field.wordStarts[start]
                if skipped || isInteriorHexHit(start, end) { return true }
                ranges.append(SearchRange(start: start, end: matchEnd))
                lit = matchEnd
                return true
            }
        }
        return split.exact ? separateExactRanges(ranges) : mergeRanges(ranges)
    }

    /// Overlaps go, longest first; touching exact matches stay apart, so find opens on the first one alone.
    static func separateExactRanges(_ ranges: [SearchRange]) -> [SearchRange] {
        var kept: [SearchRange] = []
        for range in ranges.sorted(by: { $0.start != $1.start ? $0.start < $1.start : $0.end > $1.end })
        where range.start >= (kept.last?.end ?? 0) {
            kept.append(range)
        }
        return kept
    }

    public struct SearchTextPart: Equatable {
        public var text: String
        public var highlighted: Bool
        public var start: Int
    }

    /// `graphemeBoundary`: a bold part is shaped alone, so a cut inside किताबें or 👍🏽 draws a dotted circle or a
    /// lone swatch. Swift's characters are the graphemes T3's `graphemeCutIndex` approximates.
    static func graphemeBoundary(_ text: String, _ index: Int, forward: Bool) -> Int {
        let units = text.utf16
        guard index > 0, index < units.count, units[units.index(units.startIndex, offsetBy: index)] >= 0x80 else { return index }
        let cluster = (text as NSString).rangeOfComposedCharacterSequence(at: index)
        if cluster.location == index { return index }
        return forward ? NSMaxRange(cluster) : cluster.location
    }

    /// `splitSearchText`: `text` cut into plain and highlighted parts at sorted, non-overlapping `ranges`, widened
    /// to whole graphemes.
    public static func splitSearchText(_ text: String, _ ranges: [SearchRange]) -> [SearchTextPart] {
        let ns = text as NSString
        func slice(_ start: Int, _ end: Int) -> String { ns.substring(with: NSRange(location: start, length: end - start)) }
        var parts: [SearchTextPart] = []
        var cursor = 0
        for range in ranges {
            let start = max(cursor, graphemeBoundary(text, range.start, forward: false))
            let end = graphemeBoundary(text, range.end, forward: true)
            if end <= start { continue }
            if start > cursor { parts.append(SearchTextPart(text: slice(cursor, start), highlighted: false, start: cursor)) }
            parts.append(SearchTextPart(text: slice(start, end), highlighted: true, start: start))
            cursor = end
        }
        if cursor < ns.length || parts.isEmpty { parts.append(SearchTextPart(text: slice(cursor, ns.length), highlighted: false, start: cursor)) }
        return parts
    }

    /// The highlighted ranges `splitSearchText` draws: `ranges` widened to whole graphemes.
    public static func graphemeRanges(_ text: String, _ ranges: [SearchRange]) -> [SearchRange] {
        splitSearchText(text, ranges).filter(\.highlighted).map { SearchRange(start: $0.start, end: $0.start + $0.text.utf16.count) }
    }

    /// `findForMessageMatch` (apps/web/src/components/chat/threadFindActionBus.ts:52-75): the text find opens on
    /// for a message match: the words as written together, else the longest word as the snippet writes it, a
    /// whole word first ("Café", not "Cafe" in "Cafeteria").
    /// At 6347 (threadFindStore.ts:244-283): the longest word the snippet shows (#53011), and among its hits a whole
    /// word, then a word start, then any (#52263, #51611).
    /// The snippet collapses paragraph breaks, which find does not search across, so the words count as written
    /// together only when the server's `quality` says so (#52366).
    // ponytail: no `near` context; add it with the field
    public static func findQuery(snippet: String, query: String, quality: Double? = nil) -> String {
        let ns = snippet as NSString
        func text(_ r: SearchRange) -> String { ns.substring(with: NSRange(location: r.start, length: r.end - r.start)) }
        // An exact query finds its words as the snippet writes them together.
        if isExactQuery(query), let range = findSearchTokenRanges(snippet, query: query).first { return text(range) }
        if quality.map({ $0 >= 1 + messagePhraseBonus }) ?? true, let together = findMessagePhrase(snippet, query: query) {
            return text(together)
        }
        let long = messageSearchTokens(query).long.enumerated()
            .sorted { $0.element.utf16.count != $1.element.utf16.count ? $0.element.utf16.count > $1.element.utf16.count : $0.offset < $1.offset }
            .map(\.element)
        let word = long.first { !findSearchTokenRanges(snippet, query: $0).isEmpty } ?? long.first ?? query
        let ranges = findSearchTokenRanges(snippet, query: word)
        let shown = ranges.first { isMessageWordAt(snippet, $0) } ?? ranges.first { isMessageWordStartAt(snippet, $0) } ?? ranges.first
        return shown.map(text) ?? word
    }

    // MARK: Use (paletteSearch.ts:1876-2005)

    static let dayMs = 24.0 * 60 * 60 * 1000
    /// Both activity recency and open counts halve every two weeks.
    public static let searchRecencyHalfLifeMs = 14 * dayMs
    /// Opens closer together than this count once, so flipping between threads is not frequency.
    public static let threadOpenDedupeMs = 10.0 * 60 * 1000
    static let threadSearchPickLimit = 3
    /// Picked queries are stored this long; clients send no more.
    static let threadSearchPickMaxLength = 32
    /// Picks expire from the pick time; opening a thread another way must not extend their priority.
    static let pickWindowMs = 21 * dayMs
    /// The start of a picked query counts from three letters: "n" is too little to go on.
    static let pickPrefixMinLength = 3

    /// `pickedQuery`: `query` folded, without an exact query's quotes, and cut to the stored length without
    /// splitting an emoji in two.
    public static func pickedQuery(_ query: String) -> String {
        var cut = Units(foldQueryWords(query).utf16.prefix(threadSearchPickMaxLength))
        if let last = cut.last, UTF16.isLeadSurrogate(last) { cut.removeLast() }
        return string(cut).trimmingCharacters(in: jsSpaces)
    }

    static func decay(_ ageMs: Double) -> Double { pow(2, -max(0, ageMs) / searchRecencyHalfLifeMs) }

    /// `recordThreadOpen`: next open stats after an open at `at`. `query` is the palette query that picked the
    /// thread, when it was opened from search.
    public static func recordThreadOpen(_ previous: ThreadOpens?, at: Double, query: String?) -> ThreadOpens {
        let pick = pickedQuery(query ?? "")
        // Picks that no longer count are not kept or synced.
        let earlier = (previous?.picks ?? []).filter { at - $0.at <= pickWindowMs }
        let picks = pick.isEmpty ? earlier
            : Array(([ThreadOpens.Pick(query: pick, at: at)] + earlier.filter { $0.query != pick }).prefix(threadSearchPickLimit))
        let openedAt = previous.map { max($0.openedAt, at) } ?? at
        if let previous, at - previous.scoreTime < threadOpenDedupeMs {
            let last = previous.scoreTime
            return ThreadOpens(openedAt: openedAt, scoredAt: last != openedAt ? last : nil, score: previous.score, picks: picks)
        }
        let score = previous.map { $0.score * decay(at - $0.scoreTime) + 1 } ?? 1
        return ThreadOpens(openedAt: openedAt, scoredAt: at != openedAt ? at : nil, score: score, picks: picks)
    }

    public struct ThreadSearchSubject {
        public struct PullRequest {
            public var number: Int
            public var title: String?
            /// Values such as URLs, matched only by the whole query.
            public var references: [String]
            public init(number: Int, title: String? = nil, references: [String] = []) {
                self.number = number; self.title = title; self.references = references
            }
        }

        /// A linked issue, matched only by a query naming one: its key ("#12", "ENG-12") or its link.
        public struct Issue {
            public var displayKey: String
            public var title: String
            public var scope: String
            public var url: String
            public init(displayKey: String, title: String, scope: String, url: String) {
                self.displayKey = displayKey; self.title = title; self.scope = scope; self.url = url
            }
        }

        /// Matched only by the whole query, like references.
        public var id: String?
        public var title: String { didSet { fields = Fields() } }
        public var branch: String? { didSet { fields = Fields() } }
        public var projectTitle: String? { didSet { fields = Fields() } }
        /// Only set with two or more environments; it tells same-named threads apart.
        public var environmentLabel: String? { didSet { fields = Fields() } }
        public var pullRequests: [PullRequest] { didSet { fields = Fields() } }
        public var issues: [Issue]
        /// Latest user activity, in epoch ms.
        public var activityAt: Double?
        public var opens: ThreadOpens?
        /// An agent or system thread the user never opened or wrote in.
        public var untouchedAutomated: Bool
        /// Active and pinned threads break ties ahead of settled ones.
        public var settled: Bool
        public var pinned: Bool
        /// The prepared fields, kept across keystrokes as T3's `threadFieldsCache` keeps them per subject.
        var fields = Fields()

        public init(id: String? = nil, title: String, branch: String? = nil, projectTitle: String? = nil, environmentLabel: String? = nil,
                    pullRequests: [PullRequest] = [], issues: [Issue] = [], activityAt: Double?, opens: ThreadOpens? = nil,
                    untouchedAutomated: Bool = false, settled: Bool = false, pinned: Bool = false) {
            self.id = id; self.title = title; self.branch = branch; self.projectTitle = projectTitle
            self.environmentLabel = environmentLabel; self.pullRequests = pullRequests; self.issues = issues
            self.activityAt = activityAt; self.opens = opens
            self.untouchedAutomated = untouchedAutomated; self.settled = settled; self.pinned = pinned
        }

        final class Fields {
            var list: [WeightedSearchField]?
            var charMask = 0
            var wordStartMask = 0
            var bigramMask = 0
            var maskReady = false
        }
    }

    /// Use reorders matches of about the same quality but never turns a mid-word hit on a busy thread into a
    /// better result than a whole word on a quiet one.
    static let useBoostLimit = 2.5
    static let untouchedAutomatedBoost = 0.65
    static let pinnedBoost = 0.15
    static let settledPenalty = 0.15

    /// 1 for a stale, never-opened thread, about 2 for one active today, up to 2.5 for threads opened often.
    /// Untouched agent or scheduled threads stay below threads people engaged with.
    static func threadUsageBoost(_ thread: ThreadSearchSubject, now: Double) -> Double {
        min(useBoostLimit, threadUse(thread, now: now))
    }

    /// `threadUse`: use before the cap, which orders threads whose capped scores tie.
    static func threadUse(_ thread: ThreadSearchSubject, now: Double) -> Double {
        if thread.untouchedAutomated { return untouchedAutomatedBoost }
        let recency = thread.activityAt.map { decay(now - $0) } ?? 0
        let opens = thread.opens.map { $0.score * decay(now - $0.scoreTime) } ?? 0
        let opensBoost = opens > 0 ? 0.5 * log2(1 + opens) : 0
        return 1 + recency + opensBoost + (thread.pinned ? pinnedBoost : 0) - (thread.settled ? settledPenalty : 0)
    }

    // MARK: Ranking (paletteSearch.ts:2007-2915)

    /// A ranked match for a thread, a command or a setting.
    public struct SearchMatch {
        /// Match quality times use; what results sort by.
        public var score: Double
        /// Match quality alone.
        public var quality: Double
        /// The quality its group ranks by, when lower.
        public var groupQuality: Double?
        /// Every token matched at a word start.
        public var strong: Bool
        /// Matched ranges in the title.
        public var ranges: [SearchRange]
        /// Why the thread matched when its title shows no match. Built on demand, for the rows shown.
        public var explain: (() -> SearchMatchHint?)?
        /// When the thread was picked for this query, while that pick lasts.
        public var pickedAt: Double?
        /// Picked for exactly this query.
        public var pickedExactly = false
        /// A thread's use past the cap; breaks ties between equal scores.
        public var use: Double?
        /// Every word matched whole; nil for commands, which count a whole-word quality.
        public var wholeWords: Bool?
        /// Linked to the pull request or issue the query names.
        public var linked = false
        /// Settled threads yield equal-score ties to active ones.
        public var settled = false

        public init(score: Double, quality: Double, groupQuality: Double? = nil, strong: Bool, ranges: [SearchRange],
                    explain: (() -> SearchMatchHint?)? = nil, pickedAt: Double? = nil, pickedExactly: Bool = false) {
            self.score = score; self.quality = quality; self.groupQuality = groupQuality; self.strong = strong
            self.ranges = ranges; self.explain = explain; self.pickedAt = pickedAt; self.pickedExactly = pickedExactly
        }
    }

    public struct SearchMatchHint: Equatable {
        /// `pull-request`, `issue`, `branch`, `project`, `environment` or `reference`.
        public var field: String
        public var label: String
        public var text: String
        public var ranges: [SearchRange]
        public init(field: String, label: String, text: String, ranges: [SearchRange]) {
            self.field = field; self.label = label; self.text = text; self.ranges = ranges
        }
    }

    static let referencePrefixMin = 8

    /// A number is never cut short: ".../pull/2288" is not pull request 22889.
    static func notCut(_ text: Units, _ end: Int) -> Bool { end >= text.count || !unitIsDigit(text[end]) }

    static func matchesReferenceValue(_ reference: String, _ query: Units, anywhere: Bool) -> Bool {
        let folded = Units(reference.lowercased().utf16)
        if !anywhere { return !reference.isEmpty && starts(folded, with: query, at: 0) }
        // A pasted link may go on past the reference: ".../pull/22889/files".
        if let at = indexOf(folded, query), notCut(folded, at + query.count) { return true }
        return starts(query, with: folded, at: 0) && notCut(query, folded.count)
    }

    /// `matchReference`: IDs and URLs have many word starts, so a reference needs a long prefix, or any long part
    /// holding a digit.
    static func matchReference(_ referenceQuery: String, anywhere: Bool, _ thread: ThreadSearchSubject) -> SearchFieldsMatch? {
        let query = Units(referenceQuery.utf16)
        let hit = (thread.id.map { matchesReferenceValue($0, query, anywhere: anywhere) } ?? false)
            || thread.pullRequests.contains { $0.references.contains { matchesReferenceValue($0, query, anywhere: anywhere) } }
        return hit ? SearchFieldsMatch(quality: 0.6, wholeWords: false, strong: true, primaryRanges: []) : nil
    }

    static let itemRoute = "\\/(?:pulls?|pull-requests|issues?|merge_requests)\\/(?:[0-9]+|[a-z][a-z0-9_]*-[0-9]+)(?=[/?#]|$)"
    static let hasItemRoute = try! NSRegularExpression(pattern: itemRoute)
    static let linkPattern = try! NSRegularExpression(pattern: "^(?:https?:\\/\\/[^\(jsSpace.dropFirst().dropLast())/]+|[^\(jsSpace.dropFirst().dropLast())/]+\\.[^\(jsSpace.dropFirst().dropLast())/]+)\\/\(jsNotSpace)+$")
    /// The last item route wins, so an owner or repo named "issues" is not cut.
    static let throughLastItemRoute = try! NSRegularExpression(pattern: "^.*\(itemRoute)")
    static let schemePrefix = try! NSRegularExpression(pattern: "^https?:\\/\\/")
    static let queryOrFragment = try! NSRegularExpression(pattern: "[?#].*$")
    static let trailingSlashes = try! NSRegularExpression(pattern: "\\/+$")

    /// `canonicalLink`: a link without its scheme and anything past the item: ".../pull/12/files?w=1" is ".../pull/12".
    static func canonicalLink(_ link: String) -> String {
        let bare = replacing(trailingSlashes, in: replacing(queryOrFragment, in: replacing(schemePrefix, in: link.lowercased())))
        return exec(throughLastItemRoute, bare).map { (bare as NSString).substring(with: $0) } ?? bare
    }

    /// `referencesNameLink`: whether references name the same item as a link, so a Files-tab URL matches the item's URL.
    public static func referencesNameLink(_ references: [String], _ link: String) -> Bool {
        let canonical = canonicalLink(link)
        return references.contains { canonicalLink($0) == canonical }
    }

    enum LinkedItemQuery: Equatable {
        case key(kind: String?, key: String)
        case scoped(String)
        case link(String)
    }

    static let numberQuery = try! NSRegularExpression(pattern: "^(?:(pr|pull request|pull|issue)\(jsSpace)*)?#?\(jsSpace)*([0-9]+)$")
    static let keyQuery = try! NSRegularExpression(pattern: "^[a-z][a-z0-9_]*-[0-9]+$")
    static let scopedQuery = try! NSRegularExpression(pattern: "^[A-Za-z0-9_.-]+(?:\\/[A-Za-z0-9_.-]+)+#[0-9]+$")

    @MainActor private static var lastLinkedItemQuery: (query: String, parsed: LinkedItemQuery?)?

    /// `parseLinkedItemQuery`: what a query names when it is a pull request or issue as a whole: a number with or
    /// without "#", "pr", or "issue"; a key ("ENG-12"); "owner/repo#12"; or a link. Anything else is nil.
    @MainActor static func parseLinkedItemQuery(_ normalizedQuery: String) -> LinkedItemQuery? {
        if let last = lastLinkedItemQuery, sameUnits(last.query, normalizedQuery) { return last.parsed }
        let query = (exactPhrase(normalizedQuery) ?? normalizedQuery).trimmingCharacters(in: jsSpaces)
        let ns = query as NSString
        let parsed: LinkedItemQuery?
        if let number = numberQuery.firstMatch(in: query, range: NSRange(location: 0, length: ns.length)) {
            let kind = number.range(at: 1).location == NSNotFound ? nil : ns.substring(with: number.range(at: 1)) == "issue" ? "issue" : "pr"
            parsed = .key(kind: kind, key: ns.substring(with: number.range(at: 2)))
        } else if test(keyQuery, query) {
            parsed = .key(kind: "issue", key: query)
        } else if test(scopedQuery, query) && !(test(linkPattern, query) && test(hasItemRoute, query)) {
            // "host/owner/repo/issues/7#123" is a link with a fragment, not a scoped reference.
            parsed = .scoped(query)
        } else if test(linkPattern, query) {
            parsed = .link(canonicalLink(query))
        } else {
            parsed = nil
        }
        lastLinkedItemQuery = (normalizedQuery, parsed)
        return parsed
    }

    static func linkedItemQueryNames(_ query: LinkedItemQuery, _ key: String, _ kind: String, _ references: [String]) -> Bool {
        switch query {
        case .key(let queryKind, let queryKey): queryKey == key && (queryKind ?? kind) == kind
        case .scoped(let scoped): references.contains { $0.lowercased() == scoped }
        case .link(let link): references.contains { canonicalLink($0) == link }
        }
    }

    /// `findNamedThreadPullRequest`: the pull request named by the whole search query, using the same matching
    /// as search ranking.
    @MainActor public static func findNamedThreadPullRequest(_ normalizedQuery: String, _ pullRequests: [ThreadSearchSubject.PullRequest]) -> ThreadSearchSubject.PullRequest? {
        guard !pullRequests.isEmpty, let query = parseLinkedItemQuery(normalizedQuery) else { return nil }
        return pullRequests.first { linkedItemQueryNames(query, String($0.number), "pr", $0.references) }
    }

    /// `linkedItemHint`: the linked pull request or issue the whole query names, as a hint for the result row.
    static func linkedItemHint(_ query: LinkedItemQuery, _ thread: ThreadSearchSubject) -> SearchMatchHint? {
        for pullRequest in thread.pullRequests where linkedItemQueryNames(query, String(pullRequest.number), "pr", pullRequest.references) {
            let name = "#\(pullRequest.number)"
            let title = pullRequest.title.flatMap { $0.isEmpty ? nil : $0 }
            return SearchMatchHint(field: "pull-request", label: "PR", text: title.map { "\(name) \($0)" } ?? name,
                                   ranges: [SearchRange(start: 0, end: name.utf16.count)])
        }
        for issue in thread.issues {
            var key = issue.displayKey.lowercased()
            if key.hasPrefix("#") { key.removeFirst() }
            let scoped = issue.displayKey.hasPrefix("#") ? [issue.scope + issue.displayKey] : []
            if linkedItemQueryNames(query, key, "issue", [issue.url] + scoped) {
                return SearchMatchHint(field: "issue", label: "Issue",
                                       text: issue.title.isEmpty ? issue.displayKey : "\(issue.displayKey) \(issue.title)",
                                       ranges: [SearchRange(start: 0, end: issue.displayKey.utf16.count)])
            }
        }
        return nil
    }

    /// Most threads' branches start with the app's own worktree prefix ("t3/", and "t3code/" before it, "t3-<hex>"
    /// when a "t3" branch blocks nested refs), so only before more text does it come off.
    static let worktreeBranchPrefix = try! NSRegularExpression(pattern: "^(?:(?:t3|t3code)/(?=\(jsNotSpace))|t3-(?=[0-9a-f]{8}$))")
    /// The flat prefix anywhere in a query while its hex is still being typed, so "t3-abcd" reaches the stripped branch.
    static let flatBranchQueryPrefix = try! NSRegularExpression(pattern: "(^| )t3-(?=[0-9a-f]{1,8}(?: |$))")
    static let pullRequestPrefix = try! NSRegularExpression(pattern: "^(?:pr|pull request|pull)\(jsSpace)*(?=#?[0-9])")
    static let hashPrefix = try! NSRegularExpression(pattern: "^#\(jsSpace)*")

    static func searchableBranch(_ branch: String?) -> String? {
        branch.flatMap { $0.isEmpty ? nil : replacing(worktreeBranchPrefix, in: $0) }
    }

    /// `matchHint`: the field that explains a match whose title shows none: the first that holds the whole query,
    /// else, past the words the project or environment holds, the first that holds the rest ("lakebed perf" in
    /// project "lakebed" with the PR title "perf: …"), or the project when those two hold every word but filler.
    @MainActor static func matchHint(_ normalizedQuery: String, _ thread: ThreadSearchSubject, typos: Bool) -> SearchMatchHint? {
        let candidates: [(String, String, String?)] = thread.pullRequests.map {
            ("pull-request", "PR", "#\($0.number)" + ($0.title.map { $0.isEmpty ? "" : " \($0)" } ?? ""))
        } + [("branch", "Branch", searchableBranch(thread.branch)), ("project", "Project", thread.projectTitle),
             ("environment", "Environment", thread.environmentLabel)]
        let holds = { (text: String, query: String) in
            matchSearchFields(query, [WeightedSearchField(value: text, weight: 1)], typos: typos)?.primaryRanges
        }
        let hintFor = { (query: String) -> SearchMatchHint? in
            for (field, label, text) in candidates {
                if let text, !text.isEmpty, let ranges = holds(text, query) {
                    return SearchMatchHint(field: field, label: label, text: text, ranges: ranges)
                }
            }
            return nil
        }
        if let whole = hintFor(normalizedQuery) { return whole }
        let info = queryTokens(normalizedQuery)
        let project = thread.projectTitle.flatMap { $0.isEmpty ? nil : $0 }
        let environment = thread.environmentLabel.flatMap { $0.isEmpty ? nil : $0 }
        var projectRanges: [SearchRange] = []
        var rest: [String] = []
        var words = 0
        for token in info.tokens {
            if info.fillerOptional && fillerWords.contains(token) { continue }
            words += 1
            if let project, let inProject = holds(project, token) { projectRanges += inProject }
            else if environment == nil || holds(environment!, token) == nil { rest.append(token) }
        }
        if rest.count == words { return nil }
        if !rest.isEmpty { return hintFor(rest.joined(separator: " ")) }
        guard let project, !projectRanges.isEmpty else { return nil }
        return SearchMatchHint(field: "project", label: "Project", text: project, ranges: mergeRanges(projectRanges))
    }

    @MainActor static func threadSearchFields(_ thread: ThreadSearchSubject) -> ThreadSearchSubject.Fields {
        let cache = thread.fields
        if cache.list != nil { return cache }
        var fields = [WeightedSearchField(value: thread.title, weight: 1, midWord: true)]
        for pullRequest in thread.pullRequests {
            fields.append(WeightedSearchField(value: "#\(pullRequest.number)", weight: 1))
            if let title = pullRequest.title, !title.isEmpty { fields.append(WeightedSearchField(value: title, weight: 0.5)) }
        }
        if let branch = searchableBranch(thread.branch), !branch.isEmpty { fields.append(WeightedSearchField(value: branch, weight: 0.6)) }
        if let project = thread.projectTitle, !project.isEmpty { fields.append(WeightedSearchField(value: project, weight: 0.25, context: true)) }
        if let env = thread.environmentLabel, !env.isEmpty { fields.append(WeightedSearchField(value: env, weight: 0.25, context: true)) }
        cache.list = fields
        return cache
    }

    static func finalizeThreadMask(_ prepared: ThreadSearchSubject.Fields) {
        var charMask = 0, wordStartMask = 0, bigramMask = 0
        for weighted in prepared.list ?? [] where !weighted.value.isEmpty {
            guard let field = weighted.prepared else { return }
            charMask |= field.charMask
            wordStartMask |= field.wordStartMask
            bigramMask |= field.bigramMask
        }
        prepared.charMask = charMask
        prepared.wordStartMask = wordStartMask
        prepared.bigramMask = bigramMask
        prepared.maskReady = true
    }

    struct PreparedThreadQuery {
        let query: String
        let fieldQuery: String
        let fieldQueryTokens: PreparedQueryTokens
        let fieldHasSpace: Bool
        let linkedItemQuery: LinkedItemQuery?
        let referenceQuery: String
        let canMatchReference: Bool
        let referenceAnywhere: Bool
        let picked: String
    }

    @MainActor private static var lastThreadQuery: PreparedThreadQuery?

    /// `prepareThreadQuery`: strip pull request prefixes and the worktree prefix so queries match the stored fields.
    @MainActor static func prepareThreadQuery(_ normalizedQuery: String) -> PreparedThreadQuery {
        if let last = lastThreadQuery, sameUnits(last.query, normalizedQuery) { return last }
        let phrase = exactPhrase(normalizedQuery)
        let stripped = replacing(flatBranchQueryPrefix, in: replacing(worktreeBranchPrefix, in: replacing(hashPrefix, in: replacing(pullRequestPrefix, in: phrase ?? normalizedQuery))),
                                 with: "$1")
        let fieldQuery = phrase == nil || stripped.isEmpty ? stripped : "\"\(stripped)\""
        let referenceQuery = phrase ?? normalizedQuery
        let canMatchReference = referenceQuery.utf16.count >= referencePrefixMin
        let fieldQueryTokens = queryTokens(fieldQuery)
        let prepared = PreparedThreadQuery(query: normalizedQuery, fieldQuery: fieldQuery, fieldQueryTokens: fieldQueryTokens,
                                           fieldHasSpace: fieldQuery.contains(" "), linkedItemQuery: parseLinkedItemQuery(normalizedQuery),
                                           referenceQuery: referenceQuery, canMatchReference: canMatchReference,
                                           referenceAnywhere: canMatchReference && referenceQuery.unicodeScalars.contains(where: isDigit),
                                           picked: pickedQuery(normalizedQuery))
        lastThreadQuery = prepared
        return prepared
    }

    static func threadMaskMayMatch(_ prepared: ThreadSearchSubject.Fields, _ queryInfo: PreparedQueryTokens, typos: Bool) -> Bool {
        if queryInfo.phrase != nil {
            return (prepared.charMask & queryInfo.phraseCharMask) == queryInfo.phraseCharMask
                && (prepared.bigramMask & queryInfo.phraseBigramMask) == queryInfo.phraseBigramMask
        }
        if !typos {
            if (prepared.charMask & queryInfo.requiredCharMask) != queryInfo.requiredCharMask { return false }
            if (prepared.bigramMask & queryInfo.requiredBigramMask) == queryInfo.requiredBigramMask { return true }
            // Missing bigrams can still match through joined words on the title.
            guard let primary = prepared.list?.first?.prepared else { return false }
            for token in queryInfo.preparedTokens where !(queryInfo.fillerOptional && token.isFiller) {
                if (prepared.bigramMask & token.bigramMask) == token.bigramMask { continue }
                if token.length < 2 || (primary.charMask & token.charMask) != token.charMask
                    || (token.firstWordBit != 0 && (primary.wordStartMask & token.firstWordBit) == 0) {
                    return false
                }
            }
            return true
        }
        for token in queryInfo.preparedTokens where !(queryInfo.fillerOptional && token.isFiller) {
            let missing = token.charMask & ~prepared.charMask
            if missing != 0 && (token.length < 3 || !token.hasLetter || (missing & (missing - 1)) != 0
                || (token.typoStartMask != 0 && (prepared.wordStartMask & token.typoStartMask) == 0)) {
                return false
            }
        }
        return true
    }

    /// `scoreThreadSearch`: a thread's score for a normalized query, or nil when it doesn't match. Titles and pull
    /// request numbers count fully, pull request titles and branches less, project and environment names least.
    /// `picks` off where a pick would show up unexplained.
    @MainActor public static func scoreThreadSearch(_ normalizedQuery: String, _ thread: ThreadSearchSubject, now: Double,
                                                    typos: Bool = false, picks: Bool = true) -> SearchMatch? {
        let prepared = threadSearchFields(thread)
        let pq = prepareThreadQuery(normalizedQuery)
        var fieldMatch: SearchFieldsMatch?
        if !prepared.maskReady || threadMaskMayMatch(prepared, pq.fieldQueryTokens, typos: typos) {
            fieldMatch = matchSearchFields(pq.fieldQuery, prepared.list ?? [], typos: typos, prepared: pq.fieldQueryTokens)
            if fieldMatch == nil && !prepared.maskReady { finalizeThreadMask(prepared) }
        }
        let linkedHint = pq.linkedItemQuery.flatMap { linkedItemHint($0, thread) }
        let referenceMatch = fieldMatch != nil || linkedHint != nil || !pq.canMatchReference ? nil
            : matchReference(pq.referenceQuery, anywhere: pq.referenceAnywhere, thread)
        // A thread linked to the pull request or issue the query names ranks above every thread that only mentions it.
        let match = linkedHint != nil
            ? SearchFieldsMatch(quality: wholeName, wholeWords: true, strong: true, primaryRanges: fieldMatch?.primaryRanges ?? [])
            : fieldMatch ?? referenceMatch
        guard let match else { return nil }
        // A row whose title shows no match must say why. With several words, one that cannot is a coincidence and is
        // left out; a single word always sits in the field that matched it, so its hint waits until the row shows.
        let titleShowsMatch = !match.primaryRanges.isEmpty
        let checkHint = !titleShowsMatch && referenceMatch == nil && linkedHint == nil && pq.fieldHasSpace
        let checkedHint = checkHint ? matchHint(pq.fieldQuery, thread, typos: typos) : nil
        if checkHint && checkedHint == nil { return nil }
        let pick = !picks || thread.opens?.picks.isEmpty != false ? nil : activePick(thread, picked: pq.picked, now: now)
        let use = threadUse(thread, now: now)
        let fieldQuery = pq.fieldQuery
        var result = SearchMatch(score: match.quality * min(useBoostLimit, use), quality: match.quality,
                                 // A thread's whole title never lifts its group over a command or project of that name:
                                 // every new thread is titled "New thread" for a while.
                                 groupQuality: min(match.quality, wholeName - 0.01),
                                 strong: match.strong, ranges: match.primaryRanges)
        if !titleShowsMatch {
            result.explain = {
                linkedHint ?? (referenceMatch != nil ? SearchMatchHint(field: "reference", label: "ID or link", text: normalizedQuery, ranges: [])
                    : (checkedHint ?? matchHint(fieldQuery, thread, typos: typos)))
            }
        }
        result.use = use
        result.wholeWords = match.wholeWords
        if let pick {
            result.pickedAt = pick.at
            result.pickedExactly = pick.query == pq.picked
        }
        result.linked = linkedHint != nil
        result.settled = thread.settled
        return result
    }

    /// The latest pick of the thread for this query, while it lasts: the latest exact pick, else the latest pick
    /// the query starts. `picked` is the query cut as stored.
    static func activePick(_ thread: ThreadSearchSubject, picked query: String, now: Double) -> ThreadOpens.Pick? {
        let prefix = query.utf16.count >= pickPrefixMinLength
        var exact: ThreadOpens.Pick?, latest: ThreadOpens.Pick?
        for pick in thread.opens?.picks ?? [] where now - pick.at <= pickWindowMs {
            if pick.query == query {
                if exact == nil || pick.at > exact!.at { exact = pick }
                if latest == nil || pick.at > latest!.at { latest = pick }
            } else if prefix && pick.query.hasPrefix(query) {
                if latest == nil || pick.at > latest!.at { latest = pick }
            }
        }
        return exact ?? latest
    }

    /// When the user last used a thread: their last message or their last open.
    public static func threadRecentUse(_ thread: ThreadSearchSubject) -> Double {
        max(thread.activityAt ?? 0, thread.opens?.openedAt ?? 0)
    }

    /// A thread that keeps using the word outweighs a recent passing mention: hits count for more than recency or
    /// use (21 hits about 5.5, one hit 2).
    static func messageMatchWeight(_ hits: Int) -> Double { 1 + log2(1 + Double(hits)) }
    static let userMessageSourceBoost = 1.35

    /// `rankMessageMatches`: `withoutTitleMatches` reserves message rows for threads with a better match in their
    /// messages. `source` is "user" or "assistant".
    @MainActor public static func rankMessageMatches<T>(_ matches: [T], quality: (T) -> Double?, hits: (T) -> Int?,
                                                        messageCreatedAt: (T) -> String?, source: (T) -> String? = { _ in nil },
                                                        subjectOf: (T) -> ThreadSearchSubject?,
                                                        normalizedQuery: String, now: Double, picks: Bool = true,
                                                        withoutTitleMatches: Bool = false) -> [T] {
        let picked = pickedQuery(normalizedQuery)
        let scored = matches.enumerated().compactMap { index, match -> (match: T, quality: Double, tier: Int, pickedAt: Double, score: Double, at: String, index: Int)? in
            guard let subject = subjectOf(match) else { return nil }
            // Older servers send no quality; their matches count as words.
            let q = quality(match) ?? 1
            let tier = isMessagePhraseMatch(q) ? 2 : q >= messagePrefix ? 1 : 0
            if withoutTitleMatches, let title = scoreThreadSearch(normalizedQuery, subject, now: now, picks: false),
               tier < 2 || title.quality >= wholeName {
                return nil
            }
            let boost = source(match) == "user" ? userMessageSourceBoost : 1
            return (match, q, tier, picks ? activePick(subject, picked: picked, now: now)?.at ?? 0 : 0,
                    messageMatchWeight(hits(match) ?? 1) * threadUsageBoost(subject, now: now) * boost, messageCreatedAt(match) ?? "", index)
        }
        return scored.sorted { l, r in
            if l.tier != r.tier { return l.tier > r.tier }
            if l.pickedAt != r.pickedAt { return l.pickedAt > r.pickedAt }
            if l.quality != r.quality { return l.quality > r.quality }
            if l.score != r.score { return l.score > r.score }
            if l.at != r.at { return l.at > r.at }
            return l.index < r.index
        }.map(\.match)
    }

    /// Palette limits shared by web and mobile.
    public static let paletteThreadLimit = 20
    public static let paletteMessageLimit = 10
    /// Next to matching threads, other groups show only their best few rows.
    public static let paletteSecondaryLimit = 3

    public static func isWholeNameMatch(_ quality: Double) -> Bool { quality >= wholeName }

    /// Whole words and prefixes share a class so "Compact" does not lift settings over "Compaction".
    static func matchClass(_ quality: Double) -> Int {
        isWholeNameMatch(quality) ? 3 : quality >= 0.7 ? 2 : quality >= 0.4 ? 1 : 0
    }

    /// `compareSearchGroupMatches`, negative when `left` ranks first: linked threads lead; picks reorder word
    /// matches without passing whole-name matches; use reorders equal match classes without crossing classes or
    /// lifting prefixes over whole words.
    static func compareSearchGroupMatches(_ left: SearchMatch, _ right: SearchMatch) -> Double {
        var delta = Double((right.linked ? 1 : 0) - (left.linked ? 1 : 0))
        if delta != 0 { return delta }
        let rightClass = matchClass(right.quality), leftClass = matchClass(left.quality)
        delta = Double(min(rightClass, 2) - min(leftClass, 2))
        if delta != 0 { return delta }
        delta = (right.pickedExactly ? right.pickedAt ?? 0 : 0) - (left.pickedExactly ? left.pickedAt ?? 0 : 0)
        if delta != 0 { return delta }
        delta = Double(rightClass - leftClass)
        if delta != 0 { return delta }
        delta = (right.pickedAt ?? 0) - (left.pickedAt ?? 0)
        if delta != 0 { return delta }
        delta = Double(((right.wholeWords ?? (right.quality >= wholeWord)) ? 1 : 0) - ((left.wholeWords ?? (left.quality >= wholeWord)) ? 1 : 0))
        if delta != 0 { return delta }
        delta = right.score - left.score
        if delta != 0 { return delta }
        delta = Double((left.settled ? 1 : 0) - (right.settled ? 1 : 0))
        if delta != 0 { return delta }
        return (right.use ?? 0) - (left.use ?? 0)
    }

    /// `rankSearchGroups`: groups by match class, so typing stays stable and thread use never outweighs equal
    /// commands. Typos are tried only without word-start matches: they add noise beside real matches.
    @MainActor public static func rankSearchGroups<G, T>(_ groups: [(group: G, items: [T])],
                                                         score: (T, Bool, G) -> SearchMatch?) -> [(group: G, ranked: [(item: T, match: SearchMatch)])] {
        func rank(_ typos: Bool) -> (hasStrong: Bool, groups: [(group: G, items: [(item: T, match: SearchMatch, order: Int)], best: Int, order: Int)]) {
            var hasStrong = false
            var matched: [(group: G, items: [(item: T, match: SearchMatch, order: Int)], best: Int, order: Int)] = []
            for (groupIndex, entry) in groups.enumerated() {
                var kept: [(item: T, match: SearchMatch, order: Int)] = []
                var best = -1
                for (itemIndex, item) in entry.items.enumerated() {
                    guard let match = score(item, typos, entry.group) else { continue }
                    if match.strong { hasStrong = true }
                    best = max(best, matchClass(match.groupQuality ?? match.quality))
                    kept.append((item, match, itemIndex))
                }
                if best >= 0 { matched.append((entry.group, kept, best, groupIndex)) }
            }
            return (hasStrong, matched)
        }
        var result = rank(false)
        if !result.hasStrong { result = rank(true) }
        return result.groups.sorted { $0.best != $1.best ? $0.best > $1.best : $0.order < $1.order }.map { entry in
            (group: entry.group, ranked: entry.items.sorted { l, r in
                let delta = compareSearchGroupMatches(l.match, r.match)
                return delta != 0 ? delta < 0 : l.order < r.order
            }.map { (item: $0.item, match: $0.match) })
        }
    }

    /// `rankSearchGroups` for a single list.
    @MainActor public static func rankSearchItems<T>(_ items: [T], score: (T, Bool) -> SearchMatch?) -> [(item: T, match: SearchMatch)] {
        rankSearchGroups([(group: 0, items: items)], score: { item, typos, _ in score(item, typos) }).first?.ranked ?? []
    }

    static let keywordQuality = 0.65
    /// Below this, keyword prefixes match too much: "co" or "pro" would list most settings. A short query still
    /// matches a keyword it equals ("pr").
    static let keywordQueryMinLength = 4

    /// `scoreSearchTerms`: keywords count less so hidden terms can't lift a group above a matching name, and short
    /// queries need whole keywords.
    @MainActor public static func scoreSearchTerms(_ normalizedQuery: String, _ terms: [String], typos: Bool = false) -> SearchMatch? {
        let queryInfo = queryTokens(normalizedQuery)
        let short = queryInfo.shortKeyword
        let fields = terms.enumerated().map { index, value in
            index == 0 ? WeightedSearchField(value: value, weight: 1)
                // An alias typed in full ("pr") is deliberate, above a mere name prefix.
                : WeightedSearchField(value: value, weight: short ? 0.8 : 0.6, wholeWords: short, keyword: true)
        }
        guard let match = matchSearchFields(normalizedQuery, fields, typos: typos, prepared: queryInfo) else { return nil }
        // Below the word-start class: a match only in hidden keywords must not put its group above a result whose
        // name matches. Inside the group an exact alias still beats a name prefix.
        return SearchMatch(score: match.quality, quality: match.quality,
                           groupQuality: match.primaryRanges.isEmpty ? min(match.quality, keywordQuality) : nil,
                           strong: match.strong, ranges: match.primaryRanges)
    }

    /// `projectSearchPathTerm`: the searchable end of a workspace path, without a home folder like `/Users/name`,
    /// `/home/name`, `/var/home/name`, `/mnt/c/Users/name`, `/root` or `C:\Users\name`, so user names don't match
    /// every project.
    public static func projectSearchPathTerm(_ workspaceRoot: String) -> String {
        var normalized = workspaceRoot.replacingOccurrences(of: "\\", with: "/")
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if let first = normalized.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
           normalized.unicodeScalars.dropFirst().first == ":" {
            normalized.removeFirst(2)
        }
        let segments = normalized.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return "" }
        let lower = segments.map { $0.lowercased() }
        var start = 0
        if lower[0] == "users" || lower[0] == "home" {
            start = min(2, segments.count)
        } else if lower[0] == "root" {
            start = 1
        } else if lower[0] == "var" && lower.count > 1 && lower[1] == "home" {
            start = min(3, segments.count)
        } else if lower[0] == "mnt" && lower.count > 2 && lower[1].count == 1 && lower[2] == "users" {
            start = min(4, segments.count)
        }
        return segments[start...].joined(separator: "/")
    }
}

extension PaletteScoring {
    /// `buildThreadSearchSubject` (packages/client-runtime/src/state/threadSearch.ts at 6347): what the palette ranks
    /// a thread shell by. Pass the environment label only with two or more environments.
    @MainActor public static func threadSearchSubject(_ thread: ThreadShell, projectTitle: String?, environmentLabel: String? = nil) -> ThreadSearchSubject {
        // What the user wrote, not agent wakes or task notices in the user role. A thread the user never wrote in
        // counts from its creation. T3 falls back to the latest user-role message where a server omits the field,
        // but every server this app supports sends it (since 2861, 1302ccacbd), so nil here is its null.
        let activity = (thread.latestUserAuthoredMessageAt ?? thread.createdAt).epochMs.map(Double.init)
        let local = ThreadOpenLog.localOpenedAt(thread.id) ?? 0
        let server = thread.opens.value
        // This client's own latest open counts too: the server merged it, or ignores opens.
        // The server's score stays dated by its own `scoredAt ?? openedAt` (6316 threadSearch.ts:352-366).
        let opens = local > (server?.openedAt ?? 0)
            ? ThreadOpens(openedAt: local, scoredAt: server?.scoreTime, score: server?.score ?? 1, picks: server?.picks ?? []) : server
        // An agent or scheduled thread nobody wrote in or opened stays below threads people engaged with.
        let untouchedAutomated = thread.latestUserMessageAt != nil && thread.latestUserAuthoredMessageAt == nil && opens == nil
        let issues = (thread.issues?.values ?? []).map {
            ThreadSearchSubject.Issue(displayKey: $0.displayKey, title: $0.title, scope: $0.scope, url: $0.url)
        }
        return ThreadSearchSubject(id: thread.id.localId.rawValue, title: thread.title, branch: thread.branch, projectTitle: projectTitle,
                                   environmentLabel: environmentLabel, pullRequests: searchPullRequests(thread), issues: issues,
                                   activityAt: activity?.isFinite == true ? activity : nil, opens: opens,
                                   untouchedAutomated: untouchedAutomated, settled: thread.settledOverride == .settled,
                                   pinned: thread.pinnedAt != nil)
    }

    /// `threadSearchPullRequests` (packages/shared/src/threadPullRequests.ts:23-53): every pull request matches by
    /// number and link, only the newest three by title.
    static func searchPullRequests(_ thread: ThreadShell) -> [ThreadSearchSubject.PullRequest] {
        ThreadPullRequests.searchPullRequests(thread).map { .init(number: $0.number, title: $0.title, references: $0.references) }
    }
}
