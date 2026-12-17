import Foundation

/// Find in thread's matching (packages/shared/src/threadSearch.ts): T3 lower-cases both sides (a final sigma
/// counts as a sigma), keeps a character whose lower case changes its length, and takes non-overlapping
/// matches left to right. Offsets are UTF-16, as in JavaScript, so the occurrence numbers agree with the
/// server's `countThreadSearchOccurrences`.
public enum ThreadFindText {
    /// At 6347 (threadSearch.ts): whitespace in the query matches any run of whitespace (#51477), a query typed with
    /// or without combining accents finds both forms, and a match never ends inside a character.
    public static func occurrences(_ text: String, _ query: String) -> [NSRange] {
        guard !text.isEmpty, !query.isEmpty else { return [] }
        let haystack = fold(text)
        let compiled = compile(query)
        if let pattern = compiled.pattern { return scan(pattern, haystack) }
        let needle = compiled.folded
        guard needle.count <= haystack.count, let first = needle.first else { return [] }
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor <= haystack.count - needle.count {
            guard let start = haystack[cursor...].firstIndex(of: first), start <= haystack.count - needle.count else { break }
            if haystack[start..<start + needle.count].elementsEqual(needle) {
                if !splitsCharacter(haystack, start + needle.count) { ranges.append(NSRange(location: start, length: needle.count)) }
                cursor = start + needle.count
            } else {
                cursor = start + 1
            }
        }
        return ranges
    }

    public static func count(_ text: String, _ query: String) -> Int { occurrences(text, query).count }

    /// `splitsCharacter`: the unit at `end` is a mark (U+0300 and up) that composes with the one before it.
    private static func splitsCharacter(_ units: [UInt16], _ end: Int) -> Bool {
        guard end > 0, end < units.count, units[end] >= 0x300 else { return false }
        return String(utf16CodeUnits: [units[end - 1], units[end]], count: 2).precomposedStringWithCanonicalMapping.utf16.count == 1
    }

    private struct Compiled { var query: String; var folded: [UInt16]; var pattern: NSRegularExpression? }
    /// NSCache is thread safe.
    nonisolated(unsafe) private static let cache = NSCache<NSString, Box>()
    private final class Box { let value: Compiled; init(_ v: Compiled) { value = v } }

    /// `compileThreadSearchQuery`: a plain scan for one word in one form, else one pattern over every form.
    private static func compile(_ query: String) -> Compiled {
        if let hit = cache.object(forKey: query as NSString) { return hit.value }
        var forms: [[UInt16]] = []
        for form in [query, query.precomposedStringWithCanonicalMapping, query.decomposedStringWithCanonicalMapping].map(fold)
        where !forms.contains(form) { forms.append(form) }
        let folded = forms[0]
        let words = String(utf16CodeUnits: folded, count: folded.count).split(separator: /\s+/, omittingEmptySubsequences: false)
        var pattern: NSRegularExpression?
        if words.count > 1 || forms.count > 1 {
            // A leading run starts only where whitespace starts, so a miss scans each run once.
            let anchor = words.first?.isEmpty == true ? #"(?<!\s)"# : ""
            var alternatives = forms.map { form in
                String(utf16CodeUnits: form, count: form.count).split(separator: /\s+/, omittingEmptySubsequences: false)
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#)
            }
            if forms.count > 1, let decomposed = forms.firstIndex(of: fold(query.decomposedStringWithCanonicalMapping)) {
                // ᄒ+ᅡ (하) is also how ᄒ+ᅡ+ᆫ (한) starts.
                alternatives[decomposed] += #"(?![\p{M}ᅠ-ᇿힰ-퟿])"#
            }
            if forms.count > 2, let last = String(utf16CodeUnits: folded, count: folded.count).unicodeScalars.last {
                // `wholeCharacterEndFor` (6360, #58197): the typed mixed form ends on a whole character too. A mark
                // continues only into marks, a final jamo into marks or finals, a vowel jamo into vowels or finals too.
                let v = last.value
                if (0x1160...0x11A7).contains(v) || (0xD7B0...0xD7CA).contains(v) {
                    alternatives[0] += #"(?![\p{M}\x{1160}-\x{11FF}\x{D7B0}-\x{D7FF}])"#
                } else if (0x11A8...0x11FF).contains(v) || (0xD7CB...0xD7FF).contains(v) {
                    alternatives[0] += #"(?![\p{M}\x{11A8}-\x{11FF}\x{D7CB}-\x{D7FF}])"#
                } else if last.properties.generalCategory == .nonspacingMark || last.properties.generalCategory == .spacingMark
                            || last.properties.generalCategory == .enclosingMark {
                    alternatives[0] += #"(?!\p{M})"#
                }
            }
            pattern = try? NSRegularExpression(pattern: anchor + "(?:" + alternatives.joined(separator: "|") + ")")
        }
        let compiled = Compiled(query: query, folded: folded, pattern: pattern)
        cache.setObject(Box(compiled), forKey: query as NSString)
        return compiled
    }

    private static func scan(_ pattern: NSRegularExpression, _ units: [UInt16]) -> [NSRange] {
        let text = String(utf16CodeUnits: units, count: units.count)
        var ranges: [NSRange] = []
        var position = 0
        while position <= units.count,
              let m = pattern.firstMatch(in: text, options: .withTransparentBounds, range: NSRange(location: position, length: units.count - position)) {
            if m.range.length == 0 { position = m.range.location + 1; continue }
            if splitsCharacter(units, m.range.upperBound) {
                // Resume inside the rejected hit: a valid match can overlap it.
                position = m.range.location + (UTF16.isLeadSurrogate(units[m.range.location]) ? 2 : 1)
                continue
            }
            ranges.append(m.range)
            position = m.range.upperBound
        }
        return ranges
    }

    /// `foldThreadSearchCase`. A typed straight apostrophe or double quote finds a curly one (#29759, #50330): `‘’`
    /// fold to `'` and `“”` to `"`, one UTF-16 unit each, so offsets stay put. İ folds to i for the same reason.
    static func fold(_ text: String) -> [UInt16] {
        quotes(caseFolded(text.contains("İ") ? text.replacingOccurrences(of: "İ", with: "i") : text))
    }

    private static func quotes(_ units: [UInt16]) -> [UInt16] {
        guard units.contains(where: { $0 >= 0x2018 && $0 <= 0x201D }) else { return units }
        return units.map {
            switch $0 {
            case 0x2018, 0x2019: 0x27
            case 0x201C, 0x201D: 0x22
            default: $0
            }
        }
    }

    private static func caseFolded(_ text: String) -> [UInt16] {
        let lowered = text.lowercased().replacingOccurrences(of: "ς", with: "σ")
        if lowered.utf16.count == text.utf16.count { return Array(lowered.utf16) }
        var out: [UInt16] = []
        out.reserveCapacity(text.utf16.count)
        for scalar in text.unicodeScalars {
            let original = String(scalar)
            let folded = original.lowercased().replacingOccurrences(of: "ς", with: "σ")
            out += folded.utf16.count == original.utf16.count ? Array(folded.utf16) : Array(original.utf16)
        }
        return out
    }

    /// The text find matches in `string` (its `markdownFindText` replacements applied) and, for each UTF-16 unit
    /// of it, the range of `string` that unit stands for. A replacement that spells the characters it covers once
    /// the chip's no-break space and word joiners are dropped maps unit by unit; any other covers its whole range.
    static func index(_ string: NSAttributedString) -> (text: String, sources: [NSRange]) {
        let source = string.string as NSString
        var units: [UInt16] = []
        var sources: [NSRange] = []
        units.reserveCapacity(source.length)
        sources.reserveCapacity(source.length)
        string.enumerateAttribute(.markdownFindText, in: NSRange(location: 0, length: source.length)) { value, range, _ in
            guard let replacement = value as? String else {
                for k in range.location..<range.upperBound { units.append(source.character(at: k)); sources.append(NSRange(location: k, length: 1)) }
                return
            }
            let shown = (0..<range.length).map { range.location + $0 }.filter { k in
                let c = source.character(at: k)
                return c != 0x2060 && !(c == 0x00A0 && k == range.location)
            }
            let wanted = Array(replacement.utf16)
            if shown.count == wanted.count, shown.map({ source.character(at: $0) }) == wanted {
                for (k, unit) in zip(shown, wanted) { units.append(unit); sources.append(NSRange(location: k, length: 1)) }
            } else {
                for unit in wanted { units.append(unit); sources.append(range) }
            }
        }
        return (String(utf16CodeUnits: units, count: units.count), sources)
    }
}
