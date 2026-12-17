import AppKit
import DesignSystem
import T3Protocol

/// reviewCommentContext.ts:404-456, partial patches use rendered line indices.
public enum DiffReviewContext {
    public static func anchor(_ record: JSONValue, diff: UnifiedDiff) -> DiffAnnotation? {
        guard let id = record["contextId"]?.stringValue, let path = record["filePath"]?.stringValue,
              let file = diff.files.first(where: { $0.path == path }), let patch = record["diff"]?.stringValue else { return nil }
        let excerpt = UnifiedDiff("diff --git a/context b/context\n--- a/context\n+++ b/context\n" + patch + "\n")
        guard let last = excerpt.lines.last else { return nil }
        let indices = file.hunks.flatMap { Array($0.lines) }
        guard let index = indices.first(where: {
            let line = diff.lines[$0]
            return line.oldNumber == last.oldNumber && line.newNumber == last.newNumber && line.kind == last.kind && diff.text(line) == excerpt.text(last)
        }) else { return nil }
        let line = diff.lines[index]
        return DiffAnnotation(path: path, right: line.newNumber > 0, line: Int(line.newNumber > 0 ? line.newNumber : line.oldNumber), id: id)
    }

    public static func record(diff: UnifiedDiff, path: String, start: Int, end: Int, text: String, section: String, title: String, id: String) -> JSONValue? {
        guard let file = diff.files.first(where: { $0.path == path }) else { return nil }
        let indices = file.hunks.flatMap { Array($0.lines) }
        guard let a = indices.firstIndex(of: start), let b = indices.firstIndex(of: end) else { return nil }
        let lower = min(a, b), upper = max(a, b)
        let selected = Array(indices[lower...upper])
        let lines = selected.map { diff.lines[$0] }
        let first = lines[0], last = lines[lines.count - 1]
        let marker = lines.allSatisfy { $0.kind == first.kind } ? first.kind == .addition ? "+" : first.kind == .deletion ? "-" : "" : ""
        let firstNumber = first.newNumber > 0 ? first.newNumber : first.oldNumber
        let lastNumber = last.newNumber > 0 ? last.newNumber : last.oldNumber
        // A mixed selection whose numbers run backwards names its line count (5258 reviewCommentContext.ts:437-445,
        // b61af8a5d2 #42863).
        let counted = firstNumber <= 0 || lastNumber <= 0 || firstNumber > lastNumber
        let label = counted ? (lines.count == 1 ? "line" : "\(lines.count) lines")
            : firstNumber == lastNumber ? "\(marker)\(firstNumber)" : "\(marker)\(firstNumber) to \(marker)\(lastNumber)"
        let base = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? path
        let chipRange = marker.isEmpty || counted ? label : "L\(firstNumber)" + (firstNumber == lastNumber ? "" : " to L\(lastNumber)") + (marker == "-" ? " (before)" : "")
        let patch = excerpt(diff, file: file, selected)
        return .object(["version": .number(1), "contextId": .string(ComposerContext.kindScopedId("review-comment", id)),
            "kind": .string("review-comment"), "label": .string(ComposerContext.sanitizeLabel("\(base) \(chipRange)", kind: "review-comment")),
            "sectionId": .string(section), "sectionTitle": .string(title), "filePath": .string(path),
            "startIndex": .number(Double(lower)), "endIndex": .number(Double(upper)), "rangeLabel": .string(label),
            "text": .string(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16000))),
            "diff": .string(String(patch.prefix(32000))), "fenceLanguage": .string("diff")])
    }

    /// `relocateDiffReviewComment` (6360 reviewCommentContext.ts:508-533, #51484): a queued comment follows the
    /// lines it quotes into a refreshed diff. The rows at its old line numbers win when they still hold the quote;
    /// else the copy nearest its old row (`findDiffExcerpt`). Nil when the quote is gone or nothing moved.
    public static func relocate(_ record: JSONValue, diff: UnifiedDiff) -> JSONValue? {
        guard (record["fenceLanguage"]?.stringValue ?? "diff") == "diff", let path = record["filePath"]?.stringValue,
              let patch = record["diff"]?.stringValue, let contextId = record["contextId"]?.stringValue,
              let file = diff.files.first(where: { $0.path == path }) else { return nil }
        let quoted = patch.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("@@") }.map(String.init)
        guard !quoted.isEmpty else { return nil }
        let rows = file.hunks.flatMap { Array($0.lines) }
        func row(_ i: Int) -> String {
            let line = diff.lines[rows[i]]
            var text = diff.text(line)
            if text.hasSuffix("\r") { text.removeLast() }
            return (line.kind == .addition ? "+" : line.kind == .deletion ? "-" : " ") + text
        }
        func matches(_ i: Int) -> Bool { i >= 0 && i + quoted.count <= rows.count && quoted.indices.allSatisfy { row(i + $0) == quoted[$0] } }
        // The quote's own first line numbers stand in for T3's stored `selection`.
        let excerpt = UnifiedDiff("diff --git a/context b/context\n--- a/context\n+++ b/context\n" + patch + "\n")
        let inPlace = excerpt.lines.first.flatMap { first in
            rows.firstIndex { let l = diff.lines[$0]; return l.kind == first.kind && l.oldNumber == first.oldNumber && l.newNumber == first.newNumber }
        }
        let near = record["startIndex"]?.intValue ?? 0
        var match = inPlace.flatMap { matches($0) ? $0 : nil } ?? (matches(near) ? near : -1)
        if inPlace == nil || match != inPlace {
            for i in rows.indices where i + quoted.count <= rows.count && match != near && matches(i) {
                if match < 0 || abs(i - near) < abs(match - near) { match = i }
            }
        }
        guard match >= 0, var moved = self.record(diff: diff, path: path, start: rows[match], end: rows[match + quoted.count - 1],
                                                    text: record["text"]?.stringValue ?? "", section: record["sectionId"]?.stringValue ?? "",
                                                    title: record["sectionTitle"]?.stringValue ?? "", id: "") else { return nil }
        guard moved["diff"] != record["diff"] || moved["startIndex"]?.intValue != near else { return nil }
        if case .object(var values) = moved { values["contextId"] = .string(contextId); moved = .object(values) }
        return moved
    }

    /// `formatDiffExcerpt` (6347 shared/src/diffExcerpt.ts, #47431): a selection can span hunks whose gap isn't
    /// loaded, so each run of consecutive lines gets its own header and keeps its line numbers.
    static func excerpt(_ diff: UnifiedDiff, file: UnifiedDiff.File, _ selected: [Int]) -> String {
        // Where each row sits on both sides, the side it doesn't have included: the next line there.
        var positions: [Int: (old: Int, new: Int)] = [:]
        let wanted = Set(selected)
        for hunk in file.hunks {
            var old = hunk.oldCount == 0 ? hunk.oldStart + 1 : hunk.oldStart
            var new = hunk.newCount == 0 ? hunk.newStart + 1 : hunk.newStart
            for index in hunk.lines {
                if wanted.contains(index) { positions[index] = (old, new) }
                if diff.lines[index].oldNumber > 0 { old += 1 }
                if diff.lines[index].newNumber > 0 { new += 1 }
            }
        }
        var runs: [[Int]] = []
        for index in selected {
            if let previous = runs.last?.last, let p = positions[previous], let q = positions[index],
               q.old == p.old + (diff.lines[previous].oldNumber > 0 ? 1 : 0),
               q.new == p.new + (diff.lines[previous].newNumber > 0 ? 1 : 0) {
                runs[runs.count - 1].append(index)
            } else {
                runs.append([index])
            }
        }
        return runs.flatMap { run -> [String] in
            func range(_ old: Bool) -> String {
                let count = run.filter { (old ? diff.lines[$0].oldNumber : diff.lines[$0].newNumber) > 0 }.count
                let position = positions[run[0]].map { old ? $0.old : $0.new } ?? 1
                return "\(count == 0 ? position - 1 : position),\(count)"
            }
            return ["@@ -\(range(true)) +\(range(false)) @@"] + run.map {
                let line = diff.lines[$0]
                // A CRLF file's lines keep their CR; the quote drops it (6360 reviewCommentContext.ts:105, #58039).
                var text = diff.text(line)
                if text.hasSuffix("\r") { text.removeLast() }
                return (line.kind == .addition ? "+" : line.kind == .deletion ? "-" : " ") + text
            }
        }.joined(separator: "\n")
    }
}

/// DiffCommentAnnotation.tsx:100-145. Uses the existing line annotation layout.
final class DiffReviewAnnotationView: DSView, DiffAnnotationContent {
    let editor = TextareaView(placeholder: "Add a comment…", size: .sm)
    let submit = ButtonView("Comment", size: .xs)
    let cancel = ButtonView("Cancel", variant: .ghostMuted, size: .xs)
    // T3 names the platform's own shortcut (#40274).
    private let hint = LabelView(RedesignCopy.mac("⌘ + Enter to send", "⌘Enter to send"), font: DSFont.ui(10), color: Themed.color(\.mutedForeground, 0.7))
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        [editor, submit, cancel, hint].forEach(addSubview)
        submit.isEnabled = false
        editor.onChange = { [weak self] text in self?.submit.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        submit.action = { [weak self] in guard let self else { return }; self.onSubmit?(self.editor.text) }
        cancel.action = { [weak self] in self?.onCancel?() }
        editor.onCommand = { [weak self] command in
            if command == #selector(NSResponder.cancelOperation(_:)) { self?.onCancel?(); return true }
            // ⌘ or Ctrl, without Shift or Option, sends (#49976).
            if command == #selector(NSResponder.insertNewline(_:)), let flags = NSApp.currentEvent?.modifierFlags,
               !flags.isDisjoint(with: [.command, .control]), flags.isDisjoint(with: [.shift, .option]) {
                if self?.submit.isEnabled == true { self?.submit.action?() }; return true
            }
            return false
        }
        // Completes only inside a pull request's Code tab, where the detail panel gives the scope.
        PullRequestCompletion.attach(to: editor)
        addSubview(dictation.button)
        dictation.onChange = { [weak self] in self?.needsLayout = true }
    }

    /// The mic before Cancel (DiffCommentAnnotation.tsx:181-186 at 6360, c85d66e709).
    private(set) lazy var dictation = TextFieldDictation(field: editor, ownerKey: "diff-comment-\(ObjectIdentifier(self).hashValue)")
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { dictation.detach() }
    }

    /// Escape from the comment's buttons cancels the comment instead of closing the panel around it (#48148).
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 114) }
    func height(forWidth width: CGFloat) -> CGFloat { 114 }
    override func layout() {
        super.layout()
        editor.frame = NSRect(x: 12, y: 8, width: max(0, bounds.width - 24), height: 68)
        hint.frame = NSRect(x: 12, y: 86, width: max(0, bounds.width - 176), height: 16)
        let submitWidth = submit.intrinsicContentSize.width, cancelWidth = cancel.intrinsicContentSize.width
        submit.frame = NSRect(x: bounds.width - 12 - submitWidth, y: 82, width: submitWidth, height: 24)
        cancel.frame = NSRect(x: submit.frame.minX - 4 - cancelWidth, y: 82, width: cancelWidth, height: 24)
        dictation.button.frame = NSRect(x: cancel.frame.minX - 4 - 24, y: 82, width: 24, height: 24)
        dictation.layout(in: self)
    }
}

/// DiffCommentAnnotation.tsx:68-97. Editing is also available from the card's context menu.
final class DiffReviewCommentCardView: DSView, DiffAnnotationContent, FocusWithinObserver {
    private let message: TextBlockView
    private let icon = IconView(name: .messageCircle, size: 14, strokeColor: Themed.color(\.primary, 0.7))
    private let remove = ButtonView(nil, icon: .trash2, variant: .ghostMuted, size: .iconXs)
    var onDelete: (() -> Void)?
    var onEdit: (() -> Void)?
    init(text: String) {
        message = TextBlockView(text, font: DSFont.ui(14))
        super.init(frame: .zero)
        [message, icon, remove].forEach(addSubview)
        remove.setAccessibilityLabel("Delete comment")
        remove.action = { [weak self] in self?.onDelete?() }
        remove.alphaValue = 0
        setAccessibilityLabel(text)
    }
    private var hover: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); hover = area
    }
    // `opacity-0 transition-opacity group-hover/comment:opacity-100 focus-within:opacity-100` (DiffCommentAnnotation.tsx:70).
    private var hovered = false { didSet { HoverReveal.fade([remove], visible: hovered || focusWithin) } }
    private var focusWithin = false { didSet { HoverReveal.fade([remove], visible: hovered || focusWithin) } }
    func focusWithinChanged(_ focused: Bool) { focusWithin = focused }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onEdit?() } }
    override func rightMouseDown(with event: NSEvent) {
        var edit = MenuItem("Edit comment"); edit.action = { [weak self] in self?.onEdit?() }
        var delete = MenuItem("Delete comment"); delete.action = { [weak self] in self?.onDelete?() }
        MenuPopupView.show(onEdit == nil ? [delete] : [edit, delete], from: self, placement: .dropdown)
    }
    func height(forWidth width: CGFloat) -> CGFloat {
        let rect = (message.text as NSString).boundingRect(with: NSSize(width: max(1, width - 76), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: DSFont.ui(14)])
        return max(40, ceil(rect.height) + 20)
    }
    override func layout() {
        super.layout()
        // `size-3.5 h-5`: the glyph centers in a 20pt box, the message's first line (T3 26c6df72f8).
        icon.frame = NSRect(x: 14, y: 13, width: 14, height: 14)
        message.frame = NSRect(x: 38, y: 10, width: max(0, bounds.width - 76), height: bounds.height - 20)
        remove.frame = NSRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
    }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        Themed.color(\.primary, 0.045).setFill(); bounds.fill()
        Themed.color(\.primary, 0.55).setFill(); NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
    }
}
