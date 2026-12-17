import AppKit
import AVKit
import DesignSystem
import PDFKit
import T3Protocol
import WebKit

/// One file tab (FilePreviewPanel.tsx): the subheader with breadcrumbs and icon actions, the body
/// for the file's preview mode, and the explorer aside on the right (`FileExplorerPane resizable`: 256 wide
/// until the reader drags it, `t3code.fileExplorerWidth`; `border-l border-border/60`, shown by default,
/// remembered in `t3code.fileExplorerOpen`).
///
/// The owner sets `path` and then `content` once the read or the asset URL arrives, and answers
/// `onEdit` (autosave), `onOpenFile` (breadcrumb picks) and `browseDirectory` (breadcrumb menus).
public final class FileSurfaceView: DSView {
    public enum Content {
        case loading
        /// The read file. `editable` is false for truncated reads and host files.
        case text(String, truncated: Bool, byteLength: Int, editable: Bool)
        /// A signed asset URL for media, PDFs and rendered HTML.
        case asset(URL)
        /// The read failed (`filePreviewReadErrorMessage`) with the attempted path.
        case failure(String, attemptedPath: String?, cwd: String?)
        /// A folder reached through a link: crumbs only, the tree fills the surface.
        case directory
    }

    public var attachmentMode = false { didSet { updateActions() } }

    /// `AttachmentFilePreview`'s own header (AttachmentFilePreview.tsx:284-349): `origin › name size` crumbs,
    /// then Copy, Save, Remove and Close beside the render and wrap toggles. `inline` is the right panel's
    /// `h-7 mb-3` row; otherwise the dialog's `h-10 border-b border-border/60`.
    public struct AttachmentChrome {
        public var origin: String
        public var name: String
        public var sizeBytes: Int
        public var inline: Bool
        public var onSave: (@MainActor () -> Void)?
        public var onRemove: (@MainActor () -> Void)?
        public var onClose: (@MainActor () -> Void)?
        /// Adds the file to the composer's draft; the button stays disabled until it returns.
        public var onAttach: (@MainActor () async -> Void)?
        public init(origin: String = "Attachment", name: String, sizeBytes: Int, inline: Bool,
                    onSave: (@MainActor () -> Void)? = nil, onRemove: (@MainActor () -> Void)? = nil, onClose: (@MainActor () -> Void)? = nil,
                    onAttach: (@MainActor () async -> Void)? = nil) {
            self.origin = origin; self.name = name; self.sizeBytes = sizeBytes; self.inline = inline
            self.onSave = onSave; self.onRemove = onRemove; self.onClose = onClose; self.onAttach = onAttach
        }
    }
    public var attachment: AttachmentChrome? {
        didSet {
            if attachment?.name != oldValue?.name { attachmentRendered = true }
            attachmentMode = attachment != nil
            attachmentCrumbs.set(attachment)
            crumbs.isHidden = attachment != nil
            attachmentCrumbs.isHidden = attachment == nil
            updateActions()
        }
    }
    public private(set) var path = ""
    public var projectName = "" { didSet { rebuildCrumbs() } }
    public var cwd: String?
    /// The host's home folder and `windowsDrivePaths` capability, which a Markdown preview's file links use.
    public var homeDirectory: String?
    public var windowsDrivePaths: Bool?
    public private(set) var kind = FilePreviewKind.text
    public private(set) var content = Content.loading
    /// The explorer shown beside the file, owned by the right panel.
    public weak var explorer: FilesPanelView? { didSet { needsLayout = true } }
    /// The explorer's left edge drags its width (#25737, FileExplorerPane.tsx `resizable` beside a file).
    private let explorerHandle = FileListResizeHandle(label: "Resize file explorer")
    /// The width while a drag runs, before it is saved.
    private var liveExplorerWidth: CGFloat?

    public var onReviewComment: ((JSONValue) -> Void)?
    /// A file comment's Delete, by context id.
    public var onDeleteReviewComment: ((String) -> Void)?
    /// An edit moved a file comment: its record with the new lines.
    public var onUpdateReviewComment: ((JSONValue) -> Void)?
    public var onEdit: (@MainActor (String) -> Void)?
    /// A copy that could not run: the toast's title and description.
    public var onCopyFailed: (@MainActor (String, String) -> Void)?
    /// The whole text of a file past the 1 MB read is downloading. Copy contents shows and says so until it lands
    /// (`LargeFileActions` and `CopyText`, 5258 FilePreviewPanel.tsx:1965-2001, LargeFilePreview.tsx:93-107).
    public var fullTextLoading = false { didSet { if fullTextLoading != oldValue { updateActions() } } }
    public var onOpenFile: (@MainActor (String) -> Void)?
    /// Lists a folder for a breadcrumb menu.
    public var browseDirectory: ((String) async -> [ProjectEntry]?)?
    public var onExplorerChange: (@MainActor (Bool) -> Void)?
    /// Opens a file through a local fetch (images and PDFs are decoded here).
    public var fetchData: ((URL) async -> Data?)?

    // Chrome
    private let crumbs = FileBreadcrumbsView()
    private let renderToggle = ToggleView(nil, icon: .eye, variant: .ghost, size: .sm)
    private let wrapToggle = ToggleView(nil, icon: .textWrap, variant: .ghost, size: .sm, pressed: true)
    private let explorerToggle = ToggleView(nil, icon: .folderTree, variant: .ghost, size: .sm, pressed: true)
    private let notice = LabelView("", font: DSFont.ui(11))
    private let attachmentCrumbs = AttachmentCrumbsView()
    private let copyButton = ButtonView(nil, icon: .copy, variant: .ghost, size: .iconSm)
    private let saveButton = ButtonView(nil, icon: .download, variant: .ghost, size: .iconSm)
    private let removeButton = ButtonView(nil, icon: .trash2, variant: .ghost, size: .iconSm)
    /// `Add to chat` (AttachmentFilePreview.tsx at 6316, #47797), disabled while the file downloads.
    let attachButton = ButtonView(nil, icon: .messageSquarePlus, variant: .ghost, size: .iconSm)
    private var attaching = false
    private let closeButton = ButtonView(nil, icon: .x, variant: .ghost, size: .iconSm)
    private let headerBorder = CALayer()
    private var copiedUntil: Date?
    /// "Copied" belongs to the file that was copied, not the next one shown (#47586, #47812).
    private var copiedPath: String?
    private let noticeBar = CALayer()
    private let asideBorder = CALayer()

    // Bodies, made on demand and dropped when the mode changes.
    private var body: NSView?
    private var code: CodeFileView?
    /// The file the current code body's comments belong to.
    private var commentsPath: String?
    private var pendingReveal: Int?
    private var loadTask: Task<Void, Never>?
    /// Pauses Read Aloud when the previewed audio or video starts playing.
    private var pausesReading: NSKeyValueObservation?

    static let explorerKey = "t3code.fileExplorerOpen"
    static let renderMarkdownKey = "t3code.renderMarkdown"
    /// `Open preview` from the file tree (#30027) sets the Markdown preference before it opens the file.
    public static func preferRenderedMarkdown() { UserDefaults.standard.set(true, forKey: renderMarkdownKey) }
    static let renderTableKey = "t3code.renderTable"
    static let renderBrowserKey = "t3code.renderBrowserFile"

    public var explorerOpen: Bool {
        get { UserDefaults.standard.object(forKey: Self.explorerKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.explorerKey); explorerToggle.isPressed = newValue; needsLayout = true }
    }

    /// The header's "Open in" picker after the crumbs (FilePreviewPanel.tsx:1605-1619); the owner shows it and
    /// fills it, since it knows the environment and the editors.
    public let openIn = FileOpenInPicker()
    public var showsOpenIn = false { didSet { if showsOpenIn != oldValue { openIn.isHidden = !showsOpenIn; needsLayout = true } } }
    /// The host's file manager label, like "Show in Finder", when it can reveal the open file; nil hides the button.
    public var revealLabel: (@MainActor (String) -> String?)?
    /// Reveals the file at the path in the host's file manager.
    public var onReveal: (@MainActor (String) -> Void)?

    /// `wordWrap`, default on.
    public var wrap = true { didSet { wrapToggle.isPressed = wrap; code?.wrap = wrap } }

    /// The `wordWrap` setting seeds the toggle when the surface opens.
    private func seedWrap() { wrap = ClientSettingsStore.shared.current.bool("wordWrap") }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for t in [renderToggle, wrapToggle, explorerToggle] { t.iconSize = 14 }
        renderToggle.onPressedChange = { [weak self] on in self?.setRendered(on) }
        wrapToggle.onPressedChange = { [weak self] on in self?.wrap = on }
        wrapToggle.setAccessibilityLabel("Disable word wrap")
        seedWrap()
        let focus = NSClickGestureRecognizer(target: self, action: #selector(takeKeyFocus))
        focus.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(focus)
        explorerToggle.onPressedChange = { [weak self] on in
            self?.explorerOpen = on
            self?.updateActions()
            self?.onExplorerChange?(on)
        }
        crumbs.onOpenFile = { [weak self] path in self?.onOpenFile?(path) }
        crumbs.browse = { [weak self] dir in await self?.browseDirectory?(dir) }
        notice.lineHeight = 15
        notice.isHidden = true
        noticeBar.isHidden = true
        for l in [noticeBar, asideBorder] { l.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(l) }
        [crumbs, renderToggle, wrapToggle, explorerToggle, notice, openIn].forEach(addSubview)
        openIn.isHidden = true
        explorerHandle.isHidden = true
        configureExplorerHandle()
        attachmentCrumbs.isHidden = true
        addSubview(attachmentCrumbs)
        for (b, label) in [(copyButton, "Copy contents"), (saveButton, "Save file"), (attachButton, "Add to chat"), (removeButton, "Remove from draft"), (closeButton, "Close")] {
            b.iconSize = 14
            b.isHidden = true
            b.setAccessibilityLabel(label)
            b.setTooltip(label)
            addSubview(b)
        }
        copyButton.action = { [weak self] in self?.copyContents() }
        saveButton.action = { [weak self] in self?.attachment?.onSave?() }
        removeButton.action = { [weak self] in self?.attachment?.onRemove?() }
        attachButton.action = { [weak self] in
            guard let self, let onAttach = self.attachment?.onAttach, !self.attaching else { return }
            self.attaching = true
            self.updateActions()
            Task { @MainActor [weak self] in
                await onAttach()
                self?.attaching = false
                self?.updateActions()
            }
        }
        closeButton.action = { [weak self] in self?.attachment?.onClose?() }
        headerBorder.isHidden = true
        headerBorder.actions = ["frame": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(headerBorder)
        explorerToggle.isPressed = explorerOpen
        clipsToBounds = true
    }

    // MARK: Data

    /// Shows `path`; `revealLine` scrolls to and marks that line once the text arrives.
    public func show(path: String, revealLine: Int?) {
        let changed = path != self.path
        self.path = path
        kind = FilePreviewKind.of(path)
        pendingReveal = revealLine
        rebuildCrumbs()
        if changed { setContent(.loading) } else if let line = revealLine { reveal(line) }
    }

    public func setContent(_ content: Content) {
        self.content = content
        rebuildBody()
        onContentChange?()
    }
    /// After each `setContent`: the owner's header parts that follow the read, like the Open in picker's Finder entry.
    public var onContentChange: (@MainActor () -> Void)?

    /// A turn changed the workspace and the open file read again: an unchanged read keeps the view as it is
    /// (#39736), a changed one replaces it at the same scroll offset, as T3's re-rendered preview keeps its place.
    /// Returns whether anything changed.
    @discardableResult
    public func followChange(_ next: Content) -> Bool {
        switch (content, next) {
        case let (.text(a, at, ab, ae), .text(b, bt, bb, be)) where a == b && at == bt && ab == bb && ae == be: return false
        case let (.asset(a), .asset(b)) where a == b: return false
        default: break
        }
        let origin = body.flatMap(Self.firstScrollView)?.contentView.bounds.origin
        setContent(next)
        if let origin, let scroll = body.flatMap(Self.firstScrollView) {
            layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return true
    }

    // A click in a preview gives it the keys, so Space, the Page keys, Home, End and the arrows scroll it instead
    // of typing into the composer (#50301, #49556, #57048, #57279, #50526). A focused editor keeps them.
    public override var acceptsFirstResponder: Bool { true }
    @objc private func takeKeyFocus() {
        guard let window, let body, Self.firstScrollView(body) != nil else { return }
        if let focused = window.firstResponder as? NSView, focused.isDescendant(of: self) { return }
        window.makeFirstResponder(self)
    }
    public override func keyDown(with event: NSEvent) {
        if let scroll = body.flatMap(Self.firstScrollView), Self.scroll(scroll, by: event) { return }
        super.keyDown(with: event)
    }

    static func scroll(_ scroll: NSScrollView, by event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let clip = scroll.contentView
        let page = max(40, clip.bounds.height - 40), height = scroll.documentView?.frame.height ?? 0
        let down: CGFloat
        switch event.keyCode {
        case 49: down = event.modifierFlags.contains(.shift) ? -page : page // Space
        case 121: down = page
        case 116: down = -page
        case 125: down = 40
        case 126: down = -40
        case 115: down = -.greatestFiniteMagnitude // Home
        case 119: down = .greatestFiniteMagnitude // End
        default: return false
        }
        let maxY = max(0, height - clip.bounds.height)
        let y = (scroll.documentView?.isFlipped ?? true) ? clip.bounds.minY + down : clip.bounds.minY - down
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(maxY, max(0, y))))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    private static func firstScrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let found = firstScrollView(sub) { return found } }
        return nil
    }

    /// A file past 64 MB, downloaded to `file` (nil past 256 MB): the paged plain viewer replaces the 1 MB preview
    /// (5258 LargeFilePreview.tsx:38-41). Ignored once the surface shows something else.
    public func showLargeText(file: URL?, sizeBytes: Int, allowLarge: Bool = false, onLoadAnyway: (@MainActor () -> Void)? = nil) {
        guard case .text(let preview, true, sizeBytes, _) = content, attachment == nil else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        loadTask?.cancel()
        body?.removeFromSuperview()
        code = nil
        notice.isHidden = true
        pendingScroll = nil
        let view = LargeTextFileView(file: file, sizeBytes: sizeBytes, preview: preview, allowLarge: allowLarge, onLoadAnyway: onLoadAnyway)
        if let key = bodyKey, case .origin(let origin)? = PreviewPositions.get("large", key) { view.restoreOrigin = origin }
        addSubview(view)
        body = view
        updateActions()
        needsLayout = true
    }

    /// The PDF shown, which takes Mod+F when the surface has the keys.
    public var pdfView: PDFFileView? { body as? PDFFileView }
    /// Rendered Markdown, which takes Mod+F the same way (RenderedMarkdownFind.tsx `preview.find` at 6347).
    public var markdownPreview: ChunkedMarkdownFileView? { body as? ChunkedMarkdownFileView }

    /// The text the editor holds now (unsaved edits included).
    public var currentText: String? { code?.text }

    /// An attachment keeps its own toggle, rendered at first (`useState(true)`, AttachmentFilePreview.tsx:98).
    private var attachmentRendered = true

    private var rendered: Bool {
        // A reveal wins over the preference: the line only exists in the source.
        guard pendingReveal == nil else { return kind == .pdf }
        if attachment != nil {
            switch kind {
            case .markdown, .table, .html: return attachmentRendered
            case .pdf: return true
            default: return false
            }
        }
        switch kind {
        case .markdown: return UserDefaults.standard.object(forKey: Self.renderMarkdownKey) as? Bool ?? false
        case .table: return UserDefaults.standard.object(forKey: Self.renderTableKey) as? Bool ?? true
        case .html: return UserDefaults.standard.object(forKey: Self.renderBrowserKey) as? Bool ?? true
        case .pdf: return true
        default: return false
        }
    }

    /// Whether the current mode needs the asset URL rather than the text (the owner asks).
    public var wantsAsset: Bool { kind.isAsset || (kind == .html && rendered) }
    /// Called when the render toggle changes what the body needs.
    public var onNeedsReload: (@MainActor () -> Void)?
    /// When the shown asset URL's grant ends (`expiresAt`); an HTML page asks for a fresh one before then.
    public var assetExpiresAt: Date?

    private func setRendered(_ on: Bool) {
        if attachment != nil {
            attachmentRendered = on
            if kind == .html { onNeedsReload?() } else { rebuildBody() }
            return
        }
        let key: String? = switch kind {
        case .markdown: Self.renderMarkdownKey
        case .table: Self.renderTableKey
        case .html: Self.renderBrowserKey
        default: nil
        }
        guard let key else { return }
        UserDefaults.standard.set(on, forKey: key)
        pendingReveal = nil
        if kind == .html { onNeedsReload?() } else { rebuildBody() }
    }

    private func rebuildCrumbs() {
        crumbs.set(projectName: projectName, path: path)
        needsLayout = true
    }

    private func reveal(_ line: Int) {
        guard let code, case .text(let text, _, _, _) = content else { pendingReveal = line; rebuildBody(); return }
        code.reveal(line: clampFileLine(text, line))
        pendingReveal = nil
    }

    // MARK: Bodies

    /// The path Load anyway lifted the size limit for (6360 OfficeViewer `allowLargeFile`, #49470).
    private var loadAnywayPath: String?
    private var allowsLarge: Bool { loadAnywayPath == path }

    /// "This file is too large to preview." with the size, and Load anyway once the whole file is here.
    // ponytail: a notebook or RTF past the 64 MB full-text read never arrives whole, so it gets no Load anyway
    private func tooLarge(_ bytes: Int, offerLoad: Bool) -> FileFailureView {
        let path = path
        return FileFailureView(message: Notebook.Failure.tooLarge.message, attemptedPath: nil, cwd: nil,
                               loadAnyway: offerLoad ? (bytes, { [weak self] in
                                   guard let self, self.path == path else { return }
                                   self.loadAnywayPath = path
                                   self.rebuildBody()
                               }) : nil)
    }

    private func rebuildBody() {
        loadTask?.cancel()
        savePosition()
        // Sent comments stay on their lines when the same file reloads (T3 keeps `lineAnnotations` across an
        // external change, FilePreviewPanel.tsx:710-718).
        let keptComments = commentsPath == path ? code?.comments ?? [] : []
        body?.removeFromSuperview()
        body = nil
        code = nil
        notice.isHidden = true
        let view: NSView?
        switch content {
        case .loading:
            // Redesign: lines shaped like the file instead of a lone spinner.
            if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) {
                view = StateSkeletonView(shape: .diff)
            } else {
                let spinner = SpinnerView(size: .lg, tone: .muted)
                view = Centered(spinner, size: NSSize(width: 20, height: 20))
            }
        case .directory:
            view = nil
        case .failure(let message, let attempted, let cwd):
            view = FileFailureView(message: message, attemptedPath: attempted, cwd: cwd)
        case .text(let text, let truncated, let bytes, let editable):
            if truncated, kind != .notebook {
                if let attachment {
                    // AttachmentFilePreview.tsx:342-348.
                    notice.text = "Preview limited to the first 1 MB"
                        + (attachment.sizeBytes > 0 ? " of a \(attachment.sizeBytes.formatted()) byte file" : "") + ". Save the file to read it in full."
                } else {
                    notice.text = "Preview limited to the first 1 MB of a \(bytes.formatted()) byte file."
                }
                notice.isHidden = false
            }
            if kind == .notebook {
                // T3 reads a notebook whole, up to 8 MB (officePreviewProtocol.ts:8 at 6347); a truncated read
                // waits for the full text the controller fetches next.
                view = bytes > Notebook.maxBytes && !allowsLarge
                    ? tooLarge(bytes, offerLoad: !truncated)
                    : truncated ? Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20))
                    : NotebookFileView(text: text, sizeBytes: bytes, allowLarge: allowsLarge)
            } else if kind == .markdown, rendered {
                // Past the 1 MB read, T3 renders Markdown in pieces (LargeFilePreview.tsx:71-87 at 5258).
                view = ChunkedMarkdownFileView(markdown: text, cwd: cwd, imageBase: Self.markdownImageBase(path: path, cwd: cwd),
                                               whole: !truncated && bytes <= Self.largeFileBytes, home: homeDirectory,
                                               windowsDrivePaths: windowsDrivePaths)
            } else if case .table(let d) = kind, rendered {
                let table = DelimitedTableView(text: text, delimiter: d)
                if table.truncated, notice.isHidden {
                    notice.text = "Table limited to the first 100 rows and 30 columns. Switch to source for the rest."
                    notice.isHidden = false
                }
                view = table
            } else {
                let code = CodeFileView()
                code.wrap = wrap
                code.setText(text, path: path)
                code.isEditable = editable
                code.onChange = { [weak self] text in self?.onEdit?(text) }
                wireComments(code, editable: editable && !truncated)
                if !keptComments.isEmpty { code.restoreComments(keptComments) }
                commentsPath = path
                self.code = code
                view = code
            }
        case .asset(let url):
            view = assetView(url)
        }
        if let view { addSubview(view); body = view }
        updateActions()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let line = pendingReveal, let code, case .text(let text, _, _, _) = content {
            code.reveal(line: clampFileLine(text, line))
            pendingReveal = nil
        } else {
            restorePosition()
        }
    }

    // MARK: Reading positions

    /// Names the shown file per environment and thread (`previewPositionKey`), so its viewer keeps its place across
    /// files and threads (#44374, #43254, #44517). Set before `show(path:)`; nil keeps no place.
    public var positionKey: String?
    /// The key of the file `body` shows; nil while it shows no file.
    private var bodyKey: String?
    private var pendingScroll: PendingScroll?

    private func savePosition() {
        guard let key = bodyKey, let body else { return }
        if let markdown = body as? ChunkedMarkdownFileView {
            if let place = markdown.readingPlace { PreviewPositions.set("markdown", key, .piece(place.piece, place.offset)) }
        } else if let large = body as? LargeTextFileView {
            if let origin = large.origin { PreviewPositions.set("large", key, .origin(origin)) }
        } else if let scroll = Self.firstScrollView(body) {
            PreviewPositions.set("\(type(of: body))", key, .origin(scroll.contentView.bounds.origin))
        }
    }

    private func restorePosition() {
        pendingScroll = nil
        switch content {
        case .text, .asset: bodyKey = positionKey
        default: bodyKey = nil
        }
        guard let key = bodyKey, let body else { return }
        if let markdown = body as? ChunkedMarkdownFileView {
            if case .piece(let piece, let offset)? = PreviewPositions.get("markdown", key) { markdown.restore(piece: piece, offset: offset) }
        } else if let scroll = Self.firstScrollView(body), case .origin(let origin)? = PreviewPositions.get("\(type(of: body))", key) {
            pendingScroll = PendingScroll(scroll, to: origin)
        }
    }

    private func assetView(_ url: URL) -> NSView {
        var isTable: Bool { if case .table = kind { true } else { false } }
        // A binary file of no kind T3 reads as text is `unsupported`: no decoding, just where to open it
        // (AttachmentFilePreview.tsx:507-528 at 6360).
        if kind == .text, !FilePreviewKind.namesText(path) {
            let path = path, onReveal = onReveal
            return FileNoPreviewView.unsupported(path, reveal: revealLabel?(path), onReveal: onReveal.map { reveal in { reveal(path) } })
        }
        if kind == .markdown || kind == .text || isTable || (kind == .html && !rendered) { return decodedTextView(url) }
        switch kind {
        case .image:
            let image = NSImageView()
            image.imageScaling = .scaleProportionallyDown
            image.setAccessibilityLabel(path)
            let host = Centered(image, size: nil, padding: 16)
            loadTask = Task { [weak self] in
                let data = await self?.fetchData?(url)
                // A cancelled or superseded load belongs to a file that is no longer shown (audit IMG-1).
                guard !Task.isCancelled, let self, self.body === host else { return }
                // Bytes that don't decode get T3's error, not a blank view (FilePreviewPanel.tsx:186-205, audit IMG-3).
                guard let data, let decoded = NSImage(data: data), decoded.isValid else {
                    self.replaceBody(host, with: FileFailureView(message: "Unable to load workspace image.", attemptedPath: nil, cwd: nil))
                    return
                }
                image.image = decoded
            }
            return host
        case .audio, .video:
            let player = AVPlayerView()
            let native = AVPlayer(url: url)
            player.player = native
            pausesReading = ReadAloudController.pausesReading(native)
            player.controlsStyle = kind == .audio ? .inline : .floating
            player.setAccessibilityLabel(path)
            return Centered(player, size: kind == .audio ? NSSize(width: 576, height: 54) : nil, padding: kind == .audio ? 24 : 16)
        case .pdf:
            let pdf = PDFFileView()
            loadTask = Task { [weak self] in
                let data = await self?.fetchData?(url)
                guard !Task.isCancelled, let self, self.body === pdf else { return }
                guard let data, pdf.show(data) else {
                    self.replaceBody(pdf, with: FileFailureView(message: "Unable to load file preview.", attemptedPath: nil, cwd: nil))
                    return
                }
            }
            return pdf
        case .html:
            let html = HTMLFileView(url: url, renewAt: assetExpiresAt.map { HTMLFileView.renewAt(expiresAt: $0, now: Date()) })
            html.onRenew = { [weak self] in self?.onNeedsReload?() }
            html.positionKey = positionKey
            return html
        case .archive:
            return ArchiveFileView(url: url, name: path)
        case .sqlite:
            return SQLiteFileView(url: url)
        case .font:
            return FontFileView(url: url)
        case .epub:
            return EpubFileView(url: url)
        case .office where path.lowercased().hasSuffix(".ods"):
            return OdsFileView(url: url)
        case .rtf:
            return DocumentPagesView(url: url, name: path, limit: Rtf.maxBytes) { data, _, _ in
                do throws(Rtf.Failure) { return .success(try Rtf.open(data)) } catch { return .failure(.init(message: error.message)) }
            }
        case .office where path.lowercased().hasSuffix(".odt") || path.lowercased().hasSuffix(".odp"):
            let slides = path.lowercased().hasSuffix(".odp")
            return DocumentPagesView(url: url, name: path, limit: Archive.maxBytes) { data, allowLarge, password in
                do throws(Odf.Failure) { return .success(try Odf.open(data, slides: slides, allowLarge: allowLarge, password: password)) }
                catch {
                    let locked: Bool? = switch error {
                    case .encryption(.passwordRequired): false
                    case .encryption(.passwordIncorrect): true
                    default: nil
                    }
                    return .failure(.init(message: error.message, passwordIncorrect: locked))
                }
            }
        default:
            return NativeFilePreviewView(source: url, name: path)
        }
    }

    /// A text file the server would not read as UTF-8 (`binary_file`): its bytes, read as T3's BinaryViewer reads
    /// them (`decodeFilePreviewText`), so GBK and CP949 files show their text (#50555) and an HTML page that is not
    /// UTF-8 shows its source (#48902). Other bytes get T3's binary or not-UTF-8 message.
    private func decodedTextView(_ url: URL) -> NSView {
        let host = Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20))
        loadTask = Task { [weak self] in
            let data = await self?.fetchData?(url)
            guard !Task.isCancelled, let self, self.body === host else { return }
            guard let data else {
                self.replaceBody(host, with: FileFailureView(message: "Unable to load file preview.", attemptedPath: nil, cwd: nil))
                return
            }
            switch FilePreviewText.decode(data) {
            case .success(let decoded):
                self.content = .text(decoded.text, truncated: decoded.truncated, byteLength: data.count, editable: false)
                self.rebuildBody()
            case .failure(let failure):
                self.replaceBody(host, with: FileFailureView(message: failure.message, attemptedPath: nil, cwd: nil))
            }
        }
        return host
    }

    private func replaceBody(_ expected: NSView, with view: NSView) {
        guard body === expected else { return }
        body?.removeFromSuperview()
        body = view
        addSubview(view)
        needsLayout = true
    }

    private func updateActions() {
        if let labels = kind.renderedToggle, !isDirectory {
            renderToggle.isHidden = false
            let on = rendered
            renderToggle.isPressed = on
            renderToggle.icon = on ? .code2 : (kind == .table(delimiter: ",") || kind == .table(delimiter: "\t")) ? .table2 : .eye
            renderToggle.iconSize = 14
            let label = on ? labels.rendered : labels.source
            renderToggle.setAccessibilityLabel(label)
            renderToggle.setTooltip(label)
        } else {
            renderToggle.isHidden = true
        }
        // Word wrap reaches only the text bodies.
        wrapToggle.isHidden = code == nil
        let wrapLabel = wrap ? "Disable word wrap" : "Enable word wrap"
        wrapToggle.setAccessibilityLabel(wrapLabel)
        wrapToggle.setTooltip(wrapLabel)
        explorerToggle.isHidden = attachmentMode || path.hasPrefix("/") || isDirectory
        // Save once there is a file, Remove and Close when the owner offers them.
        let copy = Self.copyAction(content, attachment: attachment != nil, fullTextLoading: fullTextLoading,
                                   copied: copiedPath == path && (copiedUntil ?? .distantPast) > Date(), largeText: body is LargeTextFileView)
        copyButton.isHidden = copy == nil
        copyButton.icon = copy == "Copied" ? .check : .copy
        let copyLabel = copy ?? "Copy contents"
        copyButton.setAccessibilityLabel(copyLabel)
        copyButton.setTooltip(copyLabel)
        saveButton.isHidden = attachment?.onSave == nil
        removeButton.isHidden = attachment?.onRemove == nil
        attachButton.isHidden = attachment?.onAttach == nil
        attachButton.isEnabled = !attaching
        closeButton.isHidden = attachment?.onClose == nil
        let explorerLabel = explorerOpen ? "Hide file explorer" : "Show file explorer"
        explorerToggle.setAccessibilityLabel(explorerLabel)
        explorerToggle.setTooltip(explorerLabel)
        needsLayout = true
    }

    /// Inline comments on an editable file (`EditableFileSurface`, FilePreviewPanel.tsx:677-960): a sent comment
    /// becomes a review-comment record, Delete takes it out of the composer, and an edit that moves it rewrites
    /// its record (`handleEditChange`).
    private func wireComments(_ code: CodeFileView, editable: Bool) {
        code.commentsEnabled = editable && onReviewComment != nil && !attachmentMode
        let path = self.path
        code.onSubmitComment = { [weak self, weak code] c in
            guard let code else { return }
            self?.onReviewComment?(FileCommentContext.record(path: path, contents: code.text, startLine: c.startLine, endLine: c.endLine, text: c.text, id: c.id))
        }
        // Quote (`quoteSelectedRange`, FilePreviewPanel.tsx:1258-1272 at 6316): the lines as a comment with no words.
        code.onQuoteLines = nil
        if onReviewComment != nil, !attachmentMode {
            code.onQuoteLines = { [weak self, weak code] (lines: ClosedRange<Int>) in
                guard let code else { return }
                let record = FileCommentContext.record(path: path, contents: code.text, startLine: lines.lowerBound, endLine: lines.upperBound, text: "")
                self?.onReviewComment?(record)
            }
        }
        code.onDeleteComment = { [weak self] c in self?.onDeleteReviewComment?(ComposerContext.kindScopedId("review-comment", c.id)) }
        code.onCommentsMoved = { [weak self, weak code] moved in
            guard let code else { return }
            for c in moved {
                self?.onUpdateReviewComment?(FileCommentContext.record(path: path, contents: code.text, startLine: c.startLine, endLine: c.endLine, text: c.text, id: c.id))
            }
        }
    }

    private var isDirectory: Bool { if case .directory = content { true } else { false } }

    /// `useCopyToClipboard`: the button shows a check while "Copied".
    /// The Copy button's label, nil while it hides. Copy shows once text loaded. A workspace file copies its loaded text
    /// when it is whole and not empty (5258 FilePreviewPanel.tsx:1400-1409 and 1652-1659, 07fe456146 #34769), and while a
    /// large file's whole text downloads (`LargeFileActions`, :1965-2001). An attachment copies what it shows
    /// (AttachmentFilePreview.tsx:462).
    static func copyAction(_ content: Content, attachment: Bool, fullTextLoading: Bool, copied: Bool, largeText: Bool = false) -> String? {
        guard case .text(let text, let truncated, _, _) = content else { return nil }
        if largeText { return copied ? "Copied" : "Copy contents" }
        if !attachment, truncated ? !fullTextLoading : text.isEmpty { return nil }
        if copied { return "Copied" }
        return truncated && attachment ? "Copy preview" : "Copy contents"
    }

    private func copyContents() {
        guard case .text(var text, let truncated, _, _) = content else { return }
        if let large = body as? LargeTextFileView {
            // `text-copy-before-loaded` (previewFailureMessages.ts:35).
            guard large.isIndexed, case .success(let whole) = large.copyText() else {
                onCopyFailed?("Could not read file", "Wait for the file to finish loading before copying.")
                return
            }
            text = whole
        } else if truncated, attachment == nil {
            onCopyFailed?("Could not read file", "The file is still loading. Try again in a moment.")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedUntil = Date().addingTimeInterval(2)
        copiedPath = path
        updateActions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.updateActions() }
    }

    /// Whether the explorer aside shows (`shouldShowFileExplorer`); a folder lets it fill the surface.
    public var showsExplorer: Bool { !attachmentMode && !path.hasPrefix("/") && (explorerOpen || isDirectory) }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let w = bounds.width
        // `FILE_SURFACE_SUBHEADER_CLASS` in the inline panel: h-7, px-3, gap-2, mb-3, no border; a dialog's
        // attachment header is h-10 with a bottom border and no margin.
        let dialogHeader = attachment.map { !$0.inline } ?? false
        let h: CGFloat = dialogHeader ? 40 : 28
        let buttonY = (h - 28) / 2
        var right = w - 12
        for t in [closeButton, removeButton, attachButton, saveButton, explorerToggle, copyButton, renderToggle, wrapToggle] as [NSView] where !t.isHidden {
            t.frame = NSRect(x: right - 28, y: buttonY, width: 28, height: 28)
            right -= 28 + 8
        }
        if !openIn.isHidden {
            let width = openIn.intrinsicContentSize.width
            openIn.frame = NSRect(x: right - width, y: buttonY, width: width, height: 28)
            right -= width + 8
        }
        crumbs.frame = NSRect(x: 12, y: 0, width: max(0, right - 12 + 8 - 8), height: h)
        attachmentCrumbs.frame = NSRect(x: 12, y: 0, width: max(0, right - 12), height: h)
        var top = h + (dialogHeader ? 0 : 12)
        headerBorder.isHidden = !dialogHeader
        headerBorder.frame = CGRect(x: 0, y: h - 1, width: w, height: 1)
        noticeBar.isHidden = notice.isHidden
        if !notice.isHidden {
            noticeBar.frame = CGRect(x: 0, y: top, width: w, height: 15 + 12 + 1)
            notice.frame = NSRect(x: 12, y: top + 6, width: max(0, w - 24), height: 15)
            top += 28
        }
        let explorerVisible = showsExplorer && explorer != nil
        let asideWidth: CGFloat = isDirectory ? w : explorerVisible ? explorerWidth(row: w) : 0
        let bodyWidth = max(0, w - asideWidth)
        body?.frame = NSRect(x: 0, y: top, width: bodyWidth, height: max(0, bounds.height - top))
        asideBorder.isHidden = !explorerVisible || isDirectory
        asideBorder.frame = CGRect(x: bodyWidth, y: top, width: 1, height: max(0, bounds.height - top))
        if explorerVisible, let explorer {
            if explorer.superview !== self { addSubview(explorer) }
            let x = isDirectory ? 0 : bodyWidth + 1
            explorer.frame = NSRect(x: x, y: top, width: max(0, w - x), height: max(0, bounds.height - top))
        } else if let explorer, explorer.superview === self {
            explorer.removeFromSuperview()
        }
        let resizable = explorerVisible && !isDirectory
        if resizable, explorerHandle.superview !== self { addSubview(explorerHandle, positioned: .above, relativeTo: explorer) }
        explorerHandle.isHidden = !resizable
        explorerHandle.frame = NSRect(x: bodyWidth - 4, y: top, width: 8, height: max(0, bounds.height - top))
    }

    /// The saved width clamped to this row, the live drag, or 256 (`useResizableWidth`).
    private func explorerWidth(row: CGFloat) -> CGFloat {
        liveExplorerWidth ?? FileListWidth.width(row: row, .filesExplorer, saved: FileListWidth.saved(FileListWidth.Sizing.filesExplorer.storageKey))
    }

    private func configureExplorerHandle() {
        explorerHandle.currentWidth = { [weak self] in self.map { $0.explorerWidth(row: $0.bounds.width) } ?? 0 }
        explorerHandle.limits = { [weak self] in
            (FileListWidth.Sizing.filesExplorer.minWidth, FileListWidth.bounds(row: self?.bounds.width ?? 0, .filesExplorer).max)
        }
        explorerHandle.onResize = { [weak self] w in self?.liveExplorerWidth = w; self?.needsLayout = true }
        explorerHandle.onCommit = { [weak self] in
            guard let self, let w = self.liveExplorerWidth else { return }
            self.liveExplorerWidth = nil
            FileListWidth.save(w, FileListWidth.Sizing.filesExplorer.storageKey)
            self.needsLayout = true
        }
    }

    public override func updateLayer() {
        layer?.backgroundColor = Themed.color(\.background).cgColor(in: self)
        noticeBar.backgroundColor = Themed.color(\.warningSurface).cgColor(in: self)
        noticeBar.borderColor = Themed.color(\.warning, 0.2).cgColor(in: self)
        notice.color = Themed.color(\.warningForeground)
        asideBorder.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
        headerBorder.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
    }

    public override func viewDidHide() {
        super.viewDidHide()
        // Media stops while the tab is hidden; HTMLFileView drops its web view itself.
        ((body as? Centered)?.child as? AVPlayerView)?.player?.pause()
    }
}

/// The attachment crumbs (`flex min-w-0 flex-1 items-center text-xs`): the origin (`px-0.5` muted), a 14pt
/// chevron (`mx-1` muted at 60%), the name (`font-medium` foreground, truncated) and the size (`ml-2` muted).
final class AttachmentCrumbsView: DSView {
    private let origin = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let chevron = IconView(name: .chevronRight, size: 14, strokeColor: Themed.color(\.mutedForeground, 0.6))
    private let name = LabelView("", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.foreground))
    private let size = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [origin, name, size] { l.lineHeight = 16 }
        name.truncates = true
        [origin, chevron, name, size].forEach(addSubview)
    }

    func set(_ chrome: FileSurfaceView.AttachmentChrome?) {
        origin.text = chrome?.origin ?? ""
        name.text = chrome?.name ?? ""
        size.text = chrome.map { $0.sizeBytes > 0 ? ComposerFileRow.formatSize($0.sizeBytes) : "" } ?? ""
        size.isHidden = size.text.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let y = ((bounds.height - 16) / 2).rounded()
        let ow = ceil(origin.textWidth)
        origin.frame = NSRect(x: 2, y: y, width: ow, height: 16)
        chevron.frame = NSRect(x: origin.frame.maxX + 2 + 4, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
        let sw = size.isHidden ? 0 : ceil(size.textWidth)
        let nameX = chevron.frame.maxX + 4 + 2
        let nameW = max(0, min(ceil(name.textWidth), bounds.width - nameX - 2 - (sw > 0 ? 8 + sw : 0)))
        name.frame = NSRect(x: nameX, y: y, width: nameW, height: 16)
        size.frame = NSRect(x: name.frame.maxX + 2 + 8, y: y, width: sw, height: 16)
    }
}

/// A view centered in its box (`flex items-center justify-center`), optionally at a fixed size.
final class Centered: NSView {
    let child: NSView
    let size: NSSize?
    let padding: CGFloat
    init(_ child: NSView, size: NSSize?, padding: CGFloat = 0) {
        self.child = child; self.size = size; self.padding = padding
        super.init(frame: .zero)
        addSubview(child)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: padding, dy: padding)
        if let size {
            let s = NSSize(width: min(size.width, inner.width), height: min(size.height, inner.height))
            child.frame = NSRect(x: inner.midX - s.width / 2, y: inner.midY - s.height / 2, width: s.width, height: s.height)
        } else {
            child.frame = inner
        }
    }
}

/// The read failure (FilePreviewPanel.tsx:1390-1420): the message in red, the attempted path and
/// the workspace folder, centered.
final class FileFailureView: DSView {
    private let lines: [LabelView]
    /// Redesign's state view in place of the red line and the path lines.
    let state = EmptyView(title: "", size: .default)
    /// `FileSurfaceFailure`'s Load anyway (6360 fileSurfaceChrome.tsx:171-202, #49470): the file's size under the
    /// message, then the button.
    private var sizeLine: LabelView?
    private(set) var loadAnywayButton: ButtonView?

    init(message: String, attemptedPath: String?, cwd: String?, loadAnyway: (sizeBytes: Int?, action: @MainActor () -> Void)? = nil) {
        var lines = [LabelView(message, font: DSFont.ui(12), color: Themed.color(\.destructive))]
        if let attemptedPath { lines.append(LabelView("Attempted path " + attemptedPath, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))) }
        if let cwd { lines.append(LabelView("Workspace folder: \(cwd). Check the link's path or locate the file in Files.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))) }
        self.lines = lines
        super.init(frame: .zero)
        for l in lines { l.alignment = .center; l.lineHeight = 19.5; addSubview(l) }
        setAccessibilityRole(.staticText)
        var copy = Self.copy(message: message, attemptedPath: attemptedPath, cwd: cwd)
        if let loadAnyway {
            let size = loadAnyway.sizeBytes.flatMap { $0 > 0 ? ComposerFileRow.formatSize($0) : nil }
            if let size {
                let line = LabelView(size, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
                line.alignment = .center
                line.lineHeight = 19.5
                addSubview(line)
                sizeLine = line
                copy.detail = [copy.detail, size].compactMap { $0 }.joined(separator: " ")
            }
            let button = ButtonView("Load anyway", variant: .outline, size: .xs)
            button.action = loadAnyway.action
            addSubview(button)
            loadAnywayButton = button
            state.action = StateAction("Load anyway", handler: loadAnyway.action)
        }
        state.redesign = copy
        addSubview(state)
        sync()
    }

    /// T3's failure lines (FileViewerSurface.tsx) as one state: what failed, and the path that was tried.
    static func copy(message: String, attemptedPath: String?, cwd: String?) -> StateCopy {
        let title = message.contains("image") ? "Could not load this image" : message.contains("preview") ? "Could not preview this file" : "Could not open this file"
        let detail = attemptedPath.map { "Nothing was found at \($0). Check the link's path or find the file in Files." }
            ?? (message.hasPrefix("Unable") ? "The file may have been moved or deleted, or it is too large to preview." : StateErrorText.sentence(message))
        return StateCopy(title: title, detail: detail, icon: .file, details: ([message] + [cwd.map { "Workspace folder: \($0)" }].compactMap { $0 }).joined(separator: "\n"))
    }

    private func sync() {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        (lines + [sizeLine].compactMap { $0 }).forEach { $0.isHidden = redesign }
        loadAnywayButton?.isHidden = redesign
        state.isHidden = !redesign
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); sync() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sync() }
    @MainActor required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        // `space-y-1` between the message and the size, `gap-3` above the button.
        let button = loadAnywayButton?.intrinsicContentSize ?? .zero
        let total = CGFloat(lines.count) * 19.5 + CGFloat(max(0, lines.count - 1)) * 12
            + (sizeLine == nil ? 0 : 4 + 19.5) + (loadAnywayButton == nil ? 0 : 12 + button.height)
        var y = (bounds.height - total) / 2
        for l in lines {
            l.frame = NSRect(x: 24, y: y, width: max(0, bounds.width - 48), height: 19.5)
            y += 19.5 + 12
        }
        y -= 12
        if let sizeLine { sizeLine.frame = NSRect(x: 24, y: y + 4, width: max(0, bounds.width - 48), height: 19.5); y += 4 + 19.5 }
        loadAnywayButton?.frame = NSRect(x: ((bounds.width - button.width) / 2).rounded(), y: y + 12, width: button.width, height: button.height)
        state.frame = bounds
    }
}

extension FileSurfaceView {
    /// The folder a Markdown file's relative images resolve against: the file's own folder, kept
    /// with its trailing separator so a timestamped name never reads as a line suffix and a file at
    /// the root resolves against "/" (5258 FileMarkdownPreview.tsx:18-25, #41505).
    /// The server's file read stops at 1 MB; a file past it takes T3's large-file path.
    static let largeFileBytes = 1024 * 1024

    static func markdownImageBase(path: String, cwd: String?) -> String? {
        guard let i = path.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return cwd }
        let folder = String(path[...i])
        guard let cwd else { return folder }
        return FileLinks.resolveAgainst(folder, cwd: cwd)
    }
}


/// A workspace HTML file in T3's sandboxed frame (BrowserDocumentFrame.tsx:53-59), hosted by `ThreadWebFrameView`
/// as `.workspaceFile`: opaque origin, no bridge, no navigation out of the frame, clicked http(s) links open in the
/// browser. The web view exists only while this view is visible; hiding or leaving tears it and its content process down.
// ponytail: `allow-downloads` is set but WKWebView downloads are not handled, so download links do nothing; add a WKDownloadDelegate when someone needs them.
final class HTMLFileView: NSView {
    let url: URL
    let frameView = ThreadWebFrameView()
    var web: WKWebView? { frameView.webView }
    /// When the page's asset grant is about to end, so a fresh URL replaces it (FilePreviewPanel.tsx at 5258, #39736).
    /// One timer runs only while the page shows; a page that comes back after it loads the fresh URL straight away.
    let renewAt: Date?
    var onRenew: (() -> Void)?
    /// The surface's `positionKey`: the page's scroll reports are saved under it, so the file reopens where the
    /// reader left it after a switch of chats, a renewal or a reload (#56230, #55539).
    var positionKey: String?
    private var renewTimer: Timer?
    private var renewed = false

    /// `htmlPreviewFrame`: two minutes before the grant expires, held at least three minutes and at most an hour, so a
    /// client clock far from the server's never renews at once, forever.
    static func renewAt(expiresAt: Date, now: Date) -> Date {
        min(max(expiresAt.addingTimeInterval(-2 * 60), now.addingTimeInterval(3 * 60)), now.addingTimeInterval(60 * 60))
    }

    init(url: URL, renewAt: Date? = nil) {
        self.url = url
        self.renewAt = renewAt
        super.init(frame: .zero)
        frameView.autoresizingMask = [.width, .height]
        addSubview(frameView)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sync()
    }

    override func viewDidHide() { super.viewDidHide(); sync() }
    override func viewDidUnhide() { super.viewDidUnhide(); sync() }

    private func sync() {
        let visible = window != nil && !isHiddenOrHasHiddenAncestor
        frameView.frame = bounds
        renewTimer?.invalidate()
        renewTimer = nil
        if visible, let renewAt, !renewed {
            let wait = renewAt.timeIntervalSinceNow
            // Not from inside the show itself: the owner replaces this view.
            if wait <= 0 { renewed = true; Task { @MainActor [weak self] in self?.onRenew?() }; return }
            renewTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.renew() }
            }
        }
        if visible, !frameView.isLive {
            frameView.restoreScroll = positionKey.flatMap { key in
                if case .origin(let origin)? = PreviewPositions.get("html", key) { origin } else { nil }
            }
            frameView.onMessage = { [weak self] json in
                guard let key = self?.positionKey, let origin = ThreadWebFrameView.filePreviewScroll(json) else { return }
                PreviewPositions.set("html", key, .origin(origin))
            }
            frameView.activate(.init(src: url, title: url.lastPathComponent, dark: effectiveAppearance.isDark, kind: .workspaceFile))
        } else if !visible {
            frameView.release()
        }
    }

    private func renew() {
        renewed = true
        renewTimer?.invalidate()
        renewTimer = nil
        onRenew?()
    }
}

final class FlippedFileView: NSView {
    override var isFlipped: Bool { true }
}

/// `createPositionMemory` (previewPosition.ts at 6347): reading positions outlive the viewer, which goes when the
/// file or thread changes. Each kind of viewer keeps the last 100 files' places; no view is kept.
@MainActor enum PreviewPositions {
    enum Place: Equatable {
        case origin(CGPoint)
        /// A piece of a long Markdown file and the distance into it, since pieces above may not be measured yet.
        case piece(Int, CGFloat)
    }
    static let limit = 100
    private static var places: [String: [String: Place]] = [:]
    private static var order: [String: [String]] = [:]

    static func get(_ viewer: String, _ key: String) -> Place? { places[viewer]?[key] }

    static func set(_ viewer: String, _ key: String, _ place: Place) {
        var keys = order[viewer] ?? []
        keys.removeAll { $0 == key }
        keys.append(key)
        places[viewer, default: [:]][key] = place
        if keys.count > limit { places[viewer]?[keys.removeFirst()] = nil }
        order[viewer] = keys
    }
}

/// Scrolls `scroll` to `origin` once its document is tall enough, for a viewer that fills in after it shows (a
/// notebook parses off the main thread). It watches only until then, or until it is dropped.
@MainActor final class PendingScroll {
    private weak var scroll: NSScrollView?
    private let origin: CGPoint
    private var observer: NSObjectProtocol?

    init(_ scroll: NSScrollView, to origin: CGPoint) {
        self.scroll = scroll
        self.origin = origin
        guard !apply(), let document = scroll.documentView else { return }
        document.postsFrameChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.apply() == true { self?.stop() } }
        }
    }
    isolated deinit { stop() }

    private func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// Scrolls as far toward `origin` as the document allows; true once it got there.
    @discardableResult private func apply() -> Bool {
        guard let scroll, let document = scroll.documentView else { return true }
        let clip = scroll.contentView
        let maxY = max(0, document.frame.height - clip.bounds.height), maxX = max(0, document.frame.width - clip.bounds.width)
        let target = NSPoint(x: min(origin.x, maxX), y: min(origin.y, maxY))
        clip.scroll(to: target)
        scroll.reflectScrolledClipView(clip)
        return target == origin
    }
}

/// "No preview for this file" over a muted explanation, centered (`flex-col items-center justify-center gap-1 px-6`, the
/// detail `max-w-sm text-xs leading-relaxed`): AttachmentFilePreview.tsx's fallback and FontViewer.tsx's error at 6360.
final class FileNoPreviewView: DSView {
    let title = LabelView("No preview for this file", font: DSFont.ui(14, weight: .medium))
    let detail = NSTextField(wrappingLabelWithString: "")
    /// The host's reveal label under the text, `variant="outline" size="sm" className="mt-3"` with the open folder.
    private(set) var reveal: ButtonView?

    init(detail text: String, reveal label: String? = nil, onReveal: (@MainActor () -> Void)? = nil) {
        super.init(frame: .zero)
        title.alignment = .center
        detail.stringValue = text
        detail.font = DSFont.ui(12)
        detail.alignment = .center
        detail.isSelectable = false
        addSubview(title)
        addSubview(detail)
        if let label, let onReveal {
            let button = ButtonView(label, icon: .folderOpen, variant: .outline, size: .sm)
            button.action = onReveal
            addSubview(button)
            reveal = button
            setAccessibilityRole(.group)
        } else {
            setAccessibilityRole(.staticText)
        }
        setAccessibilityLabel("No preview for this file. " + text)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The fallback for a file of no previewable kind: its extension names the app to look for, and a file on this
    /// machine offers the file manager (AttachmentFilePreview.tsx:176-177, 507-528 at 6360).
    static func unsupported(_ path: String, reveal: String? = nil, onReveal: (@MainActor () -> Void)? = nil) -> FileNoPreviewView {
        let base = (path as NSString).lastPathComponent
        let dot = base.lastIndex(of: ".")
        let ext = dot.flatMap { $0 > base.startIndex && base.index(after: $0) < base.endIndex ? String(base[base.index(after: $0)...]) : nil }
        return FileNoPreviewView(detail: ext.map { "Save it to open in an app that supports \($0) files." }
            ?? "Save it to open in an app that supports this format.", reveal: reveal, onReveal: onReveal)
    }

    override func updateLayer() {
        detail.textColor = NSColor(cgColor: Themed.color(\.mutedForeground).cgColor(in: self))
    }

    override func layout() {
        super.layout()
        let width = min(384, max(0, bounds.width - 48))
        let dh = ceil(detail.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 16)
        // `gap-1` plus the button's `mt-3`.
        let buttonSize = reveal?.intrinsicContentSize ?? .zero
        let buttonRoom = reveal == nil ? 0 : 16 + buttonSize.height
        let top = ((bounds.height - (20 + 4 + dh + buttonRoom)) / 2).rounded()
        let titleY = isFlipped ? top : bounds.height - top - 20
        title.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: titleY, width: width, height: 20)
        detail.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: isFlipped ? top + 24 : titleY - 4 - dh, width: width, height: dh)
        reveal?.frame = NSRect(x: ((bounds.width - buttonSize.width) / 2).rounded(),
                               y: isFlipped ? detail.frame.maxY + 16 : detail.frame.minY - 16 - buttonSize.height,
                               width: buttonSize.width, height: buttonSize.height)
    }
}
