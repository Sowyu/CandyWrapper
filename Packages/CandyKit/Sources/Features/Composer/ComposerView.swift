import AppKit
import DesignSystem
import T3Protocol

/// The composer box (ChatComposer.tsx, ComposerSurface.tsx): a 22px-radius glass surface with
/// the prompt editor, the footer's left control slots, the attach button and the primary action.
/// Spec: J-composer-visuals sections 2 to 5, behavior I-composer-flow section 7.
///
/// The app sets `runState`, `isBusy`, `placeholderInput` and the handlers; the pickers go into
/// `footerControls`. Height follows the text between 144 and 274 (`preferredHeight`), then the
/// editor scrolls; `onHeightChange` tells the parent to re-layout.
public final class ComposerView: DSView {
    public let contextWindowMeter = ThreadContextWindowMeterView()
    public var planFollowUp = false { didSet { if planFollowUp != oldValue { refresh(); needsLayout = true } } }
    /// Tokens a stale Claude session would re-read (`compactBeforeSendTokens`, ComposerPrimaryActions.tsx:53-58).
    /// While set, the Compact chip shows the count and a send compacts first unless the chip is off.
    public var compactBeforeSendTokens: Double? { didSet { if compactBeforeSendTokens != oldValue { refresh(); needsLayout = true } } }
    /// The chip is off: the next send keeps full history.
    public var keepFullHistory = false { didSet { if keepFullHistory != oldValue { refresh(); needsLayout = true } } }
    public var onToggleKeepFullHistory: (() -> Void)?
    private let planPill = MessageActionPill()
    /// The Implement split's chevron and its one item (ComposerPrimaryActions.tsx:233-258).
    private let implementMenu = MessageActionPill().menuTrigger()
    public var onImplementInNewThread: (() -> Void)?


    /// 3824 ComposerSurface.tsx:41: `rounded-2xl`.
    public static let radius: CGFloat = 16
    /// CandyWrapper's own themes retain their existing card corners.
    var cardRadius: CGFloat { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? DitherChrome.panelRadius : (modern ? Self.radius : 22) }
    /// Body `px-4 pt-4 pb-2`, footer `px-4 pb-4`, the 1px `p-px` of ComposerSurface.Main.
    static let inset: CGFloat = 1, pad: CGFloat = 16, footerHeight: CGFloat = 32
    /// `min-h-19.5` and `max-h-52` less the `p-1 -m-1` pair.
    static let editorMin: CGFloat = 70, editorMax: CGFloat = 200
    /// Dither: Capy's prompt bar, measured in Capy 2026-10-22. 28pt footer controls 9 from the bottom and right
    /// edges, the attach "+" at the left, one prompt line (79 tall) in a thread and 118 tall on the new-thread page.
    private var modern: Bool { ComposerDesign.uses3814(dark: effectiveAppearance.isDark) }
    var capy: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    static let capyEdge: CGFloat = 9, capyRow: CGFloat = 28, capyGap: CGFloat = 2, capyDraftEditorMin: CGFloat = 62
    private var editorMinimum: CGFloat { capy ? (isDraftRoute ? Self.capyDraftEditorMin : ceil(ComposerEditor.lineHeight)) : (modern ? 2 * ComposerEditor.lineHeight : Self.editorMin) }

    // MARK: Inputs

    /// The thread's runs as the primary action reads them.
    /// A draft (new thread) route: `draftThreadRoute` for the send keybindings.
    public var isDraftRoute = false { didSet { if isDraftRoute != oldValue { relayoutHeight() } } }
    /// The running turn takes no steer, so a send queues (`canSteer`): a compaction blocks it (#24138), or the provider
    /// session cannot steer at all (`threadCanSteer`, client-runtime threadWorkflows.ts at 5258, #40767).
    public var isCompacting = false { didSet { if isCompacting != oldValue { refresh() } } }
    public var runState = ComposerLogic.RunState() {
        didSet {
            guard runState != oldValue else { return }
            stopTracker.update(runState)
            scheduleStopTimer()
            refresh()
        }
    }
    private var stopTracker = ComposerLogic.StopTracker()
    private var stopTimer: DispatchWorkItem?

    /// Runs only while Stop waits or its click guard lasts, so an idle composer holds no timer.
    private func scheduleStopTimer() {
        stopTimer?.cancel()
        stopTimer = nil
        guard let delay = stopTracker.timer else { return }
        let phase = stopTracker.phase
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.stopTracker.phase == phase else { return }
            self.stopTracker.expired()
            self.scheduleStopTimer()
            self.refresh()
        }
        stopTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    /// A send or resume is in flight: the button shows a spinner and is disabled.
    public var isBusy = false { didSet { if isBusy != oldValue { refresh() } } }
    /// A send waits for pasted images to finish preparing (`isSendHeld`, ComposerPrimaryActions.tsx:406, 439 at 5258):
    /// the button shows busy and reads "Sending when ready".
    public var isSendHeld = false { didSet { if isSendHeld != oldValue { refresh() } } }
    /// Escape while a send is held cancels it; return true when it did.
    public var onHeldSendEscape: (() -> Bool)? { didSet { editor.onHeldSendEscape = onHeldSendEscape } }
    /// Sending is blocked (`sendDisabledReason`: loading, rewinding, worktree, clone, uploads); the reason is the tooltip.
    public var sendDisabledReason: String? { didSet { if sendDisabledReason != oldValue { refresh() } } }
    /// `isEnvironmentUnavailable`: the button is disabled with "Environment disconnected", but Enter still
    /// reaches `onSend`, which answers with T3's "Not connected" toast (ChatView.tsx:8797-8811).
    public var environmentUnavailable = false { didSet { if environmentUnavailable != oldValue { refresh() } } }
    /// The environment is connected and only a missing provider blocks sending.
    public var providerUnavailable = false { didSet { if providerUnavailable != oldValue { refresh() } } }
    public var placeholderInput = ComposerLogic.PlaceholderInput() { didSet { if placeholderInput != oldValue { refresh() } } }
    /// Sits over the chip last clicked, for popovers that open from it.
    public var chipAnchor: NSView { editor.chipAnchor }
    public var onOpenChip: ((String) -> Bool)? {
        get { editor.onOpenChip }
        set { editor.onOpenChip = newValue }
    }
    public var richTextEnabled: Bool {
        get { editor.richTextEnabled }
        set { editor.richTextEnabled = newValue }
    }
    public var sendShortcut = ComposerLogic.SendShortcut.enter
    /// The composer edits a queued message: the button is the check and a send saves the edit.
    public var editingQueued = false { didSet { if editingQueued != oldValue { refresh() } } }
    /// `followUpBehavior`: false queues follow-ups while a turn runs (T3's default), true steers.
    public var steerByDefault = false { didSet { refresh() } }
    /// Nightly and dev servers draw the stage art in the send button.
    public var stageArt = true { didSet { primary.stageArt = stageArt } }
    /// A context strip hangs under the composer: the outline leaves the seam between the strip's
    /// sides open, its bottom 2px from 22 to width - 22 (`contextSeamClasses`, ComposerSurface.tsx:51-53).
    public var joinsContextStrip = false { didSet { if joinsContextStrip != oldValue { needsLayout = true } } }

    /// A runtime request docked above (ChatComposer.tsx:6980, 7468, 7547-7553).
    public enum PendingState: Equatable, Sendable {
        case none
        /// The composer stays usable: a send declines the approvals and redirects the agent (a93b03c8a5).
        /// Only the drawer keeps the composer expanded (`showComposerTopDrawer`).
        case approval
        /// The footer gets `pt-2` and shows Stop (while a run can stop), Previous and the pill.
        case question(QuestionFooter)
    }

    /// The question footer (ComposerPrimaryActions.tsx:181-230).
    public struct QuestionFooter: Equatable, Sendable {
        public var label: String
        public var compactLabel: String
        public var enabled: Bool
        public var showsPrevious: Bool
        /// Submitting: Previous and the pill are disabled and the editor is read-only.
        public var responding: Bool
        /// Choice-only questions hide attach (`showComposerAttachAction`).
        public var showsAttach: Bool
        public init(label: String, compactLabel: String, enabled: Bool, showsPrevious: Bool, responding: Bool, showsAttach: Bool) {
            self.label = label; self.compactLabel = compactLabel; self.enabled = enabled
            self.showsPrevious = showsPrevious; self.responding = responding; self.showsAttach = showsAttach
        }
    }

    public var pending = PendingState.none { didSet { if pending != oldValue { refresh(); relayoutHeight(); needsLayout = true } } }

    /// The footer's left cluster (model, traits, access). Separators go between them.
    public var footerControls: [NSView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            separators.forEach { $0.removeFromSuperview() }
            separators = footerControls.dropFirst().map { _ in SeparatorView(.vertical) }
            separators.forEach(addSubview)
            footerControls.forEach(addSubview)
            needsLayout = true
        }
    }

    // MARK: Outputs

    /// Return or the button with content: the text (untrimmed) and how to deliver it. While
    /// `editingQueued`, the send saves the edit, and `.steer` then steers it in (#37507). `background` is the
    /// `background` submission intent: start the draft in the background, or send and open a new
    /// thread.
    public var onSend: ((_ text: String, _ mode: ComposerLogic.SendMode, _ background: Bool) -> Void)?
    /// `composer.sendAndNextThread`: send, then open the next thread. Nil sends normally.
    public var onSendAndNext: ((_ text: String, _ mode: ComposerLogic.SendMode) -> Void)?
    /// Sends the first queued message; false when there is none to send.
    public var onSteerNextQueued: (() -> Bool)?
    public var onStop: (() -> Void)?
    public var onResume: (() -> Void)?
    /// Every edit, for the per-thread draft.
    public var onTextChange: ((String) -> Void)?
    public var onHeightChange: (() -> Void)?
    /// A question is open: Return or the pill moves to the next question or submits.
    public var onQuestionAdvance: (() -> Void)?
    public var onQuestionPrevious: (() -> Void)?
    /// The attach button (`Attach files`); nil leaves it inert.
    public var onAttach: (() -> Void)?
    /// The attach button opens Files… and Folder… (ComposerAttachmentStrip.tsx:836-875 at 6316), so it says so.
    public var attachOffersFolder = false {
        didSet {
            guard attachOffersFolder != oldValue else { return }
            let text = attachOffersFolder ? "Attach files or a folder" : "Attach files"
            TooltipController.attach(to: attach, text: text)
            attach.setAccessibilityLabel(text)
        }
    }
    /// Files above the editor: a question's answer files, and draft files without a chip.
    public let fileList = ComposerFileListView()
    /// The draft's images above the files (`expandedComposerImages`).
    public let imageShelf = ComposerImageShelfView()
    /// The attachments of the queued message being edited, already uploaded, above the draft's own
    /// (`ComposerQueuedAttachmentRow`, ChatComposer.tsx:3896-3903 at 5258).
    public let queuedShelf = ComposerImageShelfView()
    public var queuedTiles: [ComposerImageShelfView.Tile] {
        get { queuedShelf.tiles }
        set {
            let before = shelfHeight
            queuedShelf.tiles = newValue
            queuedShelf.isHidden = newValue.isEmpty || replacement != nil
            if shelfHeight != before { needsLayout = true; onHeightChange?() }
        }
    }

    public func imagePreviewItem(_ item: ExpandedImagePreviewView.Item, for id: String) -> ExpandedImagePreviewView.Item {
        imageShelf.previewItem(item, for: id)
    }
    public var imageTiles: [ComposerImageShelfView.Tile] {
        get { imageShelf.tiles }
        set {
            let before = shelfHeight
            imageShelf.tiles = newValue
            imageShelf.isHidden = newValue.isEmpty
            if shelfHeight != before { needsLayout = true; onHeightChange?() }
        }
    }
    /// Draft attachments: a prompt with only attachments can still send (`hasSendableContent`).
    public var attachmentCount = 0 { didSet { if attachmentCount != oldValue { refresh() } } }
    /// Files dropped on the composer or pasted into it (images always, other files when the paste
    /// has no text). The app classifies and uploads them.
    public var onFiles: (([ComposerIncomingFile]) -> Void)?
    /// Pasted text and whether Cmd+Shift+V kept it inline; true when the app folded it into a file.
    public var onPasteText: ((String, Bool) -> Bool)? {
        get { editor.onPasteText }
        set { editor.onPasteText = newValue }
    }
    /// The selection's length in prompt characters, for the paste limit check.
    public func handleFormattingKey(_ event: NSEvent) -> Bool { editor.handleFormattingKey(event) }

    public var selectedPromptLength: Int { editor.expanded(editor.selectedRange()).utf16.count }
    /// Where pasted image data is written before it uploads.
    public var pasteDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("CandyWrapperPaste", isDirectory: true)
    private let fileDrop = ComposerFileDrop()
    /// `bg-accent/45 ring-1 ring-primary/70` while files hover over the composer.
    private let dropHighlight = CALayer()
    private var laidOutShelfHeight: CGFloat = 0
    private var queuedShelfHeight: CGFloat { queuedShelf.preferredHeight(width: max(0, bounds.width - 2 * (Self.inset + Self.pad))) }
    private var shelfHeight: CGFloat { queuedShelfHeight + imageShelf.preferredHeight(width: max(0, bounds.width - 2 * (Self.inset + Self.pad))) }
    public var fileRows: [ComposerFileRow] {
        get { fileList.rows }
        set {
            let before = fileList.preferredHeight
            fileList.rows = newValue
            fileList.isHidden = newValue.isEmpty
            if fileList.preferredHeight != before { needsLayout = true; onHeightChange?() }
        }
    }
    /// The open thread's timeline messages, read on ArrowUp or ArrowDown for prompt history.
    public var historyMessages: (() -> [PromptHistory.Message])?
    /// A recall put this message's prompt in the editor, so its mentions can come back with it (#31314).
    public var onHistoryRecall: ((String) -> Void)?
    /// `composerRunsDraftLocally` (composerDispatch.ts:59-74 at 4928, #32912): the draft is a command the client
    /// answers itself, so a running turn shows the plain send button instead of queue or steer.
    public var runsDraftLocally: ((String) -> Bool)?
    /// The active prompt-history recall (`promptHistoryPositionRef`).
    private var historyPosition: PromptHistory.Position?

    public var text: String {
        get { editor.expandedText }
        set { editor.setText(newValue) }
    }
    /// Shows a draft's text with that draft's own undo history (`ComposerEditor.showDraft`).
    public func showDraft(_ text: String, key: String?) { editor.showDraft(text, key: key) }
    /// The caret as a UTF-16 offset into `text`.
    public var expandedCaret: Int {
        get { editor.expandedCaret }
        set { editor.expandedCaret = newValue }
    }

    /// The open thread's title: the field reads "Message {title}", so focus landing there after a thread
    /// switch names the thread (ChatComposer.tsx:3742, 7f7daad985).
    public var threadTitle: String? {
        didSet { if threadTitle != oldValue { editor.setAccessibilityLabel(threadTitle.map { "Message \($0)" } ?? "Message") } }
    }

    /// Content that stands in for the editor and footer inside the same surface (`ProviderSubagentBar` on a
    /// provider-native subagent thread, ChatView.tsx:11559-11577, where `ChatComposer` is not mounted).
    public var replacement: NSView? {
        didSet {
            guard replacement !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let replacement { addSubview(replacement, positioned: .below, relativeTo: outline) }
            let replaced = replacement != nil
            for v in [scroll, placeholder, attach, primary] as [NSView] { v.isHidden = replaced }
            imageShelf.isHidden = replaced || imageShelf.tiles.isEmpty
            queuedShelf.isHidden = replaced || queuedShelf.tiles.isEmpty
            fileList.isHidden = replaced || fileList.rows.isEmpty
            refresh()
            needsLayout = true
            onHeightChange?()
        }
    }

    /// Composer box height for the current text: 144 to 274, +8 with a question.
    public var preferredHeight: CGFloat {
        // `py-2`, the files at their natural height, then the 32pt prompt row.
        if let replacement { return Self.inset * 2 + max(48, replacement.intrinsicContentSize.height) }
        switch pending {
        // Without the 32px send button the footer row is the 28px controls (`h-7`): 148 empty (reference 06).
        case .question: return Self.inset * 2 + Self.pad + shelfHeight + fileList.preferredHeight + editorHeight + 8 + 8 + 28 + (modern ? 8 : Self.pad)
        case .none, .approval:
            if capy { return Self.inset + Self.pad + shelfHeight + fileList.preferredHeight + editorHeight + Self.capyGap + Self.capyRow + Self.capyEdge }
            return Self.inset * 2 + Self.pad + shelfHeight + fileList.preferredHeight + editorHeight + 8 + Self.footerHeight + (modern ? 8 : Self.pad)
        }
    }

    /// `ComposerPrimaryActions` compact labels below a 780 form width when the footer holds wide actions.
    private var compactActions: Bool { bounds.width < ComposerFooterLayout.wideActionsCompactBreakpoint }
    /// `data-chat-composer-footer-compact`: the footer gap drops from 0 (`gap-2 sm:gap-0`) to `gap-1.5`.
    // ponytail: no plan follow-up, so only a question counts as wide actions; add it with plan mode
    private var compactFooter: Bool { ComposerFooterLayout.isCompact(width: bounds.width, hasWideActions: questionFooter != nil) }
    /// The chip shows beside the round send button (ComposerPrimaryActions.tsx:274-277, 355): not for
    /// Stop, Resume, a queued edit, the plan pills or a question.
    private var showsCompactPill: Bool {
        guard compactBeforeSendTokens != nil, questionFooter == nil, !planFollowUp, !editingQueued else { return false }
        return [.send, .queue, .steer, .busy].contains(primary.face)
    }
    /// The next send compacts first: Enter and the button read "Compact and send".
    public var compactsBeforeSend: Bool { compactBeforeSendTokens != nil && !keepFullHistory }
    private var questionFooter: QuestionFooter? {
        if case .question(let footer) = pending { return footer }
        return nil
    }

    // MARK: Views

    private let shadowLayer = CALayer()
    private let shadowMask = CAShapeLayer()
    let glass = DSView()
    /// A view, not a layer: `layer.render(in:)` ignores zPosition, and the outline must sit over the glass.
    private let outline = OutlineView()
    let editor = ComposerEditor()
    private let scroll = NSScrollView()
    let placeholder = TextBlockView()
    private let validation = LabelView()
    /// Attach files; Redesign's "+", which the app turns into a menu.
    public let attach = ButtonView(nil, icon: .paperclip, variant: .ghost, size: .iconSm)
    let primary = ComposerPrimaryButton()
    /// The dictation mic beside send (ChatComposer.tsx:2450-2480), shown while dictation can start here.
    public let dictation = ComposerDictationButton()
    /// The level meter or error floating centered above the composer (`dictationPill`, ChatComposer.tsx:2433-2447).
    public let dictationPill = ComposerDictationPill()
    public var showsDictation = false { didSet { if showsDictation != oldValue { needsLayout = true } } }
    let compactPill = ComposerCompactPill()
    /// Redesign with Settings > Redesign > Legacy > Compact and send button on: T3's first compact-before-send control
    /// (655dfbe8, ComposerPrimaryActions.tsx before 0647c481) instead of the chip, a "Compact and send" button with a
    /// menu to send with full history. Off, the default (the user, 2026-11-26), Redesign shows 5258's Compact toggle
    /// beside the round send button like the default themes (ComposerPrimaryActions.tsx:385-399, 503-556).
    private let compactSend = MessageActionPill()
    static var legacyCompactSend: Bool { legacyCompactSendOverride ?? ClientSettingsStore.shared.current.bool("redesignLegacyCompactSend") }
    /// Tests set the switch per task, so suites running side by side don't share it.
    @TaskLocal nonisolated static var legacyCompactSendOverride: Bool?
    private var legacyCompactObserver: Int?
    isolated deinit { legacyCompactObserver.map { ClientSettingsStore.shared.removeObserver($0) } }
    private let compactSendMenu = MessageActionPill().menuTrigger()
    let questionPill = MessageActionPill()
    /// "Previous" (`Button outline sm`), or the chevron (`outline icon-sm`) when compact.
    let previousFull = ButtonView("Previous", variant: .outline, size: .sm)
    let previousCompact = ButtonView(nil, icon: .chevronLeft, variant: .outline, size: .iconSm)
    /// The backdrop blur under the glass fill.
    private let blur = BackdropBlurView()
    private var separators: [SeparatorView] = []
    private var alternateHeld = false
    private var editorHeight = ComposerView.editorMin
    private var heightUpdateQueued = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = false
        // `shadow-composer`: 0 12px 28px -18px black/40%, light only, and only outside the box.
        shadowLayer.shadowColor = .black
        shadowLayer.shadowRadius = 14
        // The view is flipped, so its layers are too: +12 is 12px down. (-12 drew the shadow above
        // the box on screen; offscreen snapshots don't render shadows, so only the screen shows it.)
        shadowLayer.shadowOffset = CGSize(width: 0, height: 12)
        shadowLayer.mask = shadowMask
        shadowMask.fillRule = .evenOdd
        layer?.addSublayer(shadowLayer)

        // Glass: `card` / `surface-raised` at 80% over a 12px backdrop blur, saturate 1.14.
        blur.cornerRadius = cardRadius
        addSubview(blur)
        glass.layer?.cornerRadius = cardRadius
        glass.layer?.masksToBounds = true
        addSubview(glass)

        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        // No scrollbar at all, at the user's request: T3 would draw its thumb on `max-h-52 overflow-y-auto`
        // (ComposerPromptEditorTiptap.tsx:999). The wheel and the caret still scroll the clip view.
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.contentView.drawsBackground = false
        scroll.documentView = editor
        addSubview(scroll)
        // `text-placeholder/75`, leading-relaxed, wrapping in the full composer.
        placeholder.font = ComposerEditor.font
        placeholder.lineHeight = ComposerEditor.lineHeight
        updatePlaceholderContrast()
        addSubview(placeholder, positioned: .below, relativeTo: scroll)
        editor.setAccessibilityLabel("Message")
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        validation.font = DSFont.ui(12)
        validation.lineHeight = 16
        validation.color = Themed.color(\.destructive)
        validation.isHidden = true
        addSubview(validation)

        attach.iconColor = Themed.color(\.mutedForeground)
        attach.action = { [weak self] in self?.onAttach?() }
        fileList.isHidden = true
        addSubview(fileList)
        imageShelf.isHidden = true
        addSubview(imageShelf)
        queuedShelf.isHidden = true
        addSubview(queuedShelf)
        dropHighlight.cornerRadius = cardRadius
        dropHighlight.borderWidth = 1
        dropHighlight.isHidden = true
        dropHighlight.actions = ["hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glass.layer?.addSublayer(dropHighlight)
        fileDrop.onHighlight = { [weak self] on in self?.dropHighlight.isHidden = !on }
        fileDrop.onFiles = { [weak self] urls in self?.onFiles?(urls.map { ComposerIncomingFile(url: $0) }) }
        editor.fileDrop = fileDrop
        registerForDraggedTypes([.fileURL, .composerMention, .sidebarThreads, PullRequestDrag.type])
        editor.onPasteAttachments = { [weak self] pboard in
            guard let self, let onFiles = self.onFiles else { return false }
            let files = ComposerPasteboard.files(pboard, tempDir: self.pasteDirectory)
            let text = pboard.string(forType: .string) ?? ""
            // A pasted folder always becomes a reference (ChatComposer.tsx:5176-5192, `splitTransferredFiles`).
            let isFolder = { (f: ComposerIncomingFile) in (try? f.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            let plain = files.filter { !isFolder($0) }
            let described = plain.map { ($0.name, $0.mimeType) }
            let html: ComposerAttachmentRules.HTMLImageContent = text.isEmpty || plain.isEmpty ? .none : ComposerAttachmentRules.htmlImageContent(pboard.string(forType: .html) ?? "")
            guard plain.count < files.count
                    || ComposerAttachmentRules.shouldHandlePaste(files: described, plainText: text, htmlIsOnlyImage: html == .onlyImage) else {
                // The text pastes as text; a copied message's pictures attach beside it (ChatComposer.tsx:3051-3057 at 5258).
                let beside = ComposerAttachmentRules.imagesBesidePastedText(files: described, plainText: text, htmlImageContent: html)
                if !beside.isEmpty { onFiles(beside.map { plain[$0] }) }
                return false
            }
            onFiles(files)
            return true
        }
        TooltipController.attach(to: attach, text: "Attach files")
        attach.setAccessibilityLabel("Attach files")
        addSubview(attach)
        addSubview(planPill)
        planPill.isHidden = true
        planPill.action = { [weak self] in self?.send(.auto) }
        addSubview(implementMenu)
        implementMenu.isHidden = true
        implementMenu.half = .trailing
        implementMenu.setAccessibilityLabel("Implementation actions")
        implementMenu.action = { [weak self] in self?.showImplementMenu() }
        addSubview(contextWindowMeter)
        contextWindowMeter.isHidden = true
        primary.action = { [weak self] in self?.primaryPressed() }
        addSubview(primary)
        dictation.isHidden = true
        addSubview(dictation)
        dictationPill.isHidden = true
        addSubview(dictationPill)
        compactPill.isHidden = true
        compactPill.action = { [weak self] in self?.onToggleKeepFullHistory?() }
        addSubview(compactPill)
        compactSend.title = "Compact and send"
        compactSend.half = .leading
        compactSend.widePadding = true
        compactSendMenu.half = .trailing
        compactSendMenu.setAccessibilityLabel("Send options")
        compactSend.action = { [weak self] in self?.sendCompacting(true) }
        compactSendMenu.action = { [weak self] in self?.showCompactSendMenu() }
        for v in [compactSend, compactSendMenu] { v.isHidden = true; addSubview(v) }
        legacyCompactObserver = ClientSettingsStore.shared.observe { [weak self] keys in
            if keys.contains("redesignLegacyCompactSend") { self?.needsLayout = true }
        }
        questionPill.action = { [weak self] in self?.onQuestionAdvance?() }
        previousCompact.iconSize = 14
        previousCompact.setAccessibilityLabel("Previous question")
        TooltipController.redesign(previousCompact, "Previous question")
        for button in [previousFull, previousCompact] {
            button.smoothsFont = false
            button.action = { [weak self] in self?.onQuestionPrevious?() }
        }
        [questionPill, previousFull, previousCompact].forEach { $0.isHidden = true; addSubview($0) }

        // The outline sits over everything (Host::after).
        outline.layer?.cornerRadius = cardRadius
        outline.layer?.borderWidth = 1
        addSubview(outline)

        editor.onTextChange = { [weak self] in self?.textChanged() }
        editor.onSelectionChange = { [weak self] in self?.onCaretChange?(false) }
        editor.chipLook = chipLook
        editor.onSuggestionKey = { [weak self] accept in
            guard let self, suggestionOffered, let suggestion = promptSuggestion else { return false }
            // `applyPromptReplacement(0, 0, promptSuggestion)`: the text goes in as typed, so menus and chips follow.
            if accept { editor.insertText(suggestion, replacementRange: editor.selectedRange()) } else { onDismissSuggestion?() }
            return true
        }
        editor.onSubmitKey = { [weak self] key in self?.submitKey(key) ?? false }
        editor.onHistoryKey = { [weak self] backward in self?.navigateHistory(backward: backward) ?? false }
        editor.onModifierChange = { [weak self] held in
            guard let self, held != alternateHeld else { return }
            alternateHeld = held
            refresh()
        }
        refresh()
    }

    // MARK: Focus

    public func focus() {
        // Typing must stay in an open dialog (an SSH password prompt can open while a thread loads).
        guard !ModalHost.isPresented(in: window) else { return }
        window?.makeFirstResponder(editor)
    }
    public var isEditorFocused: Bool { window?.firstResponder === editor }
    /// An input method is composing in the editor: Escape and Return belong to it.
    public var editorHasMarkedText: Bool { editor.hasMarkedText() }
    /// The editor's text is still `expected`, with the caret alone at `caretAt`.
    public func isUnchanged(expected: String, caretAt: Int) -> Bool {
        let caret = editor.selectedRange()
        return editor.string == expected && caret.length == 0 && caret.location == caretAt
    }

    /// Replaces `range` of the editor's text, in the offsets the menus' triggers use, only while that text is still
    /// `expected` and the caret still sits at `caretAt` with nothing selected. False leaves the prompt alone.
    @discardableResult
    public func replace(_ range: NSRange, with text: String, expected: String, caretAt: Int) -> Bool {
        guard isUnchanged(expected: expected, caretAt: caretAt) else { return false }
        editor.replace(range, with: text)
        return true
    }
    /// `isCaretAtStart`: a collapsed selection at offset 0.
    public var isCaretAtStart: Bool { editor.selectedRange() == NSRange(location: 0, length: 0) }
    public override var acceptsFirstResponder: Bool { true }
    public override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(editor) ?? false }

    /// Clicks on padding focus the editor.
    public override func mouseDown(with event: NSEvent) {
        if editor.isEditable { focus() }
    }

    // MARK: State

    /// The prompt with chips as their source text.
    private var prompt: String { editor.expandedText }
    /// The editor's text with each chip as one U+FFFC: what menu triggers and their ranges read.
    var allowsSuggestionsAtCaret: Bool { editor.codeFenceAtCaret == nil }
    public var displayText: String { editor.string }

    /// `composerRequiresModifier` for the current draft: Return alone doesn't send.
    public var requiresSendModifier: Bool { ComposerLogic.requiresModifier(sendShortcut, prompt: prompt) }
    /// `hasSendableContent`: prose besides context links, or a context chip (ChatView.logic.ts:866-890).
    private var hasContent: Bool { hasSendableContent(prompt) }
    /// The prompt as the last refresh saw it is only whitespace, for the `composerEmpty` keybinding condition, so a
    /// shortcut never serializes the draft again.
    public private(set) var promptIsBlank = true

    private func hasSendableContent(_ text: String) -> Bool {
        !ComposerContext.stripReferences(text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !ComposerContext.referencedIds(text).isEmpty || attachmentCount > 0
    }

    /// The look of each chip; the default knows mentions and skills, and shows context links as
    /// unavailable. The app passes one that reads its skills and context records.
    public var chipLook: (ComposerInlineToken) -> ComposerChipLook = ComposerChipLook.basic {
        didSet { editor.chipLook = chipLook; editor.refreshChips() }
    }
    /// The provider's predicted next prompt (#28047 at 4928): it shows in place of the default placeholder with an
    /// outline `⇥ Tab` after it. Tab in the empty prompt takes it, Escape calls `onDismissSuggestion`.
    public var promptSuggestion: String? { didSet { if promptSuggestion != oldValue { refresh() } } }
    public var onDismissSuggestion: (() -> Void)?
    private var suggestionKbd: PromptSuggestionHintButton?
    private var suggestionOffered = false

    /// A click on the hint takes the suggestion only into an empty prompt, so a late click never prepends it to text
    /// typed since (`promptSuggestionToAccept`, usePromptSuggestion.ts:55-57 at 5258, #40841).
    func acceptSuggestionFromHint() {
        guard suggestionOffered, let suggestion = promptSuggestion, editor.string.isEmpty else { return }
        window?.makeFirstResponder(editor)
        editor.insertText(suggestion, replacementRange: editor.selectedRange())
    }

    /// `ml-2 inline-flex align-[1px]` after the placeholder's last word, or on the next line when it doesn't fit.
    private func layoutSuggestionKbd() {
        guard let kbd = suggestionKbd else { return }
        kbd.isHidden = !suggestionOffered || !editor.string.isEmpty || placeholder.isHidden
        guard !kbd.isHidden else { return }
        let size = kbd.intrinsicContentSize
        let length = (placeholder.text as NSString).length
        guard length > 0, let last = placeholder.runRects(NSRange(location: length - 1, length: 1), width: placeholder.bounds.width).last else { return }
        var x = last.rect.maxX + 8, y = last.rect.midY
        if x + size.width > placeholder.bounds.width, placeholder.maxLines != 1 { x = 0; y += placeholder.resolvedLineHeight }
        kbd.frame = NSRect(x: placeholder.frame.minX + min(x, max(0, placeholder.bounds.width - size.width)),
                           y: placeholder.frame.minY + y - size.height / 2 - 1, width: size.width, height: size.height)
    }

    /// Which `model:` references chip (#31207 at 4928): the server's models, read only when the prompt has one.
    public var knownModel: ((String, String) -> Bool)? {
        didSet { editor.knownModel = knownModel }
    }
    /// Rebuilds the chips after their data changed (skills, records, thread titles).
    public func refreshChips() { editor.refreshChips() }
    /// Copy: the records behind context ids and their environment; paste: records from the clipboard.
    public var recordsForCopy: (([String]) -> (records: [JSONValue], environmentId: String)?)? {
        get { editor.recordsForCopy }
        set { editor.recordsForCopy = newValue }
    }
    public var onPasteFragment: ((ComposerContextImport.Fragment) -> [String: String])? {
        get { editor.onPasteFragment }
        set { editor.onPasteFragment = newValue }
    }
    public var pastedThreadTitle: ((String, String) -> String?)? {
        get { editor.pastedThreadTitle }
        set { editor.pastedThreadTitle = newValue }
    }
    public var onTimelineScroll: ((Selector) -> Bool)? {
        get { editor.onTimelineScroll }
        set { editor.onTimelineScroll = newValue }
    }
    /// An edit (true) or a caret move alone (false); the menu controller follows the trigger.
    var onCaretChange: ((Bool) -> Void)?

    private var sendMode: ComposerLogic.SendMode {
        ComposerLogic.sendMode(running: runState.canInterrupt, alternate: alternateHeld, steerByDefault: steerByDefault, canSteer: !isCompacting)
    }

    /// `insertComposerText` refuses outside text while any question is open, or no
    /// project is chosen (ChatComposer.tsx:6149-6160).
    public var acceptsInsertion: Bool { !editorDisabled && placeholderInput.questionChoiceOnly == nil }
    /// A dropped file mention was refused: T3's "Unable to add to chat" toast (ChatComposer.tsx:6236-6243).
    public var onInsertRejected: (() -> Void)?

    /// Editor disabled for choice-only questions and a missing project (ChatComposer.tsx:6194-6200, a93b03c8a5).
    private var editorDisabled: Bool {
        placeholderInput.questionChoiceOnly == true || placeholderInput.projectRequired
            || questionFooter?.responding == true
    }

    /// Increase Contrast lifts the placeholder to full strength: it carries the composer's recovery guidance.
    @objc private func displayOptionsChanged(_ note: Notification) { updatePlaceholderContrast() }

    private func updatePlaceholderContrast() {
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        // Redesign's dark composer, where 75% of the placeholder nearly disappeared; in light 75% already reads.
        placeholder.color = Themed.color(\.placeholder, strong || modern || capy && effectiveAppearance.isDark ? 1 : 0.75)
    }

    /// `typed` is the prompt when the caller already serialized it: each read of `prompt` serializes the whole draft.
    func refresh(prompt typed: String? = nil) {
        defer { invalidateHeightIfNeeded() }
        let prompt = typed ?? self.prompt
        promptIsBlank = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasContent = hasSendableContent(prompt)
        // ChatComposer.tsx:7489-7490.
        let placeholderText = planFollowUp ? "Add feedback to refine the plan, or leave this blank to implement it"
            : ComposerLogic.placeholder(placeholderInput, modern: modern || capy, suggestion: promptSuggestion)
        let offersSuggestion = !planFollowUp && promptSuggestion != nil && placeholderText == promptSuggestion
        if offersSuggestion != suggestionOffered {
            suggestionOffered = offersSuggestion
            if offersSuggestion, suggestionKbd == nil {
                let kbd = PromptSuggestionHintButton()
                kbd.action = { [weak self] in self?.acceptSuggestionFromHint() }
                addSubview(kbd, positioned: .above, relativeTo: placeholder)
                suggestionKbd = kbd
            }
            layoutSuggestionKbd()
        }
        if placeholder.text != placeholderText {
            placeholder.text = placeholderText
            editor.setAccessibilityPlaceholderValue(placeholderText)
            needsLayout = true
        }
        let planTitle = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Implement" : "Refine"
        if planPill.title != planTitle {
            planPill.title = planTitle
            if planFollowUp { needsLayout = true }
        }
        planPill.isEnabled = !isBusy && sendDisabledReason == nil && !environmentUnavailable
        implementMenu.isEnabled = planPill.isEnabled
        if editor.isEditable == editorDisabled { editor.isEditable = !editorDisabled }
        if let footer = questionFooter {
            questionPill.title = compactActions ? footer.compactLabel : footer.label
            questionPill.compact = compactActions
            questionPill.isEnabled = footer.enabled
            previousFull.isEnabled = !footer.responding
            previousCompact.isEnabled = !footer.responding
        }
        // Project selection required dims the whole surface (`opacity-75`).
        alphaValue = placeholderInput.projectRequired ? 0.75 : 1
        // With a question open the round button is only Stop (`renderStopGenerationButton(true)`).
        let face = questionFooter != nil ? .stop
            : ComposerLogic.primaryAction(run: hasContent && runsDraftLocally?(prompt) == true ? ComposerLogic.RunState() : runState,
                                          hasContent: hasContent, busy: isBusy || isSendHeld, mode: sendMode, editingQueued: editingQueued,
                                          stopHeld: stopTracker.holdsStop)
        if primary.face != face { needsLayout = true }
        primary.face = face
        let validationMessage = ComposerLogic.lengthValidationMessage(prompt)
        let status = ComposerLogic.submitStatus(environmentUnavailable: environmentUnavailable, providerUnavailable: providerUnavailable,
                                                sendDisabledReason: sendDisabledReason, held: isSendHeld,
                                                busy: isBusy, editingQueued: editingQueued)
        let canSend = sendDisabledReason == nil && !environmentUnavailable
        switch face {
        case .stop:
            // Pending: `disabled:opacity-64` and "Stopping…" (ComposerPrimaryActions.tsx:155-186 at 4928).
            primary.isEnabled = !stopTracker.stopDisabled
            primary.tooltip = stopTracker.stopDisabled ? "Stopping…" : "Interrupt"
            primary.setAccessibilityLabel(stopTracker.stopDisabled ? "Stopping" : "Stop generation")
        case .resume:
            primary.isEnabled = canSend
            primary.tooltip = status ?? "Resume thread"
        case .busy:
            primary.isEnabled = false
            primary.tooltip = status ?? "Submitting message"
        case .update:
            primary.isEnabled = hasContent && canSend && validationMessage == nil
            primary.tooltip = status ?? "Update queued message"
        case .send, .queue, .steer:
            primary.isEnabled = hasContent && canSend && validationMessage == nil
            if let status {
                primary.tooltip = status
            } else if compactsBeforeSend, let tokens = compactBeforeSendTokens {
                primary.tooltip = "Summarize \(ThreadContextWindowUsage.tokens(tokens)) tokens of history, then send"
                primary.setAccessibilityLabel("Compact and send")
            } else if face == .send {
                primary.tooltip = "Submit message"
            } else {
                // ComposerPrimaryActions.tsx:306, with `alternateShortcutLabel` from ChatComposer.tsx:6288-6301.
                let action = steerByDefault ? "steer" : "queue", other = steerByDefault ? "queue" : "steer"
                let context = KeybindingContext(["composerFocus": true, "draftThreadRoute": isDraftRoute, "turnRunning": true,
                                                 "composerRequiresModifier": ComposerLogic.requiresModifier(sendShortcut, prompt: prompt)])
                let chord = ActiveKeymap.label(for: "composer.sendAlternate", context: context).map { " or \($0)" } ?? ""
                // Without a steer the tooltip is the label (ComposerPrimaryActions.tsx:431-437 at 5258).
                primary.tooltip = isCompacting ? "Queue message" : "Click to \(action), ⌘-click\(chord) to \(other)"
                // The label is `submitLabel`, not the click hint (ComposerPrimaryActions.tsx:280-289, 328).
                primary.setAccessibilityLabel(face == .queue ? "Queue message" : "Steer message")
            }
        }
        // Typing and send blockers refresh without a layout when the editor keeps its height.
        // Both halves must follow the send button immediately (T3 3669 ComposerPrimaryActions.tsx:320-326).
        compactSend.isEnabled = primary.isEnabled
        compactSendMenu.isEnabled = primary.isEnabled
        if let tokens = compactBeforeSendTokens {
            let compactDisabledReason = status ?? validationMessage ?? (!hasContent ? "Write a message or attach a file to send" : nil)
            compactSend.tooltip = compactDisabledReason
                ?? "Summarize \(ThreadContextWindowUsage.tokens(tokens)) tokens of history, then send"
            compactSendMenu.tooltip = compactDisabledReason ?? "Send options"
            compactPill.tokens = ThreadContextWindowUsage.tokens(tokens)
            compactPill.keepFullHistory = keepFullHistory
        }
        if validation.text != (validationMessage ?? "") || validation.isHidden != (validationMessage == nil) {
            validation.text = validationMessage ?? ""
            validation.isHidden = validationMessage == nil
            needsLayout = true
            relayoutHeight()
        }
    }

    /// Sets only what changed: the text view redraws on every inset or size assignment, and the
    /// composer lays out on each streamed update.
    private func setEditorGeometry(minSize: NSSize, width: CGFloat) {
        let inset = NSSize(width: 4, height: 4 + editor.lineTop)
        if editor.textContainerInset != inset { editor.textContainerInset = inset }
        if editor.minSize != minSize { editor.minSize = minSize }
        if editor.frame.size.width != width { editor.frame.size.width = width }
    }

    /// Inserts prompt text at the caret, with a space before it unless the caret follows whitespace
    /// (`insertComposerText(..., { ensureLeadingBoundary: true })`). Its tokens become chips.
    public func insertAtCaret(_ text: String) {
        let range = editor.selectedRange()
        let ns = editor.string as NSString
        var insert = text
        if range.location > 0, range.location <= ns.length,
           let scalar = Unicode.Scalar(ns.character(at: range.location - 1)), !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            insert = " " + insert
        }
        editor.insertText(insert, replacementRange: range)
    }

    /// A paste point held for content that arrives later, like a pasted image still preparing
    /// (`composerAttachmentInsertion.ts` at 4928, #35528 and #37010).
    @MainActor public final class InsertionMark {
        fileprivate var location: Int
        fileprivate var prefix: String
        fileprivate let order: Int
        /// The selection when the mark was made, which a transcript replaces if it is still there.
        fileprivate var selection = NSRange(location: 0, length: 0)
        fileprivate var selected = ""
        fileprivate var selectionLength: Int { selection.length }
        fileprivate init(location: Int, prefix: String, order: Int) { self.location = location; self.prefix = prefix; self.order = order }
    }
    private var insertionMarks: [InsertionMark] = []
    private var nextInsertionOrder = 0

    /// Holds the caret's place for a later `insert(_:at:)`.
    public func markInsertionPoint() -> InsertionMark {
        let location = editor.selectedRange().location
        let mark = InsertionMark(location: location, prefix: (editor.string as NSString).substring(to: location), order: nextInsertionOrder)
        mark.selection = editor.selectedRange()
        mark.selected = (editor.string as NSString).substring(with: mark.selection)
        nextInsertionOrder += 1
        insertionMarks.append(mark)
        return mark
    }

    public func dropInsertionMark(_ mark: InsertionMark) { insertionMarks.removeAll { $0 === mark } }

    /// Inserts at the held point, before text typed there since and after an earlier paste's content
    /// at the same point; the caret stays where the user left it. If the text before the point changed,
    /// the content goes at the caret instead.
    public func insert(_ text: String, at mark: InsertionMark) {
        dropInsertionMark(mark)
        let ns = editor.string as NSString
        guard mark.location <= ns.length, ns.substring(to: mark.location) == mark.prefix else { return insertAtCaret(text) }
        var insert = text
        if mark.location > 0, let scalar = Unicode.Scalar(ns.character(at: mark.location - 1)),
           !CharacterSet.whitespacesAndNewlines.contains(scalar) { insert = " " + insert }
        let caret = editor.selectedRange(), before = ns.length // `ns` is the live storage string
        editor.insertText(insert, replacementRange: NSRange(location: mark.location, length: 0))
        let added = (editor.string as NSString).length - before
        editor.setSelectedRange(NSRange(location: caret.location >= mark.location ? caret.location + added : caret.location, length: caret.length))
        let next = editor.string as NSString
        for other in insertionMarks where other.location > mark.location || (other.location == mark.location && other.order > mark.order) {
            other.location = min(next.length, other.location + added)
            other.prefix = next.substring(to: other.location)
        }
    }

    /// Centered 8pt above the composer (`absolute inset-x-0 bottom-full mb-2`), outside its bounds.
    private func layoutDictationPill() {
        dictationPill.isHidden = dictationPill.content == nil
        dictationPill.redesign = capy
        guard !dictationPill.isHidden else { return }
        let size = dictationPill.intrinsicContentSize
        let width = min(size.width, bounds.width)
        dictationPill.frame = NSRect(x: (bounds.width - width) / 2, y: -8 - size.height, width: width, height: size.height)
    }

    /// Shows the level meter or an error over the composer, or nothing.
    public func setDictationPill(_ content: ComposerDictationPill.Content?) {
        dictationPill.content = content
        layoutDictationPill()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        if !dictationPill.isHidden, let hit = dictationPill.hitTest(point) { return hit }
        return super.hitTest(point)
    }

    /// Inserts a transcript where the caret was when recording started (`resolveTranscriptCommit`): the words typed
    /// meanwhile stay, and a space separates the transcript from the words beside it. False when it was only silence.
    public func insertTranscript(_ transcript: String, at mark: InsertionMark, locale: String = "auto") -> Bool {
        dropInsertionMark(mark)
        let ns = editor.string as NSString
        let unchanged = mark.location <= ns.length && ns.substring(to: mark.location) == mark.prefix
        let selection = unchanged && mark.selectionLength > 0 && NSMaxRange(mark.selection) <= ns.length
            && ns.substring(with: mark.selection) == mark.selected ? mark.selection
            : NSRange(location: unchanged ? mark.location : editor.selectedRange().location, length: 0)
        guard let result = Speech.commit(text: editor.string, selection: selection, transcript: transcript, locale: locale) else { return false }
        let inserted = ((result.text as NSString).length - ns.length) + selection.length
        let insertion = (result.text as NSString).substring(with: NSRange(location: selection.location, length: inserted))
        editor.insertText(insertion, replacementRange: selection)
        editor.setSelectedRange(NSRange(location: result.caret, length: 0))
        return true
    }

    /// The composer's target changed (thread, draft, queued edit): a recall from the old one is not active here.
    public func resetPromptHistory() { historyPosition = nil }

    /// `navigatePromptHistory` (ChatComposer.tsx:4393-4436).
    private func navigateHistory(backward: Bool) -> Bool {
        if questionFooter != nil { return false }
        if historyPosition == nil, !editor.string.isEmpty { return false }
        guard editor.isCaretOnVisualEdge(start: backward), let messages = historyMessages?() else { return false }
        guard let step = PromptHistory.step(backward ? .backward : .forward, entries: PromptHistory.entries(messages),
                                            position: historyPosition, currentPrompt: prompt) else { return false }
        historyPosition = step.position
        if let id = step.position?.entryId { onHistoryRecall?(id) }
        editor.setText(step.prompt)
        editor.scrollRangeToVisible(editor.selectedRange())
        return true
    }

    private func textChanged() {
        // Any edit ends browsing, even one later undone by hand.
        let prompt = self.prompt
        if historyPosition?.recalled != prompt { historyPosition = nil }
        placeholder.isHidden = !editor.string.isEmpty
        layoutSuggestionKbd()
        refresh(prompt: prompt)
        relayoutHeight()
        onTextChange?(prompt)
        onCaretChange?(true)
    }

    /// The placeholder shares the editor's grid cell (`grid grid-cols-[minmax(0,1fr)]`, `col-start-1 row-start-1`,
    /// ComposerPromptEditorTiptap.tsx:1924-1980 at 5258, #40654), so a wrapped suggestion makes the box taller instead
    /// of running into the toolbar. Capy keeps its placeholder on one line.
    private var placeholderHeight: CGFloat {
        guard !capy, editor.string.isEmpty, !placeholder.text.isEmpty else { return 0 }
        let width = bounds.width - 2 * (Self.inset + Self.pad)
        return width > 0 ? ceil(placeholder.height(forWidth: width)) : 0
    }

    private func relayoutHeight() {
        let minimum = max(editorMinimum, placeholderHeight)
        let height = min(Self.editorMax, max(minimum, editor.contentHeight))
        // Most keystrokes keep the height; the text view grows itself, so only a new height
        // needs the composer (and its footer measuring) laid out again.
        guard height != editorHeight else { return }
        editorHeight = height
        needsLayout = true
        onHeightChange?()
    }

    /// Chrome can expand the composer without changing the editor's line count.
    private func invalidateHeightIfNeeded() {
        guard bounds.height != preferredHeight else { return }
        needsLayout = true
        onHeightChange?()
    }

    /// A menu or the timeline's overflow can change while the parent is laying out. Ask again
    /// after that pass, when AppKit will keep the parent's invalidation.
    private func reconcileLayoutHeight() {
        guard bounds.height != preferredHeight, !heightUpdateQueued, onHeightChange != nil else { return }
        heightUpdateQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            heightUpdateQueued = false
            invalidateHeightIfNeeded()
        }
    }

    // MARK: Actions

    private func submitKey(_ key: ComposerLogic.Key) -> Bool {
        guard let intent = ComposerLogic.submitIntent(key, prompt: prompt, mode: sendShortcut, turnRunning: runState.canInterrupt,
                                                      isDraft: isDraftRoute, keymap: ActiveKeymap.keymap) else {
            return false
        }
        // An open question: the send key answers it (`submissionTarget: "pending-user-input"`, no length check).
        if questionFooter != nil {
            // T3 moves past an unanswered middle question on Return; only the pill stays disabled.
            onQuestionAdvance?()
            return true
        }
        // An empty draft has nothing to send; Enter does what Resume does (ChatComposer.tsx:2221-2227 at 4928, #27079).
        if primary.face == .resume {
            if !isBusy, !environmentUnavailable, sendDisabledReason == nil, !stopTracker.swallowsClick { onResume?() }
            return true
        }
        var mode = ComposerLogic.sendMode(running: runState.canInterrupt, alternate: intent == .alternate, steerByDefault: steerByDefault, canSteer: !isCompacting)
        if editingQueued { mode = queuedEditMode(alternate: intent == .alternate) }
        // Steering or send-and-next from an empty composer sends the first queued message instead (#45418): send-and-next
        // shares Mod+Shift+Enter with the queue key when sending needs a modifier (ChatComposer.tsx:2913-2930 at 6316).
        let steersQueue = intent == .next && ComposerLogic.requiresModifier(sendShortcut, prompt: prompt) || intent == .alternate && mode == .steer
        if steersQueue, !editingQueued, !isBusy, !hasContent, onSteerNextQueued?() == true { return true }
        if intent == .next, let onSendAndNext {
            guard !isBusy, sendDisabledReason == nil, !editorDisabled, hasContent || planFollowUp,
                  ComposerLogic.lengthValidationMessage(prompt) == nil else { return true }
            onSendAndNext(prompt, mode)
            return true
        }
        send(mode, background: intent == .background)
        // A send key never inserts a newline, even when nothing was sent.
        return true
    }

    /// `requestStop`: a keyboard stop runs the Stop button's own path, so it shows the same stopping state (#57268).
    /// False when the button is not Stop, and the caller stops by itself.
    public func requestStop() -> Bool {
        guard primary.face == .stop else { return false }
        if !stopTracker.stopDisabled { primaryPressed() }
        return true
    }

    private func primaryPressed() {
        // Right after Stop lands, a repeated click must not resume or send (ComposerPrimaryActions.tsx:441-447 at 4928).
        if stopTracker.swallowsClick, primary.face != .stop { return }
        switch primary.face {
        case .stop:
            guard !stopTracker.stopDisabled else { return }
            stopTracker.requested()
            scheduleStopTimer()
            onStop?()
            refresh()
        case .resume: onResume?()
        case .busy: break
        case .update:
            send(queuedEditMode(alternate: NSApp.currentEvent.map { !$0.modifierFlags.intersection([.command, .control]).isEmpty } ?? false))
        case .send, .queue, .steer:
            let held = NSApp.currentEvent.map { !$0.modifierFlags.intersection([.command, .control]).isEmpty } ?? false
            send(ComposerLogic.sendMode(running: runState.canInterrupt, alternate: held, steerByDefault: steerByDefault, canSteer: !isCompacting))
        }
    }

    /// Selects compaction on or off before sending, as the Compact chip does.
    private func sendCompacting(_ compacting: Bool) {
        if keepFullHistory == compacting { onToggleKeepFullHistory?() }
        submit()
    }

    private func showCompactSendMenu() {
        let tokens = compactBeforeSendTokens.map(ThreadContextWindowUsage.tokens) ?? ""
        let item = MenuItem("Send with full history (\(tokens) tokens)", disabled: !compactSend.isEnabled) { [weak self] in self?.sendCompacting(false) }
        MenuPopupView.show([item], from: compactSendMenu, placement: PopupPlacement(side: .top, align: .end, sideOffset: 4, fallbackAxisSide: .none))
    }

    private func showImplementMenu() {
        let item = MenuItem("Implement in a new thread", disabled: !planPill.isEnabled) { [weak self] in self?.onImplementInNewThread?() }
        let menu = MenuPopupView.show([item], from: implementMenu, placement: PopupPlacement(side: .top, align: .end, sideOffset: 4, fallbackAxisSide: .none))
        // A click keeps the prompt focused through the menu (`preventDefault` on mousedown,
        // ComposerPrimaryActions.tsx:242-244, T3 232e930cd2); a keyboard open leaves focus on the trigger.
        guard let type = NSApp.currentEvent?.type, type == .leftMouseDown || type == .leftMouseUp else { return }
        menu?.hostPopup?.onClose = { [weak self] in
            guard let self, window?.firstResponder === implementMenu else { return }
            window?.makeFirstResponder(editor)
        }
    }

    /// Sends the prompt as the primary button would without a modifier (`submitCitationAndSend`, ChatComposer.tsx:4305-4314).
    public func submit() { send(ComposerLogic.sendMode(running: runState.canInterrupt, alternate: false, steerByDefault: steerByDefault, canSteer: !isCompacting)) }

    /// `.steer` saves the edited queued message and then steers it in; `.queue` only saves it.
    private func queuedEditMode(alternate: Bool) -> ComposerLogic.SendMode {
        ComposerLogic.queuedEditSteers(running: runState.canInterrupt, alternate: alternate, steerByDefault: steerByDefault, canSteer: !isCompacting)
            ? .steer : .queue
    }

    private func send(_ mode: ComposerLogic.SendMode, background: Bool = false) {
        guard !isBusy, sendDisabledReason == nil, !editorDisabled, hasContent || planFollowUp,
              ComposerLogic.lengthValidationMessage(prompt) == nil else { return }
        onSend?(prompt, mode, background)
    }

    // MARK: Drops on the padding

    /// Sidebar threads dropped on the composer (`THREAD_CONTEXT_DROP_EVENT`): true when they were taken.
    public var onPullRequestDropped: ((PullRequestReference) -> Bool)?
    public var onThreadsDropped: (([ThreadId]) -> Bool)?

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if PullRequestDrag.read(sender.draggingPasteboard) != nil { return .copy }
        if Self.mention(in: sender) != nil { return .copy }
        // `in-data-[thread-context-over]:bg-accent/45 ring-1 ring-primary/70`, the file drop's highlight.
        if onThreadsDropped != nil, SidebarThreadDrag.threads(sender.draggingPasteboard) != nil {
            dropHighlight.isHidden = false
            return .copy
        }
        return ComposerFileDrop.hasFiles(sender) && onFiles != nil ? fileDrop.entered(sender) : []
    }
    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    public override func draggingExited(_ sender: (any NSDraggingInfo)?) { fileDrop.exited() }
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let pr = PullRequestDrag.read(sender.draggingPasteboard) { return onPullRequestDropped?(pr) ?? false }
        if let mention = Self.mention(in: sender) {
            if insertMentionAtEnd(mention) { return true }
            onInsertRejected?()
            return false
        }
        if let threads = SidebarThreadDrag.threads(sender.draggingPasteboard), let onThreadsDropped {
            dropHighlight.isHidden = true
            return onThreadsDropped(threads)
        }
        return ComposerFileDrop.hasFiles(sender) && onFiles != nil ? fileDrop.perform(sender) : false
    }

    /// A file tree row's mention (`COMPOSER_MENTION_DRAG_TYPE`, composerMentionDrag.ts).
    static func mention(in sender: any NSDraggingInfo) -> String? {
        sender.draggingPasteboard.string(forType: .composerMention).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `insertMentionAtEnd("<mention> ")`: appended with a leading boundary, caret after it.
    @discardableResult
    public func insertMentionAtEnd(_ mention: String) -> Bool {
        guard acceptsInsertion else { return false }
        let end = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: end, length: 0))
        insertAtCaret(mention + " ")
        window?.makeFirstResponder(editor)
        return true
    }

    /// Type-to-focus (`insertTextAtEnd`, ChatComposer.tsx at 6360): a key nothing else took lands after the prompt's
    /// last character and the editor takes focus.
    public func typeAtEnd(_ event: NSEvent) -> Bool {
        guard acceptsInsertion, !ModalHost.isPresented(in: window) else { return false }
        caretToEnd()
        editor.keyDown(with: event)
        return true
    }

    /// Paste-to-focus (`pasteTextAtEnd`): the composer's own paste, as text when `asText`, at the prompt's end.
    public func pasteAtEnd(asText: Bool) -> Bool {
        guard acceptsInsertion, !ModalHost.isPresented(in: window) else { return false }
        caretToEnd()
        if asText { editor.pasteAsPlainText(nil) } else { editor.paste(nil) }
        return true
    }

    private func caretToEnd() {
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
    }

    // MARK: Drawing and layout

    public override func updateLayer() {
        let dark = effectiveAppearance.isDark
        CATransaction.begin(); CATransaction.setDisableActions(true)
        updatePlaceholderContrast()
        blur.cornerRadius = cardRadius
        glass.layer?.cornerRadius = cardRadius
        dropHighlight.cornerRadius = cardRadius
        outline.layer?.cornerRadius = cardRadius
        glass.layer?.backgroundColor = ThemeRuntime.isDither(dark: dark)
            ? RedesignTokens.Surface.fill(in: self)
            : Themed.color(light: \.card, 0.8, dark: \.surfaceRaised, 0.8).cgColor(in: self)
        outline.layer?.borderColor = ThemeRuntime.isDither(dark: dark) ? DitherChrome.rim(dark: dark).cgColor
            : (dark ? Themed.white(0.05) : Themed.black(0.08)).cgColor
        dropHighlight.backgroundColor = Themed.color(\.accent, 0.45).cgColor(in: self)
        dropHighlight.borderColor = Themed.color(\.primary, 0.7).cgColor(in: self)
        if capy {
            // Redesign: the resting shadow every surface on the picture shares.
            let shadow = RedesignTokens.Shadow.resting
            shadowLayer.shadowOpacity = shadow.opacity(dark: dark)
            shadowLayer.shadowRadius = shadow.radius
            shadowLayer.shadowOffset = CGSize(width: 0, height: shadow.y)
        } else {
            shadowLayer.shadowOpacity = dark ? 0 : 0.05
            shadowLayer.shadowRadius = 1
            shadowLayer.shadowOffset = CGSize(width: 0, height: 1)
        }
        CATransaction.commit()
    }

    public override func layout() {
        super.layout()
        // A theme or appearance change moves the editor's minimum.
        relayoutHeight()
        defer { reconcileLayoutHeight() }
        let w = bounds.width, h = bounds.height
        let box = CGRect(x: 0, y: 0, width: w, height: h)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shadowLayer.frame = box
        // Spread -18: the shadow shape is the box inset by 18.
        let spread: CGFloat = modern || capy ? 0 : 18
        let shadowBox = box.insetBy(dx: spread, dy: spread), shadowRadius = max(0, cardRadius - spread)
        shadowLayer.shadowPath = capy ? SmoothCorners.path(shadowBox, shadowRadius, flipped: false)
            : CGPath(roundedRect: shadowBox, cornerWidth: shadowRadius, cornerHeight: shadowRadius, transform: nil)
        let maskPath = CGMutablePath()
        maskPath.addRect(box.insetBy(dx: -60, dy: -60))
        if capy { maskPath.addPath(SmoothCorners.path(box, cardRadius, flipped: false)) }
        else { maskPath.addRoundedRect(in: box, cornerWidth: cardRadius, cornerHeight: cardRadius) }
        shadowMask.frame = box
        shadowMask.path = maskPath
        CATransaction.commit()
        blur.frame = box
        glass.frame = box
        outline.frame = box
        if joinsContextStrip && !modern {
            let mask = outline.layer?.mask as? CAShapeLayer ?? CAShapeLayer()
            let path = CGMutablePath()
            path.addRect(box)
            path.addRect(CGRect(x: ComposerContextStripView.inset, y: h - 2, width: max(0, w - 2 * ComposerContextStripView.inset), height: 2))
            mask.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
            mask.fillRule = .evenOdd
            mask.path = path
            mask.frame = box
            outline.layer?.mask = mask
        } else {
            outline.layer?.mask = nil
        }

        if let replacement {
            replacement.frame = box.insetBy(dx: Self.inset, dy: Self.inset)
            for v in [validation, questionPill, previousFull, previousCompact] as [NSView] { v.isHidden = true }
            footerControls.forEach { $0.isHidden = true }
            separators.forEach { $0.isHidden = true }
            return
        }
        imageShelf.isHidden = imageShelf.tiles.isEmpty
        queuedShelf.isHidden = queuedShelf.tiles.isEmpty
        fileList.isHidden = fileList.rows.isEmpty
        // Editor: text box at x 17, the scroller in the 4px `p-1` padding outside it.
        let textWidth = max(0, w - 2 * (Self.inset + Self.pad))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dropHighlight.frame = box
        CATransaction.commit()
        let shelf = shelfHeight
        // The shelf wraps by width: a new width can change the box height the parent planned with.
        if shelf != laidOutShelfHeight { laidOutShelfHeight = shelf; DispatchQueue.main.async { [weak self] in self?.onHeightChange?() } }
        let queued = queuedShelfHeight
        queuedShelf.frame = NSRect(x: Self.inset + Self.pad, y: Self.inset + Self.pad, width: textWidth,
                                   height: max(0, queued - ComposerImageShelfView.marginBottom))
        imageShelf.frame = NSRect(x: Self.inset + Self.pad, y: Self.inset + Self.pad + queued, width: textWidth,
                                  height: max(0, shelf - queued - ComposerImageShelfView.marginBottom))
        fileList.frame = NSRect(x: Self.inset + Self.pad, y: Self.inset + Self.pad + shelf, width: textWidth,
                                height: max(0, fileList.preferredHeight - ComposerFileListView.marginBottom))
        let textTop = Self.inset + Self.pad + shelf + fileList.preferredHeight
        scroll.frame = NSRect(x: Self.inset + Self.pad - 4, y: textTop - 4, width: textWidth + 8, height: editorHeight + 8)
        setEditorGeometry(minSize: NSSize(width: textWidth + 8, height: editorHeight + 8), width: textWidth + 8)
        // `absolute inset-0` over the editor (ComposerPromptEditorTiptap.tsx:1791-1798): a long placeholder wraps.
        // Capy keeps the placeholder on one line, so a narrow prompt bar never runs it into the footer.
        placeholder.maxLines = capy ? 1 : 0
        placeholder.frame = NSRect(x: Self.inset + Self.pad, y: textTop, width: textWidth,
                                   height: capy ? ComposerEditor.lineHeight : placeholder.height(forWidth: textWidth))
        placeholder.isHidden = !editor.string.isEmpty
        layoutSuggestionKbd()

        // ponytail: the length message overlaps the footer's top edge; T3 grows the box for it (ComposerPromptLengthValidation)
        validation.frame = NSRect(x: Self.inset + Self.pad, y: textTop + editorHeight - 16, width: textWidth, height: 16)

        // Footer row: 32 tall, 16 from the bottom.
        let capyFooter = capy && questionFooter == nil
        let edge = capyFooter ? Self.capyEdge : Self.inset + (modern ? 8 : Self.pad)
        let rowHeight: CGFloat = capyFooter ? Self.capyRow : questionFooter == nil ? Self.footerHeight : 28
        let rowY = h - edge - rowHeight
        let midY = rowY + rowHeight / 2
        let right = w - edge
        // Redesign keeps its "+" at its own left edge in Question mode too, never a paperclip beside the lock (round-1
        // review C2, 2026-11-26).
        let attachIcon: IconName = capy ? .plus : .paperclip
        if attach.icon != attachIcon { attach.icon = attachIcon }
        footerControls.forEach { $0.isHidden = false }
        separators.forEach { $0.isHidden = modern || capy }
        var actionsLeft: CGFloat
        if let footer = questionFooter {
            // Right to left: Stop (28, only while a run can stop), the pill, Previous; `gap-1.5` compact, else `gap-2`
            // (ComposerPrimaryActions.tsx:332-361 at 4928 renders Stop after the submit pill).
            let gap: CGFloat = compactActions ? 6 : 8
            primary.isHidden = !runState.canInterrupt
            var pillRight = right
            if runState.canInterrupt {
                primary.frame = NSRect(x: right - 28, y: midY - 14, width: 28, height: 28)
                pillRight = primary.frame.minX - gap
            }
            questionPill.compact = compactActions
            questionPill.title = compactActions ? footer.compactLabel : footer.label
            let pillWidth = questionPill.intrinsicContentSize.width
            questionPill.frame = NSRect(x: pillRight - pillWidth, y: midY - 14, width: pillWidth, height: 28)
            // Redesign's question card holds Previous and Next under its choices (`QuestionPanelView.actions`).
            questionPill.isHidden = capy
            actionsLeft = capy ? (runState.canInterrupt ? primary.frame.minX : right) : questionPill.frame.minX
            let previous = compactActions ? previousCompact : previousFull
            previousFull.isHidden = true
            previousCompact.isHidden = true
            if footer.showsPrevious, !capy {
                let pw = previous.intrinsicContentSize.width
                previous.frame = NSRect(x: actionsLeft - gap - pw, y: midY - 14, width: pw, height: 28)
                previous.isHidden = false
                actionsLeft = previous.frame.minX
            }
            attach.isHidden = !footer.showsAttach
        } else {
            [questionPill, previousFull, previousCompact].forEach { $0.isHidden = true }
            primary.isHidden = false
            attach.isHidden = false
            primary.frame = NSRect(x: right - rowHeight, y: rowY, width: rowHeight, height: rowHeight)
            actionsLeft = primary.frame.minX
        }
        let splitCompact = showsCompactPill && primary.face == .send && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            && Self.legacyCompactSend
        compactSend.isHidden = !splitCompact
        compactSendMenu.isHidden = !splitCompact
        if splitCompact {
            primary.isHidden = true
            let cw = compactSendMenu.intrinsicContentSize.width
            compactSendMenu.frame = NSRect(x: right - cw, y: midY - 16, width: cw, height: 32)
            let w = compactSend.intrinsicContentSize.width
            compactSend.frame = NSRect(x: compactSendMenu.frame.minX - w, y: midY - 16, width: w, height: 32)
            actionsLeft = compactSend.frame.minX
        }
        // The mic sits right before send, after the compact toggle (ComposerPrimaryActions.tsx:536-590, `gap-2`).
        dictation.isHidden = !showsDictation || (planFollowUp && questionFooter == nil)
        if !dictation.isHidden {
            dictation.frame = NSRect(x: actionsLeft - 8 - 28, y: midY - 14, width: 28, height: 28)
            actionsLeft = dictation.frame.minX
        }
        layoutDictationPill()
        compactPill.isHidden = !showsCompactPill || splitCompact
        if !compactPill.isHidden {
            // `flex items-center gap-2` with the send button.
            compactPill.narrow = bounds.width <= 480
            let pw = compactPill.intrinsicContentSize.width
            compactPill.frame = NSRect(x: actionsLeft - 8 - pw, y: midY - 14, width: pw, height: 28)
            actionsLeft = compactPill.frame.minX
        }
        planPill.isHidden = !planFollowUp || questionFooter != nil
        let implementing = !planPill.isHidden && planPill.title == "Implement"
        implementMenu.isHidden = !implementing
        if !planPill.isHidden {
            primary.isHidden = true
            // `h-9 sm:h-8`: Refine is `px-3` compact, else `px-4`; Implement is `px-4 rounded-r-none` beside the chevron.
            planPill.compact = compactActions
            planPill.widePadding = implementing
            planPill.half = implementing ? .leading : .whole
            var x = right
            if implementing {
                let cw = implementMenu.intrinsicContentSize.width
                implementMenu.frame = NSRect(x: right - cw, y: midY - 16, width: cw, height: 32)
                x = implementMenu.frame.minX
            }
            let w = planPill.intrinsicContentSize.width
            planPill.frame = NSRect(x: x - w, y: midY - 16, width: w, height: 32)
            actionsLeft = planPill.frame.minX
        }
        // Capy's ring sits under the composer; the thread panel takes the meter there.
        if capy {
            if contextWindowMeter.superview === self { contextWindowMeter.isHidden = true }
        } else if contextWindowMeter.superview === self {
            contextWindowMeter.isHidden = (contextWindowMeter.usage == nil && !contextWindowMeter.reserved) || questionFooter != nil
        }
        if !capy, contextWindowMeter.superview === self, !contextWindowMeter.isHidden {
            contextWindowMeter.frame = NSRect(x: actionsLeft - 8 - 28, y: midY - 14, width: 28, height: 28)
            actionsLeft = contextWindowMeter.frame.minX
        }
        // Nightly 3824 groups the controls beside send (#25869); Redesign keeps its "+" at its own edge.
        if modern || capy {
            let start = capy ? Self.capyEdge : 9
            attach.frame = NSRect(x: start, y: midY - 14, width: 28, height: 28)
            let left = attach.isHidden ? start : attach.frame.maxX + (capy ? 3 : 8)
            var available = max(0, actionsLeft - 8 - left)
            for control in footerControls.reversed() {
                let width = min(control.intrinsicContentSize.width, available)
                control.frame = NSRect(x: actionsLeft - 8 - width, y: midY - 14, width: width, height: 28)
                available -= width
            }
            return
        }
        // Left cluster: the first control's own 10px padding puts its icon at x 17 (`-ms-2.5`); gap 4,
        // separators 1x16 with 2px margins.
        var x = Self.inset + Self.pad - 10
        attach.frame = NSRect(x: actionsLeft - 8 - 28, y: midY - 14, width: 28, height: 28)
        // The left cluster is `flex-1` up to the right cluster, less the footer gap.
        let limit = (attach.isHidden ? actionsLeft : attach.frame.minX) - (compactFooter ? 6 : 0)
        for (i, control) in footerControls.enumerated() {
            if i > 0 {
                let sep = separators[i - 1]
                x += 4 + 2
                sep.frame = NSRect(x: x, y: midY - 8, width: 1, height: 16)
                x += 1 + 2 + 4
            }
            let size = control.intrinsicContentSize
            // The last control (the picker cluster) takes the rest and fits itself into it.
            let width = i == footerControls.count - 1 ? max(0, limit - x) : max(0, min(size.width, limit - x))
            control.frame = NSRect(x: x, y: midY - size.height / 2, width: width, height: size.height)
            x += width
        }
    }
}

/// The composer's 1px outline (Host::after): drawn over the content, never takes clicks.
private final class OutlineView: DSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
