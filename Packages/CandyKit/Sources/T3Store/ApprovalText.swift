import Foundation

/// `approvalTextParts` (packages/client-runtime/src/state/threadRequests.ts:74-289 at 6316, #43049): approval text
/// in parts, each character a screen would not draw replaced by its name, so a command reads as it runs. Text past
/// `limit` is cut in the middle: `parts` is its beginning and `tail` its end. Lengths count UTF-16 units, as T3's do.
public enum ApprovalText {
    public struct Part: Equatable, Sendable {
        public var text: String
        /// `text` names characters a screen would not draw.
        public var named: Bool
        public init(_ text: String, named: Bool = false) { self.text = text; self.named = named }
    }

    public struct Limit: Sendable {
        public var length = 100_000
        public var namedRuns = 2_000
        public var tailLength = 4_000
        public var tailNamedRuns = 200
        public init() {}
    }

    public struct Scan: Equatable, Sendable {
        public var parts: [Part]
        public var tail: [Part]
        public var shownLength: Int
        public var hiddenLength: Int
        public var length: Int
        public init(parts: [Part], tail: [Part], shownLength: Int, hiddenLength: Int, length: Int) {
            self.parts = parts; self.tail = tail; self.shownLength = shownLength; self.hiddenLength = hiddenLength; self.length = length
        }
    }

    /// `UNDRAWN` (:82): control, format, separator and ignorable characters. A line feed and a tab draw as themselves.
    static func isUndrawn(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v == 0x09 || v == 0x0A { return false }
        if v <= 0x1F || (0x7F...0x9F).contains(v) { return true }
        switch scalar.properties.generalCategory {
        case .lineSeparator, .paragraphSeparator, .format: return true
        default: return scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    static func name(_ scalar: Unicode.Scalar) -> String {
        switch scalar.value {
        case 0x0D: "\\r"
        case 0x08: "\\b"
        case 0x1B: "\\e"
        default: "U+" + String(String(scalar.value, radix: 16, uppercase: true).leftPadded(to: 4))
        }
    }

    static func isSkinTone(_ v: UInt32) -> Bool { (0x1F3FB...0x1F3FF).contains(v) }
    static func isPicture(_ s: Unicode.Scalar?) -> Bool {
        guard let s, !isSkinTone(s.value), !isKeycapBase(s), !(0x1F1E6...0x1F1FF).contains(s.value) else { return false }
        // ponytail: Swift exposes no Extended_Pictographic, so emoji minus keycap bases, regional indicators and
        // skin tones stands in for it; use the real property if the stdlib adds it.
        return s.properties.isEmoji
    }
    static func isKeycapBase(_ s: Unicode.Scalar?) -> Bool {
        guard let v = s?.value else { return false }
        return (0x30...0x39).contains(v) || v == 0x23 || v == 0x2A
    }

    /// `isInsideEmoji` (:119-142): a joiner between two emoji, or a presentation selector after an emoji or in a keycap.
    static func isInsideEmoji(_ scalars: [Unicode.Scalar], _ i: Int) -> Bool {
        let v = scalars[i].value
        guard v == 0x200D || v == 0xFE0F || v == 0xFE0E else { return false }
        let before = i > 0 ? scalars[i - 1] : nil
        let after = i + 1 < scalars.count ? scalars[i + 1] : nil
        if v != 0x200D {
            return isPicture(before) || (v == 0xFE0F && isKeycapBase(before) && after?.value == 0x20E3)
        }
        guard isPicture(after) else { return false }
        if isPicture(before) { return true }
        let base = i > 1 ? scalars[i - 2] : nil
        if before?.value == 0xFE0F { return isPicture(base) }
        guard let before, isSkinTone(before.value), let base else { return false }
        return base.properties.isEmojiModifierBase
    }

    /// `scanApprovalText` (:188-235) over `scalars[range]`. `starts` and `stop` are UTF-16 offsets from the range start.
    static func scan(_ scalars: ArraySlice<Unicode.Scalar>, namedRuns: Int) -> (parts: [Part], starts: [Int], stop: Int) {
        let all = Array(scalars)
        var parts: [Part] = [], starts: [Int] = []
        var current = "", currentNamed = false, currentStart = 0, runs = 0, offset = 0
        var stop: Int?
        func flush() { if !current.isEmpty { parts.append(Part(current, named: currentNamed)); starts.append(currentStart); current = "" } }
        for (i, s) in all.enumerated() {
            let named = isUndrawn(s) && !isInsideEmoji(all, i)
            if named != currentNamed || current.isEmpty {
                if named {
                    if runs == namedRuns { stop = offset; break }
                    runs += 1
                }
                flush()
                currentNamed = named
                currentStart = offset
            }
            if named { current += name(s) } else { current.unicodeScalars.append(s) }
            offset += s.utf16Count
        }
        flush()
        return (parts, starts, stop ?? offset)
    }

    /// "… N characters in the middle are not shown. The text ends with:" (ApprovalText.tsx:39-50).
    public static func cutNote(_ hidden: Int) -> String {
        "… \(hidden.formatted()) character\(hidden == 1 ? " in the middle is" : "s in the middle are") not shown. The text ends with:"
    }

    /// The scan as one plain string, for views that draw text without the named-character chips.
    public static func readable(_ text: String) -> String {
        let scan = parts(text)
        let tail = scan.hiddenLength == 0 ? "" : "\n" + cutNote(scan.hiddenLength) + "\n" + scan.tail.map(\.text).joined()
        return scan.parts.map(\.text).joined() + tail
    }

    public static func parts(_ text: String, limit: Limit = Limit()) -> Scan {
        let scalars = Array(text.unicodeScalars)
        let length = text.utf16.count
        let tailLength = max(0, min(limit.tailLength, limit.length))
        // Scalar boundaries never split a code point, which `splitsCodePoint` guards in T3.
        let headTarget = length > limit.length ? max(0, limit.length - tailLength) : length
        var headCount = 0, headUnits = 0
        while headCount < scalars.count, headUnits + scalars[headCount].utf16Count <= headTarget {
            headUnits += scalars[headCount].utf16Count; headCount += 1
        }
        let head = scan(scalars[..<headCount], namedRuns: limit.namedRuns)
        if head.stop == length { return Scan(parts: head.parts, tail: [], shownLength: length, hiddenLength: 0, length: length) }

        let tailTarget = max(head.stop, length - tailLength)
        var tailIndex = 0, tailStart = 0
        while tailIndex < scalars.count, tailStart < tailTarget { tailStart += scalars[tailIndex].utf16Count; tailIndex += 1 }
        let end = scan(scalars[tailIndex...], namedRuns: .max)
        // Past its runs the end keeps the last of them: it starts after the run before those.
        var first = 0, runs = 0
        for index in end.parts.indices.reversed() where end.parts[index].named {
            if runs == limit.tailNamedRuns { first = index + 1; break }
            runs += 1
        }
        let tail = Array(end.parts[first...])
        tailStart += first < end.starts.count ? end.starts[first] : end.stop
        if tailStart == head.stop {
            return Scan(parts: head.parts + tail, tail: [], shownLength: length, hiddenLength: 0, length: length)
        }
        return Scan(parts: head.parts, tail: tail, shownLength: head.stop, hiddenLength: tailStart - head.stop, length: length)
    }
}

private extension Unicode.Scalar {
    var utf16Count: Int { UTF16.width(self) }
}

private extension String {
    func leftPadded(to width: Int) -> String { count >= width ? self : String(repeating: "0", count: width - count) + self }
}
