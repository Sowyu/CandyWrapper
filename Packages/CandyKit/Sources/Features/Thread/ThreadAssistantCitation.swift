import Foundation
import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// shared/assistantCitations.ts:38-112 and contracts/assistantCitations.ts:4-35.
/// Offsets refer to rendered UTF-16 text. Keep them untouched when editing a comment.
public struct ThreadAssistantCitation: Equatable, Sendable {
    public var environmentId: String
    public var threadId: String
    public var messageId: String
    public var text: String
    public var start: Int
    public var end: Int
    public var prefix: String
    public var suffix: String
    public var comment: String?
    public var label: String {
        let value = (comment?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? text
        let compact = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let ns = compact as NSString
        // A cut never splits a surrogate pair or a composed character (#30367, #35701).
        guard ns.length > 64 else { return compact }
        let last = ns.rangeOfComposedCharacterSequence(at: 63)
        return ns.substring(to: last.upperBound <= 64 ? 64 : last.location) + "…"
    }
    public static func parse(_ href: String) -> Self? {
        // Ids may run to 4,096 characters (ASSISTANT_CITATION_MAX_ID_LENGTH, #28084); the cap is T3's
        // 9 × (8,000 + 8,000 + 3 × 4,096 + 2 × 32) + 1,000 (shared/assistantCitations.ts at 4928).
        guard href.hasPrefix("t3-citation://v1/"), href.utf16.count <= 256_168,
              let parts = URLComponents(string: href), parts.scheme == "t3-citation", parts.host == "v1",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false).compactMap { String($0).removingPercentEncoding }
        guard path.count == 3, path.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 4_096 }) else { return nil }
        var query: [String: String] = [:]
        // URLSearchParams decodes '+' as a space; URLComponents does not.
        for pair in (parts.percentEncodedQuery ?? "").split(separator: "&") {
            let bits = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard bits.count == 2, let key = String(bits[0]).removingPercentEncoding,
                  let value = String(bits[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  query[key] == nil else { return nil }
            query[key] = value
        }
        let required: Set<String> = ["text", "start", "end", "prefix", "suffix"]
        guard Set(query.keys) == required || Set(query.keys) == required.union(["comment"]),
              let text = query["text"], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf16.count <= 8000,
              let from = query["start"], from.range(of: "^[0-9]{1,16}$", options: .regularExpression) != nil,
              let to = query["end"], to.range(of: "^[0-9]{1,16}$", options: .regularExpression) != nil,
              let start = Int(from), let end = Int(to), start >= 0, end > start, end <= 9_007_199_254_740_991,
              let prefix = query["prefix"], prefix.utf16.count <= 32, let suffix = query["suffix"], suffix.utf16.count <= 32,
              (query["comment"]?.utf16.count ?? 0) <= 8000 else { return nil }
        return Self(environmentId: path[0], threadId: path[1], messageId: path[2], text: text, start: start, end: end, prefix: prefix, suffix: suffix, comment: query["comment"])
    }
    public var href: String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let path = [environmentId, threadId, messageId].map(encode).joined(separator: "/")
        var values = [("text", text), ("start", String(start)), ("end", String(end)), ("prefix", prefix), ("suffix", suffix)]
        if let comment { values.append(("comment", comment)) }
        return "t3-citation://v1/" + path + "?" + values.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&")
    }
    public var markdown: String { "[Assistant quote](\(href))" }
    public func withComment(_ value: String) -> Self {
        var copy = self
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.comment = trimmed.isEmpty ? nil : trimmed
        return copy
    }
}

@MainActor
public enum ThreadAssistantCitationEditor {
    /// The dialog for a citation chip already in the composer or a sent message. A fresh Cite opens
    /// `AssistantCitationCommentPopup` under the selection instead.
    // ponytail: a composer chip edits its comment in this dialog; T3 opens the same popover from the chip's pencil. Move it when the composer chips get their pencil
    public static func present(_ citation: ThreadAssistantCitation, in window: NSWindow, save: (@MainActor (ThreadAssistantCitation) -> Void)? = nil, openSource: (@MainActor () -> Void)? = nil) {
        let dialog = DialogView(title: "Assistant quote", message: citation.text)
        dialog.maxWidth = 400
        let comment = TextareaView(placeholder: "Add an optional comment...", text: citation.comment ?? "")
        comment.setAccessibilityLabel("Comment on selected text")
        let cancel = ButtonView("Cancel", variant: .outline, size: .xs)
        let commit = ButtonView("Save", size: .xs)
        let source = ButtonView("Open source", icon: .arrowUpRight, variant: .ghost, size: .xs)
        if save != nil { dialog.panelContent = [comment]; dialog.footerButtons = [cancel, commit] }
        else { dialog.message = citation.text + (citation.comment.map { "\n\nComment: " + $0 } ?? "") }
        if openSource != nil { dialog.footerButtons.insert(source, at: 0) }
        let host = ModalHost.present(dialog, in: window)
        cancel.action = { [weak host] in host?.close() }
        source.action = { [weak host] in host?.close(); openSource?() }
        let submit: @MainActor () -> Void = { [weak host, weak comment] in
            guard let comment, comment.text.utf16.count <= 8000 else { return }
            save?(citation.withComment(comment.text)); host?.close()
        }
        commit.action = submit
        comment.onChange = { [weak commit] text in commit?.isEnabled = text.utf16.count <= 8000; commit?.title = text.utf16.count <= 8000 ? "Save" : "Shorten comment" }
        comment.onSubmit = submit
    }
}

/// `AssistantCitationCommentEditor` (AssistantCitationCommentEditor.tsx:6-102) in the citation chip's popover
/// (AssistantCitationChip.tsx:167-240): `PopoverPopup width="md" padding="compact"`, anchored under the
/// selection's last line, `side="bottom" align="end"`. Enter saves, Command-Enter saves and sends,
/// Shift-Enter starts a new line. Escape is Cancel: a fresh citation goes (`removeOnCancel`), and a changed comment asks
/// first (the editor's `onKeyDown`, 6316 AssistantCitationCommentEditor.tsx:112-123, 164-173).
@MainActor
public final class AssistantCitationCommentEditorView: DSView {
    static let maxComment = 8000
    static let width: CGFloat = 320 - 2 - 24
    let input = TextareaView(placeholder: "Add an optional comment...")
    private let error = TextBlockView("Comments can contain up to 8,000 characters.", font: DSFont.ui(12), lineHeight: 16,
                                      color: Themed.color(\.destructive))
    // Cancel `ghost-muted`, Save primary with its `↵` hint, Send `outline` with `⌘↵`, gap 6
    // (AssistantCitationCommentEditor.tsx:240-308 at 6316, #51933).
    let cancel = ButtonView("Cancel", variant: .ghostMuted, size: .xs)
    let save = ButtonView("Save", size: .xs)
    let send = ButtonView("Send", variant: .outline, size: .xs)
    private let saveHint = LabelView("↵", font: DSFont.ui(12), color: Themed.color(\.primaryForeground, 0.7))
    private let sendHint = LabelView("⌘↵", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    /// "Discard your comment?" with Discard and Keep editing, after Escape or Cancel on a changed comment.
    private let discardNote = LabelView("Discard your comment?", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    let discard = ButtonView("Discard", variant: .destructiveOutline, size: .xs)
    let keepEditing = ButtonView("Keep editing", size: .xs)
    private let original: String
    private(set) var confirmingDiscard = false { didSet { update() } }
    var onSave: ((String) -> Void)?
    var onSaveAndSend: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onHeightChange: (() -> Void)?
    /// The mic left of the buttons, `gap-2` (AssistantCitationCommentEditor.tsx:237 at 6360, c85d66e709).
    private(set) lazy var dictation = TextFieldDictation(field: input, ownerKey: "citation-\(ObjectIdentifier(self).hashValue)", flush: true)
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { dictation.detach() }
    }

    public init(comment: String?) {
        original = comment ?? ""
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        input.bare = true
        input.text = comment ?? ""
        input.setAccessibilityLabel("Comment on selected text")
        input.setAccessibilityHelp("Enter to save the citation comment; Command/Ctrl+Enter to save and send; Shift+Enter for a new line.")
        error.isHidden = true
        save.accessory = saveHint
        send.accessory = sendHint
        save.setTooltip("Save to composer (↵)")
        send.setTooltip("Save and send (⌘↵)")
        [input, error, cancel, save, send, discardNote, discard, keepEditing].forEach(addSubview)
        cancel.action = { [weak self] in self?.cancelPressed() }
        save.action = { [weak self] in self?.submit(send: false) }
        send.action = { [weak self] in self?.submit(send: true) }
        discard.action = { [weak self] in self?.onCancel?() }
        keepEditing.action = { [weak self] in self?.resumeEditing() }
        input.onChange = { [weak self] _ in
            if self?.confirmingDiscard == true { self?.confirmingDiscard = false } else { self?.update() }
        }
        // Tab from the comment lands on Save, so Enter can't discard a fresh citation through Cancel
        // (`tabIndex={-1}` on Cancel, AssistantCitationCommentEditor.tsx:120-121 at 4928, #37579).
        input.onCommand = { [weak self] selector in
            guard selector == #selector(NSResponder.insertTab(_:)), let self, self.save.isEnabled else { return false }
            return self.window?.makeFirstResponder(self.save) ?? false
        }
        addSubview(dictation.button)
        dictation.onChange = { [weak self] in self?.needsLayout = true }
        update()
    }

    var tooLong: Bool { input.text.utf16.count > Self.maxComment }

    /// `assistantCitationCommentChanged`: the trimmed comment differs from the one the chip had.
    var changed: Bool {
        input.text.trimmingCharacters(in: .whitespacesAndNewlines) != original.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `confirmDiscard`: a changed comment asks first, with Keep editing focused. False when there is nothing to lose.
    func confirmDiscard() -> Bool {
        guard changed else { return false }
        confirmingDiscard = true
        window?.makeFirstResponder(keepEditing)
        return true
    }

    private func cancelPressed() { if !confirmDiscard() { onCancel?() } }

    private func resumeEditing() {
        confirmingDiscard = false
        window?.makeFirstResponder(input)
    }

    private func update() {
        error.isHidden = !tooLong
        save.isEnabled = !tooLong
        save.title = tooLong ? "Shorten comment" : "Save"
        save.setTooltip(tooLong ? nil : "Save to composer (↵)")
        // Send is offered only while the comment fits, and Save's hint only beside it.
        send.isHidden = tooLong || confirmingDiscard
        save.accessory = tooLong ? nil : saveHint
        for v in [cancel, save] as [NSView] { v.isHidden = confirmingDiscard }
        for v in [discardNote, discard, keepEditing] as [NSView] { v.isHidden = !confirmingDiscard }
        input.isInvalid = tooLong
        invalidateIntrinsicContentSize()
        needsLayout = true
        onHeightChange?()
    }

    func submit(send: Bool) {
        guard !tooLong else { return }
        if send { onSaveAndSend?(input.text) } else { onSave?(input.text) }
    }

    /// `onKeyDown` on the textarea: Enter without Shift submits, unless an input method is composing.
    func handle(_ key: PopupKey) -> Bool {
        switch key {
        case .escape:
            if confirmingDiscard { resumeEditing() } else { cancelPressed() }
            return true
        case .enter:
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            // Option-Enter is not a submit (#50206); the discard question takes Return on its focused button.
            guard !confirmingDiscard, !flags.contains(.shift), !flags.contains(.option), !input.hasMarkedText else { return false }
            submit(send: flags.contains(.command) || flags.contains(.control))
            return true
        default: return false
        }
    }

    private func errorHeight(_ width: CGFloat) -> CGFloat { error.isHidden ? 0 : 4 + error.height(forWidth: width) }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width, height: input.height(forWidth: Self.width) + errorHeight(Self.width) + 8 + 24)
    }

    public override func layout() {
        super.layout()
        let h = input.height(forWidth: bounds.width), eh = errorHeight(bounds.width)
        input.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        error.frame = NSRect(x: 0, y: h + 4, width: bounds.width, height: max(0, eh - 4))
        let y = h + eh + 8
        // Right aligned, gap 6 (`gap-1.5`); the discard question's pair keeps `gap-2` with its note at the left.
        var x = bounds.width
        let row: [ButtonView] = confirmingDiscard ? [keepEditing, discard] : [send, save, cancel].filter { !$0.isHidden }
        for b in row {
            let w = b.intrinsicContentSize.width
            x -= w
            b.frame = NSRect(x: x, y: y, width: w, height: 24)
            x -= confirmingDiscard ? 8 : 6
        }
        // The group ends 6 short of the gap-2 the mic keeps from it.
        x -= 2
        if !dictation.button.isHidden {
            dictation.button.frame = NSRect(x: x - 24, y: y, width: 24, height: 24)
            x -= 24 + 8
        }
        dictation.layout(in: self)
        discardNote.frame = NSRect(x: 0, y: y + 4, width: max(0, x), height: 16)
    }
}

/// Where a selection's comment popover anchors: the selection's last line in `view`'s coordinates.
public struct AssistantSelectionAnchor {
    public weak var view: NSView?
    public var rect: CGRect
    public init(view: NSView?, rect: CGRect) { self.view = view; self.rect = rect }
}

@MainActor
public enum AssistantCitationCommentPopup {
    /// Opens the editor under `anchor`. `save` gets the edited citation and whether to send; `remove` drops the
    /// fresh chip (Cancel or Escape). A click outside commits a changed comment without asking, as 6316's
    /// `settleDraftOnClose` does (assistantCitationCommentDismissal.ts:19-31, AssistantCitationChip.tsx:228-248).
    @discardableResult
    public static func present(_ citation: ThreadAssistantCitation, anchor: AssistantSelectionAnchor,
                               save: @escaping @MainActor (ThreadAssistantCitation, _ send: Bool) -> Void,
                               remove: @escaping @MainActor () -> Void,
                               restoreFocus: @escaping @MainActor () -> Void) -> OpenPopup? {
        guard let view = anchor.view, let host = view.popupHost else { return nil }
        let editor = AssistantCitationCommentEditorView(comment: citation.comment)
        let popover = PopoverView(content: editor, padding: .compact, width: .md)
        popover.setAccessibilityLabel("Edit citation comment")
        popover.onKey = { [weak editor] key in editor?.handle(key) ?? false }
        let placement = PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .end)
        let popup = host.open(popover, trigger: view, anchorRect: anchor.rect, placement: placement, motion: .popover,
                              pressesTrigger: false, returnsFocus: false)
        // A cited row that scrolls out leaves the draft open and unsaved (#42603, AssistantCitationChip.tsx at 5258).
        popup.staysWhenTriggerLeaves = true
        var settled = false
        let finish: @MainActor (() -> Void) -> Void = { [weak host, weak popup] run in
            guard !settled else { return }
            settled = true
            run()
            if let popup { host?.close(popup, returnFocus: false) }
            restoreFocus()
        }
        editor.onSave = { comment in finish { save(citation.withComment(comment), false) } }
        editor.onSaveAndSend = { comment in finish { save(citation.withComment(comment), true) } }
        editor.onCancel = { finish(remove) }
        editor.onHeightChange = { [weak host, weak popup] in if let popup { host?.reposition(popup) } }
        popup.onClose = { [weak editor] in
            guard !settled, let editor else { return }
            settled = true
            let draft = editor.input.text
            // ponytail: a too-long draft closes on an outside click; T3 keeps the popover open. Needs a veto hook in PopupHost
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) != (citation.comment ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
               !editor.tooLong {
                save(citation.withComment(draft), false)
            }
        }
        DispatchQueue.main.async { [weak editor] in
            guard let editor, let window = editor.window else { return }
            window.makeFirstResponder(editor.input)
            // The caret starts after the comment, scrolled to it (AssistantCitationChip.tsx:196-202 at 4928, #28667).
            editor.input.moveCaretToEnd()
        }
        return popup
    }
}

/// T3 3814 citationProcedure.ts:36-91. Older pages populate visible turn items.
public enum CitationHistory {
    public enum Step: Equatable, Sendable {
        case waiting, loadEarlier
        case found(entryId: String, runId: String?)
        case failed(title: String, message: String)
    }
    public static let couldNotLoad = Step.failed(title: "Could not load the cited response",
        message: "Load earlier turns, then click the citation to try again. Your saved quote is unchanged.")
    public static let unavailable = Step.failed(title: "The cited response is unavailable",
        message: "It may have been removed. The selected text is still saved in your citation.")

    public static func step(messageId: String, projection: ThreadProjection?, history: ThreadHistoryMeta,
                            status: ThreadSyncStatus, pages: Int) -> Step {
        guard !history.loading else { return .waiting }
        if history.error != nil { return couldNotLoad }
        if status == .deleted { return unavailable }
        guard let projection else { return .waiting }
        if let item = projection.visibleTurnItems.first(where: {
            ($0.item.type == .assistantMessage || $0.item.type == .userMessage) && $0.item.messageId?.rawValue == messageId
        })?.item {
            guard item.type == .assistantMessage else {
                return .failed(title: "The citation does not refer to an assistant response",
                               message: "The selected text is still saved in your citation.")
            }
            return .found(entryId: messageId, runId: item.runId?.rawValue)
        }
        guard status == .live else { return .waiting }
        guard history.hasMoreHistory, history.historyCursor != nil else { return unavailable }
        return pages >= 20 ? couldNotLoad : .loadEarlier
    }
}
