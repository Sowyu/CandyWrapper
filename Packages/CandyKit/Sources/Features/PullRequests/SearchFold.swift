import Foundation

/// `foldSearchText` and `foldLatinDiacritics` (shared/src/path.ts:87-134 at 6316): lower cased, accented
/// Latin letters folded to ASCII, marks on other scripts kept. Pull request and issue filters, searches
/// and pickers compare through it, so "Renee" finds "Renée" (#54265, #51927, #48613).
public enum SearchFold {
    /// Latin letters NFKD leaves whole or splits with a spacing mark, lower cased.
    static let latinFolds: [Character: String] = [
        "ŀ": "l", "ŉ": "n", "đ": "d", "ð": "d", "ß": "ss", "ł": "l", "ø": "o", "æ": "ae", "œ": "oe",
        "þ": "th", "ħ": "h", "ı": "i", "ĸ": "q", "ŋ": "n", "ŧ": "t",
    ]

    // ponytail: Latin blocks by range, since Swift has no script property; add a block if a tracker shows one
    static func isLatin(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x41...0x5a, 0x61...0x7a, 0xc0...0xd6, 0xd8...0xf6, 0xf8...0x24f, 0x1e00...0x1eff, 0x2c60...0x2c7f,
             0xa720...0xa7ff, 0xab30...0xab6f, 0xfb00...0xfb06, 0xff21...0xff3a, 0xff41...0xff5a: true
        default: false
        }
    }

    public static func fold(_ text: String) -> String {
        if text.allSatisfy(\.isASCII) { return text.lowercased() }
        var out = ""
        for ch in text.lowercased().precomposedStringWithCanonicalMapping {
            // Both Greek sigma forms match, as `lowercased` turns a typed Σ into σ (#46412).
            if ch == "ς" { out.append("σ"); continue }
            guard let first = ch.unicodeScalars.first, isLatin(first) else { out.append(ch); continue }
            if let mapped = latinFolds[ch] { out += mapped; continue }
            let kept = String(ch).decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !(0x300...0x36f).contains($0.value) }
            out.unicodeScalars.append(contentsOf: kept)
        }
        return out
    }

    /// `haystack` holds `needle` once both are folded; an empty needle matches.
    public static func contains(_ haystack: String, _ needle: String) -> Bool {
        let n = fold(needle)
        return n.isEmpty || fold(haystack).contains(n)
    }
}
