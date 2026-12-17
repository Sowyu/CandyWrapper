import AppKit
import DesignSystem
import T3Protocol

/// The prompt editor (`ComposerPromptEditorTiptap`): plain text in a TextKit 2 view, 14px system
/// font on a 22.75px line (`leading-relaxed`), foreground caret, no focus ring. Return goes
/// through `ComposerLogic.submitIntent`; anything that isn't a send edits as usual.
///
/// Inline tokens (file mentions, `$skills`, context links) show as chips: each is one attachment
/// character carrying its source text, so it deletes and selects as a unit. `string` is the
/// display text (chips as U+FFFC); `expandedText` is the prompt T3 would hold. A token becomes a
/// chip once whitespace follows it, as in T3 (composerInlineTokens.ts).
final class ComposerEditor: NSTextView, NSTextViewDelegate, FontRuntimeConsumer {
    var richTextEnabled = false {
        didSet {
            guard richTextEnabled != oldValue else { return }
            setText(expandedText)
        }
    }
    private var lastEditKind = ""
    private var lastEditAt = -Double.infinity
    /// When the edit in hand was made, for the pause that starts a new undo step: the key's own time, so keys typed in
    /// one burst stay one step when a busy main thread handles them late. Tests set it.
    lazy var editClock: () -> TimeInterval = { [unowned self] in keyTime ?? ProcessInfo.processInfo.systemUptime }
    /// The key being handled, from `keyDown`'s start to its end. An edit made outside one is timed as it happens.
    private var keyTime: TimeInterval?
    /// Chromium's caret; AppKit's indicator stays hidden (`didAddSubview`).
    private let caretView = ComposerCaretView()
    private var isFocused = false
    private var keyObservers: [NSObjectProtocol] = []
    /// Chromium's selection bands, under the text.
    private let selectionView = ComposerSelectionView()
    private(set) var codeHighlightTask: Task<Void, Never>?
    var tokenizeCodeBlock: @Sendable (String, String) -> [CodeToken] = { CodeHighlighter.tokens($0, language: $1) }
    var clipboardEdit = false
    var applyingListEdit = false

    static var font: NSFont { FontRuntime.font(.prompt, size: 14) }
    static var lineHeight: CGFloat { FontRuntime.promptSize * 1.625 }

    func applyFontRuntime() {
        applyStyle()
        styleRichText(registerUndo: false)
        needsDisplay = true
        onTextChange?()
    }

    /// Asked on Return; true when it handled the key as a send.
    var onSubmitKey: ((ComposerLogic.Key) -> Bool)?
    var onOpenChip: ((String) -> Bool)?
    var onTextChange: (() -> Void)?
    /// Plain ArrowUp (true) or ArrowDown (false); true when it handled the key (prompt history).
    var onHistoryKey: ((Bool) -> Bool)?
    /// The Cmd/Ctrl modifier went down or up (the queue and steer icons swap while it is held).
    var onModifierChange: ((Bool) -> Void)?
    /// Asked first for ArrowUp, ArrowDown, Return, Tab and Escape; true when the menu took the key.
    var onMenuKey: ((MenuKey) -> Bool)?
    /// Tab (true) or Escape (false) in an empty prompt with no menu: accepts or dismisses the prompt suggestion.
    var onSuggestionKey: ((Bool) -> Bool)?
    /// Asked first for a plain Escape: true when it cancelled a held send (ChatComposer.tsx:2571-2574 at 5258).
    var onHeldSendEscape: (() -> Bool)?
    /// The caret or selection moved (the menu trigger follows it).
    var onSelectionChange: (() -> Void)?
    /// The look for a token's chip; nil keeps tokens as plain text.
    var chipLook: ((ComposerInlineToken) -> ComposerChipLook)?
    /// Whether a `model:<instance>/<slug>` reference names a model the server lists; nil keeps them text (#31207).
    var knownModel: ((String, String) -> Bool)?
    /// Copy: the records behind the copied context ids, and the environment they come from.
    var recordsForCopy: (([String]) -> (records: [JSONValue], environmentId: String)?)?
    /// Paste: records from the clipboard fragment for the pasted links.
    var onPasteFragment: ((ComposerContextImport.Fragment) -> [String: String])?

    /// Double-clicking a citation chip opens its comment editor (AssistantCitationCommentEditor). Checks the
    /// character at the insertion point and the one before it, since a click on a chip's right half lands after it.
    private func editCitation(near insertion: Int) -> Bool {
        guard let window, let storage = textStorage else { return false }
        let candidates = [insertion, insertion - 1].filter { $0 >= 0 && $0 < storage.length }
        guard let index = candidates.first(where: { storage.attribute(.attachment, at: $0, effectiveRange: nil) is ComposerChipAttachment }),
              let chip = storage.attribute(.attachment, at: index, effectiveRange: nil) as? ComposerChipAttachment,
              let token = ComposerInlineTokens.collect(chip.source).first, case .citation(let citation) = token.kind else { return false }
        let source = chip.source
        let sourceOffset = expanded(NSRange(location: 0, length: index)).utf16.count
        ThreadAssistantCitationEditor.present(citation, in: window) { [weak self] edited in
            guard let self else { return }
            let full = NSMutableString(string: self.expandedText)
            let range = NSRange(location: sourceOffset, length: source.utf16.count)
            guard NSMaxRange(range) <= full.length, full.substring(with: range) == source else { return }
            full.replaceCharacters(in: range, with: edited.markdown)
            self.setText(full as String)
        }
        return true
    }

    enum MenuKey { case up, down, select, tab, escape }

    init() {
        let tlm = NSTextLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        tlm.textContainer = container
        let storage = NSTextContentStorage()
        storage.addTextLayoutManager(tlm)
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        focusRingType = .none
        delegate = self
        tlm.delegate = self
        applyStyle()
        addSubview(selectionView, positioned: .below, relativeTo: nil)
        addSubview(caretView)
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Top inset of the first line box, so the text's first baseline sits where Blink puts it.
    private(set) var lineTop: CGFloat = 0

    func applyStyle() {
        let metrics = textKitLineMetrics(font: Self.font, lineHeight: Self.lineHeight)
        lineTop = metrics.top
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = metrics.lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: Themed.color(\.foreground), .paragraphStyle: paragraph,
        ]
        bodyParagraph = paragraph
        typingAttributes = attributes
        if let storage = textStorage, storage.length > 0 {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        // AppKit resets its indicator's display mode as the caret moves; a clear color keeps it out of sight under ComposerCaretView.
        insertionPointColor = .clear
        // `drawBackground` paints the selection over whole CSS line boxes; TextKit's own band covers only the glyphs.
        selectedTextAttributes = [.backgroundColor: NSColor.clear]
        updateCaret(restart: false)
    }

    /// The editor has no `::selection` rule (ComposerPromptEditorTiptap.tsx:999), so Chromium paints the
    /// system selection color at 80% over the composer (#355272 on #101010 in dark mode) and keeps the text color.
    static var selectionColor: NSColor { NSColor.selectedTextBackgroundColor.withAlphaComponent(0.8) }

    /// The editor's own undo history, so a chat switch can keep each draft's (`composerDraftHistory.ts` at 6316, #54197).
    private var draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }
    // Edit › Undo and Redo stop here; the window's own manager no longer holds the editor's steps.
    @objc func undo(_ sender: Any?) { draftUndo.undo() }
    @objc func redo(_ sender: Any?) { draftUndo.redo() }
    private var historyKey: String?
    /// Histories of drafts not shown, newest last, with the text and mode they were left at.
    private var histories: [(key: String, undo: UndoManager, text: String, rich: Bool)] = []
    /// `MAX_CACHED_COMPOSER_DRAFTS` (composerDraftHistoryCache.ts at 6316).
    static let keptHistories = 20

    /// Shows another draft. The one leaving keeps its undo history, and the one arriving gets its own back while its
    /// text and mode are what they were left at; otherwise its history starts fresh, as T3's
    /// `restoreComposerDraftEditorState` drops a stale one (composerDraftHistory.ts:150-190 at 6316).
    func showDraft(_ text: String, key: String?) {
        guard key != historyKey else { setText(text); return }
        if let old = historyKey, draftUndo.canUndo || draftUndo.canRedo {
            breakUndoCoalescing()
            histories.removeAll { $0.key == old }
            histories.append((old, draftUndo, expandedText, richTextEnabled))
            if histories.count > Self.keptHistories { histories.removeFirst(histories.count - Self.keptHistories) }
        }
        historyKey = key
        draftUndo = UndoManager()
        setText(text)
        guard let key, let i = histories.firstIndex(where: { $0.key == key }) else { return }
        let saved = histories.remove(at: i)
        if saved.text == text, saved.rich == richTextEnabled { draftUndo = saved.undo }
    }

    /// Replaces the text with the editor's style (programmatic sets skip the typing attributes).
    /// `text` is the expanded prompt; its tokens come back as chips. One editor serves every thread, so a draft set in
    /// code starts a fresh undo history: the old one holds offsets into the text it replaces, and Cmd+Z would replay
    /// another draft's typing onto this one. `restyle` redraws the same text for new colors and keeps its history.
    func setText(_ text: String, restyle: Bool = false) {
        let selection = selectedRange()
        if !restyle {
            breakUndoCoalescing()
            undoManager?.removeAllActions()
        }
        isChipifying = true
        sourceShown = false
        let text = richTextEnabled ? ComposerRichTextStyler.collapseBlockSeparators(text) : text
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: baseAttributes))
        applyStyle()
        styleRichText(registerUndo: false)
        chipify(registerUndo: false)
        isChipifying = false
        let length = (string as NSString).length
        setSelectedRange(restyle ? NSRange(location: min(selection.location, length), length: min(selection.length, length - min(selection.location, length)))
                                 : NSRange(location: length, length: 0))
        highlightCodeBlocks()
        onTextChange?()
    }

    /// The prompt with every chip as its source text.
    var expandedText: String { expanded(NSRange(location: 0, length: textStorage?.length ?? 0)) }

    /// How many times the draft was serialized, and the caret placed: the keystroke test holds each to one per key.
    private(set) var serializations = 0, caretUpdates = 0

    func expanded(_ range: NSRange) -> String {
        guard let storage = textStorage, range.length > 0 else { return "" }
        serializations += 1
        return ComposerRichTextStyler.serialize(storage.attributedSubstring(from: range))
    }

    /// The caret as a UTF-16 offset into `expandedText` (T3's `expandedCursor`). It maps through the whole
    /// document, because a prefix serializes its last block as if it ended the draft (a rule drops its newline).
    var expandedCaret: Int {
        get { markdownOffset(selectedRange().location) }
        set { setCaret(markdown: newValue) }
    }

    /// Highlight whole code bodies off the main actor. Only the current document may receive tokens.
    private func highlightCodeBlocks(deferLong: Bool = false) {
        codeHighlightTask?.cancel()
        guard richTextEnabled, let storage = textStorage else { return }
        var blocks: [(range: NSRange, text: String, language: String)] = []
        var start: Int?, language = ""
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let block = value as? ComposerBlockAttachment else { return }
            switch block.kind {
            case .codeHeader(_, let info):
                start = min(storage.length, NSMaxRange(range) + 1)
                let raw = ComposerCodeLanguages.language(info).lowercased()
                language = ComposerCodeLanguages.aliases[raw] ?? raw
            case .codeEnd:
                if let a = start, range.location > a {
                    let r = NSRange(location: a, length: range.location - a)
                    blocks.append((r, storage.attributedSubstring(from: r).string, language))
                }
                start = nil
            default: break
            }
        }
        if let start, start < storage.length {
            let range = NSRange(location: start, length: storage.length - start)
            blocks.append((range, storage.attributedSubstring(from: range).string, language))
        }
        guard !blocks.isEmpty else { return }
        let snapshot = expandedText
        let batches = deferLong
            ? [blocks.filter { $0.text.utf16.count <= 2_000 }, blocks.filter { $0.text.utf16.count > 2_000 }]
            : [blocks]
        let tokenize = tokenizeCodeBlock
        codeHighlightTask = Task { [weak self] in
            for (index, requests) in batches.enumerated() where !requests.isEmpty {
                // T3 097922133, composerCodeBlockHighlight.ts:109-119: wait for a
                // pause in long fences, while short fences still update immediately.
                if index > 0 {
                    do { try await Task.sleep(for: .milliseconds(300)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .userInitiated) {
                    var result: [CodeToken] = []
                    for block in requests {
                        guard !Task.isCancelled else { return [CodeToken]() }
                        result += tokenize(block.text, block.language).map { token in
                            CodeToken(range: NSRange(location: block.range.location + token.range.location, length: token.range.length), kind: token.kind)
                        }
                    }
                    return result
                }
                let tokens = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, let self, self.expandedText == snapshot, let storage = self.textStorage else { return }
                storage.beginEditing()
                // Discard mapped colors that the new token stream no longer covers.
                for block in requests {
                    storage.addAttribute(.foregroundColor, value: Themed.color(\.foreground), range: block.range)
                }
                for token in tokens where NSMaxRange(token.range) <= storage.length {
                    storage.addAttribute(.foregroundColor, value: token.kind.color, range: token.range)
                }
                storage.endEditing()
            }
        }
    }

    private var isChipifying = false
    /// Counts outside edits, so an input rule can be undone only by the very next key.
    private(set) var editStamp = 0
    /// Text the keyboard typed (`insertText`), the only edits T3's input rules look at.
    private var typedInsert = false
    /// Display range a paste inserted whose lines are read as Markdown blocks.
    var parseRange: NSRange?
    /// The input rule the last keystroke applied, for Backspace to undo (`undoInputRule`).
    var inputRuleUndo: (range: NSRange, literal: NSAttributedString, caret: Int, stamp: Int)?
    /// The last render's block layout: first-line shift, bottom margin, last line box.
    private var blockInfo = ComposerRichTextStyler.Info()

    override func insertText(_ string: Any, replacementRange: NSRange) {
        typedInsert = !clipboardEdit
        defer { typedInsert = false }
        var replacementRange = replacementRange
        // Text typed beside shown source, outside its markers, goes into the parsed text, so it records and coalesces
        // as plain typing does. Only edits between the markers need `beginSourceEdit`.
        if sourceShown, !hasMarkedText(), let storage = textStorage {
            let at = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
            let edge = at.length == 0 && ComposerMarkdownSource.regions(storage).contains { at.location == $0.location || at.location == NSMaxRange($0) }
            if edge, typingAttributes[ComposerMarkdownSource.key] == nil {
                collapseShownSource()
                if replacementRange.location != NSNotFound { replacementRange = selectedRange() }
                typingAttributes = caretAttributes([])
            }
        }
        let range = replacementRange.location == NSNotFound ? (hasMarkedText() ? markedRange() : selectedRange()) : replacementRange
        if surroundSelection(range, with: (string as? String) ?? (string as? NSAttributedString)?.string) { return }
        if formatCodeBeforeClosingTick(range, typed: (string as? String) ?? (string as? NSAttributedString)?.string) { return }
        // A dead-key backtick commits through marked text, replacing its marked tick (`composedCodePair`, #27457,
        // composer-rich-text-doc.ts at 4928).
        let plainInsert = hasMarkedText() ? range.length <= 1 : range.length == 0
        let opensPair = richTextEnabled && plainInsert && ((string as? String) ?? (string as? NSAttributedString)?.string) == "`"
            && codePair(at: range.location - 1) == nil && typedPairCanOpen(before: range.location)
        // Text typed inside a typed pair joins it; anywhere else it stays out.
        if let id = codePair(at: range.location - 1), codePair(at: NSMaxRange(range)) == id { typingAttributes[.composerCodePair] = id }
        else { typingAttributes[.composerCodePair] = nil }
        super.insertText(string, replacementRange: replacementRange)
        if opensPair, let storage = textStorage {
            let caret = selectedRange().location
            guard caret >= 2, (storage.string as NSString).substring(with: NSRange(location: caret - 2, length: 2)) == "``" else { return }
            nextCodePair += 1
            storage.addAttribute(.composerCodePair, value: nextCodePair, range: NSRange(location: caret - 2, length: 2))
        }
    }

    /// `surroundSelectionWithMark` (composer-rich-text-doc.ts at 4928, #14870): a backtick typed over a selection
    /// formats it as code, `*` or `_` as italic, instead of replacing it. Selections over chips, markers, code
    /// blocks or a line break keep the literal replace.
    private func surroundSelection(_ range: NSRange, with typed: String?) -> Bool {
        let marks: [String: ComposerRichText.Mark] = ["`": .code, "*": .italic, "_": .italic]
        guard richTextEnabled, !hasMarkedText(), range.length > 0, let typed, let mark = marks[typed], let storage = textStorage,
              NSMaxRange(range) <= storage.length, !storage.containsAttachments(in: range),
              !(storage.string as NSString).substring(with: range).contains("\n") else { return false }
        var inCode = false
        storage.enumerateAttribute(.composerCodeBlock, in: range) { value, _, stop in if value != nil { inCode = true; stop.pointee = true } }
        guard !inCode else { return false }
        var hasAll = true
        storage.enumerateAttribute(.composerMarks, in: range) { value, _, _ in if !ComposerRichTextStyler.marks(value).contains(mark) { hasAll = false } }
        setSelectedRange(range)
        if !hasAll { toggleMark(mark) }
        return true
    }

    // MARK: Typed code pairs (`codePairCaretPlugin`, composer-rich-text-doc.ts:50-113, 7259e4f594)

    /// The opening backtick typed after the closing one (#23940, composer-rich-text-doc.ts:81-124 at 4928): "`" typed
    /// before plain `text`` on the same line formats `text` as code, with the caret at its start typing code. Doubled
    /// ticks, code blocks, marks and chips keep the tick literal.
    private func formatCodeBeforeClosingTick(_ range: NSRange, typed: String?) -> Bool {
        guard richTextEnabled, typed == "`", !hasMarkedText(), range.length == 0, let storage = textStorage, range.location < storage.length else { return false }
        let text = storage.string as NSString
        let start = lineStart(range.location)
        let before = text.substring(with: NSRange(location: start, length: range.location - start))
        guard !before.hasSuffix("`") else { return false }
        let newline = text.range(of: "\n", range: NSRange(location: range.location, length: text.length - range.location))
        let lineEnd = newline.location == NSNotFound ? text.length : newline.location
        let after = text.substring(with: NSRange(location: range.location, length: lineEnd - range.location)) as NSString
        let match = after.range(of: "^[^`\n]+`(?!`)", options: .regularExpression)
        guard match.location != NSNotFound else { return false }
        let span = NSRange(location: range.location, length: match.length)
        guard !storage.containsAttachments(in: span), ComposerRichTextStyler.plain(storage, span),
              storage.attribute(.composerCodeBlock, at: range.location, effectiveRange: nil) == nil else { return false }
        let inner = NSRange(location: range.location, length: match.length - 1)
        let code = NSAttributedString(string: text.substring(with: inner), attributes: ComposerRichTextStyler.attributes([.code], base: baseAttributes))
        replaceAttributed(span, with: code, caret: range.location)
        typingAttributes = caretAttributes([.code])
        return true
    }

    private var nextCodePair = 0
    /// Between a text change's start and its `textDidChange`: caret moves then are the edit's, not the user's.
    private var textChanging = false

    private func codePair(at index: Int) -> Int? {
        guard let storage = textStorage, index >= 0, index < storage.length else { return nil }
        return storage.attribute(.composerCodePair, at: index, effectiveRange: nil) as? Int
    }

    /// A second backtick right after a lone first one, in plain text outside code, records a pair.
    private func typedPairCanOpen(before caret: Int) -> Bool {
        guard let storage = textStorage, caret >= 1, caret <= storage.length else { return false }
        let start = lineStart(caret)
        let before = (storage.string as NSString).substring(with: NSRange(location: start, length: caret - start))
        guard before.range(of: "(^|[^`])`$", options: .regularExpression) != nil else { return false }
        let tick = caret - 1
        guard storage.attribute(.composerCodeBlock, at: tick, effectiveRange: nil) == nil,
              ComposerRichTextStyler.marks(storage.attribute(.composerMarks, at: tick, effectiveRange: nil)).isEmpty else { return false }
        // `literalBackticksBefore` (#27457): the tick before only opens a pair when the lone ticks before it pair up.
        // Code text never pairs and a chip starts the count again.
        var lone = 0
        storage.enumerateAttributes(in: NSRange(location: start, length: caret - start)) { attrs, sub, _ in
            if attrs[.attachment] != nil { lone = 0; return }
            guard !ComposerRichTextStyler.marks(attrs[.composerMarks]).contains(.code) else { return }
            let text = (storage.string as NSString).substring(with: sub) as NSString
            lone += Self.loneTick.numberOfMatches(in: text as String, range: NSRange(location: 0, length: text.length))
        }
        return lone % 2 == 1
    }
    nonisolated(unsafe) private static let loneTick = try! NSRegularExpression(pattern: "(?<!`)`(?!`)")

    /// The caret moved, with no edit, to just after a typed pair's closing backtick: a filled, plain pair becomes
    /// inline code and the caret types plain text after it. Doubled backticks on either side keep it literal.
    private func formatCodePair(endingAt caret: Int) -> Bool {
        guard let storage = textStorage, !textChanging, !isChipifying, undoManager?.isUndoing != true, undoManager?.isRedoing != true,
              let id = codePair(at: caret - 1), codePair(at: caret) != id else { return false }
        var pair = NSRange()
        _ = storage.attribute(.composerCodePair, at: caret - 1, longestEffectiveRange: &pair, in: NSRange(location: 0, length: storage.length))
        let text = storage.string as NSString
        guard NSMaxRange(pair) == caret, pair.length >= 3, pair.location == 0 || text.character(at: pair.location - 1) != 96,
              caret == text.length || text.character(at: caret) != 96,
              text.substring(with: pair).range(of: "^`[^`\n]+`$", options: .regularExpression) != nil,
              !storage.containsAttachments(in: pair), ComposerRichTextStyler.plain(storage, pair),
              storage.attribute(.composerCodeBlock, at: pair.location, effectiveRange: nil) == nil else { return false }
        let inner = NSRange(location: pair.location + 1, length: pair.length - 2)
        let code = NSAttributedString(string: text.substring(with: inner), attributes: ComposerRichTextStyler.attributes([.code], base: baseAttributes))
        replaceAttributed(pair, with: code, caret: pair.location + inner.length)
        typingAttributes = caretAttributes([])
        return true
    }

    func textDidChange(_ notification: Notification) {
        textChanging = false
        if undoManager?.isUndoing == true || undoManager?.isRedoing == true { lastEditKind = "other" }
        if !isChipifying { editStamp += 1 }
        if !isChipifying, !hasMarkedText(), undoManager?.isUndoing != true, undoManager?.isRedoing != true {
            styleRichText(registerUndo: true)
            chipify(registerUndo: true)
        } else if !isChipifying, richTextEnabled {
            // Undo and IME composition skip the styler; the layout still follows the text.
            refreshBlockInfo()
        }
        if !isChipifying {
            if undoManager?.isUndoing != true, undoManager?.isRedoing != true { normalizeMarkdownSource(typed: true) }
            endSourceEdit()
        }
        // A chip that replaced a token can rewrap a line and move the numbers and rails below it.
        if isChipifying, blockInfo.decorated { needsDisplay = true }
        highlightCodeBlocks(deferLong: true)
        onTextChange?()
        updateCaret(restart: true)
    }

    func textViewDidChangeSelection(_ notification: Notification) { onSelectionChange?() }

    /// Turns finished tokens in the plain text into chips, keeping the caret where it was.
    private func styleRichText(registerUndo: Bool) {
        guard richTextEnabled, let storage = textStorage else { return }
        let typing = registerUndo && !applyingListEdit
        let selection = selectedRange()
        let ruleCaret = typing && typedInsert && selection.length == 0 ? selection.location : nil
        let (rendered, info) = ComposerRichTextStyler.renderInfo(storage, base: baseAttributes, width: bounds.width, typing: typing,
                                                                 caret: ruleCaret, parse: parseRange)
        applyBlockInfo(info)
        guard !storage.isEqual(to: rendered) else { return }
        let prefix = storage.attributedSubstring(from: NSRange(location: 0, length: min(selection.location, storage.length)))
        let caret = ComposerRichTextStyler.render(prefix, base: baseAttributes, typing: typing, caret: ruleCaret.map { _ in prefix.length },
                                                  parse: parseRange.map { NSIntersectionRange($0, NSRange(location: 0, length: prefix.length)) }).length
        let was = isChipifying
        isChipifying = true
        defer { isChipifying = was }
        let range = NSRange(location: 0, length: storage.length)
        if registerUndo, !shouldChangeText(in: range, replacementString: rendered.string) { return }
        storage.setAttributedString(rendered)
        if registerUndo { didChangeText() }
        setSelectedRange(NSRange(location: min(caret, storage.length), length: min(selection.length, max(0, storage.length - caret))))
        if let rule = info.rule { inputRuleUndo = (rule.range, rule.literal, selectedRange().location, editStamp) }
        typingAttributes = caretAttributes([])
    }

    /// Reads the block layout of the text as it stands, without restyling it (after undo).
    private func refreshBlockInfo() {
        guard richTextEnabled, let storage = textStorage else { return }
        applyBlockInfo(ComposerRichTextStyler.renderInfo(storage, base: baseAttributes, width: bounds.width, typing: true).info)
    }

    private func applyBlockInfo(_ info: ComposerRichTextStyler.Info) {
        let shift = blockInfo.topShift
        // TextKit 2 redraws only the text of the lines an edit changed, never this view's background, where
        // `drawBlockDecorations` paints ordered numbers and quote rails. Without this, numbers of items deleted,
        // moved or renumbered stayed on screen until the composer changed height.
        if blockInfo.decorated || info.decorated { needsDisplay = true }
        blockInfo = info
        blockInfo.rule = nil
        if shift != info.topShift { invalidateTextContainerOrigin() }
    }

    /// TextKit sizes the view to its own line heights; blocks add margins and taller line boxes,
    /// so the view grows to the CSS height and a scrolled composer reaches its last line.
    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if richTextEnabled, blockInfo.structured, isVerticallyResizable {
            size.height = max(size.height, contentHeight + 2 * (textContainerInset.height - lineTop))
        }
        let width = frame.width
        super.setFrameSize(size)
        if size.width != width { updateCaret(restart: false) }
    }

    /// The first line moves down by its block's top margin and line box (`ComposerBlockLayout`).
    override var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x, y: origin.y + (richTextEnabled ? blockInfo.topShift : 0))
    }

    /// Typing attributes for the caret's line: its paragraph style, and a heading's font and color.
    private func caretAttributes(_ marks: [ComposerRichText.Mark]) -> [NSAttributedString.Key: Any] {
        ComposerRichTextStyler.attributes(marks, base: lineBase(at: selectedRange().location))
    }

    /// The base attributes of the line holding `location`: its paragraph style, and a heading's font and color.
    private func lineBase(at location: Int) -> [NSAttributedString.Key: Any] {
        var base = baseAttributes
        if richTextEnabled, let storage = textStorage, storage.length > 0 {
            let caret = min(location, storage.length)
            let start = lineStart(caret)
            if start < storage.length, (storage.string as NSString).character(at: start) != 10 {
                let attrs = storage.attributes(at: start, effectiveRange: nil)
                base[.paragraphStyle] = attrs[.paragraphStyle] ?? base[.paragraphStyle]
                base[.composerQuote] = attrs[.composerQuote]
                if let b = attrs[.attachment] as? ComposerBlockAttachment, case .heading = b.kind {
                    base[.font] = attrs[.font] ?? base[.font]
                    base[.foregroundColor] = attrs[.foregroundColor] ?? base[.foregroundColor]
                }
            }
        }
        return base
    }

    private func chipify(registerUndo: Bool) {
        guard let storage = textStorage, let chipLook else { return }
        let display = string as NSString
        // A token that already holds a chip character is left alone.
        let tokens = ComposerInlineTokens.collect(string, knownModel: knownModel).filter { !display.substring(with: $0.range).contains("\u{FFFC}") && storage.attribute(.composerCodeBlock, at: $0.range.location, effectiveRange: nil) == nil && !ComposerRichTextStyler.marks(storage.attribute(.composerMarks, at: $0.range.location, effectiveRange: nil)).contains(.code) }
        guard !tokens.isEmpty else { return }
        let wasChipifying = isChipifying
        isChipifying = true
        defer { isChipifying = wasChipifying }
        var selection = selectedRange()
        for token in tokens.reversed() {
            let chip = NSMutableAttributedString(attributedString: makeChip(token, look: chipLook(token)))
            if let marks = storage.attribute(.composerMarks, at: token.range.location, effectiveRange: nil) {
                chip.addAttribute(.composerMarks, value: marks, range: NSRange(location: 0, length: chip.length))
            }
            if registerUndo, !shouldChangeText(in: token.range, replacementString: "\u{FFFC}") { continue }
            storage.replaceCharacters(in: token.range, with: chip)
            if registerUndo { didChangeText() }
            let shift = token.range.length - 1
            if selection.location >= NSMaxRange(token.range) { selection.location -= shift }
            else if selection.location > token.range.location { selection = NSRange(location: token.range.location + 1, length: 0) }
        }
        setSelectedRange(NSRange(location: min(selection.location, storage.length), length: 0))
        typingAttributes = baseAttributes
    }

    private func makeChip(_ token: ComposerInlineToken, look: ComposerChipLook) -> NSAttributedString {
        // A skill chip writes `$name` whatever currency sigil was typed (`readAtomSource`).
        var source = token.source
        if case .skill(let name) = token.kind { source = "$" + name }
        let attachment = ComposerChipAttachment(look: look, source: source, maxWidth: max(40, bounds.width - 8))
        let out = NSMutableAttributedString(attachment: attachment)
        out.addAttributes(baseAttributes, range: NSRange(location: 0, length: out.length))
        out.addAttribute(.composerChipSource, value: source, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Rebuilds every chip (an appearance change, or new skill and record data for their labels).
    func refreshChips() {
        guard !hasMarkedText(), let storage = textStorage, storage.containsAttachments else { return }
        let caret = expanded(NSRange(location: 0, length: min(selectedRange().location, storage.length)))
        isChipifying = true
        textStorage?.setAttributedString(NSAttributedString(string: expandedText, attributes: baseAttributes))
        applyStyle()
        styleRichText(registerUndo: false)
        chipify(registerUndo: false)
        isChipifying = false
        // The caret goes back to the same place in the expanded text.
        let target = (caret as NSString).length
        var display = 0, consumed = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, sub, stop in
            let chip = value as? ComposerChipAttachment
            let units = chip.map { ($0.source as NSString).length } ?? sub.length
            if consumed + units > target {
                if chip == nil { display += target - consumed }
                stop.pointee = true
                return
            }
            consumed += units
            display += sub.length
        }
        setSelectedRange(NSRange(location: display, length: 0))
    }

    /// Replaces display `range` with expanded text (a menu pick); its tokens become chips.
    func replace(_ range: NSRange, with text: String) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        guard shouldChangeText(in: range, replacementString: text) else { return }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: baseAttributes))
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
        didChangeText()
    }

    /// The plain line's paragraph style; typing attributes carry the caret line's own.
    private var bodyParagraph: NSParagraphStyle = .default

    private var baseAttributes: [NSAttributedString.Key: Any] {
        var attributes = typingAttributes
        attributes[.paragraphStyle] = bodyParagraph
        attributes[.composerQuote] = nil
        attributes[.attachment] = nil
        attributes[.composerChipSource] = nil
        attributes[.composerMarks] = nil
        attributes[.composerCodeBlock] = nil
        attributes[.composerCodePair] = nil
        attributes[ComposerMarkdownSource.key] = nil
        attributes[.backgroundColor] = nil
        attributes[.strikethroughStyle] = nil
        attributes[.font] = Self.font
        attributes[.foregroundColor] = Themed.color(\.foreground)
        return attributes
    }

    // MARK: Blocks and caret stops (composer-rich-text-doc.ts, composer-code-block.ts)

    func lineStart(_ location: Int) -> Int {
        let text = string as NSString
        let newline = text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: min(location, text.length)))
        return newline.location == NSNotFound ? 0 : newline.location + 1
    }

    func lineEnd(_ location: Int) -> Int {
        let text = string as NSString
        let newline = text.range(of: "\n", range: NSRange(location: location, length: text.length - location))
        return newline.location == NSNotFound ? text.length : newline.location
    }

    func block(at location: Int) -> ComposerBlockAttachment? {
        guard let storage = textStorage, location >= 0, location < storage.length else { return nil }
        return storage.attribute(.attachment, at: location, effectiveRange: nil) as? ComposerBlockAttachment
    }

    private func blockAttachment(_ source: String, _ kind: ComposerBlockAttachment.Kind) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(attachment: ComposerBlockAttachment(source: source, kind: kind, width: bounds.width))
        out.addAttributes(baseAttributes, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// One undoable edit that inserts atoms as they are; `replace` takes text the renderer reads.
    func replaceAttributed(_ range: NSRange, with text: NSAttributedString, caret: Int) {
        guard let storage = textStorage, shouldChangeText(in: range, replacementString: text.string) else { return }
        storage.replaceCharacters(in: range, with: text)
        didChangeText()
        setSelectedRange(NSRange(location: min(caret, storage.length), length: 0))
    }

    /// `convertCodeFenceOnEnter`: Return at the end of a top-level line that is only an opening
    /// fence opens a closed, empty block with the caret inside.
    private func convertCodeFenceOnEnter() -> Bool {
        let selection = selectedRange()
        let start = lineStart(selection.location)
        guard selection.length == 0, selection.location == lineEnd(selection.location), selection.location > start,
              block(at: start) == nil,
              let open = ComposerBlockAttachment.openingFence(expanded(NSRange(location: start, length: selection.location - start)))
        else { return false }
        breakUndoCoalescing()
        replace(NSRange(location: selection.location, length: 0), with: "\n\n" + open.fence)
        // The fence line is now one atom: the empty code line follows it.
        setSelectedRange(NSRange(location: start + 2, length: 0))
        breakUndoCoalescing()
        return true
    }

    /// Return inside a fence: after a typed closing fence it ends the block there
    /// (`exitCodeBlockOnClosingFence`); on the second blank line at the end of the code it leaves
    /// the block (`exitCodeBlockOnTrailingBlankLines`).
    private func exitCodeBlock(fence: String) -> Bool {
        let selection = selectedRange(), text = string as NSString
        let caret = selection.location, start = lineStart(caret)
        guard selection.length == 0, caret == lineEnd(caret), block(at: start) == nil else { return false }
        let line = text.substring(with: NSRange(location: start, length: caret - start))
        func blank(_ s: String) -> Bool { s.allSatisfy { $0 == " " || $0 == "\t" } }
        if ComposerBlockAttachment.isClosingFence(line, fence) {
            // The block's old closing fence goes; the lines between stay, as paragraphs.
            var next = caret
            var oldClose: Int?
            while next < text.length {
                if let b = block(at: next + 1) {
                    if case .codeEnd = b.kind { oldClose = next + 1 }
                    if case .codeEnd = b.kind { break }
                    if case .codeHeader = b.kind { break }
                }
                next = lineEnd(next + 1)
            }
            breakUndoCoalescing()
            if let oldClose { replaceAttributed(NSRange(location: oldClose - 1, length: 2), with: NSAttributedString(), caret: caret) }
            let close = blockAttachment(line, .codeEnd(fence))
            close.append(NSAttributedString(string: "\n", attributes: baseAttributes))
            replaceAttributed(NSRange(location: start, length: caret - start), with: close, caret: start + 2)
            breakUndoCoalescing()
            return true
        }
        let closed: Bool
        if caret == text.length { closed = false }
        else if let b = block(at: caret + 1), case .codeEnd = b.kind { closed = true }
        else { return false }
        guard blank(line), start >= 1 else { return false }
        let previous = lineStart(start - 1)
        guard previous >= 1, block(at: previous) == nil,
              blank(text.substring(with: NSRange(location: previous, length: start - 1 - previous))) else { return false }
        // The code must keep a line before the two blank ones: the header line does not count.
        if let b = block(at: lineStart(previous - 1)), case .codeHeader = b.kind { return false }
        breakUndoCoalescing()
        let end = previous - 1
        replaceAttributed(NSRange(location: end, length: caret - end), with: NSAttributedString(), caret: end)
        let after = NSMutableAttributedString()
        if !closed {
            // An unclosed fence would read the prose after it as code: leaving writes the close.
            after.append(NSAttributedString(string: "\n", attributes: baseAttributes))
            after.append(blockAttachment(fence, .codeEnd(fence)))
        }
        after.append(NSAttributedString(string: "\n", attributes: baseAttributes))
        replaceAttributed(NSRange(location: closed ? end + 2 : end, length: 0), with: after, caret: end + 3)
        breakUndoCoalescing()
        return true
    }

    /// `unwrapCodeBlockAtStart`: Backspace at the start of the code keeps its lines as paragraphs
    /// and drops both fences.
    private func unwrapCodeBlockAtStart() -> Bool {
        guard richTextEnabled, selectedRange().length == 0 else { return false }
        let caret = selectedRange().location
        guard caret >= 2, caret == lineStart(caret) else { return false }
        let header = lineStart(caret - 1)
        guard let b = block(at: header), case .codeHeader = b.kind else { return false }
        let text = string as NSString
        var next = lineEnd(caret)
        while next < text.length {
            if let b = block(at: next + 1) {
                if case .codeEnd = b.kind {
                    breakUndoCoalescing()
                    replaceAttributed(NSRange(location: next, length: 2), with: NSAttributedString(), caret: caret)
                    break
                }
                if case .codeHeader = b.kind { break }
            }
            next = lineEnd(next + 1)
        }
        replaceAttributed(NSRange(location: header, length: caret - header), with: NSAttributedString(), caret: header)
        breakUndoCoalescing()
        return true
    }

    /// The marks on each side of a collapsed caret, when they differ (`styledEdge`). A line's
    /// edges and block markers carry none.
    private func styledEdge() -> (before: Set<ComposerRichText.Mark>, after: Set<ComposerRichText.Mark>, current: Set<ComposerRichText.Mark>)? {
        guard richTextEnabled, let storage = textStorage, selectedRange().length == 0 else { return nil }
        let caret = selectedRange().location, text = storage.string as NSString
        func marks(_ i: Int) -> Set<ComposerRichText.Mark> {
            guard i >= 0, i < text.length, text.character(at: i) != 10, block(at: i) == nil else { return [] }
            return Set(ComposerRichTextStyler.marks(storage.attribute(.composerMarks, at: i, effectiveRange: nil)))
        }
        let before = marks(caret - 1), after = marks(caret)
        guard before != after else { return nil }
        return (before, after, Set(ComposerRichTextStyler.marks(typingAttributes[.composerMarks])))
    }

    /// True when the caret sits on a styled edge and types with the marks before it.
    var caretTakesMarksBefore: Bool {
        guard let edge = styledEdge() else { return false }
        return edge.current == edge.before
    }

    /// Moves the caret to the other stop of the styled edge it sits on, toward `direction`
    /// (-1 left, 1 right). False when there is no stop to take, so the arrow moves as usual.
    func stepCaretAcrossStyledEdge(_ direction: Int) -> Bool {
        guard let edge = styledEdge(), edge.current == edge.before || edge.current == edge.after else { return false }
        let target = direction < 0 ? edge.before : edge.after
        guard edge.current != target else { return false }
        typingAttributes = ComposerRichTextStyler.attributes(ComposerRichText.Mark.allCases.filter(target.contains), base: baseAttributes)
        return true
    }

    /// ProseMirror's caret marks (`ResolvedPos.marks`): the text before the caret, or at the
    /// start of a line the text after it. A rule holds no caret: one landing after it moves on.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        var ranges = ranges
        let old = selectedRange().location
        if richTextEnabled, ranges.count == 1, ranges[0].rangeValue.length == 0, let storage = textStorage {
            let caret = ranges[0].rangeValue.location
            if caret > 0, caret < storage.length, let b = block(at: caret - 1), case .rule = b.kind,
               (storage.string as NSString).character(at: caret) == 10 {
                ranges = [NSValue(range: NSRange(location: caret < old ? caret - 1 : caret + 1, length: 0))]
            } else if let b = block(at: caret), b.isLineMarker, caret == lineStart(caret) {
                // A marker owns no caret position: the line's first stop is its text
                // (`runOwnsOffset`). Moving left from there goes to the line before.
                ranges = [NSValue(range: NSRange(location: caret < old && old == caret + 1 && caret > 0 ? caret - 1 : caret + 1, length: 0))]
            }
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !textChanging, !isChipifying, !normalizingSource { sourceUndoOpen = false }
        if !stillSelecting, !textChanging, !isChipifying, normalizeMarkdownSource(typed: false) { return }
        // Mid-edit, TextKit moves the caret before the text settles; `textDidChange` places it once the edit ends.
        defer { if !textChanging { selectionMoved() } }
        guard richTextEnabled, !stillSelecting, !hasMarkedText(), ranges.count == 1, ranges[0].rangeValue.length == 0,
              let storage = textStorage else { return }
        let caret = ranges[0].rangeValue.location, text = storage.string as NSString
        if caret != old, formatCodePair(endingAt: caret) { return }
        let atLineStart = caret == 0 || text.character(at: caret - 1) == 10 || block(at: caret - 1) != nil
        let source = atLineStart ? caret : caret - 1
        // An empty line or item types plain text in the line's own style.
        guard source < text.length, text.character(at: source) != 10, block(at: source) == nil else { typingAttributes = caretAttributes([]); return }
        guard storage.attribute(.composerCodeBlock, at: source, effectiveRange: nil) == nil else { return }
        let marks = ComposerRichTextStyler.marks(storage.attribute(.composerMarks, at: source, effectiveRange: nil))
        typingAttributes = caretAttributes(marks)
        // Inside shown source, typed text joins it; on its edge it stays out (the source mark is not inclusive).
        if caret > 0, caret < storage.length, let origin = storage.attribute(ComposerMarkdownSource.key, at: caret - 1, effectiveRange: nil),
           storage.attribute(ComposerMarkdownSource.key, at: caret, effectiveRange: nil) != nil {
            typingAttributes[ComposerMarkdownSource.key] = origin
        }
    }

    /// The Markdown copy writes (`serializeSelection`): across lines, the first line keeps its
    /// list, quote or heading marker.
    func clipboardText(_ range: NSRange) -> String {
        let start = lineStart(range.location)
        guard richTextEnabled, start < range.location, (string as NSString).substring(with: range).contains("\n"),
              let b = block(at: start) else { return expanded(range) }
        switch b.kind {
        case .codeHeader, .codeEnd, .rule: return expanded(range)
        default: return expanded(NSRange(location: start, length: NSMaxRange(range) - start))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // A theme or light and dark switch while typing keeps the caret and Cmd+Z.
        if richTextEnabled { setText(expandedText, restyle: true) } else { refreshChips() }
    }

    // MARK: Clipboard

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .html] }

    /// Copy writes the expanded text, and an HTML flavor carrying the context records behind any
    /// copied links (T3's `data-t3-context-fragment`), so a paste in another draft keeps them.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let text = clipboardText(selectedRange())
        guard !text.isEmpty else { return false }
        pboard.declareTypes([.string, .html], owner: nil)
        pboard.setString(text, forType: .string)
        let ids = ComposerContext.referencedIds(text)
        if !ids.isEmpty, let copy = recordsForCopy?(ids),
           let html = ComposerContext.clipboardHTML(text: text, records: copy.records, environmentId: copy.environmentId) {
            pboard.setString(html, forType: .html)
        }
        return true
    }

    /// Pasted rich text arrives as plain text with our style; its tokens become chips, and a T3
    /// fragment in the HTML flavor brings the records behind its links.
    override func paste(_ sender: Any?) { _ = insertClipboard(NSPasteboard.general, dropped: false) }

    /// `insertClipboardText` (ComposerPromptEditorTiptap.tsx at 5258): pasted and dropped text parse the same way, so
    /// Markdown, line breaks and copied context match (#31098). Only a paste can become attachments or a text file.
    private func insertClipboard(_ pboard: NSPasteboard, dropped: Bool) -> Bool {
        collapseShownSource()
        let bypass = !dropped && pasteAsTextPending
        if !dropped { pasteAsTextPending = false }
        // CRLF and CR become LF, as ProseMirror's clipboard parser does (`readPastedPlainText`, #27280).
        let plain = pboard.string(forType: .string).map(ComposerPasteboard.normalizedLineBreaks)
        // Images, and files without text, become attachments (`shouldHandleComposerAttachmentPaste`); Paste as Text
        // keeps the text even when the source also put an image of it on the clipboard (#38475).
        // Copied context wins over the image beside it, so a copied snapshot pastes as its chip (#37771,
        // ComposerPromptEditorTiptap.tsx:1563-1568 at 4928).
        let fragment = plain.flatMap { text in pboard.string(forType: .html).flatMap { ComposerContext.pastedFragment(html: $0, pastedText: text) } }
        if !dropped, !(bypass && plain?.isEmpty == false), fragment == nil, onPasteAttachments?(pboard) == true { return true }
        // Large text becomes a text file unless Cmd+Shift+V asked for it inline (`foldPastedText`).
        if !dropped, fragment == nil, let text = plain, onPasteText?(text, bypass) == true { return true }
        guard var text = plain, !(dropped && text.isEmpty) else {
            if !dropped { super.pasteAsPlainText(nil) }
            return false
        }
        // A page's links come back as Markdown links when its HTML and plain text agree; Paste as Text keeps the
        // plain text (`readPastedComposerClipboard`, composerInlineTokenPaste.ts:33-41 at 6347).
        if !bypass, let html = pboard.string(forType: .html) { text = PastedMarkdownLinks.restore(plain: text, html: html) }
        // Pasted thread links join the copied records, and become chips once the draft takes them
        // (`readPastedComposerClipboard`, `importPastedComposerText`, composerInlineTokenPaste.ts:33-100 at 6347).
        let title = pastedThreadTitle ?? { _, _ in nil }
        var context = fragment
        let threads = ComposerThreadLinks.contextReferences(text, copied: fragment?.records ?? [], title: title)
        if let source = fragment?.sourceEnvironmentId ?? threads.records.first?["environmentId"]?.stringValue, !threads.records.isEmpty {
            let pasted = Set(ComposerContext.referencedIds(threads.text))
            var records = fragment?.records ?? []
            for record in threads.records {
                records.removeAll { $0["contextId"] == record["contextId"] }
                records.append(record)
            }
            context = ComposerContextImport.Fragment(records: records.filter { pasted.contains($0["contextId"]?.stringValue ?? "") },
                                                     sourceEnvironmentId: source)
        }
        // The draft takes the records under its own ids and the text follows (`importPastedComposerText`).
        if let context, let ids = onPasteFragment?(context), !ids.isEmpty {
            text = ComposerContextImport.rewrite(text, ids: ids)
            // A thread the import refused, on a machine this agent cannot read, stays the link it was.
            text = ComposerThreadLinks.contextReferences(text, copied: context.records, title: title,
                                                        accept: { $0["contextId"]?.stringValue.flatMap { ids[$0] } }).text
        }
        // Markdown in the text becomes blocks and marks (handlePaste).
        breakUndoCoalescing()
        clipboardEdit = true
        if pasteBlocks(text) { scrollRangeToVisible(selectedRange()) } else { insertText(text, replacementRange: selectedRange()) }
        clipboardEdit = false
        breakUndoCoalescing()
        return true
    }

    // MARK: File drops

    /// A paste the composer takes as attachments; true when it did.
    var onPasteAttachments: ((NSPasteboard) -> Bool)?
    /// Pasted text and whether Cmd+Shift+V asked to keep it inline; true when the composer took it.
    var onPasteText: ((String, Bool) -> Bool)?
    /// The title of a thread this app has loaded, by environment and thread id, for chips made from pasted links.
    var pastedThreadTitle: ((String, String) -> String?)?
    /// Scrolls the conversation with a scroll command; true when it took the key.
    var onTimelineScroll: ((Selector) -> Bool)?
    static let timelineScrollSelectors: [UInt16: Selector] = [
        116: #selector(NSResponder.scrollPageUp(_:)), 121: #selector(NSResponder.scrollPageDown(_:)),
        115: #selector(NSResponder.scrollToBeginningOfDocument(_:)), 119: #selector(NSResponder.scrollToEndOfDocument(_:)),
    ]
    /// `canScrollInDirection` and `caretAtBoundary`: the prompt is at its own end that way, and for Home and End the
    /// caret sits at the prompt's start or end.
    private func timelineTakesScroll(toStart: Bool, edge: Bool) -> Bool {
        if edge {
            let selection = selectedRange()
            guard selection.length == 0, selection.location == (toStart ? 0 : (string as NSString).length) else { return false }
        }
        guard let clip = enclosingScrollView?.contentView else { return true }
        let maxY = max(0, frame.height - clip.bounds.height)
        let y = min(maxY, max(0, clip.bounds.minY))
        return toStart ? y <= 1 : y >= maxY - 1
    }
    /// Cmd+Shift+V (`isPasteAsTextShortcut`): the next paste stays text.
    private var pasteAsTextPending = false
    private var enclosingComposer: ComposerView? {
        var v = superview
        while let view = v { if let c = view as? ComposerView { return c }; v = view.superview }
        return nil
    }
    /// Files dragged over the editor go to the composer, never into the text as paths.
    var fileDrop: ComposerFileDrop?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if PullRequestDrag.read(sender.draggingPasteboard) != nil { return .copy }
        if ComposerView.mention(in: sender) != nil { return .copy }
        if let fileDrop, ComposerFileDrop.hasFiles(sender) { return fileDrop.entered(sender) }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if PullRequestDrag.read(sender.draggingPasteboard) != nil { return .copy }
        if ComposerView.mention(in: sender) != nil { return .copy }
        if let fileDrop, ComposerFileDrop.hasFiles(sender) { return fileDrop.entered(sender) }
        return super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        fileDrop?.exited()
        super.draggingExited(sender)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let pr = PullRequestDrag.read(sender.draggingPasteboard) { return enclosingComposer?.onPullRequestDropped?(pr) ?? false }
        if let mention = ComposerView.mention(in: sender), let composer = enclosingComposer {
            return composer.insertMentionAtEnd(mention)
        }
        if let fileDrop, ComposerFileDrop.hasFiles(sender) { return fileDrop.perform(sender) }
        // Text dragged in from elsewhere lands at the drop point as a paste would; a move inside the editor keeps
        // AppKit's own drop (`handleDrop`, ComposerPromptEditorTiptap.tsx at 5258).
        if isEditable, (sender.draggingSource as AnyObject?) !== self, sender.draggingPasteboard.string(forType: .string) != nil {
            let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            setSelectedRange(NSRange(location: min(index, (string as NSString).length), length: 0))
            window?.makeFirstResponder(self)
            if insertClipboard(sender.draggingPasteboard, dropped: true) { return true }
        }
        return super.performDragOperation(sender)
    }

    /// A plain-text view disables Paste when the pasteboard holds only an image or files; the
    /// composer takes those as attachments.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) {
            (item as? NSMenuItem)?.title = draftUndo.undoMenuItemTitle
            return draftUndo.canUndo
        }
        if item.action == #selector(redo(_:)) {
            (item as? NSMenuItem)?.title = draftUndo.redoMenuItemTitle
            return draftUndo.canRedo
        }
        if item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)), onPasteAttachments != nil, isEditable {
            let pboard = NSPasteboard.general
            if pboard.availableType(from: [.png, .tiff, .fileURL]) != nil { return true }
        }
        return super.validateUserInterfaceItem(item)
    }

    /// Cmd+Shift+V (`isPasteAsTextShortcut`, the Edit menu's Paste as Text): a large paste stays text.
    override func pasteAsPlainText(_ sender: Any?) {
        pasteAsTextPending = true
        paste(sender)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if !isChipifying {
            let kind = clipboardEdit ? "other" : hasMarkedText() ? "insert" : affectedCharRange.length == 0 ? "insert" : replacementString?.isEmpty == true ? "delete" : "other"
            let now = editClock()
            if kind != lastEditKind || kind == "other" || now - lastEditAt > 1 { breakUndoCoalescing() }
            lastEditKind = kind; lastEditAt = now
        }
        let began = beginSourceEdit()
        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if allowed { textChanging = true } else if began { endSourceEdit() }
        return allowed
    }

    /// Applies a list edit computed on the draft's Markdown (composerCommandKey.ts `applyListEdit` at 4928). In a
    /// rich draft a piece inside a line's marker rewrites that marker atom's source, which the styler reads back.
    private func listEdit(_ compute: (String, Int) -> ComposerListContinuation.Edit?) -> Bool {
        let selection = selectedRange()
        guard selection.length == 0, let storage = textStorage else { return false }
        let mapping = ComposerRichTextStyler.mapping(storage)
        let cursor = mapping.offsets[min(selection.location, mapping.offsets.count - 1)]
        guard let edit = compute(mapping.value, cursor) else { return false }
        func storageIndex(_ markdown: Int) -> Int { mapping.offsets.lastIndex(where: { $0 <= markdown }) ?? 0 }
        breakUndoCoalescing()
        applyingListEdit = true
        undoManager?.beginUndoGrouping()
        // Last to first, so earlier offsets hold.
        for piece in edit.pieces.reversed() {
            let start = storageIndex(piece.range.location)
            if richTextEnabled, start < storage.length, start + 1 < mapping.offsets.count, let atom = block(at: start), atom.isLineMarker,
               NSMaxRange(piece.range) <= mapping.offsets[start + 1] {
                let local = NSRange(location: piece.range.location - mapping.offsets[start], length: piece.range.length)
                replaceBlocks(NSRange(location: start, length: 1), with: (atom.source as NSString).replacingCharacters(in: local, with: piece.text))
            } else {
                let end = storageIndex(NSMaxRange(piece.range))
                replace(NSRange(location: start, length: max(0, end - start)), with: piece.text)
            }
        }
        undoManager?.endUndoGrouping()
        applyingListEdit = false
        setCaret(markdown: edit.cursorAfter)
        breakUndoCoalescing()
        return true
    }

    var codeFenceAtCaret: String? {
        guard richTextEnabled, let storage = textStorage else { return nil }
        var fence: String?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: min(selectedRange().location, storage.length))) { value, _, _ in
            guard let block = value as? ComposerBlockAttachment else { return }
            switch block.kind {
            case .codeHeader(let delimiter, _): fence = delimiter
            case .codeEnd: fence = nil
            default: break
            }
        }
        return fence
    }

    override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText(), blockBackspace() { scrollRangeToVisible(selectedRange()); return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if !hasMarkedText(), blockDeleteForward() { scrollRangeToVisible(selectedRange()); return }
        super.deleteForward(sender)
    }

    override func keyDown(with event: NSEvent) {
        keyTime = event.timestamp
        defer { keyTime = nil }
        if event.keyCode == 53, !hasMarkedText(), onHeldSendEscape?() == true { return }
        if let onMenuKey, !hasMarkedText() {
            let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
            let key: MenuKey? = switch event.keyCode {
            case 126 where flags.isEmpty: .up
            case 125 where flags.isEmpty: .down
            case 36 where flags.isEmpty, 76 where flags.isEmpty: .select
            case 48 where flags.isEmpty: .tab
            case 53: .escape
            default: nil
            }
            if let key, onMenuKey(key) { return }
        }
        // Page Up, Page Down, Home and End scroll the conversation once the prompt can't scroll that way, and
        // Home and End only from the prompt's first or last place (`getTimelinePageScrollKey`, #55127 at 6347).
        if let onTimelineScroll, !hasMarkedText(), event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty,
           let selector = Self.timelineScrollSelectors[event.keyCode], timelineTakesScroll(toStart: [116, 115].contains(event.keyCode), edge: [115, 119].contains(event.keyCode)),
           onTimelineScroll(selector) { return }
        // composerCommandKey.ts:240-282 at 4928: after the menu, a bare Tab takes the suggestion and Escape dismisses it.
        // Right arrow takes it too since 6316 (#49818).
        if let onSuggestionKey, !hasMarkedText(), string.isEmpty,
           ([48, 124].contains(event.keyCode) && event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty) || event.keyCode == 53,
           onSuggestionKey(event.keyCode != 53) { return }
        if event.keyCode == 48, codeFenceAtCaret != nil, !hasMarkedText(),
           event.modifierFlags.intersection([.option, .command, .control]).isEmpty {
            if event.modifierFlags.contains(.shift) {
                let text = string as NSString, caret = selectedRange().location
                let line = text.lineRange(for: NSRange(location: caret, length: 0))
                let prefix = text.substring(with: NSRange(location: line.location, length: caret - line.location))
                let count = prefix.hasPrefix("  ") ? 2 : prefix.hasPrefix(" ") || prefix.hasPrefix("\t") ? 1 : 0
                if count > 0 { replace(NSRange(location: line.location, length: count), with: "") }
            } else { insertText("  ", replacementRange: selectedRange()) }
            return
        }
        // Tab nests a list item and Shift+Tab lifts it back out (#17138, #27016, composerCommandKey.ts at 4928).
        if event.keyCode == 48, !hasMarkedText() {
            let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
            if flags.isEmpty, listEdit(ComposerListContinuation.indent) { return }
            if flags == .shift, listEdit(ComposerListContinuation.outdent) { return }
        }
        let returnKeys: Set<UInt16> = [36, 76]
        if returnKeys.contains(event.keyCode) {
            // A line break or a list split parses shown source first, so both halves keep their styles.
            if !hasMarkedText() { collapseShownSource() }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = ComposerLogic.Key(isReturn: true, shift: flags.contains(.shift), option: flags.contains(.option),
                                        mod: flags.contains(.command), control: flags.contains(.control),
                                        isRepeat: event.isARepeat, composing: hasMarkedText())
            let linePrefix = (expanded(NSRange(location: 0, length: selectedRange().location))).components(separatedBy: "\n").last ?? ""
            if richTextEnabled, !key.mod, !key.control, !key.composing, let storage = textStorage {
                let prior = selectedRange().location > 0 ? storage.attribute(.attachment, at: selectedRange().location - 1, effectiveRange: nil) as? ComposerBlockAttachment : nil
                var justClosed = false
                if let prior, case .codeEnd = prior.kind { justClosed = true }
                if let fence = codeFenceAtCaret, exitCodeBlock(fence: fence) { return }
                if codeFenceAtCaret == nil, !justClosed, convertCodeFenceOnEnter() { return }
                if codeFenceAtCaret != nil || justClosed {
                    let indent = justClosed ? "" : String(linePrefix.prefix { $0 == " " || $0 == "\t" })
                    insertText("\n" + indent, replacementRange: selectedRange()); return
                }
            }
            if onSubmitKey?(key) == true { return }
            // A list item splits or leaves its list, a quote or heading continues (Shift+Enter in T3).
            if !key.composing, blockReturn() { scrollRangeToVisible(selectedRange()); return }
            if !key.composing, listEdit(ComposerListContinuation.enter) { return }
        }
        let plainKey = event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty && !hasMarkedText()
        // ArrowLeft 123, ArrowRight 124: a styled edge is two caret stops (`stepCaretAcrossStyledEdge`).
        if plainKey, event.keyCode == 123 || event.keyCode == 124, stepCaretAcrossStyledEdge(event.keyCode == 123 ? -1 : 1) { return }
        // Backspace 51 at the start of a fence's code removes the fence (`unwrapCodeBlockAtStart`).
        if plainKey, event.keyCode == 51, unwrapCodeBlockAtStart() { return }
        // ArrowUp 126, ArrowDown 125, without modifiers or an IME composition (ChatComposer.tsx:4393-4400).
        if event.keyCode == 126 || event.keyCode == 125,
           event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty, !hasMarkedText(),
           onHistoryKey?(event.keyCode == 126) == true {
            return
        }
        super.keyDown(with: event)
    }

    // Cmd+Return never reaches keyDown when a menu item could claim it; route it here too.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.type == .keyDown, [36, 76].contains(event.keyCode),
           !event.modifierFlags.intersection([.command, .control]).isEmpty {
            keyDown(with: event)
            return true
        }
        if handleFormattingKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    func handleFormattingKey(_ event: NSEvent) -> Bool {
        if window?.firstResponder === self, richTextEnabled, event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
            let mark: ComposerRichText.Mark? = switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
            case ("b", .command): .bold
            case ("i", .command): .italic
            case ("e", .command): .code
            case ("s", [.command, .shift]): .strike
            default: nil
            }
            // Mod+B bolds selected text only; without a selection it toggles the sidebar
            // (composer-rich-text-doc.ts:157-169, AppSidebarLayout.tsx:149-157).
            if mark == .bold, selectedRange().length == 0 { return false }
            if let mark { toggleMark(mark); return true }
        }
        return false
    }

    func toggleMark(_ mark: ComposerRichText.Mark) {
        collapseShownSource()
        let range = selectedRange()
        guard let storage = textStorage else { return }
        if range.length == 0 {
            var marks = ComposerRichTextStyler.marks(typingAttributes[.composerMarks])
            if marks.contains(mark) { marks.removeAll { $0 == mark } } else { marks.append(mark) }
            typingAttributes = ComposerRichTextStyler.attributes(marks, base: baseAttributes)
            return
        }
        let old = storage.attributedSubstring(from: range)
        let updated = NSMutableAttributedString(attributedString: old)
        var remove = true
        old.enumerateAttribute(.composerMarks, in: NSRange(location: 0, length: old.length)) { value, _, _ in
            if !ComposerRichTextStyler.marks(value).contains(mark) { remove = false }
        }
        old.enumerateAttributes(in: NSRange(location: 0, length: old.length)) { attrs, sub, _ in
            guard attrs[.composerCodeBlock] == nil else { return }
            var marks = ComposerRichTextStyler.marks(attrs[.composerMarks]).filter { $0 != mark }
            if !remove { marks.append(mark) }
            // Unmarked text has no mark keys at all, so the old ones go first.
            for key in [NSAttributedString.Key.composerMarks, .strikethroughStyle, .backgroundColor] { updated.removeAttribute(key, range: sub) }
            updated.addAttributes(ComposerRichTextStyler.attributes(marks, base: baseAttributes), range: sub)
        }
        breakUndoCoalescing()
        isChipifying = true
        if shouldChangeText(in: range, replacementString: updated.string) {
            storage.replaceCharacters(in: range, with: updated)
            didChangeText()
        }
        isChipifying = false
        setSelectedRange(range)
        breakUndoCoalescing()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        if event.clickCount == 2, editCitation(near: index) { return }
        if let storage = textStorage, index < storage.length {
            if let chip = storage.attribute(.attachment, at: index, effectiveRange: nil) as? ComposerChipAttachment {
                placeChipAnchor(at: index)
                if onOpenChip?(chip.source) == true { return }
            }
            if let block = storage.attribute(.attachment, at: index, effectiveRange: nil) as? ComposerBlockAttachment,
               case .codeHeader(let fence, let info) = block.kind {
                guard let host = popupHost else { return }
                let picker = ComposerCodeLanguagePickerView(info: info)
                let popup = host.open(PickerPopupView(picker), trigger: self, placement: .dropdown, swallowsOutsideClick: true)
                picker.onPick = { [weak self, weak host, weak popup] language in
                    if let popup { host?.close(popup) }
                    guard let self, index < (self.textStorage?.length ?? 0),
                          self.textStorage?.attribute(.attachment, at: index, effectiveRange: nil) as? ComposerBlockAttachment === block else { return }
                    self.replace(NSRange(location: index, length: 1), with: fence + ComposerCodeLanguages.replacing(info, with: language))
                }
                window?.makeFirstResponder(picker.search)
                return
            }
        }
        if let storage = textStorage, index < storage.length,
           let block = storage.attribute(.attachment, at: index, effectiveRange: nil) as? ComposerBlockAttachment,
           case .task(let checked) = block.kind {
            replace(NSRange(location: index, length: 1), with: block.source.replacingOccurrences(of: checked ? "[x]" : "[ ]", with: checked ? "[ ]" : "[x]"))
            return
        }
        super.mouseDown(with: event)
    }

    /// An invisible view over the clicked chip, so a popover can open from the chip itself.
    let chipAnchor = NSView()

    func placeChipAnchor(at index: Int) {
        guard let rect = chipRect(at: index) else { return }
        if chipAnchor.superview !== self { addSubview(chipAnchor) }
        chipAnchor.frame = rect
    }

    /// The character's box in view coordinates. Never read `layoutManager` here: that switches the
    /// editor to TextKit 1 for good, which drops the chips' views and draws each chip as AppKit's
    /// default attachment cell, a blank page icon.
    func chipRect(at index: Int) -> NSRect? {
        guard let tlm = textLayoutManager, let content = tlm.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: index),
              let end = content.location(start, offsetBy: 1),
              let range = NSTextRange(location: start, end: end) else { return nil }
        var rect: NSRect?
        tlm.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            rect = rect.map { $0.union(frame) } ?? frame
            return true
        }
        return rect?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        onModifierChange?(!event.modifierFlags.intersection([.command, .control]).isEmpty)
    }

    override func resignFirstResponder() -> Bool {
        onModifierChange?(false)
        guard super.resignFirstResponder() else { return false }
        isFocused = false
        focusChanged()
        return true
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        isFocused = true
        focusChanged()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyObservers = []
        if window == nil { codeHighlightTask?.cancel() }
        if let window {
            highlightCodeBlocks()
            keyObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.focusChanged() }
                }
            }
            // The history holds the parsed text: undo and redo run on it, and the caret shows source again after.
            for name in [NSNotification.Name.NSUndoManagerWillUndoChange, NSNotification.Name.NSUndoManagerWillRedoChange] {
                keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                    let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
                    MainActor.assumeIsolated { if let self, let undo = self.undoManager, sender == ObjectIdentifier(undo) { self.collapseShownSource() } }
                })
            }
            for name in [NSNotification.Name.NSUndoManagerDidUndoChange, NSNotification.Name.NSUndoManagerDidRedoChange] {
                keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                    let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
                    // The manager still reports undoing while it posts this, so the caret's source shows on the next pass.
                    RunLoop.main.perform {
                        MainActor.assumeIsolated {
                            if let self, let undo = self.undoManager, sender == ObjectIdentifier(undo) { _ = self.normalizeMarkdownSource(typed: false) }
                        }
                    }
                })
            }
        }
        updateCaret(restart: true)
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? NSTextInsertionIndicator)?.displayMode = .hidden
    }

    // MARK: Markdown source (composer-markdown-source.ts at 4928, #30421)

    /// Source is shown somewhere in the text, so edits go through `beginSourceEdit`.
    private var sourceShown = false
    private var normalizingSource = false
    /// An edit made while source shows: the parsed text and selection before it. The history only ever holds
    /// parsed text, so the edit runs unrecorded and `endSourceEdit` records it as one parsed before and after.
    private var sourceEdit: (text: NSAttributedString, selection: NSRange)?
    /// The last recorded step is such an edit that typing may still extend, as text view typing coalesces.
    private var sourceUndoOpen = false

    /// Shows styled text the selection touches as Markdown and parses source it left (`normalizeMarkdownSource`).
    /// It records nothing: the history never sees shown source. True when it moved the selection.
    @discardableResult
    private func normalizeMarkdownSource(typed: Bool) -> Bool {
        guard richTextEnabled, !normalizingSource, !hasMarkedText(), window?.firstResponder === self,
              undoManager?.isUndoing != true, undoManager?.isRedoing != true, let storage = textStorage else { return false }
        let selection = selectedRange()
        // Styled runs never cross a line, so only the selection's lines are read.
        func lines(_ r: NSRange) -> NSRange {
            let from = lineStart(min(r.location, storage.length)), to = lineEnd(min(NSMaxRange(r), storage.length))
            return NSRange(location: from, length: min(storage.length, to) - from)
        }
        var styled = ComposerMarkdownSource.styledRanges(storage, within: lines(selection)).filter { ComposerMarkdownSource.touches(selection, $0) }
        guard sourceShown || !styled.isEmpty else { return false }
        let takesBefore = caretTakesMarksBefore
        normalizingSource = true
        defer { normalizingSource = false }
        let before = storage.length
        var start = selection.location, end = NSMaxRange(selection)
        storage.beginEditing()
        for region in ComposerMarkdownSource.regions(storage).reversed() {
            if ComposerMarkdownSource.touches(selection, region) {
                // Delimiters typed beside kept source join it.
                if let origin = storage.attribute(ComposerMarkdownSource.key, at: max(region.location, min(NSMaxRange(region) - 1, start)), effectiveRange: nil)
                    ?? storage.attribute(ComposerMarkdownSource.key, at: region.location, effectiveRange: nil) {
                    storage.enumerateAttribute(ComposerMarkdownSource.key, in: region) { value, sub, _ in
                        if value == nil { storage.addAttribute(ComposerMarkdownSource.key, value: origin, range: sub) }
                    }
                }
                continue
            }
            let dropped = ComposerMarkdownSource.collapse(region, in: storage, lineBase: lineBase(at: region.location))
            func map(_ p: Int) -> Int { p <= region.location ? p : p - dropped.filter { region.location + $0 < p }.count }
            start = map(start); end = map(end)
        }
        let mapped = NSRange(location: start, length: end - start)
        styled = ComposerMarkdownSource.styledRanges(storage, within: lines(mapped)).filter { ComposerMarkdownSource.touches(mapped, $0) }
        var insertions: [ComposerMarkdownSource.Insertion] = []
        for range in styled.reversed() {
            guard let source = ComposerMarkdownSource.source(of: range, in: storage) else { continue }
            insertions += ComposerMarkdownSource.reveal(range, source, in: storage)
        }
        let regions = ComposerMarkdownSource.regions(storage)
        for region in regions { ComposerMarkdownSource.restyle(region, in: storage, lineBase: lineBase(at: region.location)) }
        storage.endEditing()
        // Shown or hidden markers can rewrap a line and move the numbers and rails below it.
        if blockInfo.decorated { needsDisplay = true }
        sourceShown = !regions.isEmpty
        let empty = mapped.length == 0
        let inside = { (x: ComposerMarkdownSource.Insertion) in typed && empty && (x.closing ? takesBefore : !takesBefore) }
        let newStart = ComposerMarkdownSource.map(start, through: insertions, inside: inside)
        let newEnd = empty ? newStart : ComposerMarkdownSource.map(end, through: insertions, inside: { _ in false })
        let next = NSRange(location: newStart, length: newEnd - newStart)
        guard storage.length != before || next != selection else { return false }
        setSelectedRange(next)
        return true
    }

    /// Parses all shown source, as the history knows the text (`collapseShownMarkdownSource`), keeping the selection.
    private func collapseShownSource() {
        guard sourceShown, !normalizingSource, let storage = textStorage else { return }
        normalizingSource = true
        defer { normalizingSource = false }
        let parsed = parsedCopy(storage, selection: selectedRange())
        storage.setAttributedString(parsed.text)
        sourceShown = false
        setSelectedRange(parsed.selection)
    }

    /// The text with all shown source parsed, and `selection` mapped onto it.
    private func parsedCopy(_ storage: NSAttributedString, selection: NSRange) -> (text: NSAttributedString, selection: NSRange) {
        let copy = NSMutableAttributedString(attributedString: storage)
        var start = selection.location, end = NSMaxRange(selection)
        for region in ComposerMarkdownSource.regions(copy).reversed() {
            let dropped = ComposerMarkdownSource.collapse(region, in: copy, lineBase: lineBase(at: region.location))
            func map(_ p: Int) -> Int { p <= region.location ? p : p - dropped.filter { region.location + $0 < p }.count }
            start = map(start); end = map(end)
        }
        return (copy, NSRange(location: start, length: end - start))
    }

    /// An edit starts while source shows: the history stops recording until `endSourceEdit`.
    private func beginSourceEdit() -> Bool {
        guard sourceShown, sourceEdit == nil, !isChipifying, !normalizingSource, allowsUndo, let undoManager, let storage = textStorage,
              !undoManager.isUndoing, !undoManager.isRedoing else {
            if !isChipifying, !normalizingSource, sourceEdit == nil { sourceUndoOpen = false }
            return false
        }
        sourceEdit = parsedCopy(storage, selection: selectedRange())
        if lastEditKind == "other" { sourceUndoOpen = false }
        breakUndoCoalescing()
        undoManager.disableUndoRegistration()
        return true
    }

    /// Records the edit `beginSourceEdit` opened as one step between the parsed text before and after it.
    private func endSourceEdit() {
        guard let edit = sourceEdit, let storage = textStorage else { return }
        sourceEdit = nil
        undoManager?.enableUndoRegistration()
        let after = parsedCopy(storage, selection: selectedRange())
        guard !after.text.isEqual(to: edit.text) else { return }
        if !sourceUndoOpen { registerSourceUndo(to: edit) }
        sourceUndoOpen = lastEditKind != "other"
    }

    private func registerSourceUndo(to target: (text: NSAttributedString, selection: NSRange)) {
        undoManager?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                guard let storage = editor.textStorage else { return }
                let now = editor.parsedCopy(storage, selection: editor.selectedRange())
                editor.registerSourceUndo(to: now)
                storage.setAttributedString(target.text)
                editor.sourceShown = false
                editor.sourceUndoOpen = false
                editor.setSelectedRange(NSRange(location: min(target.selection.location, storage.length),
                                                length: min(target.selection.length, max(0, storage.length - target.selection.location))))
                editor.didChangeText()
            }
        }
    }

    // MARK: Caret and selection band

    private func focusChanged() { updateCaret(restart: true) }
    override var isEditable: Bool { didSet { if isEditable != oldValue { updateCaret(restart: true) } } }
    private func selectionMoved() { updateCaret(restart: true) }

    /// Shows Chromium's caret while the editor has focus in the key window and nothing is selected,
    /// and the selection bands while it has focus.
    private func updateCaret(restart: Bool) {
        caretUpdates += 1
        // AppKit turns its indicator back on as focus and selection change.
        for case let indicator as NSTextInsertionIndicator in subviews where indicator.displayMode != .hidden { indicator.displayMode = .hidden }
        let bands = window == nil ? [] : selectionBands()
        if !bands.isEmpty, selectionView.frame != bounds { selectionView.frame = bounds }
        selectionView.bands = bands
        guard isFocused, isEditable, window?.isKeyWindow == true, let rect = caretRect() else { caretView.hide(); return }
        caretView.show(rect, color: Themed.color(\.foreground).cgColor(in: self), restart: restart)
    }

    /// Chromium's caret box: 1px at the caret's x, from the font's ascent above the baseline to its
    /// descent below, both rounded to device pixels.
    func caretRect() -> NSRect? {
        let selection = selectedRange()
        guard selection.length == 0, !hasMarkedText(), let tlm = textLayoutManager, let content = tlm.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: selection.location) else { return nil }
        let font = typingAttributes[.font] as? NSFont ?? Self.font
        let options: NSTextLayoutManager.SegmentOptions = selectionAffinity == .upstream ? [.rangeNotRequired, .upstreamAffinity] : [.rangeNotRequired]
        var found: (frame: CGRect, baseline: CGFloat)?
        tlm.enumerateTextSegments(in: NSTextRange(location: location), type: .standard, options: options) { _, frame, baseline, _ in
            found = (frame, baseline)
            return false
        }
        let origin = textContainerOrigin
        let scale = window?.backingScaleFactor ?? 2
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        // An empty draft has no line: TextKit would put the first baseline one ascent down.
        let x = found.map { $0.frame.minX } ?? 0
        let baseline = found.map { $0.frame.minY + $0.baseline } ?? font.ascender
        let ascent = px(font.ascender), descent = px(-font.descender)
        return NSRect(x: px(origin.x + x), y: px(origin.y + baseline) - ascent, width: 1, height: ascent + descent)
    }

    /// `isCaretOnVisualEdge` (ComposerPromptEditorTiptap.tsx:1673-1705): an empty editor, or a
    /// collapsed caret on the first visual line (start) or the last (end), no newline between.
    func isCaretOnVisualEdge(start: Bool) -> Bool {
        let text = string as NSString
        if text.length == 0 { return true }
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let caret = sel.location
        let newline = start ? text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: caret))
                            : text.range(of: "\n", range: NSRange(location: caret, length: text.length - caret))
        if newline.location != NSNotFound { return false }
        guard let tlm = textLayoutManager, let storage = tlm.textContentManager,
              let location = storage.location(storage.documentRange.location, offsetBy: caret) else { return false }
        tlm.ensureLayout(for: storage.documentRange)
        // The caret's paragraph starts after the last newline before it (0 for the start edge).
        let paragraphStart = text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: caret)).location
        let offset = caret - (paragraphStart == NSNotFound ? 0 : paragraphStart + 1)
        guard let fragment = tlm.textLayoutFragment(for: location) ?? (caret == text.length
                ? tlm.textLayoutFragment(for: storage.location(location, offsetBy: -1) ?? location) : nil) else { return true }
        let lines = fragment.textLineFragments
        guard lines.count > 1 else { return true }
        // A caret on a soft wrap shows at the start of the next line.
        return start ? offset < NSMaxRange(lines[0].characterRange) : offset >= lines[lines.count - 1].characterRange.location
    }

    // MARK: Block decorations

    /// The CSS line box of a text line, in the content's coordinates (the editor's inset padding
    /// left out): TextKit's line top less how much lower CSS draws the glyphs.
    private func cssLineTop(_ fragment: NSTextLayoutFragment, _ line: NSTextLineFragment, top: CGFloat) -> CGFloat {
        lineTop + blockInfo.topShift + fragment.layoutFragmentFrame.minY + line.typographicBounds.minY - top
    }

    private func lastLine(_ tlm: NSTextLayoutManager) -> (fragment: NSTextLayoutFragment, line: NSTextLineFragment)? {
        var last: NSTextLayoutFragment?
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { last = $0; return true }
        guard let last, let line = last.textLineFragments.last else { return nil }
        return (last, line)
    }

    private func layoutLine(at index: Int, last: Bool) -> (fragment: NSTextLayoutFragment, line: NSTextLineFragment)? {
        guard let tlm = textLayoutManager, let content = tlm.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: index),
              let fragment = tlm.textLayoutFragment(for: location),
              let line = last ? fragment.textLineFragments.last : fragment.textLineFragments.first else { return nil }
        return (fragment, line)
    }

    /// Ordered markers in tabular figures (`ol > li::marker`).
    private static var markerFont: NSFont {
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if richTextEnabled, blockInfo.decorated { drawBlockDecorations(in: rect) }
    }

    /// Chromium paints a selected line's whole line box (22.75px for body text), where TextKit covers
    /// only the glyphs (17px). TextKit gives each selected line's horizontal extent; the band takes the
    /// line's CSS box, snapped to device pixels as Blink snaps it.
    func selectionBands() -> [NSRect] {
        let selection = selectedRange()
        guard isFocused, selection.length > 0, let tlm = textLayoutManager, let content = tlm.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: selection.location),
              let end = content.location(start, offsetBy: selection.length),
              let range = NSTextRange(location: start, end: end) else { return [] }
        let origin = textContainerOrigin, scale = window?.backingScaleFactor ?? 2
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        var bands: [NSRect] = []
        tlm.enumerateTextSegments(in: range, type: .selection, options: []) { _, frame, _, _ in
            var band = frame.offsetBy(dx: origin.x, dy: origin.y)
            if let top = cssBandTop(tlm, frame), top.box.height + 0.5 >= frame.height {
                band.origin.y = px(origin.y + top.y)
                band.size.height = px(origin.y + top.y + top.box.height) - band.origin.y
            }
            bands.append(band)
            return true
        }
        return bands
    }

    /// The CSS line box of the line holding a selection segment, in container coordinates: a heading's
    /// own box, else the body's. A line taller than its box (a code block's header) keeps TextKit's.
    private func cssBandTop(_ tlm: NSTextLayoutManager, _ segment: CGRect) -> (y: CGFloat, box: ComposerRichTextStyler.LineBox)? {
        guard let fragment = tlm.textLayoutFragment(for: CGPoint(x: segment.midX, y: segment.midY)),
              let content = tlm.textContentManager else { return nil }
        let frame = fragment.layoutFragmentFrame
        guard let line = fragment.textLineFragments.first(where: {
            segment.midY >= frame.minY + $0.typographicBounds.minY && segment.midY < frame.minY + $0.typographicBounds.maxY
        }) ?? fragment.textLineFragments.last else { return nil }
        var box = ComposerRichTextStyler.bodyBox
        let paragraph = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        if richTextEnabled, let b = block(at: paragraph), case .heading(let level) = b.kind { box = ComposerRichTextStyler.headingBox(level) }
        return (frame.minY + line.typographicBounds.minY - box.top, box)
    }

    /// The quote rail is the text color at 35% since 3669, `color-mix(in srgb, currentcolor 35%, transparent)`
    /// (index.css:1982-1990, 1df9c32943).
    private static let quoteRailColor = OKLab.mix(Themed.color(\.foreground), 0.35, .clear)

    /// What Chromium paints outside a line's text: an ordered item's `::marker`, which ends where
    /// the item's text starts and may overhang the list's padding, and a quote's 2px left border
    /// down all of its lines.
    private func drawBlockDecorations(in rect: NSRect) {
        guard let storage = textStorage else { return }
        let origin = textContainerOrigin, pad = origin.y - lineTop - blockInfo.topShift
        let body = ComposerRichTextStyler.bodyBox
        let all = NSRange(location: 0, length: storage.length)
        Self.quoteRailColor.setFill()
        storage.enumerateAttribute(.composerQuote, in: all) { value, range, _ in
            guard value != nil, let first = layoutLine(at: range.location, last: false),
                  let last = layoutLine(at: NSMaxRange(range) - 1, last: true) else { return }
            let top = pad + cssLineTop(first.fragment, first.line, top: body.top)
            let bottom = pad + cssLineTop(last.fragment, last.line, top: body.top) + body.height
            let rail = NSRect(x: origin.x, y: top, width: ComposerBlockLayout.quoteRail, height: bottom - top)
            if rail.intersects(rect) { rail.fill() }
        }
        storage.enumerateAttribute(.attachment, in: all) { value, range, _ in
            guard let block = value as? ComposerBlockAttachment, case .ordered = block.kind, let parts = block.listParts,
                  let line = layoutLine(at: range.location, last: false) else { return }
            let baseline = origin.y + line.fragment.layoutFragmentFrame.minY + line.line.typographicBounds.minY + line.line.glyphOrigin.y
            let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let marker = NSAttributedString(string: parts.marker + " ", attributes: [.font: Self.markerFont, .foregroundColor: Themed.color(\.foreground)])
            let width = marker.size().width
            let box = NSRect(x: origin.x + (style?.headIndent ?? ComposerBlockLayout.listPadding) - width, y: baseline, width: width, height: 0)
            if box.insetBy(dx: 0, dy: -20).intersects(rect) { marker.draw(with: box, options: []) }
        }
    }

    /// The laid-out text height (one line box when empty).
    var contentHeight: CGFloat {
        guard let tlm = textLayoutManager else { return Self.lineHeight }
        tlm.ensureLayout(for: tlm.documentRange)
        if richTextEnabled, blockInfo.structured, let last = lastLine(tlm) {
            // CSS: the last line box and the margin under it. TextKit lays the empty line after a
            // final newline out as the last line, already at its CSS place (the spacing after).
            let extra = last.line.characterRange.length == 0
            let box = extra ? ComposerRichTextStyler.bodyBox : blockInfo.lastBox
            let trailing = extra ? 0 : blockInfo.trailingGap.map { $0 + Self.lineHeight } ?? 0
            return cssLineTop(last.fragment, last.line, top: box.top) + box.height + trailing + blockInfo.bottom
        }
        var bottom: CGFloat = 0
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { f in
            bottom = max(bottom, f.layoutFragmentFrame.maxY)
            return true
        }
        // TextKit gives the last line no trailing line spacing, and an empty trailing line no fragment.
        let lines = max(1, (bottom / Self.lineHeight).rounded())
        let trailingEmpty = string.hasSuffix("\n") ? 1 : 0
        return (lines + CGFloat(trailingEmpty)) * Self.lineHeight
    }
}

extension ComposerEditor: NSTextLayoutManagerDelegate {
    nonisolated func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        GrayscaleTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

/// T3 draws the prompt with grayscale antialiasing (the composer sits on a composited
/// `backdrop-blur` layer, and T3's default `fontSmoothing` setting is `-webkit-font-smoothing:
/// antialiased`, appearanceFonts.ts:129-130). Core Text's smoothing (stem darkening) made typed text
/// visibly bolder than T3's, so the prompt draws without it, like the composer's own labels.
final class GrayscaleTextLayoutFragment: NSTextLayoutFragment {
    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setShouldSmoothFonts(false)
        super.draw(at: point, in: context)
        context.restoreGState()
    }
}
