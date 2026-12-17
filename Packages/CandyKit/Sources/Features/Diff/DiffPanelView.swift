import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// T3's read-only diff panel for one run (DiffPanel.tsx, DiffPanelShell.tsx): a header row with the
/// scope menu, line totals and view toggles, then the virtualized file list. The panel asks for a
/// run's patch through `loader` (`orchestration.getTurnDiff`, or `getFullThreadDiff` for the first
/// run, research note G 5.3), parses it off the main thread and shows every file collapsed.
public final class DiffPanelView: DSView {
    /// Sends the request and returns the server's reply.
    public typealias Loader = @Sendable (TurnDiffs.Request) async throws -> ThreadTurnDiff

    /// The thread whose runs the panel shows. Changing it clears the panel until `setSummaries`.
    public var threadId: ThreadId? {
        didSet {
            guard threadId != oldValue else { return }
            closeToolCall()
            // A cancelled load returns without clearing `loadTask`, and `setSummaries` waits for it to be nil,
            // so the next thread's git diff never loaded until Refresh.
            loadTask?.cancel()
            loadTask = nil
            summaries = []
            selectedRunId = nil
            requestedRunId = nil
            openedFile = nil
            list.setDiff(UnifiedDiff(""))
            fileTree.model = FileTreeModel(); fileTree.changes = [:]
            searchMatches = []; searchIndex = 0
            list.annotations = []; reviewDraft = nil; reviewStart = nil; reviewDraftAnchor = nil; editingReviewId = nil
            hasDiff = false; hideTestsToggle.isHidden = true; shownFull = nil
            hiddenTestsLabel.isHidden = true; showTestsButton.isHidden = true
            if case .testsHidden = redesignState { redesignState = .none; syncRedesignState() }
            shownSection = nil
            gitSource = nil
            list.loadDiffFiles = nil
            gitResultShown = false
            refreshedSummary = nil
            // A thread change shows the scope picked last in the menu, Changes until one is (#53158, 6316
            // diffPanelStore.ts:41-47, 119-124, 309-314).
            gitScope = gitLoader == nil ? nil : Self.defaultScope
            updateScopeLabel()
        }
    }
    public var loader: Loader?
    public typealias ToolCallLoader = @Sendable (GetTurnItemInput) async throws -> GetTurnItemResult
    public var toolCallLoader: ToolCallLoader?
    private(set) var toolCallTarget: ToolCallDiffTarget?
    private let recordedText = NSTextView()
    private let recordedScroll = NSScrollView()

    public func openToolCall(_ target: ToolCallDiffTarget) {
        toolCallTarget = target
        gitScope = nil; gitSource = nil; pendingFile = nil; requestedRunId = nil
        updateScopeLabel()
        reload()
    }

    public func refreshToolCall(_ items: [ProjectedTurnItem], projection: ThreadProjection? = nil) {
        // A rewind discards the selected tool call's run, or the run that started its subagent: show Changes (#51487).
        // ponytail: a side chat's own runs are not read, add when side chat tool calls open here
        if let target = toolCallTarget, let projection {
            let rolledBack = Set(projection.runs.filter { $0.status == .rolledBack }.map(\.id))
            let childRolledBack = projection.subagents.contains { subagent in
                subagent["childThreadId"]?.stringValue == target.threadId.rawValue
                    && subagent["runId"]?.stringValue.map { rolledBack.contains(RunId(rawValue: $0)) } == true
            }
            if target.runId.map(rolledBack.contains) == true || childRolledBack {
                selectGitScope(.branch)
                return
            }
        }
        guard var target = toolCallTarget,
              let row = items.first(where: { $0.sourceThreadId == target.threadId && $0.sourceItemId == target.itemId }), row.item.type == .fileChange else { return }
        let revision = TurnItemDetail.revision(row.item)
        guard revision != target.revision else { return }
        target.revision = revision
        openToolCall(target)
    }

    /// Stop the request and release recorded content when its surface closes or hides.
    public func closeToolCall() {
        guard toolCallTarget != nil else { return }
        loadTask?.cancel(); loadTask = nil
        toolCallTarget = nil
        showMessage("No patch available for this selection.")
        list.annotations = []; reviewDraft = nil; reviewStart = nil; reviewDraftAnchor = nil; editingReviewId = nil
        shownSection = nil
    }

    private func reloadToolCall(_ target: ToolCallDiffTarget) {
        showMessage("Loading tool call diff...")
        guard let toolCallLoader else { showMessage("No patch available for this selection."); return }
        let whitespace = ignoreWhitespace, root = workspaceRoot
        let request = GetTurnItemInput(threadId: target.threadId, itemId: target.itemId, revision: target.revision)
        loadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let reply = try await toolCallLoader(request)
                guard !Task.isCancelled, let item = reply.item, item.type == .fileChange else {
                    if !Task.isCancelled { self?.loadTask = nil; self?.showMessage("No patch available for this selection.") }
                    return
                }
                if !ToolCallDiff.hasRecordedContent(item) {
                    guard let self, !Task.isCancelled else { return }
                    self.open(runId: target.runId, filePath: target.filePath)
                    return
                }
                let (preview, parsed) = await Task.detached(priority: .userInitiated) {
                    let preview = ToolCallDiff(item, workspaceRoot: root)
                    return (preview, ToolCallDiff.render(preview.patch ?? "", ignoringWhitespace: whitespace))
                }.value
                guard !Task.isCancelled, let self, self.toolCallTarget == target else { return }
                self.loadTask = nil
                if !parsed.files.isEmpty {
                    self.show(parsed, collapsed: ClientSettingsStore.shared.current.bool("diffFilesCollapsed"))
                } else if let patch = preview.patch, !patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.showRecorded([.init(label: "", text: patch)], introduction: "Unsupported diff format. Showing raw patch.")
                } else if !preview.content.isEmpty {
                    self.showRecorded(preview.content)
                } else {
                    self.showMessage(preview.patch?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
                        ? "No net changes in this selection." : "No patch available for this selection.")
                }
                // Two bars, as DiffPanel.tsx:1043-1054 stacks them: the size limit, then the files the patch left out.
                self.truncatedNotice.text = "This preview exceeds the size limit. Changes shown are incomplete."
                self.truncatedNotice.isHidden = !preview.truncated
                self.truncatedBar.isHidden = !preview.truncated
                let count = item["changes"]?.arrayValue?.count ?? 0
                let omitted = parsed.files.isEmpty ? 0 : max(0, count - parsed.files.count)
                self.omittedNotice.text = "This tool call changed \(count) files. The recorded patch omits \(omitted) of them."
                self.omittedNotice.isHidden = omitted == 0
                self.omittedBar.isHidden = omitted == 0
                self.needsLayout = true
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.loadTask = nil
                self.showMessage("No patch available for this selection.", error: error.localizedDescription, failure: error)
            }
        }
    }

    private func showRecorded(_ content: [ToolCallDiff.Content], introduction: String = "The provider recorded file content without a diff.") {
        showMessage("")
        message.isHidden = true
        let text = NSMutableAttributedString(string: introduction + "\n\n",
            attributes: [.font: DSFont.ui(12), .foregroundColor: Themed.color(\.mutedForeground)])
        for entry in content {
            text.append(NSAttributedString(string: entry.label + "\n",
                attributes: [.font: DSFont.ui(12), .foregroundColor: Themed.color(\.mutedForeground)]))
            text.append(NSAttributedString(string: (entry.text.isEmpty ? "Empty content." : entry.text) + "\n\n",
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: Themed.color(\.foreground)]))
        }
        if wrapLines { recordedText.frame.size.width = max(1, bounds.width) }
        recordedText.textStorage?.setAttributedString(text)
        recordedScroll.isHidden = false
        needsLayout = true
    }


    // MARK: Git scopes

    /// T3's Changes (`branch`, the branch range against its base) and Uncommitted (`unstaged`, the working
    /// tree) scopes (diffPanelStore.ts, DiffPanel.tsx:289-412). The default selection.
    /// `commit` is one local commit's own changes (4928 diffPanelStore.ts, #19941).
    public enum GitScope: Equatable, Sendable { case branch, unstaged, commit(String) }
    private static let defaultScopeKey = "t3code.diffDefaultScope"
    /// `DiffPanelDefaultScope`: the scope picked last in the panel's menu (DiffPanel.tsx:1288-1292 sets it from Changes
    /// and Uncommitted only); threads without their own pick open on it, persisted like T3's store.
    static var defaultScope: GitScope {
        get { UserDefaults.standard.string(forKey: defaultScopeKey) == "unstaged" ? .unstaged : .branch }
        set { UserDefaults.standard.set(newValue == .unstaged ? "unstaged" : "branch", forKey: defaultScopeKey) }
    }
    /// `review.getDiffPreview` with `commitSha`.
    public typealias CommitLoader = @Sendable (_ cwd: String, _ sha: String, _ baseRef: String?, _ ignoreWhitespace: Bool) async throws -> ReviewDiffPreview
    /// `review.getBranchCommits` for the Commits submenu; nil hides it.
    public typealias BranchCommitsLoader = @Sendable (_ cwd: String, _ baseRef: String?) async throws -> ReviewBranchCommits
    public var commitLoader: CommitLoader?
    public var branchCommitsLoader: BranchCommitsLoader?
    /// The last list read; the open menu keeps the one it opened with (DiffPanel.tsx:246).
    private var branchCommits: ReviewBranchCommits?
    private var branchCommitsError: String?
    private var branchCommitsTask: Task<Void, Never>?
    /// `review.getDiffPreview` for a checkout. Without one the panel shows turn diffs only.
    public typealias GitLoader = @Sendable (_ cwd: String, _ baseRef: String?, _ ignoreWhitespace: Bool) async throws -> ReviewDiffPreview
    /// `vcs.listRefs` with `refKind` local or remote and `includeMatchingRemoteRefs`, 100 refs.
    public typealias RefLoader = @Sendable (_ cwd: String, _ remote: Bool) async -> [VcsRef]
    public var gitLoader: GitLoader? {
        didSet {
            guard (gitLoader == nil) != (oldValue == nil) else { return }
            gitScope = gitLoader == nil ? nil : Self.defaultScope
            updateScopeLabel()
        }
    }
    public var refLoader: RefLoader?
    public typealias FileContentsLoader = @Sendable (_ cwd: String, _ source: ReviewDiffPreview.Source, _ file: UnifiedDiff.File) async throws -> ReviewDiffFileContents
    public var fileContentsLoader: FileContentsLoader? { didSet { updateContextLoader() } }
    public var canReadFiles: @MainActor () -> Bool = { true } { didSet { updateContextLoader() } }
    /// The thread's checkout (`worktreePath ?? workspaceRoot`, DiffPanel.tsx:238).
    public var workspaceRoot: String?
    /// The shown git scope, nil while a turn shows.
    public private(set) var gitScope: GitScope? { didSet { if gitScope != oldValue { gitResultShown = false; updateContextLoader() } } }
    public var selectsGitScopes: Bool { gitLoader != nil }
    private var gitSource: ReviewDiffPreview.Source?
    private var gitCwd: String?
    /// The shown git scope has an answer on screen (a diff, an empty state or an error).
    private var gitResultShown = false
    /// The section whose diff shows: an unsent comment survives a refresh of the same section, as T3 keys its
    /// annotation view by section (DiffPanel.tsx:1174-1175).
    private var shownSection: String?
    private let compareHead = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let compareArrow = IconView(name: .arrowRight, size: 14, strokeColor: Themed.color(\.mutedForeground, 0.7))
    private let baseRefButton = ButtonView("", variant: .ghostMuted, size: .xs).menuTrigger()
    private let truncatedNotice = LabelView("", font: DSFont.ui(11), color: Themed.color(\.mutedForeground))
    private let truncatedBar = CALayer(), truncatedBottom = CALayer()
    /// A tool call's "the recorded patch omits" notice, a second bar under the size-limit one.
    private let omittedNotice = LabelView("", font: DSFont.ui(11), color: Themed.color(\.mutedForeground))
    private let omittedBar = CALayer(), omittedBottom = CALayer()
    private var focusObserver: NSObjectProtocol?
    private var refreshedSummary: RunId?
    private static let baseRefsKey = "t3code.diffBranchBaseRefs"

    /// `selectBranchBaseRef`, kept per thread across relaunches like T3's `branchBaseRefByThreadKey`.
    private var baseRef: String? {
        get { threadId.flatMap { (UserDefaults.standard.dictionary(forKey: Self.baseRefsKey) as? [String: String])?[$0.rawValue] } }
        set {
            guard let threadId else { return }
            var all = UserDefaults.standard.dictionary(forKey: Self.baseRefsKey) as? [String: String] ?? [:]
            // Only ASCII whitespace goes, so a name with a Unicode space keeps it (#44746).
            let normalized = newValue.map(BranchToolbarLogic.trimAsciiWhitespace)
            all[threadId.rawValue] = normalized?.isEmpty == false ? normalized : nil
            UserDefaults.standard.set(all, forKey: Self.baseRefsKey)
        }
    }

    /// `selectGitScope`: generic openings and proactive panels show Changes.
    public func selectGitScope(_ scope: GitScope) {
        guard gitLoader != nil else { return }
        let changed = gitScope != scope || toolCallTarget != nil
        closeToolCall()
        gitScope = scope
        pendingFile = nil; requestedRunId = nil
        updateScopeLabel()
        if changed || !gitResultShown { reload() }
    }

    /// The review section and its title (DiffPanel.tsx:313-325): `turn:<id>` and "Turn n", or the git scope.
    /// `useDiffPanelSessionStore.collapsedFileKeysByScopeKey` (DiffPanel.tsx:353-355, 678-692): each thread and section
    /// keeps the files the user folded or opened for the session, so a reload (an app switch, a refresh) keeps them
    /// instead of applying `diffFilesCollapsed` again.
    // ponytail: grows by one small map per thread and section visited this session; prune if sessions run for weeks
    static var folds: [String: [String: Bool]] = [:]
    private var foldScope: String? { threadId.map { "\($0.rawValue):\(reviewSection.id)" } }
    private func recordFolds() {
        guard let scope = foldScope else { return }
        var map = Self.folds[scope] ?? [:]
        for (i, file) in list.diff.files.enumerated() { map[file.path] = list.collapsed.contains(i) }
        Self.folds[scope] = map
    }

    private var reviewSection: (id: String, title: String) {
        if let target = toolCallTarget { return ("tool-call:\(target.threadId.rawValue):\(target.itemId.rawValue)", "Tool call") }
        return switch gitScope {
        case .branch: ("branch", "Changes")
        case .unstaged: ("unstaged", "Uncommitted")
        case .commit(let sha): ("commit:\(sha)", commitLabel(sha))
        case nil:
            if let summary = selectedSummary { ("turn:\(summary.runId.rawValue)", "Turn \(summary.checkpointTurnCount)") }
            else { ("diff", scopeButton.title ?? "Diff") }
        }
    }
    /// T3's `diffLayout` setting: stacked (unified, the default) or split.
    public var layoutStyle: DiffViewStyle = .unified { didSet { list.style = layoutStyle; layoutToggle.selectedIndex = layoutStyle == .unified ? 0 : 1 } }
    /// `diffWordWrap`, default on.
    public var wrapLines = true { didSet {
        list.wrap = wrapLines; wrapToggle.isPressed = wrapLines
        recordedText.isHorizontallyResizable = !wrapLines
        recordedText.autoresizingMask = wrapLines ? [.width] : []
        recordedText.textContainer?.widthTracksTextView = wrapLines
        recordedText.textContainer?.containerSize = NSSize(width: wrapLines ? recordedScroll.contentSize.width : CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        recordedScroll.hasHorizontalScroller = !wrapLines
    } }
    /// `diffIgnoreWhitespace`, default on; changing it asks the server again.
    public var ignoreWhitespace = true { didSet { whitespaceToggle.isPressed = ignoreWhitespace; if ignoreWhitespace != oldValue { reload() } } }
    /// The right panel's tab mode (`data-preview-panel-mode="inline"`): a 28px header row with 12px
    /// below and no border, as in references 09 and 10. Otherwise the 40px bordered row.
    public var inlineHeader = true { didSet { needsLayout = true; needsDisplay = true } }
    /// T3 shows refresh only for git sources; turn diffs never change.
    public var showsRefresh = false { didSet { refreshButton.isHidden = !showsRefresh; needsLayout = true } }
    public var onOpenFile: (@MainActor (String) -> Void)? {
        didSet {
            guard onOpenFile != nil else { list.onOpenFile = nil; return }
            list.onOpenFile = { [weak self] (path: String) in self?.openChangedFile(path) }
        }
    }
    public var onFileMenu: (@MainActor (String, NSView, NSEvent) -> Void)? {
        didSet {
            guard onFileMenu != nil else { list.onFileMenu = nil; return }
            list.onFileMenu = { [weak self] (path: String, view: NSView, event: NSEvent) in
                guard let self else { return }
                self.onFileMenu?(self.repositoryTarget(path)?.absolute ?? path, view, event)
            }
        }
    }
    /// Opens an absolute path in the preferred editor, for a changed file outside the thread's folder.
    public var onOpenInEditor: (@MainActor (String) -> Void)?

    /// A Git scope's paths start at its repository's folder (`gitCwd`), which can differ from the thread's.
    private func repositoryTarget(_ path: String) -> DiffFileActions.Target? {
        guard gitScope != nil, let repository = gitCwd, let workspaceRoot, repository != workspaceRoot else { return nil }
        return DiffFileActions.target(path, repositoryCwd: repository, workspaceRoot: workspaceRoot)
    }

    /// `openDiffFilePrimaryAction`: the file viewer below the thread's folder, else the editor.
    private func openChangedFile(_ path: String) {
        guard let target = repositoryTarget(path) else { onOpenFile?(path); return }
        if let threadPath = target.threadPath { onOpenFile?(threadPath) } else { onOpenInEditor?(target.absolute) }
    }

    public var onReviewComment: ((JSONValue) -> Void)?
    public var onDeleteReviewComment: ((String) -> Void)?
    public var reviewComments: [JSONValue] = [] { didSet { if reviewComments != oldValue { rebuildReviewAnnotations() } } }
    private var reviewStart: (path: String, line: Int)?
    private var reviewDraft: DiffReviewAnnotationView?
    private var reviewDraftAnchor: DiffAnnotation?
    private var editingReviewId: String?
    /// Counts diff fetches, so an image preview reads its file again after Refresh (#46433).
    private var imageGeneration = 0

    @discardableResult public func handleReviewEscape() -> Bool {
        guard reviewDraft != nil else { return false }
        reviewDraft = nil; reviewStart = nil; reviewDraftAnchor = nil; editingReviewId = nil
        rebuildReviewAnnotations()
        window?.makeFirstResponder(list)
        return true
    }
    private func rebuildReviewAnnotations() {
        // Drop cached cards when a record changes, including when editing switches view type.
        list.annotations = []
        let section = reviewSection.id
        // Comments saved before sections took T3's `turn:` prefix still anchor on their turn.
        let legacy = gitScope == nil ? selectedRunId?.rawValue : nil
        let records = reviewComments.filter {
            let id = $0["sectionId"]?.stringValue
            return (id == section || (legacy != nil && id == legacy)) && $0["contextId"]?.stringValue != editingReviewId
        }
        var byId: [String: JSONValue] = [:]
        var annotations: [DiffAnnotation] = []
        for record in records {
            guard let anchor = DiffReviewContext.anchor(record, diff: list.diff) else { continue }
            annotations.append(anchor); byId[anchor.id] = record
        }
        if let reviewDraftAnchor { annotations.append(reviewDraftAnchor) }
        var images: [String: String] = [:]
        let root = gitCwd ?? workspaceRoot ?? "", generation = imageGeneration
        let workingTree = (gitScope == .branch || gitScope == .unstaged) && !root.isEmpty
        for file in list.diff.files where DiffImagePreviewView.showsPreview(file, workingTree: workingTree) {
            let id = "image:\(generation):\(file.path)"
            images[id] = file.path
            annotations.append(DiffAnnotation(path: file.path, right: true, line: 0, id: id))
        }
        list.annotationView = { [weak self] annotation in
            guard let self else { return nil }
            if annotation.id == self.reviewDraftAnchor?.id { return self.reviewDraft }
            if let path = images[annotation.id] {
                let view = DiffImagePreviewView(absolutePath: root.hasSuffix("/") ? root + path : root + "/" + path, alt: path, generation: generation)
                view.onMeasure = { [weak self] in self?.list.reloadAnnotations() }
                return view
            }
            guard let record = byId[annotation.id] else { return nil }
            let card = DiffReviewCommentCardView(text: record["text"]?.stringValue ?? "")
            card.onDelete = { [weak self] in self?.onDeleteReviewComment?(annotation.id) }
            card.onEdit = { [weak self] in self?.editReview(record, anchor: annotation) }
            return card
        }
        list.annotations = annotations
    }
    private func editReview(_ record: JSONValue, anchor: DiffAnnotation) {
        editingReviewId = anchor.id
        let draft = DiffReviewAnnotationView(); reviewDraft = draft
        draft.editor.text = record["text"]?.stringValue ?? ""
        draft.submit.title = "Save"; draft.submit.isEnabled = true
        reviewDraftAnchor = DiffAnnotation(path: anchor.path, right: anchor.right, line: anchor.line, id: "editing:" + anchor.id)
        draft.onCancel = { [weak self] in self?.handleReviewEscape() }
        draft.onSubmit = { [weak self] text in
            guard let self, case .object(var values) = record else { return }
            values["text"] = .string(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16000)))
            self.onReviewComment?(.object(values)); self.handleReviewEscape()
        }
        rebuildReviewAnnotations(); window?.makeFirstResponder(draft.editor)
    }
    private func beginReview(_ target: DiffLineTarget, extending: Bool = false) {
        // An open comment turns the gutter and line selection off until it is sent or cancelled
        // (`enableGutterUtility: !hasOpenComment`, AnnotatableCodeView.tsx:251-275).
        guard extending || reviewDraft == nil else { return }
        guard onReviewComment != nil, let file = list.diff.files.first(where: { $0.path == target.path }),
              let index = file.hunks.flatMap({ Array($0.lines) }).first(where: {
                  target.right ? list.diff.lines[$0].newNumber == target.newLine : list.diff.lines[$0].oldNumber == target.oldLine
              }) else { return }
        if (!extending && NSApp.currentEvent?.modifierFlags.contains(.shift) != true) || reviewStart?.path != target.path { reviewStart = (target.path, index) }
        let start = reviewStart?.line ?? index
        let id = UUID().uuidString.lowercased()
        let draft = editingReviewId == nil ? reviewDraft ?? DiffReviewAnnotationView() : DiffReviewAnnotationView()
        editingReviewId = nil; reviewDraft = draft
        draft.onCancel = { [weak self] in self?.handleReviewEscape() }
        // The line indices belong to the diff on screen now; a refresh can replace it before the comment is sent.
        let diff = list.diff, section = reviewSection
        draft.onSubmit = { [weak self] text in
            guard let self, let record = DiffReviewContext.record(diff: diff, path: target.path, start: start, end: index,
                text: text, section: section.id, title: section.title, id: id) else { return }
            self.onReviewComment?(record); self.handleReviewEscape()
        }
        // An upward drag anchors the draft below its bottom line, not the line the drag ended on (84ac0eb2d2).
        let bottom = list.diff.lines[max(start, index)]
        let number = Int(target.right ? bottom.newNumber : bottom.oldNumber)
        let bottomLine = number > 0 ? number : (target.right ? target.newLine : target.oldLine)
        reviewDraftAnchor = DiffAnnotation(path: target.path, right: target.right, line: bottomLine, id: id)
        rebuildReviewAnnotations()
        window?.makeFirstResponder(draft.editor)
    }
    public let list = DiffListView()
    private let scroll: ScrollAreaView
    /// The Changes list, an aside on the right that resizes (4928 DiffPanel.tsx:1568-1581, #28244).
    private let treeScroll = FileListPane(sizing: .changes, resizeLabel: "Resize Changes files", listLabel: "Changes files")
    private var fileTree: FileTreeView { treeScroll.tree }
    /// The find widget floating over the files (@pierre/diffs' search panel).
    let findWidget = DiffFindWidget()
    private var find: InputView { findWidget.field }
    private var searchMatches: [DiffPanelSearch.Match] = []
    private var searchIndex = 0
    private let scopeButton = ButtonView("Latest turn", variant: .secondary, size: .xs).menuTrigger()
    private let totals = DiffStatView()
    private let refreshButton = ButtonView(nil, icon: .refreshCw, variant: .ghost, size: .iconSm)
    private let collapseButton = ButtonView(nil, icon: .chevronsUpDown, variant: .ghost, size: .iconSm)
    private let layoutToggle = ToggleGroupView(variant: .segmented, items: [(nil, .rows3), (nil, .columns2)], selected: 0)
    private let wrapToggle = ToggleView(nil, icon: .textWrap, variant: .ghost, size: .sm, pressed: true)
    private let whitespaceToggle = ToggleView(nil, icon: .pilcrow, variant: .ghost, size: .sm, pressed: true)
    private let treeToggle = ToggleView(nil, icon: .folderTree, variant: .ghost, size: .sm)
    /// "Hide test files", shown while the diff has any (DiffPanel.tsx:1315-1338, #26730). Display only.
    private let hideTestsToggle = ToggleView(nil, icon: .flaskConicalOff, variant: .ghost, size: .sm, pressed: DiffHideTestFiles.value)
    private var hideTestsTooltip: TooltipController?
    /// The last diff `show` got, before test files were hidden.
    private var shownFull: (diff: UnifiedDiff, collapsed: Bool)?
    let message = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground, 0.7))
    /// "N test files hidden" and "Show test files" when hiding leaves no file (5258 DiffPanel.tsx:1679-1690,
    /// e3f7eb5085 #42851): `text-xs text-muted-foreground/70`, `gap-2`, centered in the file list.
    let hiddenTestsLabel = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground, 0.7))
    let showTestsButton = DiffInlineButton("Show test files")
    /// The failed request's message above the empty state (DiffPanel.tsx:1093-1097, `text-2xs text-error/80`).
    let errorLine = LabelView("", font: DSFont.ui(11), color: Themed.color(\.error, 0.8))
    /// Redesign's state in place of `message` and `errorLine`: an icon, a plain sentence and Retry for a failure, and
    /// a skeleton while a diff loads. The default themes keep T3's two lines.
    let stateView = EmptyView(title: "", size: .default)
    let stateSkeleton = StateSkeletonView(shape: .diff)
    /// What `message` says, as Redesign shows it.
    private(set) var redesignState: DiffPanelState = .none
    private let headerBorder = CALayer()

    private var summaries: [TurnDiffSummary] = []
    private var selectedRunId: RunId?
    /// A run asked for before its summary arrived.
    private var requestedRunId: RunId?
    private var pendingFile: String?
    /// The file `open(runId:filePath:)` revealed, kept while its turn shows: the `turn` selection's `filePath`
    /// (diffPanelStore.ts:30-35 at 6316).
    private var openedFile: String?
    /// What `thread.copyReference` copies on this tab (copyThreadReference.ts:272-296 at 6316): the revealed file's
    /// path while a turn shows, the SHA while one commit shows, else nothing and the thread is copied.
    public var copyReference: (value: String, isCommit: Bool)? {
        if toolCallTarget != nil { return nil }
        if case .commit(let sha)? = gitScope, !sha.trimmingCharacters(in: .whitespaces).isEmpty { return (sha, true) }
        if gitScope == nil, let file = openedFile, !file.trimmingCharacters(in: .whitespaces).isEmpty { return (file, false) }
        return nil
    }
    private var loadTask: Task<Void, Never>?
    private var hasDiff = false

    public override init(frame frameRect: NSRect) {
        scroll = ScrollAreaView(documentView: list, scrollbars: .native) // `overflow-auto` (DiffPanel.tsx:1178)
        super.init(frame: frameRect)
        scopeButton.trailingIcon = .chevronDown
        scopeButton.iconSize = 14
        scopeButton.iconColor = Themed.color(\.secondaryForeground, 0.7)
        scopeButton.scalesWhenPressed = false
        scopeButton.action = { [weak self] in self?.showScopeMenu() }
        for button in [refreshButton, collapseButton] { button.iconSize = 14 }
        refreshButton.isHidden = true
        refreshButton.action = { [weak self] in self?.reload() }
        collapseButton.action = { [weak self] in
            guard let self else { return }
            list.setAllCollapsed(!list.allCollapsed)
        }
        layoutToggle.items.forEach { $0.iconSize = 14 }
        layoutToggle.invalidateIntrinsicContentSize()
        layoutToggle.onChange = { [weak self] index in
            guard let self else { return }
            // A segmented group always keeps one value (T3 ignores an empty selection).
            guard let index else { layoutToggle.selectedIndex = layoutStyle == .unified ? 0 : 1; return }
            layoutStyle = index == 0 ? .unified : .split
            // The toolbar toggle writes the `diffLayout` setting (DiffPanel.tsx:982-986).
            ClientSettingsStore.shared.update(["diffLayout": .string(index == 0 ? "stacked" : "split")])
        }
        for toggle in [wrapToggle, whitespaceToggle, hideTestsToggle, treeToggle] { toggle.iconSize = 14 }
        hideTestsToggle.isHidden = true
        hiddenTestsLabel.isHidden = true
        hideTestsToggle.setAccessibilityLabel("Hide test files")
        hideTestsTooltip = TooltipController.attach(to: hideTestsToggle, text: "Hide test files", placement: PopupPlacement(side: .top, align: .center, sideOffset: 4))
        showTestsButton.action = { [weak self] in
            DiffHideTestFiles.value = false
            guard let self, let full = self.shownFull else { return }
            self.show(full.diff, collapsed: full.collapsed)
        }
        hideTestsToggle.onPressedChange = { [weak self] hide in
            DiffHideTestFiles.value = hide
            guard let self, let full = self.shownFull else { return }
            self.show(full.diff, collapsed: full.collapsed)
        }
        wrapToggle.onPressedChange = { [weak self] in self?.wrapOverride = $0; self?.wrapLines = $0; self?.syncToggleTooltips() }
        whitespaceToggle.onPressedChange = { [weak self] in self?.ignoreWhitespace = $0; self?.syncToggleTooltips() }
        // Remembered across panels (`t3code.diffFileTreeOpen`, DiffPanel.tsx:123, 238-242).
        treeToggle.onPressedChange = { [weak self] shown in
            UserDefaults.standard.set(shown, forKey: "t3code.diffFileTreeOpen")
            self?.treeScroll.isHidden = !shown; self?.needsLayout = true; self?.syncToggleTooltips()
        }
        treeToggle.isPressed = UserDefaults.standard.bool(forKey: "t3code.diffFileTreeOpen")
        treeScroll.isHidden = !treeToggle.isPressed
        treeScroll.onWidthChange = { [weak self] in self?.needsLayout = true }
        list.onVisibleFile = { [weak self] path in self?.fileTree.selectedPath = path }
        fileTree.onOpenFile = { [weak self] path in self?.fileTree.selectedPath = path; self?.list.reveal(path: path) }
        findWidget.isHidden = true
        for toggle in [findWidget.matchCase, findWidget.wholeWord, findWidget.regex] {
            toggle.action = { [weak self, weak toggle] in toggle?.isPressed.toggle(); self?.search() }
        }
        findWidget.previous.action = { [weak self] in self?.stepSearch(-1) }
        findWidget.next.action = { [weak self] in self?.stepSearch(1) }
        findWidget.close.action = { [weak self] in self?.closeFind() }
        find.onChange = { [weak self] _ in self?.search() }
        find.onCommand = { [weak self] selector in
            guard let self else { return false }
            if selector == #selector(NSResponder.cancelOperation(_:)) { self.closeFind(); return true }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                self.stepSearch(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1); return true
            }
            return false
        }
        list.onLineClick = { [weak self] in self?.beginReview($0) }
        list.onLineRange = { [weak self] start, end in
            self?.beginReview(start)
            self?.beginReview(end, extending: true)
        }
        list.onCollapsedChange = { [weak self] in self?.recordFolds(); self?.updateCollapseButton() }
        list.onContextExpanded = { [weak self] in
            guard let self, !self.find.isHidden else { return }
            self.search()
        }
        headerBorder.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(headerBorder)

        recordedText.isEditable = false
        recordedText.drawsBackground = false
        recordedText.textContainerInset = NSSize(width: 12, height: 12)
        recordedText.isVerticallyResizable = true
        recordedText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        recordedText.autoresizingMask = [.width]
        recordedText.textContainer?.widthTracksTextView = true
        recordedScroll.drawsBackground = false
        recordedScroll.hasVerticalScroller = true
        recordedScroll.documentView = recordedText
        recordedScroll.isHidden = true
        addSubview(recordedScroll)
        message.alignment = .center
        message.lineHeight = 16
        errorLine.lineHeight = 16.5
        [treeScroll, scroll, scopeButton, totals, refreshButton, collapseButton, layoutToggle, wrapToggle, whitespaceToggle, hideTestsToggle, treeToggle, message, hiddenTestsLabel, showTestsButton, errorLine,
         compareHead, compareArrow, baseRefButton, truncatedNotice, omittedNotice, findWidget, stateView, stateSkeleton].forEach(addSubview)
        stateView.isHidden = true
        stateSkeleton.isHidden = true
        baseRefButton.trailingIcon = .chevronDown
        baseRefButton.iconSize = 14
        baseRefButton.scalesWhenPressed = false
        baseRefButton.action = { [weak self] in self?.showBaseRefMenu() }
        refreshButton.setAccessibilityLabel("Refresh diff")
        refreshButton.setTooltip("Refresh diff")
        // Redesign names every icon button (DiffPanel.tsx:1474-1569 for the words).
        addSubview(viewTrack, positioned: .below, relativeTo: wrapToggle)
        viewTrack.isHidden = true
        layoutToggle.items[0].setAccessibilityLabel("Stacked diff view")
        layoutToggle.items[1].setAccessibilityLabel("Split diff view")
        TooltipController.redesign(layoutToggle.items[0], "Stacked diff view")
        TooltipController.redesign(layoutToggle.items[1], "Split diff view")
        syncToggleTooltips()
        truncatedBar.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(truncatedBar); truncatedBar.addSublayer(truncatedBottom)
        truncatedBottom.actions = truncatedBar.actions
        omittedBar.actions = truncatedBar.actions; omittedBottom.actions = truncatedBar.actions
        layer?.addSublayer(omittedBar); omittedBar.addSublayer(omittedBottom)
        truncatedNotice.lineHeight = 16.5
        omittedNotice.lineHeight = 16.5
        [compareHead, compareArrow, baseRefButton, truncatedNotice, omittedNotice].forEach { $0.isHidden = true }
        truncatedBar.isHidden = true
        omittedBar.isHidden = true
        message.isHidden = true
        errorLine.isHidden = true
        totals.isHidden = true
        updateCollapseButton()
        applySettings(initial: true)
        settingsObserver = ClientSettingsStore.shared.observe { [weak self] keys in
            if keys.contains("diffLayout") { self?.applySettings(initial: false) }
            if keys.contains("diffColorScheme") {
                func repaint(_ view: NSView) { view.needsDisplay = true; view.subviews.forEach(repaint) }
                if let self { repaint(self) }
            }
        }
    }

    private var settingsObserver: Int?

    /// The wrap toggle once pressed; until then it follows the `wordWrap` default as it changes
    /// (4928 DiffPanel.tsx `wordWrapOverride ?? settings.wordWrap`, #35922).
    private var wrapOverride: Bool?

    /// `diffLayout` follows the setting; `diffIgnoreWhitespace` seeds its toggle once
    /// (`useState(settings.diffIgnoreWhitespace)`, DiffPanel.tsx:203-206).
    private func applySettings(initial: Bool) {
        let c = ClientSettingsStore.shared.current
        layoutStyle = c.string("diffLayout") == "split" ? .split : .unified
        let wrap = wrapOverride ?? c.bool("wordWrap")
        if wrap != wrapLines || initial { wrapLines = wrap }
        guard initial else { return }
        ignoreWhitespace = c.bool("diffIgnoreWhitespace")
    }

    // MARK: Public API

    /// The thread's checkpoint summaries (`TurnDiffs.summaries(projection)`), any order.
    public func setSummaries(_ summaries: [TurnDiffSummary]) {
        self.summaries = TurnDiffs.sortedForPanel(summaries)
        if toolCallTarget != nil { return }
        if gitScope != nil {
            // A finished turn changed the checkout: the git scope reads it again (`useWorkspaceMutationRefresh`).
            let latest = self.summaries.first?.runId
            if !gitResultShown, loadTask == nil { refreshedSummary = latest; reload() }
            else if latest != refreshedSummary { refreshedSummary = latest; if gitResultShown { reload() } }
            if selectedRunId == nil || !self.summaries.contains(where: { $0.runId == selectedRunId }) { selectedRunId = latest }
            return
        }
        if let requested = requestedRunId, self.summaries.contains(where: { $0.runId == requested }) {
            requestedRunId = nil
            if requested != selectedRunId || !hasDiff { selectedRunId = requested; reload() }
        } else if selectedRunId == nil || !self.summaries.contains(where: { $0.runId == selectedRunId }) {
            selectedRunId = self.summaries.first?.runId
            reload()
        }
        updateScopeLabel()
    }

    /// Selects a run (nil: the latest) and, once its diff is loaded, expands `filePath` and scrolls to it
    /// (`revealDiffFile`, DiffPanel.tsx:551-580).
    public func open(runId: RunId?, filePath: String?) {
        closeToolCall()
        let known = runId.flatMap { id in summaries.first { $0.runId == id }?.runId }
        if let runId, known == nil { requestedRunId = runId } // its summary is still on the way
        let target = known ?? summaries.first?.runId
        pendingFile = filePath
        openedFile = filePath
        let fromGit = gitScope != nil
        gitScope = nil
        if target != selectedRunId || !hasDiff || fromGit {
            selectedRunId = target
            updateScopeLabel()
            reload()
        } else if let filePath {
            pendingFile = nil
            list.reveal(path: filePath)
        }
    }

    /// Shows a patch directly, for previews, tests and git sources.
    public func showPatch(_ patch: String, scopeLabel: String? = nil, collapsed: Bool = true) {
        if let scopeLabel { scopeButton.title = scopeLabel; needsLayout = true }
        show(UnifiedDiff(patch), collapsed: collapsed)
    }

    /// File headers' counts: pierre's (turn diffs) or T3's aligned label (lazy git sources).
    public var statStyle: DiffStatStyle {
        get { list.statStyle }
        set { list.statStyle = newValue }
    }

    // MARK: Loading

    private var selectedSummary: TurnDiffSummary? { summaries.first { $0.runId == selectedRunId } }

    private func reload() {
        loadTask?.cancel()
        loadTask = nil
        if let target = toolCallTarget { reloadToolCall(target); return }
        if let gitScope { reloadGit(gitScope); return }
        guard let summary = selectedSummary, let threadId, let loader else {
            if summaries.isEmpty, threadId != nil { showMessage("No completed turns yet.") }
            return
        }
        let request = TurnDiffs.request(threadId: threadId, summary: summary, ignoreWhitespace: ignoreWhitespace)
        if !hasDiff { showMessage("Loading checkpoint diff...") }
        loadTask = Task { [weak self] in
            do {
                let reply = try await loader(request)
                let parsed = await Task.detached(priority: .userInitiated) { UnifiedDiff(reply.diff) }.value
                guard !Task.isCancelled, let self else { return }
                if reply.diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.showMessage("No net changes in this selection.")
                } else {
                    self.show(parsed, collapsed: ClientSettingsStore.shared.current.bool("diffFilesCollapsed"))
                }
            } catch {
                // T3 shows the RPC error's message, then the no-patch state under it
                // (DiffPanel.tsx:1093-1117, state/query.ts:20-25). An interrupted latest run gets
                // "Failed to load turn diff": its checkpoint is past the server's turn count.
                guard !Task.isCancelled, let self else { return }
                let text = (error as? LocalizedError)?.errorDescription ?? ""
                self.showMessage("No patch available for this selection.",
                                 error: text.trimmingCharacters(in: .whitespaces).isEmpty ? "The environment request failed." : text, failure: error)
            }
        }
    }

    var scopeTitle: String? { scopeButton.title }
    /// The Commits submenu as it would open now, for tests.
    var commitsMenuForTesting: MenuItem? { commitsMenu() }

    /// `selectedGitScopeLabel` (DiffPanel.tsx:445): the commit's subject once its source names it.
    private func commitLabel(_ sha: String) -> String {
        if let s = gitSource, s.kind == "commit", s.headRef == sha, let subject = s.commitSubject { return subject }
        if let c = branchCommits?.commits.first(where: { $0.sha == sha }) { return c.subject }
        return "Commit \(sha.prefix(7))"
    }

    /// Reads the branch's commits for the Commits submenu, once per git load (no polling).
    private func loadBranchCommits() {
        guard let branchCommitsLoader, let cwd = workspaceRoot, branchCommitsTask == nil else { return }
        let base = baseRef
        branchCommitsTask = Task { [weak self] in
            do {
                let result = try await branchCommitsLoader(cwd, base)
                self?.branchCommits = result; self?.branchCommitsError = nil
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? ""
                self?.branchCommitsError = text.isEmpty ? "The environment request failed." : text
            }
            self?.branchCommitsTask = nil
        }
    }

    /// The Commits submenu (DiffPanel.tsx:950-1037): each commit with its relative time, then a
    /// note for errors, an empty branch or a capped list.
    private func commitsMenu() -> MenuItem? {
        // A server without `review.getBranchCommits` (3824) refuses it: no submenu there.
        guard branchCommitsLoader != nil, branchCommitsError == nil || branchCommits != nil else { return nil }
        var rows: [MenuItem] = []
        let selected: String? = { if case .commit(let sha) = gitScope { return sha }; return nil }()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        for c in branchCommits?.commits ?? [] {
            var item = MenuItem(c.subject, kind: .radio(selected == c.sha))
            item.shortcut = TimestampFormat.formatRelativeTimeLabel(c.committedAt, nowMs: nowMs) + "  " + c.sha.prefix(7)
            item.closesOnClick = true
            // Choosing the selected commit again goes back to Changes (`selectScopeValue`).
            item.action = { [weak self] in self?.selectGitScope(selected == c.sha ? .branch : .commit(c.sha)) }
            rows.append(item)
        }
        func note(_ text: String) -> MenuItem { var m = MenuItem(text); m.isDisabled = true; return m }
        if let branchCommitsError { rows.append(note(branchCommitsError)) }
        else if !canReadFiles() { rows.append(note("This connection cannot read local diffs.")) }
        else if branchCommits == nil { rows.append(note("Loading commits...")) }
        else if branchCommits?.commits.isEmpty == true { rows.append(note("No commits on this branch.")) }
        else if branchCommits?.truncated == true { rows.append(note("Showing latest \(branchCommits?.commits.count ?? 0) commits")) }
        return .submenu("Commits", rows)
    }

    /// `review.getDiffPreview` for the checkout, then the scope's source: `branch-range` for Changes,
    /// `working-tree` for Uncommitted (DiffPanel.tsx:342-412, 1086-1117).
    private func reloadGit(_ scope: GitScope) {
        guard let gitLoader, let cwd = workspaceRoot else {
            showMessage("No patch available for this selection.")
            return
        }
        let baseRef = scope == .unstaged ? nil : self.baseRef
        var commitSha: String?
        if case .commit(let sha) = scope { commitSha = sha }
        let commitLoader = self.commitLoader
        if commitSha != nil, commitLoader == nil { showMessage("No patch available for this selection."); return }
        loadBranchCommits()
        let whitespace = ignoreWhitespace
        // A refresh keeps what shows until the answer arrives.
        if !gitResultShown { showMessage(scope == .unstaged ? "Loading uncommitted changes..." : "Loading changes...") }
        refreshButton.setTooltip("Refreshing diff…")
        refreshButton.setAccessibilityLabel("Refreshing diff")
        loadTask = Task { [weak self] in
            var parsed: UnifiedDiff?
            var source: ReviewDiffPreview.Source?
            var failure: String?
            var failedWith: Error?
            do {
                let preview: ReviewDiffPreview
                if let commitSha, let commitLoader { preview = try await commitLoader(cwd, commitSha, baseRef, whitespace) }
                else { preview = try await gitLoader(cwd, baseRef, whitespace) }
                let kind = commitSha != nil ? "commit" : scope == .unstaged ? "working-tree" : "branch-range"
                source = preview.sources.first { $0.kind == kind }
                if let source {
                    parsed = await Task.detached(priority: .userInitiated) { UnifiedDiff(source.diff) }.value
                }
                if !Task.isCancelled, let self { self.gitCwd = preview.cwd }
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? ""
                failure = text.trimmingCharacters(in: .whitespaces).isEmpty ? "The environment request failed." : text
                failedWith = error
            }
            guard !Task.isCancelled, let self, self.gitScope == scope else { return }
            self.loadTask = nil
            self.refreshButton.setTooltip("Refresh diff")
            self.refreshButton.setAccessibilityLabel("Refresh diff")
            self.gitSource = source
            self.gitResultShown = true
            self.updateScopeLabel()
            if let failure {
                self.showMessage("No patch available for this selection.", error: failure, failure: failedWith)
            } else if let source, let parsed {
                if source.diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.showMessage("No net changes in this selection.")
                } else {
                    self.show(parsed, collapsed: ClientSettingsStore.shared.current.bool("diffFilesCollapsed"))
                }
            } else {
                self.showMessage("No patch available for this selection.")
            }
        }
    }

    private func show(_ full: UnifiedDiff, collapsed: Bool) {
        shownFull = (full, collapsed)
        // Hiding is display only, and a file asked for stays (DiffPanel.tsx, #26730).
        let testCount = full.files.filter { ChangedFileKind.isTest($0.path) }.count
        let hide = DiffHideTestFiles.value && testCount > 0
        hideTestsToggle.isPressed = DiffHideTestFiles.value
        hideTestsToggle.isHidden = testCount == 0
        hideTestsTooltip?.text = hide ? "Show \(testCount) hidden test \(testCount == 1 ? "file" : "files")" : "Hide test files"
        let diff = hide ? full.selecting(full.files.indices.filter { full.files[$0].path == pendingFile || !ChangedFileKind.isTest(full.files[$0].path) }) : full
        recordedScroll.isHidden = true; recordedText.string = ""
        hasDiff = true
        let onlyHiddenTests = hide && diff.files.isEmpty
        hiddenTestsLabel.text = "\(testCount) test \(testCount == 1 ? "file" : "files") hidden"
        hiddenTestsLabel.isHidden = !onlyHiddenTests
        showTestsButton.isHidden = !onlyHiddenTests
        message.isHidden = true
        errorLine.isHidden = true
        redesignState = onlyHiddenTests ? .testsHidden(testCount) : .none
        syncRedesignState()
        // ponytail: a truncated source shows its partial patch; T3 loads each file's patch on demand
        // (useReviewFilePatches) when the server sends complete file stats. Port it if large branches bite.
        let truncated = gitScope != nil && gitSource?.truncated == true
        truncatedNotice.text = "This preview exceeds the size limit. Changes shown are incomplete."
            + (gitSource?.files != nil ? " Totals include all changes." : "")
        truncatedNotice.isHidden = !truncated
        truncatedBar.isHidden = !truncated
        omittedNotice.isHidden = true
        omittedBar.isHidden = true
        // An unsent comment stays when the same section reloads (a refresh), else it goes.
        let section = reviewSection.id
        let keepDraft = section == shownSection && reviewDraft != nil
        shownSection = section
        if !keepDraft { reviewDraft = nil; reviewStart = nil; reviewDraftAnchor = nil; editingReviewId = nil }
        scroll.isHidden = onlyHiddenTests
        list.annotations = []
        updateContextLoader()
        imageGeneration &+= 1
        list.setDiff(diff, collapsedByDefault: collapsed, folds: foldScope.flatMap { Self.folds[$0] } ?? [:])
        // Queued comments follow the lines they quote after a refresh (AnnotatableCodeView.tsx, #51484). The
        // composer answers each with new `reviewComments`, which rebuilds the cards.
        for record in reviewComments where record["sectionId"]?.stringValue == section {
            if let moved = DiffReviewContext.relocate(record, diff: diff) { onReviewComment?(moved) }
        }
        rebuildReviewAnnotations()
        fileTree.changes = Dictionary(diff.files.map { ($0.path, $0.change) }, uniquingKeysWith: { a, b in a == b ? a : .change })
        fileTree.model = DiffPanelSearch.tree(diff)
        if !find.isHidden { search() }
        // A truncated source's complete file stats give the totals (`diffLineStat`).
        if truncated, let files = gitSource?.files {
            totals.setInline(additions: files.reduce(0) { $0 + $1.additions }, deletions: files.reduce(0) { $0 + $1.deletions })
        } else {
            totals.setInline(additions: full.additions, deletions: full.deletions)
        }
        totals.isHidden = full.files.isEmpty
        updateCollapseButton()
        needsLayout = true
        if let file = pendingFile {
            pendingFile = nil
            layoutSubtreeIfNeeded()
            list.reveal(path: file)
        }
    }

    private func updateContextLoader() {
        guard gitScope != nil, canReadFiles(), let source = gitSource, let cwd = gitCwd,
              let fileContentsLoader else { list.loadDiffFiles = nil; return }
        list.loadDiffFiles = { file in try await fileContentsLoader(cwd, source, file) }
    }

    private func showMessage(_ text: String, error: String? = nil, failure: Error? = nil) {
        recordedScroll.isHidden = true; recordedText.string = ""
        hasDiff = false
        list.setDiff(UnifiedDiff(""))
        fileTree.model = FileTreeModel(); fileTree.changes = [:]
        searchMatches = []; searchIndex = 0
        message.text = text
        message.isHidden = false
        hiddenTestsLabel.isHidden = true
        showTestsButton.isHidden = true
        errorLine.text = error ?? ""
        errorLine.isHidden = error == nil
        scroll.isHidden = true
        totals.isHidden = true; hideTestsToggle.isHidden = true; shownFull = nil
        truncatedNotice.isHidden = true
        truncatedBar.isHidden = true
        omittedNotice.isHidden = true
        omittedBar.isHidden = true
        redesignState = DiffPanelState(message: text, error: error, failure: failure)
        syncRedesignState()
        needsLayout = true
    }

    /// Under Redesign, swaps T3's message lines for the state view or the skeleton. Runs on every state change and
    /// theme change.
    func syncRedesignState() {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let state = redesign ? redesignState : .none
        if case .testsHidden = redesignState {
            // T3's line and inline button in the default themes; Redesign's state view says it instead.
            hiddenTestsLabel.isHidden = redesign
            showTestsButton.isHidden = redesign
        } else if redesign, state != .none { message.isHidden = true; errorLine.isHidden = true }
        else if !redesign, redesignState != .none { message.isHidden = false; errorLine.isHidden = errorLine.text.isEmpty }
        stateSkeleton.isHidden = state != .loading
        switch state {
        case .testsHidden(let count):
            stateView.redesign = StateCopy(title: "\(count) test \(count == 1 ? "file" : "files") hidden",
                                           detail: "Only test files changed in this selection.", icon: .fileDiff)
            stateView.action = StateAction("Show test files", icon: .eye) { [weak self] in self?.showTestsButton.action?() }
            stateView.isHidden = false
        case .empty(let copy), .failed(let copy):
            stateView.redesign = copy
            stateView.action = state.isFailure ? StateAction("Retry", icon: .refreshCw) { [weak self] in self?.retry() } : nil
            stateView.isHidden = false
        case .none, .loading:
            stateView.isHidden = true
            stateView.action = nil
        }
        needsLayout = true
    }

    /// Retry from a failed state: the request that failed, again.
    func retry() {
        if gitScope != nil { gitResultShown = false }
        reload()
    }

    // MARK: Header

    private func updateScopeLabel() {
        // `selectedScopeLabel` (DiffPanel.tsx:302-310), and the branch range's `head → base` (:810-850).
        showsRefresh = gitScope != nil
        // The selector stays after a failed read, so another base can be picked (4928 DiffPanel.tsx
        // `canSelectBranchBase`, #27635): head and base fall back to HEAD and the saved choice or Automatic.
        // ponytail: HEAD where T3 shows the git status branch name, read it here if users miss it
        let canSelectBase = gitScope == .branch && gitResultShown && canReadFiles()
        let compare = canSelectBase ? (gitSource?.headRef ?? "HEAD", gitSource?.baseRef ?? baseRef ?? "Automatic") : nil
        compareHead.text = compare?.0 ?? ""
        compareHead.setTooltip(compare.map { "\($0.0) → \($0.1)" })
        baseRefTitle = compare?.1 ?? ""
        baseRefButton.setAccessibilityLabel(compare.map { "Change comparison target. Currently \($0.1)" } ?? "")
        [compareHead, compareArrow, baseRefButton].forEach { $0.isHidden = compare == nil }
        needsLayout = true
        if toolCallTarget != nil { scopeButton.title = "Tool call"; return }
        switch gitScope {
        case .branch: scopeButton.title = "Changes"; return
        case .unstaged: scopeButton.title = "Uncommitted"; return
        case .commit(let sha): scopeButton.title = commitLabel(sha); return
        case nil: break
        }
        guard let summary = selectedSummary else { return }
        scopeButton.title = summary.runId == summaries.first?.runId ? "Latest turn" : "Turn \(summary.checkpointTurnCount)"
    }

    /// The comparison target menu: Automatic, then the local branches paired with their remotes and the
    /// remote-only refs (DiffPanel.tsx:826-920).
    // ponytail: no per-branch local/remote switch, and the search filters the first 100 refs of each kind
    // here instead of asking the server again with `query`. Port both if users compare against remote
    // branches often or have more than 100 branches.
    private func showBaseRefMenu(from anchor: NSView? = nil) {
        guard let refLoader, let cwd = gitCwd ?? workspaceRoot else { return }
        let anchor = anchor ?? baseRefButton
        let head = gitSource?.headRef, selected = baseRef
        Task { [weak self] in
            async let local = refLoader(cwd, false)
            async let remote = refLoader(cwd, true)
            let choices = DiffBaseRefChoice.build(local: await local.filter { $0.name != head }, remote: await remote)
            guard let self, self.gitScope == .branch, self.window != nil, let host = anchor.popupHost else { return }
            // `filteredBaseRefItems`: Automatic only while the query is empty, then the matching choices.
            let items: @MainActor (String) -> [MenuItem] = { [weak self] query in
                var automatic = MenuItem("Automatic", kind: .radio(selected == nil))
                automatic.closesOnClick = true
                automatic.action = { [weak self] in self?.selectBaseRef(nil) }
                let rows = DiffBaseRefChoice.filter(choices, query: query).map { choice -> MenuItem in
                    let value = choice.value(selected: selected)
                    var item = MenuItem(choice.label, kind: .radio(value == selected))
                    item.closesOnClick = true
                    item.action = { [weak self] in self?.selectBaseRef(value) }
                    return item
                }
                return (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [automatic] : []) + rows
            }
            let menu = MenuPopupView(items: [], style: .combobox)
            menu.fixedWidth = 288 // `w-72`
            menu.maximumHeight = 256 + MenuPopupView.searchHeight // the list's `max-h-64` under the search
            menu.autoHighlight = true // Enter picks the first match (#46400)
            menu.emptyText = "No matching refs."
            menu.search = MenuSearch(placeholder: "Search refs...", filter: items)
            menu.hostPopup = host.open(menu, trigger: anchor, placement: .dropdown, swallowsOutsideClick: true)
            menu.highlightOnOpen(menu.items.firstIndex { if case .radio(true) = $0.kind { true } else { false } })
        }
    }

    private var baseRefTitle = ""

    /// `FileExplorerPane`'s width: the saved one clamped to this row, or min(256, 40%), at least 160.
    var treeWidth: CGFloat { treeScroll.isHidden ? 0 : treeScroll.width(row: bounds.width) }

    /// The xs button's label font (12px medium).
    private static func textWidth(_ text: String) -> CGFloat {
        TextLine(NSAttributedString(string: text, attributes: [.font: DSFont.ui(12, weight: .medium)])).width
    }

    /// `truncate`: the text cut at the end with an ellipsis to fit `width`.
    private static func truncate(_ text: String, to width: CGFloat) -> String {
        guard textWidth(text) > width else { return text }
        var cut = text
        while !cut.isEmpty, textWidth(cut + "…") > width { cut.removeLast() }
        return cut + "…"
    }

    private func selectBaseRef(_ ref: String?) {
        guard ref != baseRef else { return }
        baseRef = ref
        reload()
    }

    private func updateCollapseButton() {
        collapseButton.icon = list.allCollapsed ? .chevronsUpDown : .chevronsDownUp
        collapseButton.iconSize = 14
        collapseButton.setAccessibilityLabel(list.allCollapsed ? "Expand all files" : "Collapse all files")
        TooltipController.redesign(collapseButton, list.allCollapsed ? "Expand all files" : "Collapse all files")
    }

    /// The toggles' tooltips say what a click does next, as T3's do.
    private func syncToggleTooltips() {
        TooltipController.redesign(wrapToggle, wrapToggle.isPressed ? "Disable line wrapping" : "Enable line wrapping")
        TooltipController.redesign(whitespaceToggle, whitespaceToggle.isPressed ? "Show whitespace changes" : "Hide whitespace changes")
        TooltipController.redesign(treeToggle, treeToggle.isPressed ? "Hide file tree" : "Show file tree")
    }

    /// Redesign's view toggles sit on one segmented track, so they take the segmented look; elsewhere they are T3's ghosts.
    private let viewTrack = ToggleTrackView()
    private func syncToggleStyle(redesign: Bool) {
        let variant: ToggleView.Variant = redesign ? .segmented : .ghost
        for toggle in [wrapToggle, whitespaceToggle, hideTestsToggle, treeToggle] where toggle.variant != variant {
            toggle.variant = variant
            toggle.size = redesign ? .xs : .sm
        }
    }

    /// "Latest turn" and a Turn submenu (DiffPanel.tsx:757-822). Git scopes are not offered yet.
    private func showScopeMenu() {
        guard gitLoader != nil || !summaries.isEmpty else { return }
        let latest = summaries.first?.runId
        let turnShown = gitScope == nil && toolCallTarget == nil
        var turns: [MenuItem] = []
        for summary in summaries {
            var item = MenuItem("Turn \(summary.checkpointTurnCount)", kind: .radio(turnShown && summary.runId == selectedRunId))
            item.closesOnClick = true
            item.action = { [weak self] in self?.open(runId: summary.runId, filePath: nil) }
            turns.append(item)
        }
        var latestItem = MenuItem("Latest turn", kind: .radio(turnShown && latest != nil && selectedRunId == latest))
        latestItem.closesOnClick = true
        latestItem.action = { [weak self] in if let latest { self?.open(runId: latest, filePath: nil) } }
        var items = [latestItem]
        if gitLoader != nil {
            var changes = MenuItem("Changes", kind: .radio(gitScope == .branch))
            changes.closesOnClick = true
            changes.action = { [weak self] in self?.selectGitScope(.branch); Self.defaultScope = .branch }
            var uncommitted = MenuItem("Uncommitted", kind: .radio(gitScope == .unstaged))
            uncommitted.closesOnClick = true
            uncommitted.action = { [weak self] in self?.selectGitScope(.unstaged); Self.defaultScope = .unstaged }
            items = [changes, uncommitted, latestItem]
        }
        // The menu shows the list read last; opening it reads again for next time (DiffPanel.tsx:938-945).
        let commits = gitLoader != nil ? commitsMenu() : nil
        // Redesign drops the comparison target from a narrow toolbar rather than cut its name; the menu offers it then.
        var compare: [MenuItem] = []
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark), gitScope == .branch, refLoader != nil, !baseRefTitle.isEmpty, baseRefButton.isHidden {
            var item = MenuItem("Compare with \(baseRefTitle)…")
            item.closesOnClick = true
            item.action = { [weak self] in guard let self else { return }; self.showBaseRefMenu(from: self.scopeButton) }
            compare = [.separator, item]
        }
        // No Turn submenu before any turn completes (#48056).
        MenuPopupView.show(items + (turns.isEmpty ? [] : [.submenu("Turn", turns)]) + [commits].compactMap { $0 } + compare, from: scopeButton, placement: .dropdown)
        if gitLoader != nil { loadBranchCommits() }
    }

    private var statusRevision: String?

    /// Git status moved outside a turn, after a Git menu commit or a branch checkout: a shown git scope
    /// reads the checkout again (#46714, #47406, #47385; DiffPanel.tsx passes `branchChangesStatusRevision`
    /// as the query's `detail` at 6316). A hidden panel only remembers it.
    public func gitStatusChanged(revision: String?) {
        guard revision != statusRevision else { return }
        let first = statusRevision == nil
        statusRevision = revision
        guard !first, gitScope != nil, gitResultShown, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        reload()
    }

    /// A git scope reads the checkout again when the window comes forward (`refreshOnFocus`, DiffPanel.tsx:512-517).
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { syncRedesignState() }
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver); self.focusObserver = nil }
        guard let window else { closeToolCall(); return }
        focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.gitScope != nil, self.gitResultShown, self.loadTask == nil, !self.isHiddenOrHasHiddenAncestor else { return }
                self.reload()
            }
        }
    }

    public override var acceptsFirstResponder: Bool { true }
    public override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    public func showFind() {
        findWidget.isHidden = false; search(); needsLayout = true
        window?.makeFirstResponder(find)
    }
    private func closeFind() {
        findWidget.isHidden = true
        list.searchMatches = []; list.activeSearchMatch = nil
        needsLayout = true; window?.makeFirstResponder(list)
    }
    private func search() {
        searchMatches = DiffPanelSearch.matches(find.text, in: list.diff, caseSensitive: findWidget.matchCase.isPressed,
                                               wholeWord: findWidget.wholeWord.isPressed, regex: findWidget.regex.isPressed)
        searchIndex = 0; revealSearch()
    }
    private func stepSearch(_ direction: Int) {
        guard !searchMatches.isEmpty else { return }
        searchIndex = (searchIndex + direction + searchMatches.count) % searchMatches.count
        revealSearch()
    }
    private func revealSearch() {
        list.searchMatches = searchMatches
        list.activeSearchMatch = searchMatches.isEmpty ? nil : searchMatches[searchIndex]
        findWidget.hasMatches = !searchMatches.isEmpty
        findWidget.countText = searchMatches.isEmpty ? "No results" : "\(searchIndex + 1) of \(searchMatches.count)"
        if !searchMatches.isEmpty { list.revealSearch(searchMatches[searchIndex]) }
    }

    private var headerHeight: CGFloat { inlineHeader ? 28 : 40 }
    private var bodyTop: CGFloat { (inlineHeader ? 28 + 12 : 40) + bodyOffset }
    /// For the fidelity test: the reference captures' tab strip ends at a half pixel and the list
    /// lands on the next whole one, 0.5pt lower than the header row's offset says.
    var bodyOffset: CGFloat = 0

    public override func layout() {
        super.layout()
        let h = headerHeight
        let scopeWidth = min(scopeButton.intrinsicContentSize.width, max(0, bounds.width / 2))
        // Measured in references 09 and 10: 8px each side in the right panel's tab mode.
        let pad: CGFloat = inlineHeader ? 8 : 16
        scopeButton.frame = NSRect(x: pad, y: (h - 24) / 2, width: scopeWidth, height: 24)
        // Right cluster: `gap-1`, laid out from the right edge.
        var x = bounds.width - pad
        func place(_ view: NSView, width: CGFloat, height: CGFloat) {
            x -= width
            view.frame = NSRect(x: x, y: ((h - height) / 2 * 2).rounded() / 2, width: width, height: height)
            x -= 4
        }
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        syncToggleStyle(redesign: redesign)
        viewTrack.isHidden = !redesign
        if redesign {
            // Redesign: wrap, whitespace, test files and the tree are one segmented track, beside the layout group.
            let toggles = [wrapToggle, whitespaceToggle] + (hideTestsToggle.isHidden ? [] : [hideTestsToggle]) + [treeToggle]
            let width = 2 + CGFloat(toggles.count) * 28 + CGFloat(toggles.count - 1) * 2 + 2
            place(viewTrack, width: width, height: 28)
            var tx = viewTrack.frame.minX + 2
            for toggle in toggles {
                toggle.frame = NSRect(x: tx, y: viewTrack.frame.minY + 2, width: 28, height: 24)
                tx += 30
            }
            x -= 4
        } else {
            place(treeToggle, width: 28, height: 28)
            if !hideTestsToggle.isHidden { place(hideTestsToggle, width: 28, height: 28) }
            place(whitespaceToggle, width: 28, height: 28)
            place(wrapToggle, width: 28, height: 28)
        }
        let group = layoutToggle.intrinsicContentSize
        place(layoutToggle, width: group.width, height: group.height)
        if redesign { x -= 4 }
        place(collapseButton, width: 28, height: 28)
        if showsRefresh { place(refreshButton, width: 28, height: 28) }
        if !totals.isHidden {
            x -= 4 // `mr-1`
            place(totals, width: totals.preferredWidth, height: h)
        }
        // `head → base` after the scope menu (`gap-3`): each ref `max-w-48`, `gap-2`, a 14px arrow at 70%.
        if gitScope == .branch, !baseRefTitle.isEmpty {
            // Both refs shrink with the room left (`min-w-0` in a `flex-1` row); the button's title truncates.
            var left = scopeButton.frame.maxX + 12
            let room = x - left - 8 - 14 - 8
            let chrome = baseRefButton.intrinsicContentSize.width - Self.textWidth(baseRefButton.title ?? "")
            let head = min(192, compareHead.intrinsicContentSize.width), base = min(192, chrome + Self.textWidth(baseRefTitle))
            let scale = min(1, max(0, room) / max(1, head + base))
            let fits = room >= chrome + 24
            [compareHead, compareArrow, baseRefButton].forEach { $0.isHidden = !fits }
            if redesign {
                // Redesign never cuts a ref name: the head goes first, then the base, which the scope menu then offers.
                let full = room >= head + base, baseFits = room + 8 >= base
                compareHead.isHidden = !full
                compareArrow.isHidden = !baseFits
                baseRefButton.isHidden = !baseFits
                if full {
                    compareHead.frame = NSRect(x: left, y: (h - 16) / 2, width: head, height: 16)
                    left += head + 8
                }
                if baseFits {
                    compareArrow.frame = NSRect(x: left, y: (h - 14) / 2, width: 14, height: 14)
                    left += 14 + 8
                    // Only a name past T3's `max-w-48` is cut.
                    let title = Self.truncate(baseRefTitle, to: base - chrome)
                    if baseRefButton.title != title { baseRefButton.title = title }
                    baseRefButton.frame = NSRect(x: left, y: (h - 24) / 2, width: base, height: 24)
                }
            } else if fits {
                let headWidth = (head * scale).rounded(.up), baseWidth = (base * scale).rounded(.up)
                compareHead.frame = NSRect(x: left, y: (h - 16) / 2, width: headWidth, height: 16)
                left += headWidth + 8
                compareArrow.frame = NSRect(x: left, y: (h - 14) / 2, width: 14, height: 14)
                left += 14 + 8
                let title = scale < 1 ? Self.truncate(baseRefTitle, to: baseWidth - chrome) : baseRefTitle
                if baseRefButton.title != title { baseRefButton.title = title }
                baseRefButton.frame = NSRect(x: left, y: (h - 24) / 2, width: baseWidth, height: 24)
            }
        }
        headerBorder.frame = CGRect(x: 0, y: h - 1, width: bounds.width, height: 1)
        headerBorder.isHidden = inlineHeader
        treeScroll.isHidden = !treeToggle.isPressed || !recordedScroll.isHidden
        let treeWidth = treeScroll.isHidden ? 0 : treeScroll.place(in: NSRect(x: 0, y: bodyTop, width: bounds.width, height: max(0, bounds.height - bodyTop)), host: self)
        // The size-limit notice: `border-b border-border/70 bg-muted/40 px-3 py-1.5 text-2xs` over the files.
        let bar: CGFloat = 6 + 16.5 + 6 + 1
        let sizeBar: CGFloat = truncatedNotice.isHidden ? 0 : bar, omittedHeight: CGFloat = omittedNotice.isHidden ? 0 : bar
        let notice = sizeBar + omittedHeight
        truncatedBar.frame = CGRect(x: 0, y: bodyTop, width: bounds.width - treeWidth, height: sizeBar)
        truncatedBottom.frame = CGRect(x: 0, y: sizeBar - 1, width: bounds.width - treeWidth, height: 1)
        truncatedNotice.frame = NSRect(x: 12, y: bodyTop + 6, width: max(0, bounds.width - treeWidth - 24), height: 16.5)
        omittedBar.frame = CGRect(x: 0, y: bodyTop + sizeBar, width: bounds.width - treeWidth, height: omittedHeight)
        omittedBottom.frame = CGRect(x: 0, y: omittedHeight - 1, width: bounds.width - treeWidth, height: 1)
        omittedNotice.frame = NSRect(x: 12, y: bodyTop + sizeBar + 6, width: max(0, bounds.width - treeWidth - 24), height: 16.5)
        scroll.frame = NSRect(x: 0, y: bodyTop + notice, width: bounds.width - treeWidth, height: max(0, bounds.height - bodyTop - notice))
        recordedScroll.frame = NSRect(x: 0, y: bodyTop + notice, width: bounds.width, height: max(0, bounds.height - bodyTop - notice))
        if !recordedScroll.isHidden, wrapLines {
            recordedText.setFrameSize(NSSize(width: recordedScroll.contentSize.width, height: max(recordedScroll.contentSize.height, recordedText.frame.height)))
        }
        // `[data-search-panel]`: sticky 32pt down the scroller plus `top: 8px`, 16pt in from its end plus `right: 16px`.
        let widget = findWidget.preferredSize
        findWidget.frame = NSRect(x: scroll.frame.maxX - 32 - widget.width + DiffFindWidget.overhang,
                                  y: scroll.frame.minY + 40 - DiffFindWidget.overhang, width: widget.width, height: widget.height)
        // The error paragraph (`px-3`, `mb-2`) takes its height off the top of the centered area.
        errorLine.frame = NSRect(x: 12, y: bodyTop, width: max(0, bounds.width - 24), height: 16.5)
        let hw = ceil(hiddenTestsLabel.textWidth), bw = showTestsButton.intrinsicContentSize.width
        let hx = scroll.frame.minX + max(12, (scroll.frame.width - hw - 8 - bw) / 2), hy = scroll.frame.minY + (scroll.frame.height - 16) / 2
        hiddenTestsLabel.frame = NSRect(x: hx, y: hy, width: hw, height: 16)
        showTestsButton.frame = NSRect(x: hx + hw + 8, y: hy, width: bw, height: 16)
        let messageTop = bodyTop + (errorLine.isHidden ? 0 : 16.5 + 8)
        message.frame = NSRect(x: 20, y: messageTop + (bounds.height - messageTop - 16) / 2, width: max(0, bounds.width - 40), height: 16)
        let stateFrame = NSRect(x: 0, y: bodyTop, width: max(0, bounds.width - treeWidth), height: max(0, bounds.height - bodyTop))
        stateView.frame = stateFrame
        stateSkeleton.frame = stateFrame
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncRedesignState()
        needsLayout = true // the toolbar regroups in and out of Redesign
    }

    public override func updateLayer() {
        layer?.backgroundColor = Themed.color(\.background).cgColor(in: self)
        headerBorder.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
        // `bg-muted/40` with the 1px `border-border/70` along its bottom.
        truncatedBar.backgroundColor = Themed.color(\.muted, 0.4).cgColor(in: self)
        truncatedBottom.backgroundColor = Themed.color(\.border, 0.7).cgColor(in: self)
        omittedBar.backgroundColor = truncatedBar.backgroundColor
        omittedBottom.backgroundColor = truncatedBottom.backgroundColor
    }
}

/// The quiet track a segmented group draws, behind toggles that each keep their own state.
final class ToggleTrackView: DSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateLayer() {
        layer?.cornerRadius = DesignGeometry.radius(10, in: self)
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = (RedesignTokens.Segment.light(in: self) ? RedesignTokens.Segment.trackFill
            : Themed.color(\.contrastInput, 0.4)).cgColor(in: self)
    }
}

/// What the Diff panel's message says, as Redesign draws it.
enum DiffPanelState: Equatable {
    case none, loading
    case empty(StateCopy)
    case failed(StateCopy)
    /// Hiding test files left no file: Redesign says so with "Show test files" as its action.
    case testsHidden(Int)

    var isFailure: Bool { if case .failed = self { return true }; return false }

    /// T3's message text (DiffPanel.tsx) to Redesign's copy. T3's meaning stays; the words say what to do next.
    init(message: String, error: String?, failure: Error?) {
        if error != nil || failure != nil {
            self = .failed(failure.map { StateErrorText.describe($0, title: "Could not load changes", icon: .fileDiff) }
                ?? StateErrorText.describe(raw: error, title: "Could not load changes", icon: .fileDiff))
            return
        }
        switch message {
        case "": self = .none
        case _ where message.hasPrefix("Loading"): self = .loading
        case "No net changes in this selection.":
            self = .empty(StateCopy(title: "No net changes", detail: "The edits in this selection cancel each other out.", icon: .fileDiff))
        case "No completed turns yet.":
            self = .empty(StateCopy(title: "No completed turns yet", detail: "Changes show here once the agent finishes a turn.", icon: .history))
        case "No patch available for this selection.":
            self = .empty(StateCopy(title: "No changes to show", detail: "This selection has no patch. Pick another turn or scope.", icon: .fileDiff))
        default:
            self = .empty(StateCopy(title: message, icon: .fileDiff))
        }
    }
}

/// `InlineButton` (5258 ui/button.tsx:103-120) at `text-xs`: medium foreground text, underlined on hover.
final class DiffInlineButton: ControlView {
    private let label: LabelView
    /// `InlineButton` takes the size of the text around it: 12 in the Diff panel, 14 in the PR Code tab.
    init(_ title: String, size: CGFloat = 12) {
        label = LabelView("", font: DSFont.ui(size, weight: .medium))
        super.init(frame: .zero)
        label.text = title
        label.lineHeight = size + 4
        scalesWhenPressed = false
        addSubview(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        isHidden = true
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.textWidth), height: label.lineHeight ?? 16) }
    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    private func restyle() {
        label.color = Themed.color(\.foreground)
        label.isUnderlined = state.hoverOrPressed
    }
    override func layout() { super.layout(); label.frame = bounds }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
