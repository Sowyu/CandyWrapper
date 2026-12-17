import AppKit
import DesignSystem
import T3Protocol
import T3Store
import T3Protocol

/// T3's `ChatMarkdown` for one message: all text, rules and boxes drawn into one layer, plus the
/// code block and table buttons as real controls. Height follows the width: `height(forWidth:)`
/// lays out once per width and caches the result until the document changes, so the virtualized
/// timeline can measure rows cheaply. Reuse a view for another message by setting `document`.
// ponytail: one backing layer per message; a very long message gets a large layer. Switch to tiled drawing if memory shows it.
/// A view that opens the files Markdown inside it links to, for Markdown that has no `onOpenFile`
/// of its own. `cwd` is the folder that Markdown resolved its paths against.
@MainActor
public protocol MarkdownFileLinkHost: AnyObject {
    var opensMarkdownFiles: Bool { get }
    func openMarkdownFile(_ meta: FileLinkMeta, inEditor: Bool, cwd: String?)
}

public final class MarkdownView: DSView {
    /// Search changes only the paint of visible rows, never their Markdown layout.
    public var threadFindOccurrence: Int? { didSet { if threadFindOccurrence != oldValue { needsDisplay = true } } }
    public var threadFindQuery = "" { didSet { if threadFindQuery != oldValue { needsDisplay = true } } }
    /// "Run in terminal" on shell code blocks (`onRunShellCommand`, ChatView.tsx:5105-5116): set for a finished assistant
    /// answer in a thread with a project, nil elsewhere.
    public var onRunShellCommand: ((String) -> Void)? {
        didSet { if (oldValue == nil) != (onRunShellCommand == nil) { invalidate() } }
    }
    /// "Use template" on a Codex artifact template card (`onUseArtifactTemplate`, ChatView.tsx:2306-2321). Without it the
    /// card shows no button.
    public var onUseArtifactTemplate: ((CodexDirectives.Template) -> Void)? {
        didSet { if (oldValue == nil) != (onUseArtifactTemplate == nil) { needsLayout = true } }
    }

    /// The owner changes this before recycling the view for a different message.
    public var messageID: String? {
        didSet {
            guard messageID != oldValue else { return }
            unwrappedCode = []; diagramCode = []; renderedMarkdown = []; toggledDetails = []; codeOffsets = [:]
            for reset in copiedResets.values { reset.cancel() }
            copiedResets = [:]
            scrollLatch = nil; thumbDrag = nil
            invalidate()
            // A background layout still running belongs to the last message: its result is dropped when it lands.
            identity += 1
            running = nil
            Self.release([lastLayout].compactMap { $0 })
            lastLayout = nil
        }
    }
    public var onHeightChange: (() -> Void)?

    /// The reader's per-message layout choices, which change the message's height. A recycled view drops them with
    /// `messageID`, so an owner that caches heights keeps them by message and hands them back after setting `messageID`.
    public struct LayoutChoices: Equatable, Sendable {
        public var unwrappedCode: Set<Int> = []
        public var diagramCode: Set<Int> = []
        public var renderedMarkdown: Set<Int> = []
        /// Raw `details` blocks the reader opened or closed (`MarkdownLayout.detailsKey`).
        public var toggledDetails: Set<Int> = []
        public init() {}
    }
    public var layoutChoices: LayoutChoices {
        get {
            var choices = LayoutChoices()
            choices.unwrappedCode = unwrappedCode; choices.diagramCode = diagramCode; choices.renderedMarkdown = renderedMarkdown
            choices.toggledDetails = toggledDetails
            return choices
        }
        set {
            guard newValue != layoutChoices else { return }
            unwrappedCode = newValue.unwrappedCode; diagramCode = newValue.diagramCode; renderedMarkdown = newValue.renderedMarkdown
            toggledDetails = newValue.toggledDetails
            invalidate()
        }
    }
    private var toggledDetails: Set<Int> = []

    /// A link that stays in the message: a `details` summary (`candy-details:`) toggles its block. True when handled.
    func followInternalLink(_ url: URL) -> Bool {
        if url.scheme == nil, url.absoluteString.hasPrefix("#") {
            if let onFragment { onFragment(url.absoluteString); return true }
            // T3 never follows the fragment itself; it scrolls the target to the top (`handleMarkdownFragmentClick`,
            // markdownFragments.ts:55-72), and a link to nothing does nothing.
            if let y = fragmentTop(url.absoluteString), let clip = enclosingScrollView?.contentView {
                scrollToVisible(NSRect(x: 0, y: y, width: 1, height: clip.bounds.height))
            }
            return true
        }
        guard url.scheme == "candy-details", let key = Int(url.absoluteString.dropFirst("candy-details:".count)) else { return false }
        if toggledDetails.contains(key) { toggledDetails.remove(key) } else { toggledDetails.insert(key) }
        invalidate()
        onLayoutChoicesChange?(layoutChoices)
        onHeightChange?()
        return true
    }
    /// A `#fragment` link, for a host that shows this view as one piece of a longer document.
    var onFragment: ((String) -> Void)?
    /// The y of the element `href` (`#…`) names in this message, in drawing order (`MarkdownFragments.target`).
    func fragmentTop(_ href: String) -> CGFloat? {
        guard bounds.width > 0 else { return nil }
        var anchors: [(id: String, y: CGFloat)] = []
        for item in layout(forWidth: bounds.width).items {
            guard case .text(let box, let origin) = item else { continue }
            anchors += box.anchors().map { ($0.id, origin.y + $0.y) }
        }
        guard let id = MarkdownFragments.target(href, in: anchors.map(\.id)) else { return nil }
        return anchors.first { $0.id == id }?.y
    }
    /// A toggle changed `layoutChoices`.
    public var onLayoutChoicesChange: ((LayoutChoices) -> Void)?

    public var document = MarkdownDocument(blocks: []) {
        didSet {
            // T3 reads the wrap setting when a code block mounts (`readInitialWordWrapSetting`, ChatMarkdown.tsx:555-557); a
            // view shown again after the setting changed counts as mounted again.
            let wraps = ClientSettingsStore.shared.current.bool("wordWrap")
            guard document != oldValue || wraps != wrapsCode else { return }
            if fadesNewBlocks, document.blocks.count > oldValue.blocks.count {
                fadeIn(blocks: oldValue.blocks.count..<document.blocks.count)
            }
            clearAssistantSelection()
            if messageID == nil && !fadesNewBlocks {
                unwrappedCode = []; diagramCode = []; renderedMarkdown = []; toggledDetails = []; codeOffsets = [:]
            }
            let previous = wraps == wrapsCode ? cache[bounds.width] : nil
            wrapsCode = wraps
            invalidate(redraw: previous == nil, document: true)
            reusable = previous
            if let previous { redrawChanges(from: previous, oldBlocks: oldValue.blocks) }
            observeDiagrams()
        }
    }

    // VoiceOver reads a message as its plain text; code block buttons and chips stay reachable as children.
    public override func isAccessibilityElement() -> Bool { !document.blocks.isEmpty }
    public override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    public override func accessibilityValue() -> Any? {
        document.blocks.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A streaming answer grows at its end: redraw from the first top-level block that changed
    /// down to the lower of the old and new bottoms, not the whole message.
    private func redrawChanges(from previous: MarkdownLayout, oldBlocks: [MarkdownBlock]) {
        let width = bounds.width
        guard width > 0, let rect = Self.changedRect(previous: previous, oldBlocks: oldBlocks,
                                                      current: layout(forWidth: width), blocks: document.blocks)
        else { needsDisplay = true; return }
        setNeedsDisplay(rect)
    }

    /// Nil when the change moved earlier content (diagrams, wrap toggles, images, a new width), so all of it redraws.
    static func changedRect(previous: MarkdownLayout, oldBlocks: [MarkdownBlock], current: MarkdownLayout, blocks: [MarkdownBlock]) -> NSRect? {
        let first = zip(oldBlocks, blocks).enumerated().first { $1.0 != $1.1 }?.offset ?? min(oldBlocks.count, blocks.count)
        guard previous.width == current.width, previous.blockTops.count == oldBlocks.count, current.blockTops.count == blocks.count,
              previous.blockTops.prefix(first) == current.blockTops.prefix(first)
        else { return nil }
        let top = min(first < oldBlocks.count ? previous.blockTops[first] : previous.height,
                      first < blocks.count ? current.blockTops[first] : current.height)
        // Glyphs and box borders reach a little past a block's top; 8 pt covers descenders and focus rings.
        let y = max(0, top - 8)
        return NSRect(x: 0, y: y, width: current.width, height: max(previous.height, current.height) - y + 8)
    }

    /// Body text color; nil is T3's 80% foreground. Headings, links and code keep their own colors.
    public var bodyColor: NSColor? {
        didSet { if bodyColor != oldValue { invalidate() } }
    }

    /// The body text's size and line height; `.xs` for a question option's preview (#34784).
    public var body = MarkdownBody.chat {
        didSet { if body != oldValue { invalidate() } }
    }

    /// The directory relative file paths resolve against: T3's `markdownCwd`, the thread's worktree
    /// or else the project's workspace root. Path-shaped inline code and file links render as chips.
    public var cwd: String? {
        didSet { if cwd != oldValue { invalidate() } }
    }
    /// False on a host that can't open Windows drive paths: inline `C:\x` stays code, not a chip that opens
    /// nothing, and takes no part in naming other chips (6360 Markdown `windowsDrivePaths`, #55930, #56240).
    public var windowsDrivePaths: Bool? {
        didSet { if windowsDrivePaths != oldValue { invalidate() } }
    }
    /// The host's home folder (ServerConfig `homeDirectory`), which `~/` file links name (6360, #56165).
    public var homeDirectory: String? {
        didSet { if homeDirectory != oldValue { invalidate() } }
    }
    /// Where relative images resolve when it differs from `cwd`: a Markdown file preview's own
    /// folder (`imageBaseDir`, 5258 FileMarkdownPreview.tsx:18-31).
    public var imageBaseDir: String? {
        didSet { if imageBaseDir != oldValue { invalidate() } }
    }
    /// A pull request's or issue's URL when this renders its text. A root-relative image there, like
    /// GitCafe's `/api/attachments/<id>`, loads from the forge, never as a file on the host
    /// (`resolveChangeRequestMediaUrl`, 6347 pullRequestReferences.ts:25-37, wordsHast.ts:955-961).
    public var changeRequestURL: String? {
        didSet { if changeRequestURL != oldValue { invalidate() } }
    }

    /// A plain click on a file chip (`inEditor` false) or a Cmd-click (`inEditor` true). T3 opens the file
    /// in its right files panel (`panelPath`; media in the media viewer, PDF and HTML in the browser
    /// preview when one is available) and Cmd-click opens it in the preferred editor. Without a
    /// handler a click shows the chip's menu, as T3 does when no open action is available.
    public var onOpenFile: ((FileLinkMeta, _ inEditor: Bool) -> Void)?
    /// `onOpenFile`, or else the nearest enclosing view that opens files for the Markdown inside
    /// it, told which folder this Markdown resolved its paths against (a pull request's body, 5258
    /// ChatMarkdown.tsx `panelRoot`, #41073).
    var fileOpener: ((FileLinkMeta, _ inEditor: Bool) -> Void)? {
        if let onOpenFile { return onOpenFile }
        guard let host = sequence(first: superview, next: { $0?.superview }).lazy.compactMap({ $0 as? MarkdownFileLinkHost }).first,
              host.opensMarkdownFiles else { return nil }
        let cwd = cwd
        return { [weak host] meta, inEditor in host?.openMarkdownFile(meta, inEditor: inEditor, cwd: cwd) }
    }

    /// Mermaid fences render as diagrams.
    public var diagramsEnabled = true {
        didSet { if diagramsEnabled != oldValue { invalidate() } }
    }
    /// The reply streams inside its last code fence, which stays code until it closes; every closed fence
    /// already draws its diagram (`isStreaming && !isClosedCodeFence`, ChatMarkdown.tsx:1531, 48b486bd73).
    public var streamsInOpenFence = false {
        didSet { if streamsInOpenFence != oldValue, hasDiagrams { invalidate() } }
    }
    private var diagramCode: Set<Int> = []
    /// A settled agent reply or proposed plan: ```` ```markdown ```` fences offer "Show rendered markdown"
    /// (`previewMarkdownFences`, 6316 TimelineAssistantRows.tsx:78,175, #43101).
    public var previewsMarkdownFences = false {
        didSet { if previewsMarkdownFences != oldValue, hasMarkdownFence { invalidate() } }
    }
    private var renderedMarkdown: Set<Int> = []
    private var hasMarkdownFence: Bool { MarkdownLayout.hasMarkdownFence(document.blocks) }
    // A reply without a Markdown fence keeps its layout key, so it is never laid out again for this.
    private var layoutsFences: Bool { hasDiagrams || (previewsMarkdownFences && hasMarkdownFence) }
    private func fenceChoices() -> MarkdownLayout.Diagrams? {
        layoutsFences ? MarkdownLayout.Diagrams(enabled: diagramsEnabled, palette: .current(dark: effectiveAppearance.isDark), showingCode: diagramCode,
                                                openIndex: streamsInOpenFence ? MarkdownLayout.codeBlockCount(document.blocks) - 1 : nil,
                                                markdownFences: previewsMarkdownFences, renderedMarkdown: renderedMarkdown) : nil
    }
    /// The message streams: a code block it ends with shows without syntax colors until text follows it (`MarkdownLayout`).
    public var streaming = false {
        didSet { if streaming != oldValue { invalidate() } }
    }
    private var diagramObserver: NSObjectProtocol?
    private var hasDiagrams: Bool { document.blocks.contains { if case .code(let l, _, _) = $0 { l.lowercased() == "mermaid" } else { false } } }

    /// A sent message: Find never matches across one of its line breaks.
    public var findStopsAtLineBreaks = false

    /// Parses and shows `markdown`. User messages pass `preservesLineBreaks` and `escapesHTML`.
    public func setMarkdown(_ markdown: String, preservesLineBreaks: Bool = false, escapesHTML: Bool = false) {
        findStopsAtLineBreaks = preservesLineBreaks
        document = MarkdownDocument(parsing: markdown, preservesLineBreaks: preservesLineBreaks, escapesHTML: escapesHTML,
                                    math: ClientSettingsStore.shared.current.bool("mathRenderingEnabled"))
    }

    public var inlineSkills: [ServerProviderSkill] = [] { didSet { if inlineSkills != oldValue { invalidate() } } }
    /// Draws `t3-context://` links as T3's context chips (user messages); nil shows their labels as text.
    public var contextChips: MarkdownContextChips? { didSet { if contextChips != oldValue { invalidate() } } }
    /// A click on an interactive context chip other than a terminal excerpt, which opens its own popover.
    public var onContextChip: ((MarkdownContextChip.Action, NSView) -> Void)?
    /// An image attachment decoded at a pixel side, for the image chip's thumbnail and accent.
    public var contextImageLoader: (@Sendable (_ attachmentId: String, _ side: Int) async -> CGImage?)?
    private var contextChipViews: [ContextChipHitView] = []
    private var hoveredContextChip: Int? {
        didSet {
            guard hoveredContextChip != oldValue else { return }
            if window != nil, !Motion.reduced, let layer { Motion.crossfade(layer) }
            needsDisplay = true
        }
    }
    /// Indices of code blocks whose wrap toggle flipped `wrapsCode`.
    private var unwrappedCode: Set<Int> = []
    private var wrapsCode = true
    /// `scrollLeft` of each code block body with wrapping off, by code block index. Clamped where it is read, so a
    /// narrower width or shorter code needs no fix-up.
    private(set) var codeOffsets: [Int: CGFloat] = [:]
    private var cache: [CGFloat: MarkdownLayout] = [:]
    /// Measuring and drawing can alternate widths. Keep those two, and release widths a panel slide passed.
    private var cachedWidths: [CGFloat] = []
    /// The layout before the last document change, whose unchanged leading blocks the next layout
    /// at its width keeps. Only a document change sets it; any other invalidation drops it.
    private var reusable: MarkdownLayout?
    private var buttons: [ButtonView] = []
    /// The control each pooled button shows, by position in `buttons`.
    private var buttonControls: [Int] = []
    private func button(forControl index: Int) -> ButtonView? { buttonControls.firstIndex(of: index).map { buttons[$0] } }
    private var chipViews: [FileChipHitView] = []
    public var audioPlayback: InlineAudioPlayback? {
        didSet {
            guard audioPlayback !== oldValue else { return }
            audioViews.values.forEach { $0.releasePlayer(); $0.removeFromSuperview() }
            audioViews = [:]
            needsLayout = true
        }
    }
    private var audioViews: [String: ThreadMediaAttachmentView] = [:]
    private var mediaVisible = true
    public func setMediaVisible(_ visible: Bool) {
        mediaVisible = visible
        audioViews.values.forEach { $0.setVisible(visible) }
        updateMediaPriority()
    }

    /// Tells the image queue which of this message's pictures are on screen and how recent they are (lower in the
    /// window is more recent). Runs on each layout and each timeline scroll pass.
    private func updateMediaPriority() {
        let shown = mediaVisible && window != nil ? visibleRect : .zero
        for view in imageViews {
            guard let key = view.key, !key.hasPrefix("diagram-") else { continue }
            MediaPriority.mark(key, view: view, visible: !shown.isEmpty && view.frame.intersects(shown))
        }
    }
    private var imageViews: [AsyncImageView] = []
    private var imageItems: [ExpandedImagePreviewView.Item] = []
    private var linkViews: [MarkdownLinkHitView] = []

    /// Opens, menus and previews web links for every Markdown view (the app sets it: it knows the
    /// open thread, the browser panel and the pull request reads). Without one a click opens the
    /// system browser and the menu offers that and Copy Link.
    public static var onOpenCitation: ((ThreadAssistantCitation) -> Void)?
    /// Opens a workflow run in the app for a `/workflows?env=…&run=…` link (ChatMarkdown.tsx at 6347, #54101). Set by the app.
    public static var onOpenWorkflowRun: ((_ environmentId: String, _ runId: String) -> Void)?
    /// `parseWorkflowRunHref` (shared/workflowRunLinks.ts at 6347).
    static func workflowRun(_ href: String) -> (environmentId: String, runId: String)? {
        guard href.hasPrefix("/workflows?") else { return nil }
        let query = href.dropFirst("/workflows?".count).split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let items = URLComponents(string: "?" + query)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let env = value("env"), !env.trimmingCharacters(in: .whitespaces).isEmpty,
              let run = value("run"), !run.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return (env, run)
    }
    /// A workflow run link opens in the app; false for any other link.
    static func openWorkflowRun(_ url: URL) -> Bool {
        guard let run = workflowRun(url.absoluteString), let open = onOpenWorkflowRun else { return false }
        open(run.environmentId, run.runId)
        return true
    }
    /// The file chip menu's shell items for the open thread (ChatMarkdown.tsx:2335-2397): the preferred editor's
    /// "Open in ..." and the reveal label, each nil when the environment cannot run it. Set by the app.
    public static var fileChipShell: (() -> (openLabel: String?, revealLabel: String?))?
    /// "Open in <editor>": the chip's target path in the preferred editor (`openInPreferredEditor`).
    public static var onOpenFileInEditor: ((FileLinkMeta) -> Void)?
    /// "Reveal in Finder": the chip's file in the server's file manager (`revealMarkdownFileInFileManager`).
    public static var onRevealFile: ((FileLinkMeta) -> Void)?
    /// The file a link names once the workspace lookup found it (`resolveHostPath`), which "Preview media" opens
    /// (ChatMarkdown.tsx at 6360, e0bd19215b). Nil, or no match, keeps the link as written.
    public static var resolveCitedFile: (@MainActor (FileLinkMeta) async -> FileLinkMeta?)?
    /// "Open diff": the action that opens the chip's file in the thread's diff, nil when no turn changed it. Gets
    /// the Markdown view's cwd, so a link from another folder offers no diff.
    public static var resolveOpenInDiff: ((FileLinkMeta, String?) -> (() -> Void)?)?
    /// False in a side chat, whose links the route thread's diff can't show.
    public var offersOpenInDiff = true
    /// Whether the open thread can show a browser tab (`canOperatePreview && isPreviewAvailableFor`).
    public static var canOpenFileInBrowser: (() -> Bool)?
    /// "Open in integrated browser": an HTML or PDF file as a signed asset URL in a new tab (`openFileInPreview`).
    public static var onOpenFileInBrowser: ((FileLinkMeta) -> Void)?
    public static weak var linkHandler: MarkdownLinkHandler?
    /// The hover card a thread chip shows in place of its "Open thread" tooltip (5258 ThreadContextChip.tsx:15,
    /// ThreadChipHoverCard.tsx, #38895): the sidebar's card with the project, branch, model and pull requests. The app
    /// answers by the chip's `openThread` destination, nil for a thread it cannot describe.
    public static var threadHoverCard: (@MainActor (String) -> SidebarThreadHoverCardModel?)?
    private var hoveredChip: Int? {
        didSet {
            guard hoveredChip != oldValue else { return }
            // `[a&]:transition-colors` (ContextChip.tsx:26): the chip's border fades. Only the chip differs
            // between the two images, so a cross-fade of the text layer fades just its border.
            if window != nil, !Motion.reduced, let layer { Motion.crossfade(layer) }
            needsDisplay = true
        }
    }
    private var copiedResets: [Int: DispatchWorkItem] = [:]

    public override var wantsUpdateLayer: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.isOpaque = false
    }

    /// A closed thread's long answer frees its layouts in the background, not as the view goes.
    isolated deinit {
        let dropped = Array(cache.values) + [lastLayout, reusable].compactMap { $0 }
        cache = [:]; lastLayout = nil; reusable = nil
        Self.release(dropped)
        imageProgressObservers.forEach(NotificationCenter.default.removeObserver)
    }

    public override func fontRuntimeDidChange() {
        super.fontRuntimeDidChange()
        invalidate()
    }

    /// `document`: only the text changed, so a streaming answer may still extend a layout of its earlier text.
    private func invalidate(redraw: Bool = true, document: Bool = false) {
        if !document { inputs += 1 }
        let dropped = Array(cache.values) + [lastLayout].compactMap { $0 }
        if let shown = cache[bounds.width] ?? cache.values.first { lastLayout = shown }
        generation += 1
        pendingCache = nil
        cache.removeAll()
        Self.release(dropped)
        cachedWidths.removeAll()
        reusable = nil
        invalidateIntrinsicContentSize()
        needsLayout = true
        if redraw { needsDisplay = true }
    }

    /// Height changes follow the document, which redraws what moved; a new width redraws everything.
    public override var redrawsOnResize: Bool { false }

    /// Re-lays out when a diagram this message shows finished rendering.
    private func observeDiagrams() {
        guard hasDiagrams else {
            if let diagramObserver { NotificationCenter.default.removeObserver(diagramObserver); self.diagramObserver = nil }
            return
        }
        guard diagramObserver == nil else { return }
        diagramObserver = NotificationCenter.default.addObserver(forName: MermaidDiagrams.didRender, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // A `picture` picks its source by the view's appearance (markdownHast.ts:122-145).
        if hasDiagrams || MarkdownLayout.hasThemedImage(document.blocks) { invalidate() }
    }

    // MARK: Background layout

    /// The owner sets this for long message text: a layout this view has no reuse for runs off the main thread, and until
    /// it lands the view keeps showing its last layout, or reserves `pendingHeight` blank.
    public var laysOutInBackground = false
    /// The height to reserve while a background parse or layout runs and nothing was shown yet (the timeline's estimate).
    public var pendingHeight: ((CGFloat) -> CGFloat)?
    /// The last layout this view had, which stands in while the next one is made in the background.
    private var lastLayout: MarkdownLayout?
    /// Bumped by every change that drops the cache, so a background layout for older inputs is not cached.
    private var generation = 0
    /// The background layout running: its width and token. One runs at a time, so a live resize lays out the width it
    /// ends on, not every width it passes.
    private var running: (width: CGFloat, token: Int)?
    private var jobs = 0
    /// Bumped when the view starts showing another message, and by every change other than the text, so a result that
    /// lands later is never shown for another message or extended under other settings.
    private var identity = 0
    private var inputs = 0
    /// Whether the view shows a stand-in for `width` (tests, and the owner's "ready" check).
    public func isPending(forWidth width: CGFloat) -> Bool { cache[width] == nil && running != nil }

    /// The reserved height for the last width asked, until the inputs change.
    private var pendingCache: (width: CGFloat, height: CGFloat)?
    private func reservedHeight(_ width: CGFloat) -> CGFloat {
        if let pendingCache, pendingCache.width == width { return pendingCache.height }
        let height = pendingHeight?(width) ?? 0
        pendingCache = (width, height)
        return height
    }

    /// The last layout of this message, at whatever width it had: a resize shows the old wrap for a moment, not a gap.
    private func standIn(_ width: CGFloat) -> MarkdownLayout {
        if let lastLayout, !lastLayout.items.isEmpty { return lastLayout }
        return MarkdownLayout(placeholderWidth: width, height: document.blocks.isEmpty ? 0 : reservedHeight(width))
    }

    /// Starts the background layout for `width` unless one is running. A run that lands stale starts the next one, except
    /// for a streaming answer, whose next layout reuses its blocks and lays out only the new end on the main thread.
    private func layoutInBackground(_ width: CGFloat, make: @escaping @Sendable () -> MarkdownLayout) {
        guard running == nil else { return }
        let started = generation, startedIdentity = identity, startedInputs = inputs, startedTheme = (ThemeRuntime.generation, FontRuntime.generation)
        jobs += 1
        let token = jobs
        nonisolated(unsafe) let appearance = effectiveAppearance
        let design = ThreadDesign.uses3814(dark: appearance.isDark)
        // A scoped design (layout tests, always nil in the app) must reach the layout this view makes again when the
        // theme changed meanwhile, which runs below, outside the caller's task.
        let scoped = ThreadDesign.layoutUses3814
        running = (width, token)
        DispatchQueue.global(qos: .userInitiated).async {
            let made = ThreadDesign.layout(in: appearance, design: design, make)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { ThreadDesign.$layoutUses3814.withValue(scoped) {
                    // Whoever drops it last, the layout is freed in the background, even if this view went meanwhile.
                    Self.release([made])
                    guard let self else { return }
                    if self.running?.token == token { self.running = nil }
                    guard self.identity == startedIdentity else { self.needsLayout = true; return }
                    // The theme or the fonts changed while it ran, so it may have read either one's metrics: lay out again.
                    guard (ThemeRuntime.generation, FontRuntime.generation) == startedTheme else { _ = self.layout(forWidth: width); return }
                    Self.release([self.lastLayout].compactMap { $0 })
                    self.lastLayout = made
                    if self.generation == started {
                        self.store(made, width)
                    } else if self.streaming, self.inputs == startedInputs, self.reusable == nil {
                        // A streaming answer grew meanwhile: its next layout keeps these blocks and lays out the new end here.
                        self.reusable = made
                    }
                    self.invalidateIntrinsicContentSize()
                    self.needsLayout = true
                    self.needsDisplay = true
                    self.onHeightChange?()
                } }
            }
        }
    }

    private func store(_ made: MarkdownLayout, _ width: CGFloat) {
        Self.release([cache.updateValue(made, forKey: width)].compactMap { $0 })
        cachedWidths.removeAll { $0 == width }
        cachedWidths.append(width)
        if cachedWidths.count > 2 { Self.release([cache.removeValue(forKey: cachedWidths.removeFirst())].compactMap { $0 }) }
    }

    /// Frees long layouts on a background queue: a megabyte answer's layout holds tens of thousands of text boxes, and
    /// freeing them took the main thread a quarter of a second. Layouts still referenced elsewhere just stay alive. The
    /// short delay lets the caller drop its own references first, so the background queue holds the last one.
    static func release(_ layouts: [MarkdownLayout]) {
        guard layouts.contains(where: { $0.items.count >= 2_000 }) else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) { withExtendedLifetime(layouts) {} }
    }

    public func layout(forWidth width: CGFloat) -> MarkdownLayout {
        ThreadDesign.layout(in: effectiveAppearance) { layoutWithCurrentAppearance(forWidth: width) }
    }

    private func layoutWithCurrentAppearance(forWidth width: CGFloat) -> MarkdownLayout {
        if let hit = cache[width] {
            if cachedWidths.last != width {
                cachedWidths.removeAll { $0 == width }
                cachedWidths.append(width)
            }
            return hit
        }
        let reuse = reusable?.width == width ? reusable : nil
        if laysOutInBackground {
            // One run per width at a time; the view shows its stand-in meanwhile.
            guard running == nil else { return standIn(width) }
            // A streaming answer extends its last layout; anything else lays out whole.
            nonisolated(unsafe) let reuse = streaming ? reuse : nil
            if reuse != nil { reusable = nil }
            // Everything the layout reads on the main thread is captured here; the rest is plain values.
            let diagrams = fenceChoices()
            nonisolated(unsafe) let contexts = contextChips
            nonisolated(unsafe) let bodyColor = bodyColor
            let body = body
            let document = document, skills = inlineSkills, wrapsCode = wrapsCode, unwrappedCode = unwrappedCode, cwd = cwd, drivePaths = windowsDrivePaths, home = homeDirectory,
                runsShell = onRunShellCommand != nil, streaming = streaming, toggledDetails = toggledDetails, isDark = effectiveAppearance.isDark,
                imageRoot = imageBaseDir, imageBase = changeRequestURL
            layoutInBackground(width) {
                MarkdownLayout(document: MarkdownContextChips.modelDocument(MarkdownContextChips.document(MarkdownInlineSkills.document(document, skills: skills), hiddenContextIds: contexts?.inlineAudioContextIds ?? []), models: contexts?.models ?? [:]), width: width,
                               wrapsCode: wrapsCode, unwrappedCode: unwrappedCode, bodyColor: bodyColor, cwd: cwd, windowsDrivePaths: drivePaths, home: home,
                               diagrams: diagrams, contexts: contexts, runsShell: runsShell, streaming: streaming,
                               reusing: reuse, parallel: true, body: body, toggledDetails: toggledDetails, isDark: isDark,
                               imageRoot: imageRoot, imageBase: imageBase)
            }
            return standIn(width)
        }
        let diagrams = fenceChoices()
        let made = MarkdownLayout(document: MarkdownContextChips.document(MarkdownInlineSkills.document(document, skills: inlineSkills), hiddenContextIds: contextChips?.inlineAudioContextIds ?? []), width: width,
                                  wrapsCode: wrapsCode, unwrappedCode: unwrappedCode, bodyColor: bodyColor, cwd: cwd, windowsDrivePaths: windowsDrivePaths, home: homeDirectory, diagrams: diagrams, contexts: contextChips,
                                  runsShell: onRunShellCommand != nil,
                                  streaming: streaming, reusing: reuse, body: body, toggledDetails: toggledDetails,
                                  isDark: effectiveAppearance.isDark, imageRoot: imageBaseDir, imageBase: changeRequestURL)
        if reuse != nil { reusable = nil }
        store(made, width)
        lastLayout = made
        return made
    }

    public func height(forWidth width: CGFloat) -> CGFloat {
        // An empty document of a long answer is its text still parsing in the background.
        document.blocks.isEmpty ? (laysOutInBackground ? reservedHeight(width) : 0) : layout(forWidth: width).height
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: bounds.width > 0 ? height(forWidth: bounds.width) : NSView.noIntrinsicMetric)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width, oldHeight = frame.height
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize(); needsDisplay = true }
        // The strip a taller frame uncovers; the document change already marked what moved.
        else if newSize.height > oldHeight { setNeedsDisplay(NSRect(x: 0, y: oldHeight, width: newSize.width, height: newSize.height - oldHeight)) }
    }

    // MARK: Streaming fade

    /// T3 fades each top-level block a streaming answer adds, opacity 0 to 1 over 600ms `ease-out`
    /// (`index.css:2007-2020`, gated on `data-streaming` so history never replays it). The owner sets
    /// this only while the same message streams. The fade is a mask: one opaque band above the new
    /// blocks and one band per new block whose opacity animates, so chips and buttons fade with it.
    public var fadesNewBlocks = false
    private(set) var fadeMask: CALayer?
    private(set) var fadeBands: [(block: Int, layer: CALayer)] = []
    /// When each band in `fadeBands` started fading.
    private var fadeStarts: [CFTimeInterval] = []
    private var fadeEnd: CFTimeInterval = 0
    /// CSS `ease-out`.
    private static let easeOut = CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1)

    private func fadeIn(blocks: Range<Int>) {
        guard window != nil, !Motion.reduced, let layer else { return }
        let mask: CALayer
        if let fadeMask { mask = fadeMask } else {
            mask = CALayer()
            mask.addSublayer(CALayer()) // the settled band above the fading blocks
            fadeMask = mask
            layer.mask = mask
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A steady stream never pauses long enough to drop the mask, so bands that finished fading go now: fully opaque,
        // they look like the settled band above them.
        let now = CACurrentMediaTime()
        var finished = 0
        while finished < fadeStarts.count, fadeStarts[finished] + 0.6 <= now { fadeBands[finished].layer.removeFromSuperlayer(); finished += 1 }
        fadeBands.removeFirst(finished); fadeStarts.removeFirst(finished)
        // Blocks that arrive together fade together: past a few, one band covers them all and looks the same.
        let starts = blocks.count > 32 ? [blocks.lowerBound] : Array(blocks)
        for block in starts {
            let band = CALayer()
            band.backgroundColor = CGColor(gray: 0, alpha: 1)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.6
            fade.timingFunction = Self.easeOut
            band.add(fade, forKey: "opacity")
            mask.addSublayer(band)
            fadeBands.append((block, band))
            fadeStarts.append(now)
        }
        fadeEnd = CACurrentMediaTime() + 0.6
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, CACurrentMediaTime() >= self.fadeEnd else { return }
                self.cancelBlockFades()
            }
        }
        needsLayout = true
    }

    /// Drops any running fade at once, for a recycled view that now shows another message.
    public func cancelBlockFades() {
        guard fadeMask != nil else { return }
        layer?.mask = nil
        fadeMask = nil
        fadeBands = []
        fadeStarts = []
    }

    private func layoutFadeMask() {
        guard let mask = fadeMask, let first = fadeBands.first else { return }
        let tops = bounds.width > 0 ? layout(forWidth: bounds.width).blockTops : []
        guard tops.count == document.blocks.count, first.block < tops.count else { cancelBlockFades(); return }
        // Wide margins: glyphs, rings and shadows that reach past the bounds stay visible.
        let margin: CGFloat = 400
        let x = -margin, w = bounds.width + 2 * margin
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        mask.sublayers?.first?.backgroundColor = CGColor(gray: 0, alpha: 1)
        mask.sublayers?.first?.frame = CGRect(x: x, y: -margin, width: w, height: tops[first.block] + margin)
        for (i, band) in fadeBands.enumerated() {
            let top = band.block < tops.count ? tops[band.block] : bounds.height
            let bottom = i + 1 < fadeBands.count ? min(tops.count > fadeBands[i + 1].block ? tops[fadeBands[i + 1].block] : bounds.height, bounds.height + margin)
                                                 : bounds.height + margin
            band.layer.frame = CGRect(x: x, y: top, width: w, height: max(0, bottom - top))
        }
        CATransaction.commit()
    }

    // MARK: Controls

    public override func layout() {
        super.layout()
        hitWindow = nil
        layoutFadeMask()
        layoutChips()
        layoutContextChips()
        layoutLinks()
        layoutImages()
        let controls = bounds.width > 0 ? layout(forWidth: bounds.width).controls : []
        let shown = shownIndices(controls.map(\.frame))
        while buttons.count < shown.count {
            let button = ButtonView(icon: .copy, variant: .ghostMuted, size: .iconXs)
            button.iconSize = 12
            addSubview(button)
            buttons.append(button)
        }
        buttonControls = Array(shown)
        for (slot, button) in buttons.enumerated() {
            guard slot < shown.count else { button.isHidden = true; continue }
            let i = shown[slot], control = controls[i]
            button.isHidden = false
            button.frame = control.frame
            if button.title != control.title { button.title = control.title }
            let icon = copiedResets[i] == nil ? control.icon : .check
            if button.icon != icon { button.icon = icon }
            if button.variant != control.variant { button.variant = control.variant }
            if button.size != control.size { button.size = control.size }
            button.setTooltip(nil)
            switch control.action {
            case .copy(let text):
                button.setAccessibilityLabel("Copy")
                button.action = { [weak self] in self?.copy(text, button: i) }
            case .copyTable(let table):
                let label = copiedResets[i] == nil ? "Copy table" : "Copied"
                button.setAccessibilityLabel(label)
                button.setTooltip(label)
                button.action = { [weak self] in self?.showTableCopy(table, button: i) }
            case .runShell(let command):
                button.setAccessibilityLabel("Run in terminal")
                button.setTooltip("Run in terminal")
                button.action = { [weak self] in self?.onRunShellCommand?(command) }
            case .toggleWrap(let index):
                button.setAccessibilityLabel(wrapsCode != unwrappedCode.contains(index) ? "Disable line wrap" : "Wrap lines")
                button.action = { [weak self] in self?.toggleWrap(index) }
            case .toggleDiagram(let index):
                let label = diagramCode.contains(index) ? "Show diagram" : "Show code"
                button.setAccessibilityLabel(label)
                button.setTooltip(label)
                button.action = { [weak self] in self?.toggleDiagram(index) }
            case .toggleMarkdown(let index):
                let label = renderedMarkdown.contains(index) ? "Show markdown source" : "Show rendered markdown"
                button.setAccessibilityLabel(label)
                button.setTooltip(label)
                button.action = { [weak self] in self?.toggleRenderedMarkdown(index) }
            case .useTemplate(let template):
                button.setAccessibilityLabel("Use template")
                button.isHidden = onUseArtifactTemplate == nil
                button.action = { [weak self] in self?.onUseArtifactTemplate?(template) }
            case .retryDiagram(let code):
                button.setAccessibilityLabel("Retry")
                button.action = { [weak self] in
                    guard let self else { return }
                    MermaidDiagrams.shared.retry(code, palette: .current(dark: self.effectiveAppearance.isDark))
                }
            }
        }
    }

    // MARK: Hit views near the viewport

    /// A long message (an 8,000 code block reply has 25,000 buttons and link areas) keeps hit views only for what lies
    /// within this distance of the visible rect, and places them again as the reader scrolls.
    static let hitViewMargin: CGFloat = 600
    /// Messages with up to this many hit regions of a kind keep a view for every one.
    static let hitViewsAll = 200
    /// The y range hit views cover now; nil while every region has one.
    private var hitWindow: ClosedRange<CGFloat>?
    private var clipObserver: NSObjectProtocol?

    /// The indices of `frames` that get a view: all of them, or those near the visible rect in a long message.
    private func shownIndices(_ frames: [CGRect]) -> [Int] {
        guard frames.count > Self.hitViewsAll else { return Array(frames.indices) }
        let visible = visibleRect
        let window = (visible.isEmpty ? 0 : visible.minY - Self.hitViewMargin)...(visible.isEmpty ? Self.hitViewMargin : visible.maxY + Self.hitViewMargin)
        hitWindow = window
        observeClip()
        return frames.indices.filter { frames[$0].maxY >= window.lowerBound && frames[$0].minY <= window.upperBound }
    }

    /// Places the hit views again once the visible rect comes within half the margin of the covered range's edge.
    private func observeClip() {
        guard clipObserver == nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.hitWindow else { return }
                let visible = self.visibleRect, slack = Self.hitViewMargin / 2
                if visible.isEmpty || visible.minY < window.lowerBound + slack && window.lowerBound > 0 || visible.maxY > window.upperBound - slack {
                    self.needsLayout = true
                }
            }
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver); self.clipObserver = nil }
    }

    /// Hit regions move and clip with the table content, including after a scroll without relayout.
    private func visibleFrame(_ frame: CGRect) -> CGRect {
        for scroller in codeScrollers where scroller.index < 0 {
            let viewport = scroller.viewport
            if frame.midY >= viewport.minY && frame.midY < viewport.maxY {
                let moved = frame.offsetBy(dx: -codeOffset(scroller.index, viewport, scroller.contentWidth), dy: 0)
                let clipped = moved.intersection(viewport)
                return clipped.isNull ? .zero : clipped
            }
        }
        return frame
    }

    /// A picture moves with its table's content, and a mask cuts what scrolled out, so it keeps its shape.
    private func placePicture(_ view: NSView, at frame: CGRect) {
        guard let table = codeScrollers.first(where: { $0.index < 0 && $0.contentWidth > $0.viewport.width && frame.midY >= $0.viewport.minY && frame.midY < $0.viewport.maxY }) else {
            view.frame = frame
            view.layer?.mask = nil
            return
        }
        let moved = frame.offsetBy(dx: -codeOffset(table.index, table.viewport, table.contentWidth), dy: 0)
        view.frame = moved
        guard moved.minX < table.viewport.minX || moved.maxX > table.viewport.maxX else { view.layer?.mask = nil; return }
        let mask = view.layer?.mask ?? CALayer()
        mask.backgroundColor = .black
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = CGRect(x: table.viewport.minX - moved.minX, y: 0, width: table.viewport.width, height: moved.height)
        if view.layer?.mask !== mask { view.layer?.mask = mask }
        CATransaction.commit()
    }

    /// One transparent view per file chip: pointer cursor, hover, tooltip, click and context menu.
    private func layoutChips() {
        let chips = bounds.width > 0 ? layout(forWidth: bounds.width).fileChips : []
        let shown = shownIndices(chips.map(\.frame))
        while chipViews.count < shown.count {
            let view = FileChipHitView(owner: self, index: chipViews.count)
            addSubview(view)
            chipViews.append(view)
        }
        for (slot, view) in chipViews.enumerated() {
            guard slot < shown.count else { view.isHidden = true; continue }
            let i = shown[slot]
            view.index = i
            view.isHidden = false
            view.frame = visibleFrame(chips[i].frame)
            view.chip = chips[i]
        }
        if let hovered = hoveredChip, hovered >= chips.count { hoveredChip = nil }
    }

    /// One transparent view per context chip: cursor and hover for interactive chips, tooltip, click.
    private func layoutContextChips() {
        let chips = bounds.width > 0 ? layout(forWidth: bounds.width).contextChips : []
        let shown = shownIndices(chips.map(\.frame))
        while contextChipViews.count < shown.count {
            let view = ContextChipHitView(owner: self, index: contextChipViews.count)
            addSubview(view)
            contextChipViews.append(view)
        }
        for (slot, view) in contextChipViews.enumerated() {
            guard slot < shown.count else { view.isHidden = true; continue }
            let i = shown[slot]
            view.index = i
            view.isHidden = false
            view.frame = visibleFrame(chips[i].frame)
            view.chip = chips[i]
        }
        if let hovered = hoveredContextChip, hovered >= chips.count { hoveredContextChip = nil }
        loadContextThumbnails(chips)
        if !observesProjectIcons, chips.contains(where: { $0.look.project != nil }) {
            // A thread chip draws its project's monogram until the icon file arrives.
            observesProjectIcons = true
            NotificationCenter.default.addObserver(self, selector: #selector(projectIconsChanged), name: ProjectIconStore.didChange, object: nil)
        }
    }

    private var observesProjectIcons = false
    @objc private func projectIconsChanged() { needsDisplay = true }

    /// Loads each image chip's thumbnail once, then redraws with the picture and its average color.
    private func loadContextThumbnails(_ chips: [MarkdownContextChip]) {
        guard let loader = contextImageLoader else { return }
        for id in chips.compactMap(\.imageAttachmentId) where MarkdownContextChips.thumbnails[id] == nil
            && !MarkdownContextChips.loading.contains(id) && !MarkdownContextChips.failed.contains(id) {
            MarkdownContextChips.loading.insert(id)
            Task { [weak self] in
                let image = await loader(id, 32)
                MarkdownContextChips.loading.remove(id)
                guard let image else { MarkdownContextChips.failed.insert(id); return }
                MarkdownContextChips.thumbnails[id] = (image, MarkdownContextChips.averageColor(image))
                self?.needsDisplay = true
            }
        }
    }

    fileprivate func contextChipHover(_ index: Int, _ inside: Bool) {
        if inside { hoveredContextChip = index } else if hoveredContextChip == index { hoveredContextChip = nil }
    }

    fileprivate func contextChipClicked(_ chip: MarkdownContextChip, view: NSView) {
        if case .skill(let stored) = chip.action {
            let skill = inlineSkills.first { $0.name == stored.name } ?? stored
            let open: (() -> Void)? = skill.path.isEmpty || fileOpener == nil ? nil : { [weak self] in
                let path = skill.path
                self?.fileOpener?(FileLinkMeta(filePath: path, targetPath: path, workspaceRelativePath: path,
                    basename: (path as NSString).lastPathComponent, line: nil, column: nil), false)
            }
            SkillDetailsView.show(skill: skill, from: view, onViewInstructions: open)
            return
        }
        if case .terminal(let record) = chip.action {
            PopoverView(content: TerminalContextDetailsView(record: record), padding: .compact, width: .lg)
                .show(from: view, placement: PopupPlacement(side: .top, align: .center, sideOffset: 4, fallbackAxisSide: .end))
            return
        }
        if case .reviewComment(let record) = chip.action {
            PopoverView(content: ReviewCommentDetailsView(record: record), padding: .compact, width: .lg)
                .show(from: view, placement: PopupPlacement(side: .top, align: .center, sideOffset: 4, fallbackAxisSide: .end))
            return
        }
        onContextChip?(chip.action, view)
    }

    /// One transparent view per line a web link touches: pointer cursor, click, menu, hover.
    private func layoutLinks() {
        let links = bounds.width > 0 ? layout(forWidth: bounds.width).links : []
        let shown = shownIndices(links.map(\.frame))
        while linkViews.count < shown.count {
            let view = MarkdownLinkHitView(owner: self)
            addSubview(view)
            linkViews.append(view)
        }
        for (slot, view) in linkViews.enumerated() {
            guard slot < shown.count else { view.isHidden = true; continue }
            let i = shown[slot]
            view.isHidden = false
            view.frame = visibleFrame(links[i].frame)
            view.url = links[i].url
        }
    }

    /// ChatMarkdown.tsx:1320-1347, 3180-3297 and MermaidDiagram.tsx:204-216: images share the gallery. Web and
    /// `data:` sources load directly, host paths through a signed asset URL (`media-file`), others never load.
    /// A decoded image reports its natural size, and the message lays out again around its own box.
    private func layoutImages() {
        imageItems = []
        var placed: [(frame: CGRect, radius: CGFloat, fallback: String)] = []
        imageKeys = []
        var audioKeys: Set<String> = []
        if bounds.width > 0 {
            for item in layout(forWidth: bounds.width).images {
                switch item {
                case .remoteImage(let url, let alt, let rect):
                    let source = MarkdownImageSource.classify(MarkdownImageSource.changeRequestMedia(url.absoluteString, base: changeRequestURL),
                                                              workspaceRoot: imageBaseDir ?? cwd)
                    if InlineAudioSource.isAudio(name: url.absoluteString), source != .blocked {
                        let key = source.key
                        audioKeys.insert(key)
                        let view: ThreadMediaAttachmentView
                        if let existing = audioViews[key] { view = existing }
                        else {
                            let open: (() -> Void)?
                            if case .workspaceFile(let path) = source {
                                open = { [weak self] in
                                    guard let self, let meta = FileLinks.resolveLink(path, cwd: self.cwd) else { return }
                                    self.fileOpener?(meta, false)
                                }
                            } else { open = nil }
                            view = ThreadMediaAttachmentView(id: key, name: url.scheme == "data" || url.lastPathComponent.isEmpty ? (alt.isEmpty ? "Audio" : alt) : url.lastPathComponent,
                                audio: true, loader: { _ in
                                    switch source {
                                    case .workspaceFile(let path): return await MarkdownImages.audioURL(path)
                                    case .direct(let uri): return URL(string: uri.hasPrefix("//") ? "https:" + uri : uri)
                                    case .blocked: return nil
                                    }
                                }, playback: audioPlayback, onOpen: open)
                            audioViews[key] = view
                            addSubview(view)
                        }
                        view.frame = rect
                        view.setVisible(mediaVisible)
                        continue
                    }
                    let key = source.key
                    let reference: MediaReference? = switch source {
                    case .workspaceFile(let path): MediaReference.file(path, workspaceRoot: imageBaseDir ?? cwd)
                    case .direct(let uri): MediaReference.link(uri)
                    case .blocked: nil
                    }
                    let failed = source == .blocked || MarkdownImages.failed.contains(key)
                    imageItems.append(.init(key: key.isEmpty ? "blocked-\(imageItems.count)" : key, name: alt.isEmpty ? "image" : alt,
                                            load: MarkdownImages.loader(source, scope: MarkdownImages.cacheScope), reference: reference))
                    imageKeys.insert(key)
                    let sized = MarkdownImages.sizes[key] != nil && !failed
                    placed.append((rect, sized ? (source.framed ? 9 : 0) : 10, failed ? MarkdownImages.unavailableLabel(alt, detail: MarkdownImages.missingFileAccess.contains(key) ? MarkdownImages.missingFileAccessMessage : nil) : ""))
                case .image(let image, let rect):
                    imageItems.append(.init(key: "diagram-\(imageItems.count)-\(ObjectIdentifier(image))", name: "Diagram", load: { _ in image }))
                    placed.append((rect, 10, "Image unavailable. The file may have been moved or deleted."))
                default: break
                }
            }
        }
        observeImageSizes()
        for key in Array(audioViews.keys) where !audioKeys.contains(key) {
            audioViews[key]?.releasePlayer()
            audioViews.removeValue(forKey: key)?.removeFromSuperview()
        }
        while imageViews.count > placed.count { imageViews.removeLast().removeFromSuperview() }
        while imageViews.count < placed.count {
            let view = AsyncImageView(); view.cover = false
            // `text-xs text-muted-foreground`
            view.fallback.color = Themed.color(\.mutedForeground)
            view.fallback.font = DSFont.ui(12)
            // No path or URL tooltip on hover, unlike MediaActions.tsx:248-276, at the user's request (2026-11-21).
            view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(expandMarkdownImage(_:))))
            view.onLoad = { [weak self, weak view] in
                // A failed source keeps its slot and says so (ChatMarkdown.tsx:1455-1475).
                guard let self, let view, view.image == nil, let key = view.key, self.imageKeys.contains(key), !key.hasPrefix("diagram-") else { return }
                MarkdownImages.failed.insert(key)
                // In running text the layout swaps the picture for its label.
                self.invalidate()
            }
            // Under the link areas, so a linked picture opens its link.
            addSubview(view, positioned: .below, relativeTo: nil); imageViews.append(view)
        }
        for (index, view) in imageViews.enumerated() {
            let item = imageItems[index], place = placed[index]
            // Nothing is on screen at this size yet, so one decode at the largest box replaces a tiny one and a second.
            view.requestedSide = place.frame.width <= 1 ? Int(MarkdownStyle.imageMaxWidth * (window?.backingScaleFactor ?? 2)) : nil
            placePicture(view, at: place.frame)
            view.layer?.cornerRadius = place.radius
            // Host files of the open environment carry their revision in the disk cache, which drops their pixels when
            // the file changes (`MarkdownImages.didChange`), so their decodes can live in memory too.
            // ponytail: memory keys omit the environment; add it if two environments show different files at one path
            view.cacheable = item.key.hasPrefix("diagram-") || (item.key.hasPrefix("media-file:") && MarkdownImages.cacheScope != nil && MediaDiskCache.shared != nil)
            view.progress = MarkdownImages.progress[item.key]
            view.skeleton = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            view.set(key: item.key, fallbackText: place.fallback, loader: item.load)
            view.setAccessibilityLabel("Preview " + item.name)
            view.onContextMenu = { [weak self] event, source in
                MediaAttachmentContextMenu.show(name: item.name, load: (source as? AsyncImageView)?.loader ?? item.load, event: event, view: source,
                                                reference: item.reference, openFile: self?.openInFileViewer(item.reference))
            }
        }
        updateMediaPriority()
    }

    /// Sources of the images this message shows, to relayout when one of them reports its size.
    private var imageKeys: Set<String> = []
    private var imageSizeObserver: NSObjectProtocol?
    private var imageProgressObservers: [NSObjectProtocol] = []

    private func observeImageSizes() {
        guard !imageKeys.isEmpty else {
            if let imageSizeObserver { NotificationCenter.default.removeObserver(imageSizeObserver); self.imageSizeObserver = nil }
            imageProgressObservers.forEach(NotificationCenter.default.removeObserver)
            imageProgressObservers = []
            return
        }
        guard imageSizeObserver == nil else { return }
        imageProgressObservers = [
            NotificationCenter.default.addObserver(forName: MarkdownImages.didProgress, object: nil, queue: .main) { [weak self] note in
                let key = note.userInfo?["key"] as? String
                MainActor.assumeIsolated {
                    guard let self, let key, self.imageKeys.contains(key) else { return }
                    for view in self.imageViews where view.key == key { view.progress = MarkdownImages.progress[key] }
                }
            },
            // A kept copy that changed on the server: its views load the new bytes.
            NotificationCenter.default.addObserver(forName: MarkdownImages.didChange, object: nil, queue: .main) { [weak self] note in
                let key = note.userInfo?["key"] as? String
                MainActor.assumeIsolated {
                    guard let self, let key, self.imageKeys.contains(key) else { return }
                    let source = MarkdownImageSource.workspaceFile(String(key.dropFirst("media-file:".count)))
                    for view in self.imageViews where view.key == key {
                        view.reload(loader: MarkdownImages.loader(source, scope: MarkdownImages.cacheScope))
                    }
                    self.invalidate()
                }
            },
        ]
        imageSizeObserver = NotificationCenter.default.addObserver(forName: MarkdownImages.didMeasure, object: nil, queue: .main) { [weak self] note in
            let key = note.userInfo?["key"] as? String
            MainActor.assumeIsolated {
                guard let self, let key, self.imageKeys.contains(key) else { return }
                self.invalidate()
            }
        }
    }

    /// "Open in file viewer" for a workspace image (MediaActions.tsx `onOpenFile`).
    private func openInFileViewer(_ reference: MediaReference?) -> (() -> Void)? {
        guard case .file(_, let relative?)? = reference, let open = MarkdownImages.openInFileViewer else { return nil }
        return { open(relative) }
    }
    @objc private func expandMarkdownImage(_ gesture: NSClickGestureRecognizer) {
        guard let window, let index = imageViews.firstIndex(where: { $0 === gesture.view }) else { return }
        let items = zip(imageItems, imageViews).map { $0.withPreview(from: $1, sharingLoader: true) }
        ExpandedImagePreviewView(items: items, index: index).present(in: window)
    }

    /// The quote card under the pointer.
    private var hoveredCitation: URL? { didSet { if hoveredCitation != oldValue { needsDisplay = true } } }
    fileprivate func citationHover(_ url: URL, _ inside: Bool) {
        if inside { hoveredCitation = url } else if hoveredCitation == url { hoveredCitation = nil }
    }

    fileprivate func chipHover(_ index: Int, _ inside: Bool) {
        if inside { hoveredChip = index } else if hoveredChip == index { hoveredChip = nil }
    }

    /// A chip's primary action (ChatMarkdown.tsx:2197-2245): Cmd-click opens the preferred editor; a PDF, or any
    /// browser document nothing else opens, goes to the integrated browser; else the files panel, else the media
    /// preview, else the editor. With none of them the click shows the menu.
    fileprivate func chipClicked(_ chip: FileChip, event: NSEvent, view: NSView) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let actions = chipActions(chip.meta)
        guard actions.editor || actions.browser || actions.panel || actions.media else { chipMenu(chip, event: event, view: view); return }
        if modifiers.contains(.command), !modifiers.contains(.control), actions.editor {
            if let open = fileOpener { open(chip.meta, true) } else { Self.onOpenFileInEditor?(chip.meta) }
            return
        }
        if actions.browser, chip.meta.filePath.lowercased().hasSuffix(".pdf") || (!actions.editor && !actions.panel) {
            Self.onOpenFileInBrowser?(chip.meta)
        } else if actions.panel {
            fileOpener?(chip.meta, false)
        } else if actions.media {
            previewMedia(chip.meta)
        } else {
            Self.onOpenFileInEditor?(chip.meta)
        }
    }

    /// Which of T3's file actions this chip has (`fileLinkChip`, ChatMarkdown.tsx:2639-2690). A thread is open
    /// when the owner handles clicks (`onOpenFile`).
    private func chipActions(_ meta: FileLinkMeta) -> (editor: Bool, browser: Bool, panel: Bool, media: Bool) {
        let thread = fileOpener != nil
        let kind = FilePreviewKind.of(meta.filePath)
        return (Self.fileChipShell?().openLabel != nil,
                thread && (kind == .html || kind == .pdf) && Self.canOpenFileInBrowser?() == true && Self.onOpenFileInBrowser != nil,
                thread && (meta.panelPath != nil || kind == .audio),
                thread && FileLinks.isMedia(meta.basename))
    }

    /// "Preview media" (`openMarkdownMedia`): an image in the media preview through a signed asset URL. A video
    /// opens in the file viewer, which plays it.
    private func previewMedia(_ meta: FileLinkMeta) {
        if FilePreviewKind.of(meta.filePath) == .video {
            if meta.panelPath != nil { fileOpener?(meta, false) }
            return
        }
        // `openMarkdownMedia` (ChatMarkdown.tsx:510-575): sign the URL first and open the preview only when that works,
        // else say why in a toast. Only the latest click opens.
        mediaRequest += 1
        let request = mediaRequest, key = "media-file:" + meta.filePath
        MarkdownImages.unavailableReasons[key] = nil
        Task { [weak self] in
            let meta = await Self.resolveCitedFile?(meta) ?? meta
            guard request == self?.mediaRequest else { return }
            let asset = await MarkdownImages.signedURL(meta.filePath)
            guard let self, request == self.mediaRequest, let window = self.window else { return }
            guard let asset else {
                MarkdownImages.onMediaUnavailable?(MarkdownImages.unavailableReasons[key]
                    ?? MarkdownImages.mediaUnavailableDescription(errorTag: nil, message: nil, checkedPath: nil, path: meta.filePath, remoteHost: nil))
                return
            }
            let item = ExpandedImagePreviewView.Item(key: key, name: meta.basename, load: { side in
                if let size = asset.size { await MarkdownImages.record(size, for: key) }
                guard let decoded = await MarkdownImages.download(asset.url, side: side) else { return nil }
                await MarkdownImages.record(decoded.natural, for: key)
                return decoded.image
            }, reference: MediaReference.file(meta.filePath, workspaceRoot: self.cwd))
            ExpandedImagePreviewView(items: [item], index: 0).present(in: window)
        }
    }
    private var mediaRequest = 0

    /// T3's native file menu (ChatMarkdown.tsx:2115-2160 `showFileContextMenu`): "Preview media" for images and video,
    /// "Open in <editor>" where the environment runs shell actions, "Open in integrated browser" for HTML and PDF,
    /// the reveal item, then the copies. "Copy relative path" shows only inside the workspace and keeps the position
    /// (`markdownFileCopyMenuItems`, a81961d756, MarkdownFileLink.logic.ts:32-49).
    fileprivate func chipMenu(_ chip: FileChip, event: NSEvent, view: NSView) {
        let relative = chip.meta.workspaceRelativePath.map { FileLinks.format($0, chip.meta.line, chip.meta.column) }
        let shell = Self.fileChipShell?()
        let actions = chipActions(chip.meta)
        var items: [ThreadMenuItem] = []
        if actions.media { items.append(ThreadMenuItem("preview-media", "Preview media")) }
        // MarkdownFileLink.tsx at 6316 (ca5eaf2f34): "Open diff" sits after "Preview media".
        let openInDiff = offersOpenInDiff ? Self.resolveOpenInDiff?(chip.meta, cwd) : nil
        if openInDiff != nil { items.append(ThreadMenuItem("open-in-diff", "Open diff")) }
        if let open = shell?.openLabel { items.append(ThreadMenuItem("open", open)) }
        if actions.browser { items.append(ThreadMenuItem("open-in-browser", "Open in integrated browser")) }
        if let reveal = shell?.revealLabel { items.append(ThreadMenuItem("reveal", reveal)) }
        if relative != nil { items.append(ThreadMenuItem("relative", "Copy relative path")) }
        items.append(ThreadMenuItem("full", "Copy full path"))
        let menu = NativeItemContextMenu.make(items) { [weak self, weak view] action in
            if action == "preview-media" { self?.previewMedia(chip.meta); return }
            if action == "open-in-diff" { openInDiff?(); return }
            if action == "open" { Self.onOpenFileInEditor?(chip.meta); return }
            if action == "open-in-browser" { Self.onOpenFileInBrowser?(chip.meta); return }
            if action == "reveal" { Self.onRevealFile?(chip.meta); return }
            NSPasteboard.general.clearContents()
            let copied = NSPasteboard.general.setString(action == "relative" ? relative ?? chip.meta.targetPath : chip.meta.targetPath, forType: .string)
            if let view { AnchoredCopyToast.show(from: view, success: copied) }
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func showTableCopy(_ table: MarkdownTable, button index: Int) {
        MenuPopupView.show([
            MenuItem("Copy as Markdown") { [weak self] in self?.copy(MarkdownLayout.tableMarkdown(table), button: index) },
            MenuItem("Copy as CSV") { [weak self] in self?.copy(MarkdownLayout.tableCSV(table), button: index) },
            // Plain-text targets get the markup, rich targets a table (MarkdownTable.tsx:46-52).
            MenuItem("Copy as HTML") { [weak self] in
                let html = MarkdownLayout.tableHTML(table)
                self?.copy(html, html: "<meta charset=\"utf-8\">" + html, button: index)
            },
            // 6316 MarkdownTable.tsx:106-115 (#44055, #43435).
            MenuItem("Copy for chat apps") { [weak self] in
                let chat = MarkdownLayout.tableForChat(table)
                self?.copy(chat.text, html: chat.html, button: index)
            },
            MenuItem("Copy as PNG") { [weak self] in self?.copyTablePNG(table, button: index) }
        ], from: button(forControl: index) ?? self, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
    }

    /// "Copy as PNG" (6316 tablePng.ts, #43435): the table drawn alone at this view's width, in its theme, at 2x.
    /// A table wider than the view is drawn at its full width, every column, as T3 copies the whole `<table>` box
    /// (`renderTablePng`, tablePng.ts:214-219).
    private func copyTablePNG(_ table: MarkdownTable, button index: Int) {
        guard let image = Self.tablePNG(table, width: bounds.width, appearance: effectiveAppearance) else { return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setData(image, forType: .png) else { return }
        flashCopied(button: index)
    }

    static func tablePNG(_ table: MarkdownTable, width: CGFloat, appearance: NSAppearance) -> Data? {
        let view = MarkdownView()
        view.appearance = appearance
        view.document = MarkdownDocument(blocks: [.table(table)])
        // A table that scrolls at `width` is laid out again at the width it needs.
        let full = view.layout(forWidth: max(1, width)).scrollers.first { $0.index < 0 }?.contentWidth ?? 0
        let width = max(width, full)
        let tableSize = CGSize(width: max(1, width.rounded(.up)), height: max(1, view.height(forWidth: width).rounded(.up)))
        view.frame = CGRect(origin: .zero, size: tableSize)
        // A 12pt margin, so the first and last columns don't touch the image's edge.
        let margin: CGFloat = 12
        let size = CGSize(width: tableSize.width + 2 * margin, height: tableSize.height + 2 * margin)
        view.layoutSubtreeIfNeeded()
        for button in view.buttons { button.isHidden = true }
        func bitmap(_ size: CGSize) -> NSBitmapImageRep? {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            rep?.size = size
            return rep
        }
        guard let content = bitmap(tableSize), let flat = bitmap(size), let context = NSGraphicsContext(bitmapImageRep: flat) else { return nil }
        view.cacheDisplay(in: view.bounds, to: content)
        // The view draws on a clear ground; the copy gets the theme's background so it reads anywhere it is pasted.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            Themed.color(\.background).setFill()
            CGRect(origin: .zero, size: size).fill()
        }
        content.draw(in: CGRect(origin: CGPoint(x: margin, y: margin), size: tableSize))
        NSGraphicsContext.restoreGraphicsState()
        return flat.representation(using: .png, properties: [:])
    }

    private func flashCopied(button index: Int) {
        needsLayout = true
        button(forControl: index)?.icon = .check
        copiedResets[index]?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copiedResets[index] = nil
            self.needsLayout = true
        }
        copiedResets[index] = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: reset)
    }

    private func copy(_ text: String, html: String? = nil, button index: Int) {
        NSPasteboard.general.clearContents()
        if let html { NSPasteboard.general.setString(html, forType: .html) }
        guard NSPasteboard.general.setString(text, forType: .string) else { return }
        // T3 swaps the icon to a check for 1.2s.
        flashCopied(button: index)
    }

    private func toggleDiagram(_ index: Int) {
        if diagramCode.contains(index) { diagramCode.remove(index) } else { diagramCode.insert(index) }
        invalidate()
        onLayoutChoicesChange?(layoutChoices)
        NotificationCenter.default.post(name: MermaidDiagrams.didRender, object: nil)
    }

    func toggleRenderedMarkdown(_ index: Int) {
        if renderedMarkdown.contains(index) { renderedMarkdown.remove(index) } else { renderedMarkdown.insert(index) }
        invalidate()
        onLayoutChoicesChange?(layoutChoices)
    }

    func toggleWrap(_ index: Int) {
        if unwrappedCode.contains(index) { unwrappedCode.remove(index) } else { unwrappedCode.insert(index) }
        // A wrapped `pre` has nothing to scroll, so Chromium clamps its scrollLeft to 0.
        codeOffsets[index] = nil
        invalidate()
        onLayoutChoicesChange?(layoutChoices)
        onHeightChange?()
    }

    // MARK: Code block scrolling

    /// Code block bodies with wrapping off, in layout order.
    private var codeScrollers: [(index: Int, viewport: CGRect, contentWidth: CGFloat)] {
        bounds.width > 0 ? layout(forWidth: bounds.width).scrollers : []
    }

    private func codeOffset(_ index: Int, _ viewport: CGRect, _ contentWidth: CGFloat) -> CGFloat {
        min(max(0, codeOffsets[index] ?? 0), max(0, contentWidth - viewport.width))
    }

    /// Sets a block's scroll offset, clamped and snapped to device pixels, and redraws the block when it moved.
    @discardableResult
    private func setCodeOffset(_ index: Int, _ value: CGFloat, _ viewport: CGRect, _ contentWidth: CGFloat) -> CGFloat {
        let old = codeOffset(index, viewport, contentWidth)
        codeOffsets[index] = min(max(0, contentWidth - viewport.width), (max(0, value) * 2).rounded() / 2)
        let new = codeOffset(index, viewport, contentWidth)
        if new != old { setNeedsDisplay(viewport); needsLayout = true }
        return new
    }

    /// The scrollbar thumb of an overflowing body (index.css:2072-2079): a 6px pill along the bottom lane, as long as the
    /// visible share of the scroll width and at least as long as it is thick; nil when the code fits.
    static func codeThumb(_ viewport: CGRect, _ contentWidth: CGFloat, _ offset: CGFloat) -> CGRect? {
        guard contentWidth > viewport.width else { return nil }
        let t = MarkdownStyle.codeScrollbar, track = viewport.width
        let length = min(track, max(t, track * viewport.width / contentWidth))
        let x = viewport.minX + (track - length) * offset / (contentWidth - viewport.width)
        return CGRect(x: x, y: viewport.maxY - t, width: length, height: t)
    }

    /// The code block a trackpad gesture scrolls sideways, from its first event to the end of its momentum.
    private var scrollLatch: Int?

    /// Chromium scrolls the code block under the pointer sideways and the timeline for everything else: a gesture whose
    /// first movement is mostly sideways, over a block that overflows, stays with that block; any other gesture goes up the
    /// responder chain untouched, so vertical scrolling never stops at a code block. A mouse wheel with Shift (which macOS
    /// already turns sideways) decides per event.
    public override func scrollWheel(with event: NSEvent) {
        let precise = event.hasPreciseScrollingDeltas
        // Chromium scrolls 40px per mouse wheel tick on macOS (`kScrollbarPixelsPerCocoaTick`).
        var dx = precise ? event.scrollingDeltaX : event.deltaX * 40
        var dy = precise ? event.scrollingDeltaY : event.deltaY * 40
        if !precise, dx == 0, event.modifierFlags.contains(.shift) { swap(&dx, &dy) }
        let gesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        if !gesture || event.phase.contains(.began) {
            scrollLatch = nil
            let point = convert(event.locationInWindow, from: nil)
            if abs(dx) > abs(dy), let hit = codeScrollers.first(where: { $0.viewport.contains(point) }), hit.contentWidth > hit.viewport.width {
                scrollLatch = hit.index
            }
        }
        guard let index = scrollLatch, let s = codeScrollers.first(where: { $0.index == index }) else {
            super.scrollWheel(with: event)
            return
        }
        if !gesture { scrollLatch = nil }
        setCodeOffset(index, codeOffset(index, s.viewport, s.contentWidth) - dx, s.viewport, s.contentWidth)
    }

    /// A drag that started on a code block's thumb: the block, the pointer's x and the offset at the start.
    private var thumbDrag: (index: Int, x: CGFloat, offset: CGFloat)?

    /// A press on a code block's scrollbar lane: the thumb drags, the track pages toward the pointer. True when it hit one.
    private func pressCodeScrollbar(at point: CGPoint) -> Bool {
        guard let s = codeScrollers.first(where: { $0.viewport.contains(point) }), !MarkdownMathStyle.isInlineScroll(s.index),
              let thumb = Self.codeThumb(s.viewport, s.contentWidth, codeOffset(s.index, s.viewport, s.contentWidth)),
              point.y >= thumb.minY else { return false }
        let offset = codeOffset(s.index, s.viewport, s.contentWidth)
        if thumb.contains(point) {
            thumbDrag = (s.index, point.x, offset)
        } else {
            // Chromium's page step is 87.5% of the visible width (ScrollableArea::PageStep).
            // ponytail: one page per press; Chromium repeats while the button is held, add a timer if that is missed
            setCodeOffset(s.index, offset + (point.x < thumb.minX ? -1 : 1) * s.viewport.width * 0.875, s.viewport, s.contentWidth)
        }
        return true
    }

    private func dragCodeThumb(to point: CGPoint) {
        guard let drag = thumbDrag, let s = codeScrollers.first(where: { $0.index == drag.index }),
              let thumb = Self.codeThumb(s.viewport, s.contentWidth, 0), s.viewport.width > thumb.width else { return }
        let perPoint = (s.contentWidth - s.viewport.width) / (s.viewport.width - thumb.width)
        setCodeOffset(drag.index, drag.offset + (point.x - drag.x) * perPoint, s.viewport, s.contentWidth)
    }

    // MARK: Assistant selection (AssistantSelectionToolbar.tsx)
    // ponytail: selection uses layout text and a local toolbar; add chip text mapping and viewport dismissal with full selection parity

    public var citationSourceID: String? { didSet { if citationSourceID != oldValue { clearAssistantSelection() } } }
    public var onCiteSelection: ((AssistantSelectionText, AssistantSelectionAnchor) -> Void)? {
        didSet { if onCiteSelection == nil { clearAssistantSelection() } }
    }
    /// "Ask in side chat" on the selection (#50871); nil leaves Cite alone.
    public var onAskInSideChat: ((AssistantSelectionText) -> Void)?
    /// Whether a side chat can start when the toolbar opens; the button is left out otherwise.
    public var canAskInSideChat: () -> Bool = { true }
    /// "Read from here": the selection and the shown text after its start; nil leaves the button out.
    public var onReadFromHere: ((AssistantSelectionText, String) -> Void)?
    private var selectionAnchor: Int?
    private var assistantRange: NSRange?
    private var citeButton: AssistantSelectionToolbar?
    public override var acceptsFirstResponder: Bool { onCiteSelection != nil }

    private var selectionBoxes: [(box: MarkdownTextBox, origin: CGPoint, offset: Int)] {
        var offset = 0, dx: CGFloat = 0
        return layout(forWidth: bounds.width).items.compactMap { item in
            if case .scroll(let index, let viewport, let width) = item { dx = codeOffset(index, viewport, width) }
            if case .endClip = item { dx = 0 }
            guard case .text(let box, let origin) = item, !box.unselectable else { return nil }
            defer { offset += (box.text as NSString).length + 1 }
            return (box, CGPoint(x: origin.x - dx, y: origin.y), offset)
        }
    }
    var selectionText: String { selectionBoxes.map { $0.box.text }.joined(separator: "\n") }
    private func selectionIndex(_ point: CGPoint) -> Int? {
        let boxes = selectionBoxes
        guard let hit = boxes.min(by: {
            abs($0.origin.y + $0.box.height / 2 - point.y) < abs($1.origin.y + $1.box.height / 2 - point.y)
        }) else { return nil }
        return hit.offset + hit.box.character(at: CGPoint(x: point.x - hit.origin.x, y: point.y - hit.origin.y))
    }
    /// The character on the line under `point`, the text a reader keeps their place by when the lane rewraps
    /// (`preserveReadingPosition`, 5258 lib/preserveReadingPosition.ts:37-60, #41184). Nil off the text.
    func readingCharacter(at point: CGPoint) -> Int? {
        guard selectionBoxes.contains(where: { point.y >= $0.origin.y && point.y < $0.origin.y + $0.box.height }) else { return nil }
        return selectionIndex(point)
    }

    /// The top of the line holding `index` at the current width.
    func readingLineTop(_ index: Int) -> CGFloat? {
        for (box, origin, offset) in selectionBoxes {
            let length = (box.text as NSString).length
            guard index >= offset, index <= offset + length else { continue }
            guard length > 0 else { return origin.y }
            let local = min(index - offset, length - 1)
            guard let span = box.spans(NSRange(location: local, length: 1)).first else { return origin.y }
            return origin.y + box.lineTop(baseline: span.baseline)
        }
        return nil
    }

    /// The reply whose selection toolbar shows, for the `chat.citeSelection` key.
    private static weak var toolbarOwner: MarkdownView?
    /// Presses the shown toolbar's Cite in `window`; false when no toolbar shows or Cite is off (selection too long).
    public static func citeShownSelection(in window: NSWindow?) -> Bool {
        guard let owner = toolbarOwner, owner.window === window, !owner.isHiddenOrHasHiddenAncestor,
              let cite = owner.citeButton?.cite, cite.isEnabled else { return false }
        cite.action?()
        return true
    }

    /// Select All in a file preview: the whole text drawn as selected, with no toolbar.
    func selectAllText() {
        assistantRange = NSRange(location: 0, length: (selectionText as NSString).length)
        needsDisplay = true
    }

    public func clearAssistantSelection() {
        let hadSelection = assistantRange != nil
        selectionAnchor = nil; assistantRange = nil
        if Self.toolbarOwner === self { Self.toolbarOwner = nil }
        citeButton?.removeFromSuperview(); citeButton = nil
        if hadSelection { needsDisplay = true }
    }
    public override func mouseDown(with event: NSEvent) {
        if pressCodeScrollbar(at: convert(event.locationInWindow, from: nil)) { return }
        guard onCiteSelection != nil else { super.mouseDown(with: event); return }
        window?.makeFirstResponder(self)
        clearAssistantSelection()
        let index = selectionIndex(convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, let index, let range = Self.doubleClickRange(at: index, in: selectionBoxes.map { ($0.box, $0.offset) }) {
            assistantRange = range
            needsDisplay = true
            return
        }
        // A triple-click selects the block's own text, so a copy leaves out the empty block after it (6360, #57126).
        if event.clickCount >= 3, let index, let hit = selectionBoxes.first(where: { index >= $0.offset && index < $0.offset + $0.box.length }) {
            assistantRange = NSRange(location: hit.offset, length: hit.box.length)
            needsDisplay = true
            return
        }
        selectionAnchor = index
    }
    /// A double-click selects the word, and the whole span inside inline code, where word selection
    /// would stop at hyphens and dots (`selectInlineCode`, ChatMarkdown.tsx:946-949 at 4928, #26639).
    static func doubleClickRange(at index: Int, in boxes: [(box: MarkdownTextBox, offset: Int)]) -> NSRange? {
        guard let hit = boxes.first(where: { index >= $0.offset && index < $0.offset + $0.box.length }) else { return nil }
        let local = index - hit.offset
        if let code = hit.box.codeRanges.first(where: { NSLocationInRange(local, $0) }) {
            return NSRange(location: code.location + hit.offset, length: code.length)
        }
        let word = NSAttributedString(string: hit.box.text).doubleClick(at: local)
        guard word.length > 0 else { return nil }
        return NSRange(location: word.location + hit.offset, length: word.length)
    }
    public override func mouseDragged(with event: NSEvent) {
        if thumbDrag != nil { dragCodeThumb(to: convert(event.locationInWindow, from: nil)); return }
        guard let anchor = selectionAnchor, let end = selectionIndex(convert(event.locationInWindow, from: nil)) else { return }
        assistantRange = NSRange(location: min(anchor, end), length: abs(end - anchor))
        needsDisplay = true
    }
    /// The toolbar for a selection; "Ask in side chat" only where a side chat can start now (6316 ChatView.tsx:4169-4171).
    func selectionToolbar(tooLong: Bool) -> AssistantSelectionToolbar {
        AssistantSelectionToolbar(tooLong: tooLong, sideChat: onAskInSideChat != nil && canAskInSideChat(),
                                  readFromHere: onReadFromHere != nil && ReadAloudController.shared.settings.speaks)
    }

    public override func mouseUp(with event: NSEvent) {
        if thumbDrag != nil { thumbDrag = nil; return }
        guard let range = assistantRange, let captured = AssistantSelectionText.capture(selectionText, range: range) else { return }
        let tooLong = captured.text.utf16.count > 8000
        let button = selectionToolbar(tooLong: tooLong)
        let point = convert(event.locationInWindow, from: nil), size = button.intrinsicContentSize
        let last = lastLineRect(range)
        // The pointer anchors the button only when it let go on the selected text; past it (a drag that ended in the
        // margin) the button sits under the selection's last line (AssistantSelectionToolbar.tsx:64-81, T3 3105 55fc13ff6;
        // `resolveSelectionActionPosition`, lib/selectionActions.ts:5-26).
        // A double- or triple-click withholds its pointer, so the button sits under the selection, clear of where a
        // following click lands (`immediateMultiClick`, 5258 lib/selectionActions.ts:57-62,143, #33221).
        let onText = event.clickCount < 2 && selectedLineRects(range).contains { $0.insetBy(dx: -8, dy: -8).contains(point) }
        let preferred = onText || last == nil ? NSPoint(x: point.x + 8, y: point.y + 8) : NSPoint(x: last!.maxX, y: last!.maxY + 4)
        // The card's left edge is the message's, so every selection in a reply shows it in one column
        // (`anchorLeft`, AssistantSelectionToolbar.tsx:203-206 at 6316); only its height follows the selection.
        button.frame = NSRect(x: 0, y: max(0, min(preferred.y, bounds.height - size.height)), width: size.width, height: size.height)
        let anchor = AssistantSelectionAnchor(view: self, rect: last ?? NSRect(origin: point, size: .zero))
        button.cite.action = { [weak self] in self?.clearAssistantSelection(); self?.onCiteSelection?(captured, anchor) }
        button.askInSideChat?.action = { [weak self] in self?.clearAssistantSelection(); self?.onAskInSideChat?(captured) }
        // The shown text from the selection on, for when the selection can't be found in the reply's words.
        let tail = (selectionText as NSString).substring(from: range.location)
        button.readFromHere?.action = { [weak self] in self?.clearAssistantSelection(); self?.onReadFromHere?(captured, tail) }
        citeButton?.removeFromSuperview(); citeButton = button; addSubview(button)
        Self.toolbarOwner = self
    }
    /// The selection as copied: `selectionText` with each formula's TeX in place of its placeholder.
    /// A quote card spans its title, passage and comment boxes, and copies once for all of them.
    func copiedText(_ range: NSRange) -> String {
        var out = ""
        var lastCard: String?
        var newlines = 0
        for (box, _, offset) in selectionBoxes {
            let length = (box.text as NSString).length
            let overlap = NSIntersectionRange(range, NSRange(location: offset, length: length))
            if overlap.length > 0 {
                // One box's text copies bare; a copy across boxes keeps the list markers (#39150).
                if let marker = box.copyMarker, overlap.length < range.length { out += String(repeating: "\n", count: newlines) + marker; newlines = 0 }
                for piece in box.copyPieces(NSRange(location: overlap.location - offset, length: overlap.length)) {
                    // The same card's next box: no copy, and no line break inside the card.
                    if piece.card, piece.text == lastCard { newlines = 0; continue }
                    out += String(repeating: "\n", count: newlines) + piece.text
                    newlines = 0
                    lastCard = piece.card ? piece.text : nil
                }
            }
            if range.location <= offset + length, range.upperBound > offset + length { newlines += 1 }
        }
        return out + String(repeating: "\n", count: newlines)
    }

    /// The selection as ⌘C copies it, as Markdown (`chatMarkdownClipboardPayload`): inside one box its inline Markdown,
    /// or a code block's text as written; across boxes each block with its marker, a blank line between blocks and one
    /// line break between list items. A heading stays one line and a quote marks every line.
    /// The selection as copied: Markdown, and HTML when it lies in one table's cells.
    func copiedPayload(_ range: NSRange) -> (markdown: String, html: String?) {
        let markdown = copiedMarkdown(range)
        var cells: [(cell: MarkdownSelectionCopy.Cell, text: String, whole: Bool)] = []
        for (box, _, offset) in selectionBoxes {
            let length = (box.text as NSString).length
            let overlap = NSIntersectionRange(range, NSRange(location: offset, length: length))
            guard overlap.length > 0 else { continue }
            guard let cell = box.copyCell, cell.source === (cells.first?.cell.source ?? cell.source) else { return (markdown, nil) }
            cells.append((cell, (box.text as NSString).substring(with: NSRange(location: overlap.location - offset, length: overlap.length)), overlap.length == length))
        }
        return (markdown, MarkdownSelectionCopy.table(cells).map(MarkdownLayout.tableHTML))
    }

    func copiedMarkdown(_ range: NSRange) -> String {
        // A table piece is cut from the selected cells; its box is the first cell's, for the quotes around it.
        var pieces: [(text: String, box: MarkdownTextBox?, table: Bool)] = []
        var cells: [(cell: MarkdownSelectionCopy.Cell, text: String, whole: Bool)] = []
        // Cells selected in one table, two or more, copy as a table of those cells.
        func flushCells() {
            if let table = MarkdownSelectionCopy.table(cells) {
                let first = pieces[pieces.count - cells.count].box
                pieces.removeLast(cells.count)
                pieces.append((MarkdownLayout.tableMarkdown(table), first, true))
            }
            cells = []
        }
        for (box, _, offset) in selectionBoxes {
            let length = (box.text as NSString).length
            let overlap = NSIntersectionRange(range, NSRange(location: offset, length: length))
            guard overlap.length > 0 else { continue }
            let local = NSRange(location: overlap.location - offset, length: overlap.length)
            if let cell = box.copyCell {
                if let previous = cells.first?.cell.source, previous !== cell.source { flushCells() }
                cells.append((cell, (box.text as NSString).substring(with: local), overlap.length == length))
            } else {
                flushCells()
            }
            pieces.append((box.copyMarkdown(local), box, false))
        }
        flushCells()
        // A callout's title copies as the callout's opening line, which the first block inside it writes.
        if pieces.count > 1 { pieces.removeAll { $0.box?.copyCalloutTitle == true } }
        // A table keeps the quotes around it even alone (#56683).
        guard pieces.count > 1 || pieces.first?.table == true else {
            guard let only = pieces.first else { return "" }
            return only.table || only.box.map { $0.copyFence != nil } ?? true ? only.text : MarkdownSelectionCopy.escapeBlockStarts(only.text)
        }
        // A selection that starts inside a nested list or a list item's later block drops the indent above it
        // (#56595, #56683): the indent every piece shares after its quotes goes.
        func split(_ marker: String) -> (quote: String, rest: Substring) {
            guard let last = marker.lastIndex(of: ">") else { return ("", marker[...]) }
            let end = marker.index(after: last)
            let quote = end < marker.endIndex && marker[end] == " " ? marker.index(after: end) : end
            return (String(marker[..<quote]), marker[quote...])
        }
        let shared = pieces.compactMap { $0.box.map { split($0.copyMarker ?? "").rest.prefix { $0 == " " }.count } }.min() ?? 0
        var out = ""
        var previousQuote: String?
        var previousList = false
        var previousCallout: String?
        for (index, (text, box, table)) in pieces.enumerated() {
            let parts = split(box?.copyMarker ?? "")
            let marker = parts.quote + parts.rest.dropFirst(shared)
            let quote = String(marker.prefix { $0 == ">" || $0 == " " })
            var block: String
            if table || box?.copyFence != nil {
                // Code copies as shown, without fences (markdown-clipboard.ts:88-91), under its quotes and indent.
                block = text.split(separator: "\n", omittingEmptySubsequences: false).map { quote + $0 }.joined(separator: "\n")
            } else if marker.hasPrefix("#") {
                // A trailing `#` run would close the ATX heading.
                block = marker + text.trimmingCharacters(in: .whitespacesAndNewlines).replacing(#/[ \t]*\n[ \t]*/#, with: " ")
                    .replacing(#/(^|[ \t])(#+)$/#) { $0.1 + "\\" + $0.2 }
            } else {
                let body = MarkdownSelectionCopy.escapeBlockStarts(text.trimmingCharacters(in: .whitespaces))
                block = marker + (quote.isEmpty ? body : body.replacingOccurrences(of: "\n", with: "\n" + quote))
            }
            if let callout = box?.copyCallout, callout != previousCallout { block = callout + "\n" + block }
            previousCallout = box?.copyCallout
            if index > 0 {
                if previousList, box?.copyListItem == true { out += "\n" }
                else if let previousQuote, previousQuote.contains(">"), quote.contains(">") {
                    out += "\n" + String(quote.reversed().drop { $0 == " " }.reversed()) + "\n"
                } else { out += "\n\n" }
            }
            out += block
            previousQuote = quote
            previousList = !table && box?.copyListItem == true
        }
        return out
    }

    /// Every line box the selection covers (`range.getClientRects()`).
    private func selectedLineRects(_ range: NSRange) -> [NSRect] {
        var rects: [NSRect] = []
        for (box, origin, offset) in selectionBoxes {
            let overlap = NSIntersectionRange(range, NSRange(location: offset, length: (box.text as NSString).length))
            guard overlap.length > 0 else { continue }
            for span in box.spans(NSRange(location: overlap.location - offset, length: overlap.length)) {
                rects.append(NSRect(x: origin.x + span.x0, y: origin.y + box.lineTop(baseline: span.baseline),
                                    width: max(1, span.x1 - span.x0), height: box.lineHeight(baseline: span.baseline)))
            }
        }
        return rects
    }

    /// The selection's last line box: a multi-line selection anchors its comment where the pointer let go
    /// (AssistantCitationChip.tsx:92-102).
    private func lastLineRect(_ range: NSRange) -> NSRect? {
        var last: NSRect?
        for (box, origin, offset) in selectionBoxes {
            let overlap = NSIntersectionRange(range, NSRange(location: offset, length: (box.text as NSString).length))
            guard overlap.length > 0 else { continue }
            if let span = box.lastSpan(NSRange(location: overlap.location - offset, length: overlap.length)) {
                last = NSRect(x: origin.x + span.x0, y: origin.y + box.lineTop(baseline: span.baseline),
                              width: max(1, span.x1 - span.x0), height: box.lineHeight(baseline: span.baseline))
            }
        }
        return last
    }

    // MARK: Citation highlight (AssistantCitationSource.tsx:12-18,282-317 at 6360)

    /// The cited quote, as offsets into `selectionText`, and its tint's opacity now.
    private(set) var citationTint: (range: NSRange, opacity: CGFloat)?
    private var citationTimer: Timer?
    private var citationKeys: Any?
    private var citationStart = Date.distantPast
    /// `CITATION_PULSE_DURATION_MS`, `_HOLD_MS`, `_FADE_MS` and `_PEAK`.
    static let citationPulse = 0.65, citationHold = 1.575, citationFade = 0.45, citationPeak: CGFloat = 0.45
    static var citationTotal: Double { 1.5 * citationPulse + citationHold + citationFade }
    /// Whether Escape belongs to an open Find in Thread first; that Escape closes the bar and keeps the highlight (#46522).
    public var citationFindBarOpen: (() -> Bool)?

    /// The tint's opacity `t` seconds in: two pulses, a hold, then a fade; with reduced motion only the hold and fade.
    static func citationOpacity(at t: Double, reducedMotion: Bool) -> CGFloat {
        let total = citationTotal, holdEnd = total - citationFade
        guard t >= 0, t < total else { return 0 }
        if t >= holdEnd { return citationPeak * CGFloat(1 - (t - holdEnd) / citationFade) }
        if reducedMotion { return citationPeak }
        let p = citationPulse
        switch t {
        case ..<(p * 0.5): return citationPeak * CGFloat(t / (p * 0.5))
        case ..<p: return citationPeak * CGFloat(1 - (t - p * 0.5) / (p * 0.5))
        case ..<(p * 1.5): return citationPeak * CGFloat((t - p) / (p * 0.5))
        default: return citationPeak
        }
    }

    /// Tints the cited quote, as T3 paints `::highlight(t3-assistant-citation)`. False when the quote is gone.
    @discardableResult
    public func highlightCitation(_ citation: ThreadAssistantCitation) -> Bool {
        dismissCitationHighlight()
        guard let range = AssistantSelectionText.locate(citation, in: selectionText) else { return false }
        citationTint = (range, 0)
        citationStart = Date()
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Runs only for the three seconds the pulse lasts.
        citationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let tint = self.citationTint else { return }
                let t = Date().timeIntervalSince(self.citationStart)
                guard t < Self.citationTotal else { self.dismissCitationHighlight(); return }
                self.citationTint = (tint.range, Self.citationOpacity(at: t, reducedMotion: reduced))
                for rect in self.selectedLineRects(tint.range) { self.setNeedsDisplay(rect) }
            }
        }
        citationKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let window = event.window, bare = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            nonisolated(unsafe) let unsafeWindow = window
            let dismissed = MainActor.assumeIsolated { () -> Bool in
                guard let self, unsafeWindow === self.window, self.citationFindBarOpen?() != true else { return false }
                self.dismissCitationHighlight()
                return true
            }
            // A bare Escape ends here; one with modifiers still reaches the app.
            return dismissed && bare ? nil : event
        }
        return true
    }

    /// The first line of the cited quote, for scrolling it into view.
    public var citationRect: NSRect? { citationTint.flatMap { selectedLineRects($0.range).first } }

    public func dismissCitationHighlight() {
        citationTimer?.invalidate()
        citationTimer = nil
        if let keys = citationKeys { NSEvent.removeMonitor(keys) }
        citationKeys = nil
        guard let tint = citationTint else { return }
        citationTint = nil
        for rect in selectedLineRects(tint.range) { setNeedsDisplay(rect) }
    }

    // MARK: Read-aloud highlight (readAloudHighlight.ts at 6347)

    /// The reply this view shows, for the read-aloud highlight; nil while it streams.
    public var readAloudId: String? {
        didSet {
            guard readAloudId != oldValue else { return }
            if readAloudId != nil { ReadAloudController.shared.add(self) }
            ReadAloudController.shared.visibilityChanged()
            readAloudWordChanged()
        }
    }
    /// The block and the word being read, as offsets into `selectionText`.
    private var readAloudTint: (block: NSRange, word: NSRange?)?
    /// Watches the timeline scroll while this view shows the word being read, for `Jump to current`.
    private var readAloudScrollObserver: NSObjectProtocol?

    /// Starts or stops watching the scroll; only the view showing the word being read watches.
    private func followReadAloud(_ on: Bool) {
        let clip = enclosingScrollView?.contentView
        if on, readAloudScrollObserver == nil, let clip {
            ReadAloudController.shared.following = self
            readAloudScrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.measureReadAloudAway() }
            }
        } else if !on, let o = readAloudScrollObserver {
            NotificationCenter.default.removeObserver(o)
            readAloudScrollObserver = nil
        }
    }

    /// `measureAway`: which way the word being read sits outside the timeline's visible part.
    private func measureReadAloudAway() {
        let c = ReadAloudController.shared
        guard let id = readAloudId, c.readingId == id, let clip = enclosingScrollView?.contentView,
              let range = readAloudTint?.word ?? readAloudTint?.block, let rect = selectedLineRects(range).first else { return }
        let r = clip.convert(rect, from: self)
        let view = clip.bounds
        let (top, bottom) = clip.isFlipped ? (r.minY, r.maxY) : (-r.maxY, -r.minY)
        let (viewTop, viewBottom) = clip.isFlipped ? (view.minY, view.maxY) : (-view.maxY, -view.minY)
        c.reportAway(bottom < viewTop ? .above : top > viewBottom ? .below : nil)
    }
    /// Each spoken word's place in `selectionText`, found once per reading; nil for words the reply doesn't show.
    private var spokenMap: (spoken: String, layoutWidth: CGFloat, starts: [Int], ranges: [NSRange?])?

    private func readAloudMap(_ spoken: String) -> (starts: [Int], ranges: [NSRange?]) {
        if let m = spokenMap, m.spoken == spoken, m.layoutWidth == bounds.width { return (m.starts, m.ranges) }
        let shown = selectionText as NSString
        let words = try! NSRegularExpression(pattern: #"\S+"#).matches(in: spoken, range: NSRange(location: 0, length: (spoken as NSString).length))
        let trim = CharacterSet.punctuationCharacters.union(.symbols)
        var cursor = 0
        var ranges: [NSRange?] = []
        for w in words {
            let core = (spoken as NSString).substring(with: w.range).trimmingCharacters(in: trim)
            // The words are said in order, so each is looked for a little way past the last one found.
            let window = NSRange(location: cursor, length: min(shown.length - cursor, 2_000))
            let found = core.isEmpty ? NSRange(location: NSNotFound, length: 0) : shown.range(of: core, range: window)
            if found.location == NSNotFound { ranges.append(nil) } else { ranges.append(found); cursor = NSMaxRange(found) }
        }
        spokenMap = (spoken, bounds.width, words.map(\.range.location), ranges)
        return (words.map(\.range.location), ranges)
    }

    private func repaint(_ tint: (block: NSRange, word: NSRange?)?) {
        for r in [tint?.block, tint?.word].compactMap({ $0 }) {
            for rect in selectedLineRects(r) { setNeedsDisplay(rect) }
        }
    }

    public func readAloudChanged() {}

    public func readAloudShows(_ id: String) -> Bool {
        readAloudId == id && window != nil && !isHiddenOrHasHiddenAncestor
    }

    /// Repaints only the old and the new word's lines (and their blocks when the block changes).
    public func readAloudWordChanged() {
        let c = ReadAloudController.shared
        var next: (block: NSRange, word: NSRange?)?
        if let id = readAloudId, c.readingId == id, let word = c.word, readAloudShows(id) {
            let map = readAloudMap(c.spokenText)
            let index = (map.starts.lastIndex { $0 <= word.location }) ?? 0
            if index < map.ranges.count, let shown = map.ranges[index] {
                let block = selectionBoxes.lazy.map { NSRange(location: $0.offset, length: ($0.box.text as NSString).length) }
                    .first { NSLocationInRange(shown.location, $0) } ?? shown
                next = (block, shown)
            } else if let tint = readAloudTint {
                next = (tint.block, nil)
            }
        }
        let old = readAloudTint
        followReadAloud(next != nil)
        if old?.block == next?.block, old?.word == next?.word { return }
        readAloudTint = next
        measureReadAloudAway()
        if old?.block != next?.block { repaint(old); repaint(next) } else {
            for r in [old?.word, next?.word].compactMap({ $0 }) { for rect in selectedLineRects(r) { setNeedsDisplay(rect) } }
        }
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { clearAssistantSelection(); return }
        if event.keyCode == 48, let cite = citeButton?.cite, cite.isEnabled { window?.makeFirstResponder(cite); return }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c", let range = assistantRange {
            NSPasteboard.general.clearContents()
            let payload = copiedPayload(range)
            NSPasteboard.general.setString(payload.markdown, forType: .string)
            if let html = payload.html { NSPasteboard.general.setString(html, forType: .html) }
            return
        }
        super.keyDown(with: event)
    }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            clearAssistantSelection()
            dismissCitationHighlight()
            // Recycled out of the timeline: the word went the way it was last seen going.
            if readAloudScrollObserver != nil {
                followReadAloud(false)
                let c = ReadAloudController.shared
                c.reportAway(c.away ?? .below)
            }
        }
        updateMediaPriority()
        if readAloudId != nil, ReadAloudController.shared.readingId == readAloudId {
            ReadAloudController.shared.visibilityChanged()
            readAloudWordChanged()
        }
    }

    /// The active find match's first line box, counted as `draw` counts. A match in a diagram's source switches the
    /// block to its code first (`revealSource`, ChatMarkdown.tsx:1029-1031).
    public func activeFindRect() -> CGRect? {
        guard let active = threadFindOccurrence, !threadFindQuery.isEmpty, bounds.width > 0 else { return nil }
        var seen = 0
        var scroller: (index: Int, viewport: CGRect, contentWidth: CGFloat)?
        for item in layout(forWidth: bounds.width).items {
            switch item {
            case .scroll(let index, let viewport, let width): scroller = (index, viewport, width)
            case .endClip: scroller = nil
            case .text(let box, let origin):
                let ranges = box.findRanges(threadFindQuery, stopsAtLineBreaks: findStopsAtLineBreaks)
                if active < seen + ranges.count, let span = box.spans(ranges[active - seen]).first {
                    let area = box.contentArea(at: ranges[active - seen].location, baseline: MarkdownTextBox.snappedBaseline(origin.y + span.baseline))
                    var x = origin.x + span.x0
                    let w = max(1, span.x1 - span.x0)
                    if let s = scroller {
                        // A match in a scrolled code block comes into its viewport with 16px to spare (useThreadFindNavigation.ts:185-193).
                        let old = codeOffset(s.index, s.viewport, s.contentWidth)
                        var left = old
                        if x - left < s.viewport.minX { left += x - left - s.viewport.minX - 16 }
                        else if x + w - left > s.viewport.maxX { left += x + w - left - s.viewport.maxX + 16 }
                        left = setCodeOffset(s.index, left, s.viewport, s.contentWidth)
                        x -= left
                    }
                    return CGRect(x: x, y: area.y, width: w, height: area.height)
                }
                seen += ranges.count
            case .hiddenText(let code, let index):
                let count = ThreadFindText.count(code, threadFindQuery)
                if active < seen + count, !diagramCode.contains(index) {
                    toggleDiagram(index)
                    layoutSubtreeIfNeeded()
                    return activeFindRect()
                }
                seen += count
            default: break
            }
        }
        return nil
    }

    /// The bottom of each find match's last line, in order; nil for a match in a diagram's hidden source, which has no
    /// box on screen. Unlike `activeFindRect`, it switches no diagram to its source.
    func findMatchBottoms() -> [CGFloat?] {
        guard !threadFindQuery.isEmpty, bounds.width > 0 else { return [] }
        var out: [CGFloat?] = []
        for item in layout(forWidth: bounds.width).items {
            switch item {
            case .text(let box, let origin):
                for range in box.findRanges(threadFindQuery, stopsAtLineBreaks: findStopsAtLineBreaks) {
                    out.append(box.spans(range).last.map { origin.y + box.lineTop(baseline: $0.baseline) + box.lineHeight(baseline: $0.baseline) })
                }
            case .hiddenText(let code, _): out += Array(repeating: nil, count: ThreadFindText.count(code, threadFindQuery))
            default: break
            }
        }
        return out
    }

    /// How many find matches this message shows (the plan card's preview decides whether to open).
    public func findMatchCount() -> Int {
        guard !threadFindQuery.isEmpty, bounds.width > 0 else { return 0 }
        return layout(forWidth: bounds.width).items.reduce(0) { sum, item in
            switch item {
            case .text(let box, _): sum + box.findRanges(threadFindQuery, stopsAtLineBreaks: findStopsAtLineBreaks).count
            case .hiddenText(let code, _): sum + ThreadFindText.count(code, threadFindQuery)
            default: sum
            }
        }
    }

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0, !document.blocks.isEmpty else { return }
        ctx.setShouldSmoothFonts(FontRuntime.smoothing)
        ctx.setAllowsFontSmoothing(FontRuntime.smoothing)
        let dark = effectiveAppearance.isDark
        let layout = layout(forWidth: bounds.width)
        // Find counts every match before the active one, so a search walks the whole message.
        let range = threadFindQuery.isEmpty ? layout.drawRange(dirtyRect) : (layout.items.indices, 0, 0, 0)
        var chipIndex = range.chip - 1
        var contextIndex = range.context - 1
        var findOccurrence = 0
        var selectionOffset = range.selection
        // One entry per open `.clip` or `.scroll`, so a formula scrolling inside a scrolling table closes only its own fade.
        var fades: [(CGRect, CGFloat, CGFloat, CGFloat)?] = []
        for item in layout.items[range.items] {
            switch item {
            case .text(let box, let origin):
                // A long code block lays out only the lines near what this pass paints.
                let boxClip = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
                // The read-aloud tint behind the block being read and, stronger, the word (index.css:478-484 at 6347).
                if let reading = readAloudTint { for (tint, alpha) in [(reading.block, dark ? 0.22 : 0.09), (reading.word, dark ? 0.55 : 0.32)] {
                    guard let tint else { continue }
                    let overlap = NSIntersectionRange(tint, NSRange(location: selectionOffset, length: (box.text as NSString).length))
                    guard overlap.length > 0 else { continue }
                    ctx.setFillColor(Themed.color(\.info, alpha).cgColor(in: self))
                    for span in box.spans(NSRange(location: overlap.location - selectionOffset, length: overlap.length), clip: boxClip) {
                        ctx.fill(CGRect(x: origin.x + span.x0, y: origin.y + box.lineTop(baseline: span.baseline),
                                        width: max(1, span.x1 - span.x0), height: box.lineHeight(baseline: span.baseline)))
                    }
                } }
                if let cited = citationTint, cited.opacity > 0 {
                    let overlap = NSIntersectionRange(cited.range, NSRange(location: selectionOffset, length: (box.text as NSString).length))
                    if overlap.length > 0 {
                        ctx.setFillColor(Themed.color(\.primary, cited.opacity).cgColor(in: self))
                        for span in box.spans(NSRange(location: overlap.location - selectionOffset, length: overlap.length), clip: boxClip) {
                            ctx.fill(CGRect(x: origin.x + span.x0, y: origin.y + box.lineTop(baseline: span.baseline),
                                            width: max(1, span.x1 - span.x0), height: box.lineHeight(baseline: span.baseline)))
                        }
                    }
                }
                if let range = assistantRange {
                    let overlap = NSIntersectionRange(range, NSRange(location: selectionOffset, length: (box.text as NSString).length))
                    if overlap.length > 0 {
                        ctx.setFillColor(NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).cgColor)
                        for span in box.spans(NSRange(location: overlap.location - selectionOffset, length: overlap.length), clip: boxClip) {
                            ctx.fill(CGRect(x: origin.x + span.x0, y: origin.y + box.lineTop(baseline: span.baseline),
                                            width: max(1, span.x1 - span.x0), height: box.lineHeight(baseline: span.baseline)))
                        }
                    }
                }
                selectionOffset += (box.text as NSString).length + 1
                // T3 indexes the rendered text: chip labels, not code block titles or image alt text (threadFindText.ts).
                // Matches paint as CSS highlights (index.css:376-394): a background behind the font's content area
                // and the text inside it in the highlight's foreground.
                let visible = origin.y <= dirtyRect.maxY && origin.y + box.height >= dirtyRect.minY
                if visible { box.draw(in: ctx, at: origin, clip: dirtyRect) }
                if !threadFindQuery.isEmpty {
                    for range in box.findRanges(threadFindQuery, stopsAtLineBreaks: findStopsAtLineBreaks) {
                        let active = findOccurrence == threadFindOccurrence
                        findOccurrence += 1
                        guard visible else { continue }
                        ctx.setFillColor(SearchMatchColors.background(active: active, dark: dark).cgColor)
                        for span in box.spans(range, clip: boxClip) {
                            let area = box.contentArea(at: range.location, baseline: MarkdownTextBox.snappedBaseline(origin.y + span.baseline))
                            ctx.fill(CGRect(x: origin.x + span.x0, y: area.y, width: span.x1 - span.x0, height: area.height))
                        }
                        box.draw(range, color: SearchMatchColors.foreground(active: active, dark: dark), in: ctx, at: origin, clip: dirtyRect)
                    }
                }
            case .box(let rect, let fill, let border, let radius):
                drawBox(rect, fill: fill, border: border, radius: radius, in: ctx)
            case .citationCard(let rect, let url):
                // `bg-black/10 hover:bg-black/14 dark:bg-black/35 dark:hover:bg-black/50`.
                let alpha: CGFloat = dark ? (hoveredCitation == url ? 0.5 : 0.35) : (hoveredCitation == url ? 0.14 : 0.1)
                drawBox(rect, fill: NSColor.black.withAlphaComponent(alpha), border: nil, radius: 8, in: ctx)
            case .glyphs(let string, let point):
                let line = CTLineCreateWithAttributedString(string)
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                ctx.saveGState()
                ctx.textMatrix = .identity
                ctx.translateBy(x: point.x - width, y: point.y)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textPosition = .zero
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            case .symbol(let kind, let rect, let color):
                ctx.setFillColor(color.cgColor(in: self))
                ctx.setStrokeColor(color.cgColor(in: self))
                switch kind {
                case 0: ctx.fillEllipse(in: rect)
                case 1: ctx.setLineWidth(1); ctx.strokeEllipse(in: rect)
                default: ctx.fill(rect)
                }
            case .checkbox(let rect, let checked):
                drawCheckbox(rect, checked: checked, dark: dark, in: ctx)
            case .icon(let name, let rect, let color):
                Self.drawIcon(name.definition, in: rect, color: color.cgColor(in: self), ctx: ctx)
            case .fileIcon(let path, let rect):
                let (icon, color) = FileTypeIcon.icon(for: path)
                Self.drawIcon(icon, in: rect, color: color.cgColor(in: self), ctx: ctx)
            case .fileChip(let chip):
                chipIndex += 1
                let hovered = hoveredChip == chipIndex
                drawBox(chip.frame, fill: ThreadDesign.uses3814(dark: dark) ? nil : hovered ? FileChipStyle.hoverFill : FileChipStyle.fill,
                        border: ThreadDesign.uses3814(dark: dark) ? nil : hovered ? FileChipStyle.hoverBorder : FileChipStyle.border, radius: chip.frame.height / 1.41 * 0.5,
                        fillUnderBorder: true, in: ctx)
                if hovered, ThreadDesign.uses3814(dark: dark) {
                    ctx.setStrokeColor(FileChipStyle.foreground.cgColor(in: self)); ctx.setLineWidth(0.5)
                    ctx.move(to: CGPoint(x: chip.icon.maxX + chip.icon.width * 0.2, y: chip.frame.maxY - 1))
                    ctx.addLine(to: CGPoint(x: chip.frame.maxX, y: chip.frame.maxY - 1)); ctx.strokePath()
                }
                let (icon, color) = FileChipStyle.icon(for: chip.meta)
                Self.drawIcon(icon, in: chip.icon, color: color.cgColor(in: self), ctx: ctx)
            case .contextChip(let chip) where chip.card:
                contextIndex += 1
                let hovered = hoveredContextChip == contextIndex
                if ThemeRuntime.isDither(dark: dark), ThreadDesign.layoutUses3814 == nil {
                    drawBox(chip.frame, fill: RedesignTokens.Card.fill, border: RedesignTokens.Card.border, radius: RedesignTokens.Card.radius, in: ctx)
                    if hovered { drawBox(chip.frame, fill: RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark), border: nil, radius: RedesignTokens.Card.radius, in: ctx) }
                } else {
                    // `bg-black/10 hover:bg-black/14 dark:bg-black/35 dark:hover:bg-black/50`, as a quote card.
                    let alpha: CGFloat = dark ? (hovered ? 0.5 : 0.35) : (hovered ? 0.14 : 0.1)
                    drawBox(chip.frame, fill: NSColor.black.withAlphaComponent(alpha), border: nil, radius: 8, in: ctx)
                }
            case .contextChip(let chip):
                contextIndex += 1
                var look = chip.look
                let thumbnail = chip.imageAttachmentId.flatMap { MarkdownContextChips.thumbnails[$0] }
                if let accent = thumbnail?.accent { look.accentOverride = accent }
                let (icon, iconColor) = look.icon
                ComposerChipAttachment.draw(look: look, label: chip.label, icon: icon, iconColor: iconColor, in: chip.snappedFrame, ctx: ctx,
                                            hovered: chip.isInteractive && hoveredContextChip == contextIndex, thumbnail: thumbnail?.image)
            case .remoteImage:
                break
            case .link:
                break
            case .hiddenText(let code, _):
                if !threadFindQuery.isEmpty { findOccurrence += ThreadFindText.count(code, threadFindQuery) }
            case .math(let layout, let origin, let color, let clip):
                guard CGRect(x: origin.x, y: origin.y - layout.height, width: layout.width, height: layout.height + layout.depth)
                    .insetBy(dx: -2, dy: -2).intersects(dirtyRect) else { break }
                ctx.saveGState()
                if let clip { ctx.clip(to: clip) }
                layout.draw(in: ctx, at: origin, color: color.cgColor(in: self), error: MarkdownStyle.mathError.cgColor(in: self))
                ctx.restoreGState()
            case .favicon(let host, let rect):
                guard rect.intersects(dirtyRect) else { break }
                let color = MarkdownStyle.link.cgColor(in: self)
                switch MarkdownFavicons.face(host, ready: { [weak self] in self?.needsDisplay = true }) {
                case .brand(let icon): Self.drawIcon(icon.definition, in: rect, color: color, ctx: ctx)
                case .globe: Self.drawIcon(IconName.globe.definition, in: rect, color: color, ctx: ctx)
                case .loading: break
                case .image(let image):
                    // `rounded-sm` (6px).
                    ctx.saveGState()
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
                    ctx.clip()
                    ctx.translateBy(x: rect.minX, y: rect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.interpolationQuality = .high
                    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
                    ctx.restoreGState()
                }
            case .clip(let rect):
                fades.append(nil)
                ctx.saveGState()
                ctx.clip(to: rect)
            case .scroll(let index, let viewport, let width):
                // Redesign fades a too-wide inline formula's edges too, so the part past the line reads as scrolled off.
                let inlineFormula = MarkdownMathStyle.isInlineScroll(index) && ThreadDesign.redesign
                if index < 0 || inlineFormula, width > viewport.width {
                    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                    fades.append((viewport, codeOffset(index, viewport, width), width, inlineFormula ? 0 : MarkdownStyle.codeScrollbar))
                } else {
                    fades.append(nil)
                }
                ctx.saveGState()
                if !MarkdownMathStyle.isInlineScroll(index), let thumb = Self.codeThumb(viewport, width, codeOffset(index, viewport, width)) {
                    // The frame's `overflow-hidden rounded-lg` clips the bar at the block's bottom corners.
                    ctx.saveGState()
                    ctx.addPath(CGPath(roundedRect: CGRect(x: viewport.minX, y: viewport.minY - 10, width: viewport.width, height: viewport.height + 10),
                                       cornerWidth: 9, cornerHeight: 9, transform: nil))
                    ctx.clip()
                    ctx.setFillColor(Themed.color(\.contrastBorder, 0.78).cgColor(in: self))
                    ctx.addPath(CGPath(roundedRect: thumb, cornerWidth: thumb.height / 2, cornerHeight: thumb.height / 2, transform: nil))
                    ctx.fillPath()
                    ctx.restoreGState()
                }
                if inlineFormula, let thumb = Self.codeThumb(viewport, width, codeOffset(index, viewport, width)) {
                    // A 2pt scroll thumb just under a too-wide inline formula: the edge fade alone read as a hard
                    // clip (T8, Sol and Gemini, round 2). It sits in the line gap, so nothing moves.
                    // The thumb alone, quiet: a full track and a muted-text thumb read as an underline.
                    ctx.setFillColor(Themed.color(\.contrastBorder, 0.78).cgColor(in: self))
                    let bar = CGRect(x: thumb.minX, y: viewport.maxY + 2, width: thumb.width, height: 2)
                    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 1, cornerHeight: 1, transform: nil))
                    ctx.fillPath()
                }
                ctx.clip(to: viewport)
                ctx.translateBy(x: -codeOffset(index, viewport, width), y: 0)
            case .endClip:
                ctx.restoreGState()
                if let (viewport, offset, width, lane) = fades.popLast() ?? nil {
                    Self.drawTableFade(viewport, offset: offset, contentWidth: width, lane: lane, in: ctx)
                    // Redesign's Copy stays in the header row over a scrolling table: the header text fades out under it.
                    if offset < width - viewport.width, let copy = layout.controls.first(where: {
                        if case .copyTable = $0.action { return viewport.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                        return false
                    }) {
                        Self.clearHeader(under: copy.frame, viewport: viewport, in: ctx)
                    }
                    ctx.endTransparencyLayer()
                }
            case .image(let image, let rect):
                // The view is flipped; CGImage draws bottom up.
                ctx.saveGState()
                ctx.translateBy(x: rect.minX, y: rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
                ctx.restoreGState()
            }
        }
    }

    /// ScrollArea's 1.5rem mask, shortened to the remaining overflow at either edge.
    private static func drawTableFade(_ viewport: CGRect, offset: CGFloat, contentWidth: CGFloat, lane: CGFloat, in ctx: CGContext) {
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)] as CFArray, locations: [0, 1])!
        let edges: [(CGFloat, CGFloat)] = [(viewport.minX, min(24, offset)), (viewport.maxX, -min(24, contentWidth - viewport.width - offset))]
        for (x, length) in edges where length != 0 {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: min(x, x + length), y: viewport.minY, width: abs(length), height: viewport.height - lane))
            ctx.setBlendMode(.destinationIn)
            ctx.drawLinearGradient(gradient, start: CGPoint(x: x, y: 0), end: CGPoint(x: x + length, y: 0), options: [])
            ctx.restoreGState()
        }
    }

    /// Clears the header row from `Space.m` before the Copy control to the card's edge, with a fade over that space.
    /// The header row is as tall as the control is centred in it.
    private static func clearHeader(under control: CGRect, viewport: CGRect, in ctx: CGContext) {
        let fade = RedesignTokens.Space.m, start = control.minX - fade
        let row = CGRect(x: start, y: viewport.minY, width: viewport.maxX - start, height: control.maxY + (control.minY - viewport.minY) - viewport.minY)
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1])!
        ctx.saveGState()
        ctx.clip(to: row)
        ctx.setBlendMode(.destinationIn)
        ctx.drawLinearGradient(gradient, start: CGPoint(x: start, y: 0), end: CGPoint(x: control.minX, y: 0), options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }

    /// CSS box: the border is drawn inside the rect, the fill inside the border.
    /// Blink snaps box edges to device pixels (`PixelSnappedIntRect`): each edge rounds on its own.
    // ponytail: 2x device pixels, like TextLine.baseline
    /// `fillUnderBorder`: the CSS default `background-clip: border-box`, visible under a translucent border.
    private func drawBox(_ unsnapped: CGRect, fill: NSColor?, border: NSColor?, radius: CGFloat, fillUnderBorder: Bool = false, in ctx: CGContext) {
        func snap(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
        let x0 = snap(unsnapped.minX), y0 = snap(unsnapped.minY)
        let rect = CGRect(x: x0, y: y0, width: max(0.5, snap(unsnapped.maxX) - x0), height: max(0.5, snap(unsnapped.maxY) - y0))
        func path(_ r: CGRect, _ radius: CGFloat) -> CGPath {
            radius > 0 ? CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil)
                       : CGPath(rect: r, transform: nil)
        }
        let inner = border == nil ? rect : rect.insetBy(dx: 1, dy: 1)
        if let fill {
            ctx.setFillColor(fill.cgColor(in: self))
            if fillUnderBorder { ctx.addPath(path(rect, radius)) } else { ctx.addPath(path(inner, max(0, radius - (border == nil ? 0 : 1)))) }
            ctx.fillPath()
        }
        if let border {
            ctx.setFillColor(border.cgColor(in: self))
            ctx.addPath(path(rect, radius))
            ctx.addPath(path(inner, max(0, radius - 1)))
            ctx.fillPath(using: .evenOdd)
        }
    }

    /// Chromium's disabled checkbox, sampled from the reference renders: 13px, 2px radius, 1px border;
    /// checked is a solid box with a check stroked at 16% of its size.
    private func drawCheckbox(_ rect: CGRect, checked: Bool, dark: Bool, in ctx: CGContext) {
        func gray(_ v: CGFloat) -> CGColor { CGColor(srgbRed: v / 255, green: v / 255, blue: v / 255, alpha: 1) }
        if ThemeRuntime.isDither(dark: dark), ThreadDesign.layoutUses3814 == nil {
            // Redesign: a done task is an accent box with its check, an open one a muted outline, so neither reads as disabled.
            let radius = RedesignTokens.Radius.joined
            if checked {
                ctx.setFillColor(Themed.color(\.primary).cgColor(in: self))
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.fillPath()
                let w = rect.width, h = rect.height
                ctx.move(to: CGPoint(x: rect.minX + w * 0.25, y: rect.minY + h * 0.5))
                ctx.addLine(to: CGPoint(x: rect.minX + w * 0.43, y: rect.minY + h * 0.68))
                ctx.addLine(to: CGPoint(x: rect.minX + w * 0.77, y: rect.minY + h * 0.32))
                ctx.setStrokeColor(Themed.color(\.primaryForeground).cgColor(in: self))
                ctx.setLineWidth(1.5)
                ctx.setLineCap(.round); ctx.setLineJoin(.round)
                ctx.strokePath()
            } else {
                ctx.setStrokeColor(Themed.color(\.mutedForeground).cgColor(in: self))
                ctx.setLineWidth(1)
                ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5, cornerHeight: radius - 0.5, transform: nil))
                ctx.strokePath()
            }
            return
        }
        let outer = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
        if checked {
            ctx.setFillColor(gray(dark ? 0x88 : 0xd9))
            ctx.addPath(outer)
            ctx.fillPath()
            let w = rect.width, h = rect.height
            ctx.move(to: CGPoint(x: rect.minX + w * 0.2, y: rect.minY + h * 0.5))
            ctx.addLine(to: CGPoint(x: rect.minX + w * 0.4, y: rect.minY + h * 0.7))
            ctx.addLine(to: CGPoint(x: rect.minX + w * 0.8, y: rect.minY + h * 0.3))
            ctx.setStrokeColor(gray(dark ? 0x4c : 0xf0))
            ctx.setLineWidth(h * 0.16)
            ctx.strokePath()
        } else {
            ctx.setFillColor(gray(dark ? 0x75 : 0xd9))
            ctx.addPath(outer)
            ctx.fillPath()
            ctx.setFillColor(gray(dark ? 0x4c : 0xf9))
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 1, cornerHeight: 1, transform: nil))
            ctx.fillPath()
        }
    }

    /// An icon scaled from its view box: lucide strokes, pierre fills. `currentColor` is `color`.
    static func drawIcon(_ definition: IconDefinition, in rect: CGRect, color: CGColor, ctx: CGContext) {
        let scale = rect.width / definition.viewBox.width
        ctx.saveGState()
        ctx.translateBy(x: rect.minX - definition.viewBox.x * scale, y: rect.minY - definition.viewBox.y * scale)
        ctx.scaleBy(x: scale, y: scale)
        func resolve(_ c: IconColor) -> CGColor? {
            switch c {
            case .none: nil
            case .current: color
            case .rgba(let v): CGColor(srgbRed: CGFloat(v >> 24 & 0xFF) / 255, green: CGFloat(v >> 16 & 0xFF) / 255,
                                       blue: CGFloat(v >> 8 & 0xFF) / 255, alpha: CGFloat(v & 0xFF) / 255)
            }
        }
        for element in definition.elements {
            guard let path = try? element.cgPath() else { continue }
            let paint = element.paint
            ctx.saveGState()
            ctx.translateBy(x: paint.offsetX, y: paint.offsetY)
            ctx.setAlpha(paint.opacity)
            if let fill = resolve(paint.fill) {
                ctx.setFillColor(fill)
                ctx.addPath(path)
                ctx.fillPath(using: paint.evenOdd ? .evenOdd : .winding)
            }
            if let stroke = resolve(paint.stroke) {
                ctx.setStrokeColor(stroke)
                ctx.setLineWidth(paint.strokeWidth)
                let cap: CGLineCap = switch paint.lineCap { case .butt: .butt; case .round: .round; case .square: .square }
                let join: CGLineJoin = switch paint.lineJoin { case .miter: .miter; case .round: .round; case .bevel: .bevel }
                ctx.setLineCap(cap)
                ctx.setLineJoin(join)
                ctx.addPath(path)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}

/// The interactive part of a file chip; the chip itself is drawn by `MarkdownView`.
private final class FileChipHitView: NSView, HoverSyncClient {
    weak var owner: MarkdownView?
    var index: Int
    var chip: FileChip? { didSet { tooltip.text = chip?.meta.targetPath ?? ""; window?.invalidateCursorRects(for: self) } }
    private lazy var tooltip = TooltipController.attach(to: self, text: "", variant: .code)

    init(owner: MarkdownView, index: Int) {
        self.owner = owner
        self.index = index
        super.init(frame: .zero)
        _ = tooltip
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityRole(.link)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { owner?.chipHover(index, true) }
    override func mouseExited(with event: NSEvent) { owner?.chipHover(index, false) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard let chip, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        tooltip.hide()
        owner?.chipClicked(chip, event: event, view: self)
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let chip else { return }
        tooltip.hide()
        owner?.chipMenu(chip, event: event, view: self)
    }
    override func accessibilityLabel() -> String? { chip?.label }

    @objc func copyPath(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

/// The interactive part of a context chip; the chip itself is drawn by `MarkdownView`.
private final class ContextChipHitView: NSView, HoverSyncClient {
    weak var owner: MarkdownView?
    var index: Int
    var chip: MarkdownContextChip? {
        didSet {
            tooltip.text = chip?.tooltip ?? ""
            if case .openThread(let destination)? = chip?.action, let card = MarkdownView.threadHoverCard {
                let text = tooltip.text
                tooltip.content = { () -> NSView & PopupContent in
                    if let model = card(destination) { return SidebarThreadHoverCardView(model) }
                    return TooltipView(text)
                }
            } else {
                tooltip.content = nil
            }
            setAccessibilityRole(chip?.isInteractive == true ? .button : .staticText)
            window?.invalidateCursorRects(for: self)
        }
    }
    private lazy var tooltip = TooltipController.attach(to: self, text: "")

    init(owner: MarkdownView, index: Int) {
        self.owner = owner
        self.index = index
        super.init(frame: .zero)
        _ = tooltip
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { if chip?.isInteractive == true { addCursorRect(bounds, cursor: .pointingHand) } }
    override func mouseEntered(with event: NSEvent) { owner?.contextChipHover(index, true) }
    override func mouseExited(with event: NSEvent) { owner?.contextChipHover(index, false) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard let chip, chip.isInteractive, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        tooltip.hide()
        owner?.contextChipClicked(chip, view: self)
    }
    override func accessibilityLabel() -> String? { chip?.accessibility }
    override func accessibilityPerformPress() -> Bool {
        guard let chip, chip.isInteractive else { return false }
        owner?.contextChipClicked(chip, view: self)
        return true
    }
}

/// What the app does with a web link in Markdown (ChatMarkdown.tsx:2990-3125): open it, show T3's
/// link menu (with Link to thread or Unlink for a pull request), and the pull request preview card.
@MainActor
public protocol MarkdownLinkHandler: AnyObject {
    func openLink(_ url: URL, from markdown: MarkdownView)
    func showLinkMenu(_ url: URL, event: NSEvent, in view: NSView, from markdown: MarkdownView)
    /// True when the link gets a preview card instead of the URL tooltip.
    func previewsLink(_ url: URL, from markdown: MarkdownView) -> Bool
    func showLinkPreview(_ url: URL, anchor: NSView, from markdown: MarkdownView)
    func hideLinkPreview(anchor: NSView)
}

/// The interactive part of a web link; the text is drawn by `MarkdownView`. The hover waits 350 ms
/// and leaves after 120 ms (`PreviewCardTrigger delay={350} closeDelay={120}`).
private final class MarkdownLinkHitView: NSView, HoverSyncClient {
    weak var owner: MarkdownView?
    var url: URL? {
        didSet {
            // A pull request link shows its card instead of the URL. A quote card is `AssistantCitationEmbed`, which
            // replaces the link and has no URL tooltip (AssistantCitationChip.tsx:117 at 4928).
            tooltip.text = hasPreview || citation != nil || url?.scheme == "candy-details" ? "" : url?.absoluteString ?? ""
            window?.invalidateCursorRects(for: self)
        }
    }
    private var tooltip: TooltipController!
    private var pending: DispatchWorkItem?
    private var previewing = false

    init(owner: MarkdownView) {
        self.owner = owner
        super.init(frame: .zero)
        tooltip = TooltipController.attach(to: self, text: "")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityRole(.link)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var handler: MarkdownLinkHandler? { MarkdownView.linkHandler }
    private var hasPreview: Bool {
        guard let url, let owner, let handler else { return false }
        return handler.previewsLink(url, from: owner)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    private var citation: ThreadAssistantCitation? { url.flatMap { ThreadAssistantCitation.parse($0.absoluteString) } }

    override func mouseEntered(with event: NSEvent) {
        if let url, citation != nil { owner?.citationHover(url, true) }
        guard hasPreview else { return }
        tooltip.hide()
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let url = self.url, let owner = self.owner else { return }
            self.previewing = true
            self.handler?.showLinkPreview(url, anchor: self, from: owner)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        if let url, citation != nil { owner?.citationHover(url, false) }
        pending?.cancel()
        pending = nil
        guard previewing else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.previewing = false
            self.handler?.hideLinkPreview(anchor: self)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard let url, let owner, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        tooltip.hide()
        pending?.cancel()
        if previewing { previewing = false; handler?.hideLinkPreview(anchor: self) }
        if owner.followInternalLink(url) { return }
        if let citation = ThreadAssistantCitation.parse(url.absoluteString) {
            // A quote card goes to the quoted response (`useCitationSourceLinkProps`, AssistantCitationChip.tsx:36-52 at 4928).
            MarkdownView.onOpenCitation?(citation)
        } else if MarkdownView.openWorkflowRun(url) {
        } else if !SafeExternalURL.isSafe(url) {
            // T3 opens only http and https from a message (`parseSafeExternalUrl`); a `file:` or app link does nothing.
        } else if let handler { handler.openLink(url, from: owner) } else { NSWorkspace.shared.open(url) }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let url, let owner, url.scheme != "candy-details" else { return }
        tooltip.hide()
        if let handler {
            handler.showLinkMenu(url, event: event, in: self, from: owner)
            return
        }
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open in system browser", action: #selector(openExternal), keyEquivalent: "")
        open.target = self
        let copy = NSMenuItem(title: "Copy Link", action: #selector(copyLink), keyEquivalent: "")
        copy.target = self
        menu.addItem(open)
        menu.addItem(copy)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func openExternal() { if let url, SafeExternalURL.isSafe(url) { NSWorkspace.shared.open(url) } }
    @objc private func copyLink() {
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    override func accessibilityLabel() -> String? { url?.absoluteString }
    override func accessibilityPerformPress() -> Bool {
        guard let url, let owner else { return false }
        if owner.followInternalLink(url) { return true }
        if let citation = ThreadAssistantCitation.parse(url.absoluteString) {
            // A quote card goes to the quoted response (`useCitationSourceLinkProps`, AssistantCitationChip.tsx:36-52 at 4928).
            MarkdownView.onOpenCitation?(citation)
        } else if MarkdownView.openWorkflowRun(url) {
        } else if !SafeExternalURL.isSafe(url) {
            // T3 opens only http and https from a message (`parseSafeExternalUrl`); a `file:` or app link does nothing.
        } else if let handler { handler.openLink(url, from: owner) } else { NSWorkspace.shared.open(url) }
        return true
    }
}

extension MarkdownView: ReadAloudListener {}

extension MarkdownView: ReadAloudFollowing {
    /// `follow(readingRange, true)`: the word scrolled to 40% of the timeline's height.
    public func revealReadAloudWord() -> Bool {
        guard window != nil, let clip = enclosingScrollView?.contentView,
              let range = readAloudTint?.word ?? readAloudTint?.block, let rect = selectedLineRects(range).first else { return false }
        let pad = clip.bounds.height * 0.4
        return scrollToVisible(rect.insetBy(dx: 0, dy: -pad))
    }
}
