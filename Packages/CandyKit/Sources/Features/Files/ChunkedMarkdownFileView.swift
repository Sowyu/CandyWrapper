import AppKit
import DesignSystem

/// Rendered Markdown (ChunkedMarkdown.tsx at 6347, which FilePreviewPanel and LargeFilePreview both use). Past the
/// 1 MB read (fb4558d77d #40631) one `MarkdownView` over a 1.25 MB file held the main thread for about 8 s, so the file
/// is cut into pieces (`MarkdownChunks`) off the main thread and only the pieces within 800pt of the viewport
/// (`drawDistance`) hold a view. A piece starts at an estimated height and takes its real one once laid out; pieces
/// above the viewport that change height move the scroll with them, so the text in view stays put. A file under the
/// 1 MB read is one piece (`whole`), laid out at once.
///
/// Mod+F opens "Find in file" (RenderedMarkdownFind.tsx at 6347) above the text, Select All then Copy copies the
/// file's Markdown (#57019), and `#heading` links reach headings in any piece (#52819, #52927, #53186).
// ponytail: no drag selection in file previews; MarkdownView selects only where a thread gives it a Cite action. Add
// a preview selection mode when someone wants to copy part of a rendered file.
public final class ChunkedMarkdownFileView: NSView, NSMenuItemValidation {
    /// Rendered Markdown measured about 22 px per source line (largeTextProtocol.ts:6-8).
    static let estimatedLine: CGFloat = 22
    static let drawDistance: CGFloat = 800
    /// `py-5` around the list and `pb-5` under each piece.
    static let gap: CGFloat = 20

    let scroll = NSScrollView()
    private let document = FlippedFileView()
    private let links: MarkdownPiecesIndex.FileLinkBase
    private let imageBase: String?
    private let source: String
    private let whole: Bool
    private(set) var chunks: [MarkdownChunks.Chunk] = []
    private var split = MarkdownChunks.Split(chunks: [], definitions: "", footnotes: nil)
    /// The trailing footnotes section's source, when the file has footnotes.
    private var section: String?
    private var heights: [CGFloat] = []
    /// The width each height was measured at; 0 while it is an estimate.
    private var measuredWidth: [CGFloat] = []
    private(set) var live: [Int: NSView] = [:]
    private var tiling = false
    private let spinner = SpinnerView(size: .lg, tone: .muted)
    /// Set once the pieces are in, for tests.
    var onReady: (() -> Void)?
    /// Set once the pieces' find text and heading ids are in, for tests.
    var onIndexed: (() -> Void)?
    private(set) var index: MarkdownPiecesIndex?
    private var pendingFragment: String?

    private(set) var findBar: ThreadFindBarView?
    private(set) var findQuery = ""
    private(set) var find = RenderedMarkdownFind()
    private var countTask: Task<Void, Never>?
    private var pendingReveal = false
    private(set) var allSelected = false

    init(markdown text: String, cwd: String?, imageBase: String? = nil, whole: Bool = false, home: String? = nil, windowsDrivePaths: Bool? = nil) {
        let links = MarkdownPiecesIndex.FileLinkBase(cwd: cwd, home: home, windowsDrivePaths: windowsDrivePaths)
        self.links = links
        self.imageBase = imageBase
        self.source = text
        self.whole = whole
        super.init(frame: .zero)
        scroll.documentView = document
        scroll.useT3Scrollbars(.overlay)
        scroll.drawsBackground = false
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipMoved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        if whole {
            take(MarkdownChunks.Split(chunks: [MarkdownChunks.Chunk(text: text, lines: text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 })], definitions: "", footnotes: nil))
            return
        }
        addSubview(spinner)
        let math = ClientSettingsStore.shared.current.bool("mathRenderingEnabled")
        Task { [weak self] in
            // FilePreviewPanel.tsx:1434 at 6360 splits with web's math HTML blocks on.
            let split = await Task.detached(priority: .userInitiated) { MarkdownChunks.split(text, math: math, mathHtmlBlocks: true) }.value
            guard let self else { return }
            self.take(split)
            self.spinner.isHidden = true
            self.onReady?()
            let rows = self.rowCount
            let index = await Task.detached(priority: .utility) {
                let pieces = (0..<rows).map { Self.piece(split, $0) }
                return MarkdownPiecesIndex.build(pieces.map(\.text), modes: pieces.map(\.mode), math: math, links: links)
            }.value
            self.indexed(index)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    isolated deinit { countTask?.cancel() }

    private func take(_ split: MarkdownChunks.Split) {
        self.split = split
        chunks = split.chunks
        // Footnotes number across the file and show once, after the last piece (buildMarkdownFootnotesSection).
        section = MarkdownChunks.footnotesSection(split.definitions, split.footnotes)?.text
        heights = (0..<rowCount).map { CGFloat(max(1, lines(of: $0))) * Self.estimatedLine }
        measuredWidth = Array(repeating: 0, count: rowCount)
        needsLayout = true
    }

    /// The pieces, then the footnotes section when the file has one.
    var rowCount: Int { chunks.count + (section == nil ? 0 : 1) }

    private func lines(of row: Int) -> Int {
        row < chunks.count ? chunks[row].lines : section.map { $0.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 } } ?? 1
    }

    /// What row `i` renders and how it shows footnotes (prepareMarkdownChunk, ChunkedMarkdown.tsx at 6360).
    private static func piece(_ split: MarkdownChunks.Split, _ i: Int) -> (text: String, mode: MarkdownFootnotes.Mode?) {
        guard i < split.chunks.count else {
            return (MarkdownChunks.footnotesSection(split.definitions, split.footnotes)?.text ?? "", .only)
        }
        let chunk = i == 0 ? MarkdownFrontmatter.mask(split.chunks[i].text) : split.chunks[i].text
        let prepared = MarkdownChunks.prepare(chunk, i, split.definitions, split.footnotes)
        let mode: MarkdownFootnotes.Mode? = switch prepared.footnotesMode {
        case .omit?: .omit
        case .omitSeeded?: .omitSeeded
        case nil: nil
        }
        return (prepared.text, mode)
    }

    private func piece(_ i: Int) -> (text: String, mode: MarkdownFootnotes.Mode?) {
        if i == chunks.count, let section { return (section, .only) }
        return Self.piece(split, i)
    }

    private func rowSource(_ row: Int) -> String { row < chunks.count ? chunks[row].text : section ?? "" }

    private func indexed(_ index: MarkdownPiecesIndex) {
        self.index = index
        // Pieces shown before the ids were counted take them now.
        for (i, view) in live { if let markdown = view as? MarkdownView { markdown.document = document(i) } }
        onIndexed?()
        if !findQuery.isEmpty { recount() }
        if let href = pendingFragment { pendingFragment = nil; followFragment(href) }
    }

    @objc private func clipMoved() { tile() }

    /// T3 puts the bar in the layout, not over it, so it never covers the first lines (`flex justify-end px-3 pt-2`).
    private var barHeight: CGFloat { findBar == nil ? 0 : 8 + 36 }

    public override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - barHeight))
        if let findBar {
            let w = max(0, min(320, bounds.width - 24))
            findBar.frame = NSRect(x: bounds.maxX - 12 - w, y: bounds.maxY - 8 - 36, width: w, height: 36)
        }
        spinner.frame = NSRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
        tile()
        if let place = pendingPlace, !chunks.isEmpty, bounds.width > 0 { pendingPlace = nil; restore(piece: place.piece, offset: place.offset) }
    }

    /// `mx-auto max-w-4xl px-6`.
    private var column: (x: CGFloat, width: CGFloat) {
        let width = min(896, bounds.width)
        return ((bounds.width - width) / 2 + 24, max(0, width - 48))
    }

    private func top(of piece: Int) -> CGFloat {
        heights[..<piece].reduce(Self.gap) { $0 + $1 + Self.gap }
    }

    func tile() {
        guard !tiling, !chunks.isEmpty, bounds.width > 0 else { return }
        tiling = true
        defer { tiling = false }
        let (x, width) = column
        let clip = scroll.contentView
        var top = clip.bounds.minY
        let low = top - Self.drawDistance, high = clip.bounds.maxY + Self.drawDistance
        var wanted = Set<Int>()
        var changed = false
        var counts = false
        var y = Self.gap
        for i in 0..<rowCount {
            if y + heights[i] + Self.gap >= low, y <= high {
                wanted.insert(i)
                let made = live[i] == nil
                let view = live[i] ?? makeView(i)
                if measuredWidth[i] != width {
                    let real = measure(view, i, width: width)
                    // A piece wholly above the viewport that grows or shrinks moves the scroll with it.
                    if y + heights[i] <= top { top += real - heights[i] }
                    if real != heights[i] { changed = true }
                    heights[i] = real
                    measuredWidth[i] = width
                }
                view.frame = NSRect(x: x, y: y, width: width, height: heights[i])
                if made, let markdown = view as? MarkdownView {
                    if allSelected { markdown.selectAllText() }
                    if !findQuery.isEmpty, find.measured[i] != markdown.findMatchCount() {
                        find.measured[i] = markdown.findMatchCount()
                        counts = true
                    }
                }
            }
            y += heights[i] + Self.gap
        }
        for (i, view) in live where !wanted.contains(i) { view.removeFromSuperview(); live[i] = nil }
        let size = NSSize(width: bounds.width, height: max(scroll.frame.height, y))
        if document.frame.size != size { document.frame = NSRect(origin: .zero, size: size) }
        if top != clip.bounds.minY {
            clip.scroll(to: NSPoint(x: 0, y: max(0, min(top, size.height - clip.bounds.height))))
            scroll.reflectScrolledClipView(clip)
        }
        // Heights that changed move the pieces below; one more pass places them.
        if changed { DispatchQueue.main.async { [weak self] in self?.tile() } }
        if counts { DispatchQueue.main.async { [weak self] in self?.countsChanged() } }
    }

    private func document(_ i: Int) -> MarkdownDocument {
        let math = ClientSettingsStore.shared.current.bool("mathRenderingEnabled")
        let (text, mode) = piece(i)
        var doc = MarkdownDocument(parsing: text, math: math, headingIDs: false)
        if let mode { doc.blocks = MarkdownFootnotes.applying(mode, to: doc.blocks) }
        if let ids = index?.headingIDs[i], !ids.isEmpty {
            var next = ids.makeIterator()
            doc.blocks = MarkdownFragments.assignHeadingIDs(doc.blocks) { _ in next.next() }
        }
        return doc
    }

    private func makeView(_ i: Int) -> NSView {
        let text = rowSource(i)
        let view: NSView
        if !whole, text.utf16.count > MarkdownChunks.largeChunkMaxChars {
            // One block this long (a huge fence or HTML block) is too slow to parse: its source, unwrapped.
            let pre = NSTextField(labelWithString: text)
            pre.font = DSFont.mono(12)
            pre.textColor = Themed.color(\.foreground)
            pre.lineBreakMode = .byClipping
            pre.maximumNumberOfLines = 0
            view = pre
        } else {
            let markdown = MarkdownView()
            markdown.cwd = links.cwd
            markdown.homeDirectory = links.home
            markdown.windowsDrivePaths = links.windowsDrivePaths
            markdown.imageBaseDir = imageBase
            if whole {
                markdown.setMarkdown(piece(i).text)
            } else {
                markdown.document = document(i)
                markdown.onFragment = { [weak self] in self?.followFragment($0) }
            }
            markdown.threadFindQuery = findQuery
            markdown.threadFindOccurrence = find.active?.row == i ? find.active?.occurrence : nil
            view = markdown
        }
        document.addSubview(view)
        live[i] = view
        return view
    }

    private func measure(_ view: NSView, _ i: Int, width: CGFloat) -> CGFloat {
        if let markdown = view as? MarkdownView { return markdown.height(forWidth: width) }
        return CGFloat(lines(of: i)) * 16
    }

    /// Mounts piece `i` with its top at the viewport's.
    private func mount(_ i: Int) {
        guard live[i] == nil else { return }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, min(top(of: i), document.frame.height - clip.bounds.height))))
        scroll.reflectScrolledClipView(clip)
        tile()
    }

    // MARK: Reading position

    /// The piece at the viewport's top and how far into it, for the surface's reading positions (#43254).
    var readingPlace: (piece: Int, offset: CGFloat)? {
        guard !chunks.isEmpty else { return nil }
        let y = scroll.contentView.bounds.minY
        var top = Self.gap
        for i in 0..<rowCount {
            if top + heights[i] + Self.gap > y { return (i, y - top) }
            top += heights[i] + Self.gap
        }
        return (rowCount - 1, 0)
    }

    private var pendingPlace: (piece: Int, offset: CGFloat)?

    /// Scrolls back to a place `readingPlace` gave; a long file that is still splitting takes it once its pieces are in.
    func restore(piece: Int, offset: CGFloat) {
        guard !chunks.isEmpty, bounds.width > 0 else { pendingPlace = (piece, offset); return }
        // The file may have got shorter since.
        let piece = min(max(0, piece), rowCount - 1)
        let clip = scroll.contentView
        for pass in 0..<2 {
            let y = max(0, min(top(of: piece) + offset, document.frame.height - clip.bounds.height))
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            // The first pass measures the pieces it reaches, which moves the place; the second lands on it.
            if pass == 0 { tile() }
        }
    }

    // MARK: Heading links

    /// A `#fragment` link scrolls the first element with that id in the whole file to the top
    /// (`findFragmentDestination`, ChunkedMarkdown.tsx at 6347).
    func followFragment(_ href: String) {
        guard let index else { pendingFragment = href; return }
        guard let (piece, id) = index.fragment(href) else { return }
        for pass in 0..<2 {
            mount(piece)
            guard let markdown = live[piece] as? MarkdownView, let y = markdown.fragmentTop("#" + id) else { return }
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, min(markdown.frame.minY + y, document.frame.height - clip.bounds.height))))
            scroll.reflectScrolledClipView(clip)
            // Pieces above that took their real height moved the heading; the second pass lands on it.
            if pass == 0 { tile() }
        }
    }

    // MARK: Find in file

    public var isFindShown: Bool { findBar != nil }

    /// Mod+F: opens the bar, or focuses and selects its query again.
    public func showFind() {
        if findBar == nil {
            let bar = ThreadFindBarView(label: "Find in file")
            bar.input.onChange = { [weak self] q in self?.queryChanged(String(q.prefix(200))) }
            bar.onStep = { [weak self] delta in self?.step(delta > 0 ? 1 : -1) }
            bar.onClose = { [weak self] in self?.closeFind() }
            addSubview(bar)
            findBar = bar
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        findBar?.focus()
        present()
    }

    public func closeFind() {
        guard let bar = findBar else { return }
        bar.removeFromSuperview()
        findBar = nil
        countTask?.cancel()
        findQuery = ""
        find = RenderedMarkdownFind()
        applyFind()
        needsLayout = true
        // Focus stays in the preview, also after stepping with the buttons (#53815).
        window?.makeFirstResponder(self)
    }

    public override func viewDidHide() { super.viewDidHide(); closeFind() }

    func queryChanged(_ query: String) {
        findQuery = query
        find = RenderedMarkdownFind()
        pendingReveal = true
        for (i, view) in live { if let markdown = view as? MarkdownView { markdown.threadFindQuery = query; markdown.threadFindOccurrence = nil; find.measured[i] = markdown.findMatchCount() } }
        recount()
    }

    /// Counts the pieces off the main thread from their parsed text; mounted pieces' own counts win.
    private func recount() {
        countTask?.cancel()
        guard !findQuery.isEmpty, !whole, let text = index?.text else { countsChanged(); return }
        let query = findQuery
        countTask = Task { [weak self] in
            let counts = await Task.detached(priority: .userInitiated) { () -> [Int]? in
                var counts: [Int] = []
                for piece in text {
                    if Task.isCancelled { return nil }
                    counts.append(ThreadFindText.count(piece, query))
                }
                return counts
            }.value
            guard let self, let counts, !Task.isCancelled, query == self.findQuery else { return }
            self.find.indexed = counts
            self.countsChanged()
        }
    }

    private var counted: Bool { whole ? find.measured[0] != nil : find.indexed != nil }

    private func countsChanged() {
        guard !findQuery.isEmpty else { present(); return }
        find = find.withActive(from: firstInView(), rows: rowCount, counted: counted)
        sync()
    }

    private func step(_ direction: Int) {
        guard counted else { return }
        pendingReveal = true
        find.active = find.step(direction, rows: rowCount)
        sync()
    }

    /// The first match whose bottom is below the viewport's top (`firstInView`): find starts where the reader is
    /// (#54004), skipping matches in a diagram's hidden source.
    func firstInView() -> RenderedMarkdownFind.Match {
        let top = scroll.contentView.bounds.minY
        var last = -1
        for i in live.keys.sorted() {
            last = i
            guard let view = live[i], view.frame.maxY > top else { continue }
            guard let markdown = view as? MarkdownView else { return .init(row: i, occurrence: 0) }
            if let first = markdown.findMatchBottoms().firstIndex(where: { ($0 ?? -.infinity) + view.frame.minY > top }) {
                return .init(row: i, occurrence: first)
            }
        }
        return .init(row: last + 1, occurrence: 0)
    }

    private func applyFind() {
        for (i, view) in live {
            guard let markdown = view as? MarkdownView else { continue }
            markdown.threadFindQuery = findQuery
            markdown.threadFindOccurrence = find.active?.row == i ? find.active?.occurrence : nil
        }
    }

    private func sync() {
        applyFind()
        present()
        guard pendingReveal, let match = find.active else { return }
        pendingReveal = false
        reveal(match)
    }

    private func present() {
        let (index, total) = find.position(rows: rowCount)
        findBar?.present(query: findQuery, index: index, total: total, loading: !findQuery.isEmpty && !counted)
    }

    /// Scrolls the active match into view a third of the way down when it is within 24pt of an edge or outside.
    private func reveal(_ match: RenderedMarkdownFind.Match) {
        for pass in 0..<2 {
            mount(match.row)
            guard let markdown = live[match.row] as? MarkdownView else { return }
            markdown.threadFindOccurrence = match.occurrence
            guard let rect = markdown.activeFindRect() else { return }
            let clip = scroll.contentView
            let y = markdown.frame.minY + rect.minY, height = clip.bounds.height
            if y < clip.bounds.minY + 24 || y + rect.height > clip.bounds.maxY - 24 {
                clip.scroll(to: NSPoint(x: 0, y: max(0, min(y - height / 3, document.frame.height - height))))
                scroll.reflectScrolledClipView(clip)
            }
            if pass == 0 { tile() }
        }
    }

    // MARK: Select All and Copy

    public override var acceptsFirstResponder: Bool { true }

    /// Esc anywhere in the preview closes find.
    public override func cancelOperation(_ sender: Any?) {
        if findBar != nil { closeFind() } else { super.cancelOperation(sender) }
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        deselect()
        super.mouseDown(with: event)
    }

    public override func selectAll(_ sender: Any?) {
        allSelected = true
        for view in live.values { (view as? MarkdownView)?.selectAllText() }
    }

    private func deselect() {
        guard allSelected else { return }
        allSelected = false
        for view in live.values { (view as? MarkdownView)?.clearAssistantSelection() }
    }

    /// The pieces hold only part of the file, so a selection of all of it copies the file's source (#57019).
    @objc public func copy(_ sender: Any?) {
        guard allSelected else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) { return allSelected }
        return item.action == #selector(selectAll(_:)) ? !chunks.isEmpty : true
    }
}
