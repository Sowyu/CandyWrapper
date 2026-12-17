import AppKit

/// Where Core Text's line breaker and Blink's disagree. Core Text breaks after a slash, so
/// "notes/a.txt" can end a line at "notes/"; Blink's ASCII break table has no break between a slash
/// and a letter or digit after it, so a path stays whole and moves to the next line. Measured on
/// the 6316 web app: "…create the files notes/" fit in the 564.8px bubble (564.2px) and Chromium still
/// carried "notes/a.txt" to the next line.
public enum BlinkLineBreaks {
    /// Whether a line may start at UTF-16 offset `index` of `text`, as far as the slash rule goes.
    public static func allowsBreak(_ text: NSString, at index: Int) -> Bool {
        guard index > 0, index < text.length, text.character(at: index - 1) == 0x2F else { return true }
        let next = text.character(at: index)
        guard let scalar = Unicode.Scalar(next) else { return true }
        return !(CharacterSet.alphanumerics.contains(scalar))
    }

    /// The text layout manager delegate that applies `allowsBreak` to TextKit 2 boxes. The delegate
    /// is weak, so boxes share this one.
    public static let textKitDelegate = Delegate()

    public final class Delegate: NSObject, NSTextLayoutManagerDelegate, @unchecked Sendable {
        public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, shouldBreakLineBefore location: any NSTextLocation,
                                      hyphenating: Bool) -> Bool {
            guard let content = textLayoutManager.textContentManager as? NSTextContentStorage,
                  let string = content.textStorage?.mutableString else { return true }
            // `mutableString` reads the storage in place; `string` would copy the whole text on every line.
            return allowsBreak(string, at: content.offset(from: content.documentRange.location, to: location))
        }
    }
}
