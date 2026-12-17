import AppKit
import DesignSystem
import T3Protocol

/// The popover a sent review comment opens (UserMessageReviewCommentCard.tsx at 6316): the file, the section and
/// range, the comment's words when it has any, and the lines as a highlighted code block. A quote of a file's lines
/// has no words and reads "File excerpt" (`resolveReviewCommentSectionTitle`, reviewCommentFormat.ts:101-112).
final class ReviewCommentDetailsView: DSView {
    private let path = LabelView("", font: DSFont.ui(12, weight: .medium))
    private let meta = LabelView("", font: DSFont.ui(11))
    private let words = MarkdownView(frame: .zero)
    private let code = MarkdownView(frame: .zero)
    /// `width="lg"` (384) inside `padding="compact"` (12 each side) and the popup's 1px border.
    static let width: CGFloat = 384 - 2 - 24

    static func isFileQuote(_ record: JSONValue) -> Bool {
        (record["sectionId"]?.stringValue ?? "").hasPrefix("file:")
            && (record["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func sectionTitle(_ record: JSONValue) -> String {
        let title = record["sectionTitle"]?.stringValue ?? ""
        guard (record["sectionId"]?.stringValue ?? "").hasPrefix("file:"), title == "File comment" else { return title }
        return isFileQuote(record) ? "File excerpt" : "File comment"
    }

    /// `formatReviewCommentFence`: a fence longer than any backtick run in the lines.
    static func fence(_ language: String, _ contents: String) -> String {
        var longest = 0, run = 0
        for c in contents { run = c == "`" ? run + 1 : 0; longest = max(longest, run) }
        let marks = String(repeating: "`", count: max(3, longest + 1))
        var trimmed = contents
        while trimmed.last?.isWhitespace == true { trimmed.removeLast() }
        return "\(marks)\(language)\n\(trimmed)\n\(marks)"
    }

    init(record: JSONValue) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        path.text = record["filePath"]?.stringValue ?? ""
        meta.text = "\(Self.sectionTitle(record)) · \(record["rangeLabel"]?.stringValue ?? "")"
        let text = record["text"]?.stringValue ?? ""
        words.isHidden = text.isEmpty
        if !text.isEmpty { words.setMarkdown(text, preservesLineBreaks: true, escapesHTML: true) }
        let diff = record["diff"]?.stringValue ?? ""
        code.isHidden = diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !code.isHidden { code.setMarkdown(Self.fence(record["fenceLanguage"]?.stringValue ?? "diff", diff)) }
        [path, meta, words, code].forEach(addSubview)
        setAccessibilityLabel("\(Self.sectionTitle(record)), \(record["label"]?.stringValue ?? "")")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        var h: CGFloat = 16 + 4 + 14
        if !words.isHidden { h += 8 + words.height(forWidth: Self.width) }
        if !code.isHidden { h += 8 + min(320, code.height(forWidth: Self.width)) }
        return NSSize(width: Self.width, height: h)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        path.frame = NSRect(x: 0, y: 0, width: w, height: 16)
        meta.frame = NSRect(x: 0, y: 20, width: w, height: 14)
        var y: CGFloat = 34
        if !words.isHidden { y += 8; let h = words.height(forWidth: w); words.frame = NSRect(x: 0, y: y, width: w, height: h); y += h }
        if !code.isHidden { y += 8; code.frame = NSRect(x: 0, y: y, width: w, height: min(320, code.height(forWidth: w))) }
    }

    override func updateLayer() {
        path.color = Themed.color(\.foreground)
        meta.color = Themed.color(\.mutedForeground)
    }
}
