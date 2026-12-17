import AppKit
import DesignSystem
import T3Protocol

/// A card pinned under one line of a file (pierre's line annotations): a review conversation, a
/// pending review comment or the draft of a new one. `right` is the new side.
public struct DiffAnnotation: Equatable, Sendable {
    public var path: String
    public var right: Bool
    public var line: Int
    public var id: String
    public init(path: String, right: Bool, line: Int, id: String) { self.path = path; self.right = right; self.line = line; self.id = id }
}

/// An annotation's view, which knows its height for a width.
@MainActor
public protocol DiffAnnotationContent: NSView {
    func height(forWidth width: CGFloat) -> CGFloat
    /// Set for a control drawn on the line above at the list's right edge (`absolute right-3 bottom-full`) instead
    /// of a card under it: its width. Such an annotation adds no height.
    var lineOverlayWidth: CGFloat? { get }
}

public extension DiffAnnotationContent {
    var lineOverlayWidth: CGFloat? { nil }
}

/// A line number clicked: the file and both of the line's numbers (0 where the side has none).
public struct DiffLineTarget: Equatable, Sendable {
    public var path: String
    public var oldPath: String?
    public var right: Bool
    public var oldLine: Int
    public var newLine: Int
    public var kind: UnifiedDiff.Line.Kind
}

/// The diff body: every file's header and, for expanded files, its hunks, in one virtualized
/// column like T3's `CodeView`. Only rows inside the clip view plus `overscan` have views, recycled
/// per kind; a 20,000-line diff keeps the same few dozen views. The current file's header sticks
/// to the top while its body scrolls (`stickyHeaders: true`).
public final class DiffListView: DSView {
    static let overscan: CGFloat = 200

    public var searchMatches: [DiffPanelSearch.Match] = [] { didSet { if searchMatches != oldValue { searchByLine = Dictionary(grouping: searchMatches, by: \.line); reconfigureAll() } } }
    private var searchByLine: [Int: [DiffPanelSearch.Match]] = [:]
    public var activeSearchMatch: DiffPanelSearch.Match? { didSet { if activeSearchMatch != oldValue { reconfigureAll() } } }
    public private(set) var diff = UnifiedDiff("")
    public private(set) var collapsed: Set<Int> = []
    public var style: DiffViewStyle = .unified { didSet { if style != oldValue { relayout() } } }
    public var wrap = true { didSet { if wrap != oldValue { scrollX = 0; relayout() } } }
    public var statStyle: DiffStatStyle = .pierre { didSet { if statStyle != oldValue { reconfigureAll() } } }
    /// Called with a file path when its name is clicked (T3 opens it in the editor). Unset: the
    /// name toggles the file like the rest of the header.
    public var onOpenFile: (@MainActor (String) -> Void)?
    /// A right click on a file name, for the file menu (DiffPanel.tsx `onContextMenuCapture` at 6347).
    public var onFileMenu: (@MainActor (String, NSView, NSEvent) -> Void)?
    var onCollapsedChange: (@MainActor () -> Void)?
    /// The pull request Code tab's viewed marks by path; nil hides the tick.
    public var viewedState: (@MainActor (String) -> (viewed: Bool, stale: Bool)?)? { didSet { updateViewedHeaders() } }
    /// A tick pressed: viewing a file folds it, clearing the tick opens it (`toggleFileDiffFoldForViewed`).
    public var onSetViewed: (@MainActor (String, Bool) -> Void)?
    /// The reader folded or unfolded a file from its header, with its new state (`onItemCollapsedChange`).
    public var onUserToggle: (@MainActor (Int, Bool) -> Void)?
    /// Cards under lines. Their views come from `annotationView` and are kept while their id stays.
    public var annotations: [DiffAnnotation] = [] { didSet { if annotations != oldValue { relayout() } } }
    public var annotationView: (@MainActor (DiffAnnotation) -> DiffAnnotationContent?)?
    private var annotationViews: [String: DiffAnnotationContent] = [:]
    /// A click in a line's number gutter (the Code tab starts a review comment there).
    public var onLineClick: (@MainActor (DiffLineTarget) -> Void)?
    /// The list's end came within a screen of the viewport (`renderCodeViewFooter`'s sentinel).
    public var onVisibleFile: ((String) -> Void)?
    private var visibleFile: String?
    public var onNearEnd: (@MainActor () -> Void)?
    var onContextExpanded: (() -> Void)?

    public typealias FileContentsLoader = @Sendable (UnifiedDiff.File) async throws -> ReviewDiffFileContents
    /// Set only for a readable git selection, never turn diffs. No file is loaded until a click.
    public var loadDiffFiles: FileContentsLoader? {
        didSet { clearContextLoads(); relayout() }
    }
    private var contextTasks: [Int: Task<Void, Never>] = [:]
    private var fileContents: [Int: ReviewDiffFileContents] = [:]
    private var contextGeneration = 0
    private var expandsContext: Bool { loadDiffFiles != nil && !DesignGeometry.usesClassic(self) }

    deinit { for task in contextTasks.values { task.cancel() } }

    private func clearContextLoads() {
        contextGeneration += 1
        for task in contextTasks.values { task.cancel() }
        contextTasks = [:]; fileContents = [:]
    }

    /// `FileDiff.expandHunk` loads the full sides once, then reveals this gap in chunks.
    func expandContext(file: Int, gap: Int, direction: DiffContextDirection, all: Bool = false) {
        guard expandsContext, diff.files.indices.contains(file), contextTasks[file] == nil,
              let loadDiffFiles else { return }
        let generation = contextGeneration, metadata = diff.files[file], cached = fileContents[file]
        contextTasks[file] = Task { [weak self] in
            do {
                let contents: ReviewDiffFileContents
                if let cached { contents = cached } else { contents = try await loadDiffFiles(metadata) }
                guard !Task.isCancelled, let self, self.contextGeneration == generation else { return }
                let expanded = try self.diff.expandingContext(file: file, gap: gap, contents: contents,
                                                              direction: direction, count: all ? Int.max : 100)
                let previous = self.diff
                self.fileContents[file] = contents
                self.diff = expanded
                self.highlighter.reset(expanded)
                self.contextTasks[file] = nil
                self.relayoutKeepingAnchor(previousDiff: previous)
                self.onContextExpanded?()
                if let p = self.pendingLineReveal {
                    self.pendingLineReveal = nil
                    _ = self.reveal(path: p.path, line: p.line, side: p.side, expands: false)
                }
            } catch {
                guard !Task.isCancelled, let self, self.contextGeneration == generation else { return }
                self.contextTasks[file] = nil
                // A failed load still leaves the reader at the file (#47643).
                self.pendingLineReveal = nil
                // Keep the control available for retry, as Pierre does on a failed load.
                for case let row as DiffSeparatorView in self.visible.values where row.file == file {
                    row.setTooltip(error.localizedDescription)
                }
            }
        }
    }

    private(set) var rowLayout = DiffLayout(diff: UnifiedDiff(""), collapsed: [], style: .unified, width: 0, wrap: true, ch: 7.8)
    private lazy var highlighter: DiffHighlighter = {
        let highlighter = DiffHighlighter(diff: UnifiedDiff(""))
        // A large file's colors arrived: redraw the plain rows.
        highlighter.onReady = { [weak self] _ in self?.reconfigureAll() }
        return highlighter
    }()
    private var visible: [Int: DiffRowView] = [:]
    private var pools: [DiffLayout.Row.Kind: [DiffRowView]] = [:]
    private var clipObserver: NSObjectProtocol?
    private var hoverTracking: NSTrackingArea?
    private var hoveredFile: Int?
    private var focusObserver: NSObjectProtocol?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        focusObserver = nil
        guard let window else { clearContextLoads(); return }
        // Window updates include keyboard focus changes. No timer runs while the diff is idle.
        focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isHiddenOrHasHiddenAncestor else { return }
                for case let header as DiffFileHeaderView in self.visible.values { header.updateCopyVisibility() }
            }
        }
    }

    public override func viewDidHide() {
        super.viewDidHide()
        clearContextLoads()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    private func updateFileHover(_ point: NSPoint?) {
        var file: Int?
        // The list fills the viewport and `rowIndex` clamps, so the space under the last file is no file
        // (index.css:1312-1316 shows Copy path only over the file).
        if let point, visibleRect.contains(point), point.y >= 0, point.y < rowLayout.height, !rowLayout.rows.isEmpty {
            let index = rowLayout.rowIndex(at: point.y)
            if rowLayout.rows.indices.contains(index) { file = Int(rowLayout.rows[index].file) }
        }
        guard file != hoveredFile else { return }
        hoveredFile = file
        for case let header as DiffFileHeaderView in visible.values { header.fileHovered = header.file == file }
    }

    public override func mouseMoved(with event: NSEvent) { updateFileHover(convert(event.locationInWindow, from: nil)) }
    public override func mouseEntered(with event: NSEvent) { updateFileHover(convert(event.locationInWindow, from: nil)) }
    public override func mouseExited(with event: NSEvent) { updateFileHover(nil) }

    /// Shared horizontal offset of code text when lines do not wrap.
    // ponytail: one offset for the whole list instead of pierre's per-file scrollers; fine while
    // files are read one at a time. Give each file its own offset if users compare across files.
    private var scrollX: CGFloat = 0
    private var maxScrollX: CGFloat = 0

    /// Counters for tests.
    public private(set) var createdRowViews = 0
    public private(set) var configuredRowViews = 0
    public var liveRowViews: Int { visible.count }

    public override var acceptsFirstResponder: Bool { true }

    /// Space and Shift+Space page the diff as a browser pages a focused scroller, 87.5% of the view
    /// (DiffPanel.tsx `aria-keyshortcuts="Space Shift+Space"`, #50803).
    public override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let scroll = enclosingScrollView, scroll.documentView === self else { return super.keyDown(with: event) }
        let dy = scroll.contentView.bounds.height * 0.875 * (event.modifierFlags.contains(.shift) ? -1 : 1)
        var b = scroll.contentView.bounds
        b.origin.y += isFlipped ? dy : -dy
        scrollTo(scroll.contentView.constrainBoundsRect(b).origin)
    }

    // MARK: Data

    /// Shows a parsed diff with every file collapsed or expanded (T3's `diffFilesCollapsed`
    /// setting, default true).
    /// `folds` overrides the default per file path, as T3's per-scope store does (DiffPanel.tsx:678-692).
    public func setDiff(_ diff: UnifiedDiff, collapsedByDefault: Bool = true, folds: [String: Bool] = [:]) {
        clearContextLoads()
        self.diff = diff
        collapsed = Set(diff.files.indices.filter { folds[diff.files[$0].path] ?? collapsedByDefault })
        highlighter.reset(diff)
        for view in visible.values { recycle(view) }
        visible = [:]
        scrollX = 0
        relayout()
    }

    public func setCollapsed(_ file: Int, _ value: Bool) {
        guard diff.files.indices.contains(file), collapsed.contains(file) != value else { return }
        if value { collapsed.insert(file) } else { collapsed.remove(file) }
        fadingFiles = value ? [] : [file]
        relayoutKeepingAnchor()
        fadingFiles = []
        onCollapsedChange?()
    }

    /// Files whose body rows fade in as they mount: expanding eases the body in over 200ms `ease-out`
    /// (StyledDiffCodeView.tsx:241-250). Collapsing cuts, as in T3.
    private var fadingFiles: Set<Int> = []
    private static let easeOut = CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1)

    private func fadeIn(_ view: NSView) {
        guard let layer = view.layer, window != nil, !Motion.reduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        fade.timingFunction = Self.easeOut
        layer.add(fade, forKey: "expand-fade")
    }

    /// Sets every file's fold at once, with one relayout; files that open fade in.
    public func setCollapsedFiles(_ files: Set<Int>) {
        let files = files.filter { diff.files.indices.contains($0) }
        guard files != collapsed else { return }
        fadingFiles = collapsed.subtracting(files)
        collapsed = files
        relayoutKeepingAnchor()
        fadingFiles = []
        onCollapsedChange?()
    }

    public func toggle(_ file: Int) { setCollapsed(file, !collapsed.contains(file)) }

    public var allCollapsed: Bool { !diff.files.isEmpty && collapsed.count == diff.files.count }

    public func setAllCollapsed(_ value: Bool) {
        fadingFiles = value ? [] : collapsed
        collapsed = value ? Set(diff.files.indices) : []
        relayoutKeepingAnchor()
        fadingFiles = []
        onCollapsedChange?()
    }

    /// Scrolls `path`'s header to the top; `expand` also opens it (T3's lazy git sources do, turn
    /// diffs only scroll, DiffPanel.tsx:595-650).
    public func revealSearch(_ match: DiffPanelSearch.Match) {
        setCollapsed(match.file, false)
        if let row = rowLayout.rows.first(where: { $0.kind == .line && ($0.left == Int32(match.line) || $0.right == Int32(match.line)) }) {
            scrollTo(NSPoint(x: 0, y: max(0, row.top - DiffStyle.headerHeight)))
        }
    }

    public func reveal(path: String, expand: Bool = true) {
        guard let file = diff.files.firstIndex(where: { $0.path == path }) else { return }
        if expand, collapsed.contains(file) { collapsed.remove(file); relayout(); onCollapsedChange?() }
        layoutSubtreeIfNeeded()
        let y = rowLayout.rows[rowLayout.headerRow[file]].top
        scrollTo(NSPoint(x: 0, y: min(y, max(0, frame.height - viewportHeight))))
    }

    /// The collapsed gap holding `line`, nil when a hunk shows it. A removed line is always in a hunk (#45258), so
    /// only a line on the new side, or an unchanged one named from the old side, opens anything: the old number
    /// moves by the offset of the next hunk (`additionLine`).
    static func gap(revealing line: Int, side: String, in file: UnifiedDiff.File) -> Int? {
        let hunks = file.hunks
        // A linked line comes from a URL like `#L9223372036854775807`; diff lines are Int32, so past that it is in no gap.
        guard !hunks.isEmpty, line > 0, line <= Int(Int32.max) else { return nil }
        var newLine = line
        if side == "left" {
            if hunks.contains(where: { line >= $0.oldStart && line < $0.oldStart + $0.oldCount }) { return nil }
            if let next = hunks.first(where: { line < $0.oldStart + $0.oldCount }) { newLine = line + next.newStart - next.oldStart }
            else if let last = hunks.last { newLine = line + last.newStart + last.newCount - last.oldStart - last.oldCount }
        }
        if hunks.contains(where: { newLine >= $0.newStart && newLine < $0.newStart + $0.newCount }) { return nil }
        return hunks.firstIndex { newLine < $0.newStart } ?? hunks.count
    }

    /// A line asked of `reveal(path:line:side:)` while its file's contents load.
    private var pendingLineReveal: (path: String, line: Int, side: String)?

    /// Opens `path` and scrolls `line` on `side` (`left` is the old file) under the header, as a
    /// linked diff line does (useCodeViewFileReveal.ts, #33989). False when the file or line is not here.
    @discardableResult
    public func reveal(path: String, line: Int, side: String) -> Bool { reveal(path: path, line: line, side: side, expands: true) }

    private func reveal(path: String, line: Int, side: String, expands: Bool) -> Bool {
        guard let file = diff.files.firstIndex(where: { $0.path == path }) else { return false }
        if collapsed.contains(file) { collapsed.remove(file); relayout(); onCollapsedChange?() }
        layoutSubtreeIfNeeded()
        let lines = diff.lines
        func number(_ i: Int32) -> Int32 {
            guard i >= 0, Int(i) < lines.count else { return 0 }
            return side == "left" ? lines[Int(i)].oldNumber : lines[Int(i)].newNumber
        }
        guard let row = rowLayout.rows.first(where: { $0.file == Int32(file) && $0.kind == .line && (number($0.left) == line || number($0.right) == line) }) else {
            // A line outside every hunk: load the file and open its gap, then come back (useCodeViewFileReveal.ts at 6360).
            if expands, let gap = Self.gap(revealing: line, side: side, in: diff.files[file]), expandsContext {
                pendingLineReveal = (path, line, side)
                expandContext(file: file, gap: gap, direction: .up, all: true)
                if contextTasks[file] != nil { reveal(path: path, expand: true); return true }
                pendingLineReveal = nil
            }
            reveal(path: path)
            return false
        }
        scrollTo(NSPoint(x: 0, y: min(max(0, row.top - DiffStyle.headerHeight - 48), max(0, frame.height - viewportHeight))))
        return true
    }

    // MARK: Geometry

    private var viewportHeight: CGFloat { hostScrollView?.contentView.bounds.height ?? bounds.height }
    /// Not `visibleRect`, which is empty while another tab hides the list.
    private var scrollTop: CGFloat { max(0, hostScrollView?.contentView.bounds.minY ?? 0) }

    /// The scroll view this list is the document of. A list placed inside some other scrolling page (the
    /// settings font preview) sizes itself to its own bounds and mounts every row: it took that page's
    /// viewport for its own, tiled once while the preview sat below the fold, and never tiled again as
    /// the page scrolled, so the preview stayed blank.
    private var hostScrollView: NSScrollView? {
        guard let scroll = enclosingScrollView, scroll.documentView === self else { return nil }
        return scroll
    }

    /// Annotation heights changed (a card expanded, a reply box opened): lay out again.
    public func reloadAnnotations() { relayoutKeepingAnchor() }

    public override func fontRuntimeDidChange() {
        super.fontRuntimeDidChange()
        relayoutKeepingAnchor()
        reconfigureAll()
    }

    /// The rows' height, for a list sized to its content instead of scrolled.
    public var contentHeight: CGFloat { rowLayout.height }

    private func relayout() {
        let width = hostScrollView?.contentView.bounds.width ?? bounds.width
        var anchors: [Int: [DiffLayout.Anchor]] = [:]
        var live: [String: DiffAnnotationContent] = [:]
        if !annotations.isEmpty, annotationView != nil {
            let fileIndex = Dictionary(diff.files.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { a, _ in a })
            for (i, a) in annotations.enumerated() {
                guard let f = fileIndex[a.path], !collapsed.contains(f) else { continue }
                guard let view = annotationViews[a.id] ?? annotationView?(a) else { continue }
                live[a.id] = view
                anchors[f, default: []].append(DiffLayout.Anchor(right: a.right, line: a.line, index: i))
            }
        }
        for (id, view) in annotationViews where live[id] == nil { view.removeFromSuperview() }
        annotationViews = live
        let views = annotations.map { live[$0.id] }
        rowLayout = DiffLayout(diff: diff, collapsed: collapsed, style: style, width: width, wrap: wrap, ch: DiffStyle.ch,
                               anchors: anchors, anchorHeight: { views[$0]?.height(forWidth: width) ?? 0 }, expandsContext: expandsContext)
        var placed = Set<String>()
        for (i, row) in rowLayout.rows.enumerated() where row.kind == .annotation {
            guard let view = views[Int(row.left)] else { continue }
            if view.superview !== self { addSubview(view) }
            view.layer?.zPosition = 1
            if let w = view.lineOverlayWidth {
                view.frame = NSRect(x: width - 12 - w, y: row.top - DiffStyle.lineHeight, width: w, height: DiffStyle.lineHeight)
            } else {
                view.frame = NSRect(x: 0, y: row.top, width: width, height: rowLayout.bottom(of: i) - row.top)
            }
            placed.insert(annotations[Int(row.left)].id)
        }
        // A card whose line is not in a rendered hunk is drawn nowhere here; the caller lists it.
        for (id, view) in annotationViews where !placed.contains(id) { view.removeFromSuperview() }
        maxScrollX = wrap ? 0 : longestLineWidth(width: width)
        let height = max(rowLayout.height, viewportHeight)
        if frame.size != NSSize(width: width, height: height) { setFrameSize(NSSize(width: width, height: height)) }
        reconfigureAll()
    }

    /// Keeps the first visible row at the same viewport offset through a relayout (a file above it
    /// folds, an annotation grows). If that row is gone, its file folded: show the file header.
    private func relayoutKeepingAnchor(previousDiff: UnifiedDiff? = nil) {
        let top = scrollTop
        let anchor = rowLayout.rows.isEmpty ? nil : rowLayout.rows[rowLayout.rowIndex(at: top)]
        let offset = anchor.map { top - $0.top } ?? 0
        relayout()
        guard let anchor else { return }
        let file = Int(anchor.file)
        guard rowLayout.headerRow.indices.contains(file) else { return }
        let end = file + 1 < rowLayout.headerRow.count ? rowLayout.headerRow[file + 1] : rowLayout.rows.count
        let same = rowLayout.rows[rowLayout.headerRow[file]..<end].first {
            if let previousDiff, anchor.kind == .line, $0.kind == .line {
                func numbers(_ diff: UnifiedDiff, _ index: Int32) -> [Int32] {
                    index >= 0 ? [diff.lines[Int(index)].oldNumber, diff.lines[Int(index)].newNumber] : []
                }
                return numbers(previousDiff, anchor.left) == numbers(diff, $0.left)
                    && numbers(previousDiff, anchor.right) == numbers(diff, $0.right)
            }
            return $0.kind == anchor.kind && $0.left == anchor.left && $0.right == anchor.right
        }
        if let same {
            let y = max(0, min(same.top + offset, frame.height - viewportHeight))
            if y != visibleRect.minY { scrollTo(NSPoint(x: 0, y: y)) }
        } else {
            let y = rowLayout.rows[rowLayout.headerRow[file]].top
            if y < visibleRect.minY { scrollTo(NSPoint(x: 0, y: y)) }
        }
    }

    /// Where the list is scrolled, by the row at its top, so a rebuilt list lands on the same line even where rows
    /// loaded since then changed the heights above it (`SavedPosition`, useCodeViewScrollRestore.ts at 6360).
    public struct ScrollPlace: Equatable, Sendable {
        var path: String
        var kind: DiffLayout.Row.Kind
        var numbers: [Int32]
        var offset: CGFloat
        var top: CGFloat
    }

    public var scrollPlace: ScrollPlace? {
        guard !rowLayout.rows.isEmpty, hostScrollView != nil else { return nil }
        let top = scrollTop
        let row = rowLayout.rows[rowLayout.rowIndex(at: top)]
        guard diff.files.indices.contains(Int(row.file)) else { return nil }
        return ScrollPlace(path: diff.files[Int(row.file)].path, kind: row.kind, numbers: lineNumbers(row), offset: top - row.top, top: top)
    }

    /// Scrolls back to `place`. False while its file isn't in the list yet, so the caller can try again once more
    /// files load; a file that is there but lost the row clamps to the saved offset.
    @discardableResult
    public func restore(_ place: ScrollPlace) -> Bool {
        guard let file = diff.files.firstIndex(where: { $0.path == place.path }), rowLayout.headerRow.indices.contains(file) else { return false }
        let end = file + 1 < rowLayout.headerRow.count ? rowLayout.headerRow[file + 1] : rowLayout.rows.count
        let row = rowLayout.rows[rowLayout.headerRow[file]..<end].first { $0.kind == place.kind && lineNumbers($0) == place.numbers }
        let y = row.map { $0.top + place.offset } ?? place.top
        scrollTo(NSPoint(x: 0, y: max(0, min(y, frame.height - viewportHeight))))
        return true
    }

    private func lineNumbers(_ row: DiffLayout.Row) -> [Int32] {
        [row.left, row.right].flatMap { $0 >= 0 && Int($0) < diff.lines.count ? [diff.lines[Int($0)].oldNumber, diff.lines[Int($0)].newNumber] : [-1] }
    }

    private func longestLineWidth(width: CGFloat) -> CGFloat {
        var longest: Int32 = 0
        for f in diff.files.indices where !collapsed.contains(f) {
            for hunk in diff.files[f].hunks { for i in hunk.lines { longest = max(longest, diff.lines[i].length) } }
        }
        let code = rowLayout.columns.first.map { $0.codeWidth.min() ?? width } ?? width
        return max(0, CGFloat(longest) * DiffStyle.ch + 2 * DiffStyle.ch - code)
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tile() }
        }
    }

    /// Width follows the clip view; a change re-wraps every line.
    public override func layout() {
        super.layout()
        let width = hostScrollView?.contentView.bounds.width ?? bounds.width
        if width != rowLayout.width || frame.height < viewportHeight { relayout() } else { tile() }
    }

    // MARK: Tiling

    private func updateViewedHeaders() {
        // PullRequestCodeTab.tsx at bb3039093: a viewed press only changes header controls.
        for (index, view) in visible {
            guard let header = view as? DiffFileHeaderView else { continue }
            let file = Int(rowLayout.rows[index].file)
            header.configure(viewed: viewedState?(diff.files[file].path))
        }
    }

    private func reconfigureAll() {
        for (index, view) in visible { recycle(view); visible[index] = nil }
        tile()
    }

    private var context: DiffRowContext {
        DiffRowContext(diff: diff, layout: rowLayout, highlighter: highlighter, scrollX: scrollX, searchByLine: searchByLine, activeSearchMatch: activeSearchMatch)
    }

    func tile() {
        let rows = rowLayout.rows
        guard !rows.isEmpty else {
            for view in visible.values { recycle(view) }
            visible = [:]
            return
        }
        // Outside its own scroll view nothing re-tiles as the page scrolls, so every row mounts (a short sample).
        let rect = hostScrollView == nil ? bounds : visibleRect
        let lo = rowLayout.rowIndex(at: max(0, rect.minY - Self.overscan))
        var hi = lo
        while hi < rows.count, rows[hi].top < rect.maxY + Self.overscan { hi += 1 }
        // The sticky header: the header of the expanded file whose body crosses the top edge.
        let topRow = rows[rowLayout.rowIndex(at: rect.minY)]
        let file = Int(topRow.file)
        if diff.files.indices.contains(file), visibleFile != diff.files[file].path {
            visibleFile = diff.files[file].path; onVisibleFile?(diff.files[file].path)
        }
        let sticky = !collapsed.contains(file) && topRow.kind != .header ? rowLayout.headerRow[file] : -1
        var wanted = Set(lo..<hi)
        wanted = wanted.filter { rows[$0].kind != .footer && rows[$0].kind != .annotation }
        if hi >= rows.count - 1 || rect.maxY > rowLayout.height - max(rect.height, 240) { onNearEnd?() }
        if sticky >= 0 { wanted.insert(sticky) }
        for (index, view) in visible where !wanted.contains(index) {
            visible[index] = nil
            recycle(view)
        }
        let context = self.context
        for index in wanted {
            let row = rows[index]
            var frame = NSRect(x: 0, y: row.top, width: bounds.width, height: rowLayout.bottom(of: index) - row.top)
            if index == sticky || (row.kind == .header && index == rowLayout.headerRow[file] && !collapsed.contains(file)) {
                // Pinned at the top until the file's end pushes it up.
                let fileEnd = Int(row.file) + 1 < rowLayout.headerRow.count ? rows[rowLayout.headerRow[Int(row.file) + 1]].top : rowLayout.height
                frame.origin.y = max(row.top, min(rect.minY, fileEnd - DiffStyle.fileBottomPadding - DiffStyle.headerHeight))
            }
            if let view = visible[index] {
                if view.frame != frame { view.frame = frame }
            } else {
                // A header goes back to the view that last showed its file, so its chevron can turn.
                let view = row.kind == .header ? dequeueHeader(path: diff.files[Int(row.file)].path) : dequeue(row.kind)
                view.frame = frame
                configure(view, row, index: index, context)
                if row.kind != .header, fadingFiles.contains(Int(row.file)) { fadeIn(view) }
                visible[index] = view
            }
            visible[index]?.layer?.zPosition = row.kind == .header ? 2 : 0
        }
        if hoveredFile != nil, let window { updateFileHover(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    private func configure(_ view: DiffRowView, _ row: DiffLayout.Row, index: Int, _ context: DiffRowContext) {
        configuredRowViews += 1
        view.rowIndex = index
        switch view {
        case let header as DiffFileHeaderView:
            let f = Int(row.file)
            header.configure(file: f, diff.files[f], collapsed: collapsed.contains(f), statStyle: statStyle)
            header.configure(viewed: viewedState?(diff.files[f].path))
            header.fileHovered = f == hoveredFile
        case let separator as DiffSeparatorView:
            let file = Int(row.file), gap = Int(row.left)
            separator.configure(hidden: Int(row.right), split: rowLayout.columns[file].isSplit,
                                file: file, gap: gap, last: gap == diff.files[file].hunks.count,
                                expandable: expandsContext && (diff.files[file].change == .change || diff.files[file].change == .renameChanged))
        case let line as DiffLineRowView:
            line.configure(row: row, context)
        default: break
        }
    }

    private func dequeueHeader(path: String) -> DiffRowView {
        if let i = pools[.header]?.lastIndex(where: { ($0 as? DiffFileHeaderView)?.path == path }), let view = pools[.header]?.remove(at: i) {
            view.isHidden = false
            return view
        }
        return dequeue(.header)
    }

    private func dequeue(_ kind: DiffLayout.Row.Kind) -> DiffRowView {
        let poolKind: DiffLayout.Row.Kind = kind == .noNewline ? .line : kind
        if let view = pools[poolKind]?.popLast() {
            view.isHidden = false
            return view
        }
        createdRowViews += 1
        let view: DiffRowView
        switch poolKind {
        case .header:
            let header = DiffFileHeaderView()
            header.onToggle = { [weak self] file in
                guard let self else { return }
                self.toggle(file)
                self.onUserToggle?(file, self.collapsed.contains(file))
            }
            header.onOpenFile = { [weak self] path in self?.onOpenFile?(path) ?? self?.togglePath(path) }
            header.onFileMenu = { [weak self] path, view, event in self?.onFileMenu?(path, view, event) }
            header.onViewed = { [weak self] path, viewed in
                guard let self else { return }
                self.onSetViewed?(path, viewed)
                if let f = self.diff.files.firstIndex(where: { $0.path == path }) { self.setCollapsed(f, viewed) }
            }
            view = header
        case .separator:
            let separator = DiffSeparatorView()
            separator.onExpand = { [weak self] file, gap, direction, all in
                self?.expandContext(file: file, gap: gap, direction: direction, all: all)
            }
            view = separator
        default: view = DiffLineRowView()
        }
        addSubview(view)
        return view
    }

    private func togglePath(_ path: String) {
        if let f = diff.files.firstIndex(where: { $0.path == path }) { toggle(f) }
    }

    private func recycle(_ view: DiffRowView) {
        view.isHidden = true
        let kind: DiffLayout.Row.Kind = view is DiffFileHeaderView ? .header : view is DiffSeparatorView ? .separator : .line
        pools[kind, default: []].append(view)
    }

    private func scrollTo(_ point: NSPoint) {
        guard let clip = hostScrollView?.contentView else { return }
        clip.scroll(to: point)
        hostScrollView?.reflectScrolledClipView(clip)
    }

    /// Horizontal wheel deltas scroll unwrapped code; vertical ones go to the scroll view.
    public override func scrollWheel(with event: NSEvent) {
        if !wrap, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            let next = min(maxScrollX, max(0, scrollX - event.scrollingDeltaX))
            if next != scrollX { scrollX = next; reconfigureAll() }
            return
        }
        super.scrollWheel(with: event)
    }

    public override func updateLayer() {
        layer?.backgroundColor = DiffStyle.surface.cgColor(in: self)
    }

    /// The ids of annotations placed on a rendered line (the rest belong in an off-diff list).
    public var placedAnnotationIds: Set<String> {
        Set(rowLayout.rows.filter { $0.kind == .annotation }.map { annotations[Int($0.left)].id })
    }

    // MARK: Line clicks

    public var onLineRange: ((DiffLineTarget, DiffLineTarget) -> Void)?
    private var rangeStart: DiffLineTarget?
    public override func mouseDown(with event: NSEvent) {
        rangeStart = lineTarget(at: convert(event.locationInWindow, from: nil))
        window?.makeFirstResponder(self)
        if onLineClick == nil { super.mouseDown(with: event) }
    }

    public override func mouseUp(with event: NSEvent) {
        guard let onLineClick, let target = lineTarget(at: convert(event.locationInWindow, from: nil)) else { super.mouseUp(with: event); return }
        defer { rangeStart = nil }
        if let start = rangeStart, start.path == target.path,
           start.oldLine != target.oldLine || start.newLine != target.newLine {
            onLineRange?(start, target)
        } else { onLineClick(target) }
    }

    /// The gutter under `point`: unified rows pick the side by the line's kind, split rows by column.
    func lineTarget(at point: NSPoint) -> DiffLineTarget? {
        guard !rowLayout.rows.isEmpty else { return nil }
        let index = rowLayout.rowIndex(at: point.y)
        let row = rowLayout.rows[index]
        guard row.kind == .line else { return nil }
        let f = Int(row.file)
        let cols = rowLayout.columns[f]
        let file = diff.files[f]
        let onRight: Bool
        let lineIndex: Int32
        if cols.isSplit {
            let rightGutter = cols.codeX[1] - cols.gutter
            if point.x >= rightGutter && point.x < cols.codeX[1] { onRight = true; lineIndex = row.right }
            else if point.x < cols.gutter { onRight = false; lineIndex = row.left }
            else { return nil }
        } else {
            guard point.x < cols.gutter else { return nil }
            lineIndex = row.left
            onRight = lineIndex >= 0 && diff.lines[Int(lineIndex)].kind != .deletion
        }
        guard lineIndex >= 0 else { return nil }
        let line = diff.lines[Int(lineIndex)]
        return DiffLineTarget(path: file.path, oldPath: file.oldPath, right: onRight, oldLine: Int(line.oldNumber), newLine: Int(line.newNumber), kind: line.kind)
    }
}
