import AppKit
import DesignSystem
import UniformTypeIdentifiers

/// `ThemeImportDialog` (ThemeImportDialog.tsx and ThemeSearchSection.tsx at 6360): search Open VSX, drop or choose theme
/// files, or paste Theme JSON. Closing the dialog cancels its searches, reads and installs.
final class ThemeImportDialog: DialogView {
    var close: (() -> Void)?
    /// `onImported`: the one theme added from the JSON field; false when it couldn't be selected.
    var onImported: ((ThemeDefinition) -> Bool)?
    /// `onImportedMany`: themes from a batch, a "Keep both" or an Open VSX package.
    var onImportedMany: (([ThemeDefinition], _ updated: Bool) -> Void)?
    /// Asks before an Open VSX update replaces the installed variants; calls back with true to go on.
    var confirmUpdate: ((String, @escaping (Bool) -> Void) -> Void)?

    private let themes: ThemeLibrary
    private let fetch: OpenVsxThemes.Fetch
    private let column = ThemeImportColumn()

    // Search
    private let searchHeading = LabelView("Search community themes", font: DSFont.ui(14, weight: .medium))
    private let searchNote = LabelView("Find open-source themes from Open VSX.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    let searchField = InputGroupView(placeholder: "Search themes...", size: .lg, leading: .icon(.search))
    private let suggestions = ThemeImportRow()
    private let sortSelect = settingsSelect(OpenVsxThemes.Sort.allCases.map(\.label), width: 160, hideIndicator: true)
    private let searchStatus = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.mutedForeground))
    private let searchError = AlertView()
    private let resultsGrid = ThemeImportGrid()
    private var query = "", sort = OpenVsxThemes.Sort.downloadCount
    private var results: [OpenVsxThemes.Extension]?
    private var searching = false
    private var searchTask: Task<Void, Never>?, debounce: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var installingId: String?
    private var shownKey: String?

    // Files and JSON
    private let divider = CloudVoiceDivider("OR IMPORT A FILE")
    private let dropZone = ThemeImportDropZone()
    private let jsonLabel = LabelView("Theme JSON", font: DSFont.ui(14, weight: .medium))
    let editor = TextareaView()
    /// T3's six-line example placeholder. A field placeholder is one line, so this draws over the empty editor.
    private let hint = TextBlockView("{\n  \"version\": 1,\n  \"name\": \"Rosewood\",\n  \"appearance\": \"light\",\n  \"colors\": { ... }\n}",
                                     font: DSFont.mono(12), lineHeight: 20, color: Themed.color(\.mutedForeground))
    private let cancel = ButtonView("Cancel", variant: .ghost)
    let add = ButtonView("Add theme")
    private let actions = ThemeImportRow(trailing: true)
    private let errorAlert = AlertView()
    private var fileName: String?
    private var error: String?
    private var reading = false
    private var readGeneration = 0

    // Conflicts
    private let conflictBox = ThemeImportConflictBox()
    private let conflictActions = ThemeImportRow()
    private var conflicts: [ThemeDefinition]?
    private var conflictFileName: String?

    init(themes: ThemeLibrary, fetch: @escaping OpenVsxThemes.Fetch = OpenVsxThemes.liveFetch) {
        self.themes = themes
        self.fetch = fetch
        super.init(title: "Add a theme")
        maxWidth = 768 // max-w-3xl
        searchField.input.setAccessibilityLabel("Search Open VSX themes")
        searchField.input.onChange = { [weak self] in self?.setQuery($0) }
        searchField.input.onSubmit = { [weak self] in self?.searchNow() }
        searchField.input.takesEscape = { [weak self] in
            // Escape clears a query here instead of closing the dialog.
            guard let self, !self.query.isEmpty || !self.searchField.input.text.isEmpty else { return false }
            self.searchField.input.text = ""
            self.setQuery("")
            return true
        }
        sortSelect.setAccessibilityLabel("Sort themes")
        sortSelect.selectedIndex = 0
        sortSelect.onChange = { [weak self] i in
            guard let self else { return }
            self.sort = OpenVsxThemes.Sort.allCases[i]
            if self.debounce == nil { self.settle() }
        }
        let popular = LabelView("Popular", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        let chips: [NSView] = ["Dracula", "Catppuccin", "Nord", "Tokyo Night"].map { name in
            let b = ButtonView(name, variant: .ghost, size: .xs)
            b.action = { [weak self] in
                guard let self else { return }
                if self.query == name { self.searchNow() } else { self.searchField.input.text = name; self.setQuery(name) }
            }
            return b
        }
        suggestions.items = [popular] + chips
        searchError.variant = .error
        errorAlert.variant = .error
        editor.setAccessibilityLabel("Theme JSON")
        editor.setFont(DSFont.mono(12), lineHeight: 20)
        editor.ligatures = false
        editor.rows = 8 // `min-h-44`
        hint.frame = NSRect(x: 12, y: 6, width: 400, height: 120)
        editor.addSubview(hint)
        editor.colorRuns = { json in ThemeImport.tokens(json).map { ($0.range, ThemeImport.color($0.token)) } }
        editor.onChange = { [weak self] text in
            self?.hint.isHidden = !text.isEmpty
            // Editing clears a stale error (#45517).
            guard let self, self.error != nil else { self?.syncButtons(); return }
            self.error = nil
            self.apply()
        }
        dropZone.choose.action = { [weak self] in self?.openFilePicker() }
        dropZone.onDrop = { [weak self] urls in self?.readFiles(urls) }
        cancel.action = { [weak self] in self?.dismiss() }
        add.icon = .plus
        add.action = { [weak self] in self?.submit() }
        actions.items = [cancel, add]
        let update = ButtonView("Update existing", size: .sm), copy = ButtonView("Keep both", variant: .outline, size: .sm)
        let back = ButtonView("Back", variant: .ghost, size: .sm), cancelConflict = ButtonView("Cancel", variant: .ghost, size: .sm)
        update.action = { [weak self] in self?.resolveConflicts(update: true) }
        copy.action = { [weak self] in self?.resolveConflicts(update: false) }
        back.action = { [weak self] in self?.conflicts = nil; self?.apply() }
        cancelConflict.action = { [weak self] in self?.dismiss() }
        conflictActions.items = [update, copy, back, cancelConflict]
        resultsGrid.onInstall = { [weak self] ext in self?.install(ext, allowUpdate: false) }
        panelContent = [column]
        apply()
    }

    required init?(coder: NSCoder) { fatalError() }

    func dismiss() {
        cancelWork()
        close?()
    }

    /// Ends every search, read and install this opening started; the host calls it however the dialog closes.
    func cancelWork() {
        debounce?.cancel(); searchTask?.cancel(); installTask?.cancel()
        readGeneration += 1
    }

    // MARK: Layout

    private func apply() {
        var rows: [(NSView, CGFloat)] = [(searchHeading, 0), (searchNote, 2), (searchField, 12)]
        let showBar = !searching || results != nil
        if showBar {
            suggestions.trailingView = (results?.isEmpty == false) ? sortSelect : nil
            rows.append((suggestions, 12))
        }
        if let message = shownSearchError {
            searchError.message = message
            rows.append((searchError, 12))
        }
        if searching, results == nil {
            searchStatus.text = "Searching themes..."
            rows.append((searchStatus, 12))
        } else if let results {
            resultsGrid.installed = Set(themes.customThemes.compactMap(\.collection?.id))
            resultsGrid.installingId = installingId
            resultsGrid.results = results
            rows.append((resultsGrid, 12))
        }
        rows.append((divider, 16))
        if let conflicts {
            conflictBox.names = conflicts.map(\.label).joined(separator: ", ")
            rows += [(conflictBox, 16), (conflictActions, 12)]
        } else {
            dropZone.fileText = fileName ?? "Drop T3 Code or VS Code .json files"
            dropZone.choose.title = reading ? "Reading…" : "Choose files"
            dropZone.choose.isEnabled = !reading
            rows += [(dropZone, 16), (jsonLabel, 16), (editor, 8), (actions, 16)]
        }
        if let error {
            errorAlert.message = error
            rows.append((errorAlert, 16))
        }
        syncButtons()
        column.rows = rows
        changed()
    }

    private var searchErrorText: String?
    private var shownSearchError: String? { searchErrorText }

    private func syncButtons() {
        add.isEnabled = !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !reading
    }

    /// Re-measures the dialog after its content changed height.
    private func changed() {
        column.invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    // MARK: Search (`createThemeSearch`)

    private var key: String { query + "\u{0}" + sort.rawValue }

    private func setQuery(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != query else { return }
        query = trimmed
        debounce?.cancel(); debounce = nil
        if trimmed.isEmpty {
            if installingId == nil { clearSearch() }
            return
        }
        // An unsettled query would ask Open VSX about text that's no longer shown, so typing waits 350 ms.
        debounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.debounce = nil
            self.settle()
        }
    }

    private func clearSearch() {
        searchTask?.cancel(); searchTask = nil
        shownKey = nil
        results = nil
        searchErrorText = nil
        searching = false
        apply()
    }

    private func settle() {
        guard installingId == nil, !query.isEmpty else { return }
        if shownKey == key { return }
        searchErrorText = nil
        fetchResults()
    }

    private func searchNow() {
        guard installingId == nil, !query.isEmpty, !searching else { return }
        debounce?.cancel(); debounce = nil
        searchErrorText = nil
        fetchResults()
    }

    private func fetchResults() {
        searchTask?.cancel()
        searching = true
        apply()
        let key = self.key, query = self.query, sort = self.sort, fetch = self.fetch
        searchTask = Task { @MainActor [weak self] in
            do {
                let found = try await OpenVsxThemes.search(query, sort: sort, fetch: fetch)
                guard !Task.isCancelled, let self else { return }
                self.results = found
                self.shownKey = key
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.results = nil
                self.shownKey = nil
                self.searchErrorText = (error as? LocalizedError)?.errorDescription ?? "Open VSX search failed."
            }
            self?.searching = false
            self?.searchTask = nil
            self?.apply()
        }
    }

    private func install(_ ext: OpenVsxThemes.Extension, allowUpdate: Bool) {
        searchErrorText = nil
        let installed = themes.collection(ext.collectionId)
        let updated = !installed.isEmpty
        if updated, !allowUpdate {
            confirmUpdate?(ext.name) { [weak self] go in if go { self?.install(ext, allowUpdate: true) } }
            return
        }
        searchTask?.cancel(); searchTask = nil
        searching = false
        installingId = ext.id
        apply()
        let fetch = self.fetch
        installTask = Task { @MainActor [weak self] in
            do {
                let downloaded = try await OpenVsxThemes.importExtension(ext, fetch: fetch)
                guard !Task.isCancelled, let self else { return }
                let imported = try self.themes.replaceCollection(ext.collectionId, with: downloaded, expected: installed)
                self.installingId = nil
                self.onImportedMany?(imported, updated)
                self.dismiss()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.searchErrorText = (error as? LocalizedError)?.errorDescription ?? "That theme could not be added."
                self.installingId = nil
                self.installTask = nil
                if self.query.isEmpty { self.clearSearch() } else { self.apply() }
            }
        }
    }

    // MARK: Files

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.readFiles(panel.urls)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    private struct File { var name: String; var size: Int; var url: URL }

    private func readFiles(_ urls: [URL]) {
        let files = urls.map { File(name: $0.lastPathComponent, size: (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, url: $0) }
        guard !files.isEmpty else { return }
        readGeneration += 1
        let generation = readGeneration
        if files.count == 1 { readFile(files[0], generation) } else { readBatch(files, generation) }
    }

    /// One file fills the JSON field, so it can be checked before adding.
    private func readFile(_ file: File, _ generation: Int) {
        if let oversized = ThemeImport.oversized(file.size) {
            reading = false
            error = oversized
            return apply()
        }
        reading = true
        apply()
        Task { @MainActor [weak self] in
            let text = await Task.detached { try? Self.readText(file.url) }.value
            guard let self, generation == self.readGeneration else { return }
            self.reading = false
            guard let text else {
                self.error = "Could not read that file. Paste the JSON below instead."
                return self.apply()
            }
            self.editor.text = text
            self.hint.isHidden = !text.isEmpty
            self.fileName = file.name
            self.error = nil
            self.apply()
        }
    }

    /// Several files install at once (`installThemeBatch`). A new pick supersedes it, and its name never sticks to the
    /// field (#45628).
    private func readBatch(_ files: [File], _ generation: Int) {
        reading = true
        apply()
        Task { @MainActor [weak self] in
            var failures: [String] = []
            var parsed: [(theme: ThemeDefinition, sourceName: String?)] = []
            for file in files {
                if let oversized = ThemeImport.oversized(file.size) { failures.append("\(file.name): \(oversized)"); continue }
                do {
                    let text = try await Task.detached { try Self.readText(file.url) }.value
                    parsed.append((try ThemeImport.parse(text), file.name))
                } catch {
                    failures.append("\(file.name): \((error as? LocalizedError)?.errorDescription ?? "not a theme file")")
                }
            }
            guard let self, generation == self.readGeneration else { return }
            self.reading = false
            var installed: [ThemeDefinition] = [], conflicting: [ThemeDefinition] = []
            for theme in ThemeImport.pair(ThemeImport.resolveCollisions(parsed)) {
                let t = ThemePalette.withInstalledThemeId(theme, installed: self.themes.customThemes)
                if self.themes.customThemes.contains(where: { $0.id == t.id }) { conflicting.append(t); continue }
                do { installed.append(try self.themes.install(t)) } catch {
                    failures.append("\(t.label): \((error as? LocalizedError)?.errorDescription ?? "could not install")")
                }
            }
            if !installed.isEmpty { self.onImportedMany?(installed, false) }
            self.error = failures.isEmpty ? nil : failures.joined(separator: "; ")
            if !conflicting.isEmpty {
                self.conflictFileName = nil
                self.conflicts = conflicting
            } else if !installed.isEmpty, failures.isEmpty {
                return self.dismiss()
            }
            self.apply()
        }
    }

    /// Reads at most the theme limit, whatever the file grew to since its size was checked.
    nonisolated private static func readText(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: ThemeImport.maxFileBytes + 1) ?? Data()
        if let oversized = ThemeImport.oversized(data.count) { throw ThemePalette.FileError(message: oversized) }
        guard let text = String(data: data, encoding: .utf8) else { throw ThemePalette.FileError(message: "That theme file is invalid.") }
        return text
    }

    // MARK: JSON and conflicts

    private func submit() {
        let json = editor.text
        if let oversized = ThemeImport.oversized(json.utf8.count) { error = oversized; return apply() }
        do {
            let theme = ThemePalette.withInstalledThemeId(try ThemeImport.parse(json), installed: themes.customThemes)
            if themes.customThemes.contains(where: { $0.id == theme.id }) {
                error = nil
                conflictFileName = fileName
                conflicts = [theme]
                return apply()
            }
            let installed = try themes.install(theme)
            if onImported?(installed) == false {
                themes.remove([installed.id])
                error = "Theme added, but it could not be selected. Try again."
                return apply()
            }
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "That theme file is invalid."
            apply()
        }
    }

    private func resolveConflicts(update: Bool) {
        guard let conflicts else { return }
        var resolved: [ThemeDefinition] = [], failures: [String] = []
        let preferred = conflicts.count == 1 ? conflictFileName.map { ThemeImport.humanize(($0 as NSString).deletingPathExtension) } : nil
        for theme in conflicts {
            do {
                if update {
                    // Updating a theme that belongs to a collection keeps it in that collection.
                    var t = theme
                    if let existing = themes.customThemes.first(where: { $0.id == theme.id })?.collection { t.collection = existing }
                    resolved.append(try themes.update(t))
                } else {
                    resolved.append(try themes.install(try ThemeImport.versionedCopy(theme, preferredName: preferred, installed: themes.customThemes)))
                }
            } catch {
                failures.append("\(theme.label): \((error as? LocalizedError)?.errorDescription ?? "failed")")
            }
        }
        if !resolved.isEmpty { onImportedMany?(resolved, update) }
        self.conflicts = nil
        if !failures.isEmpty {
            error = ([error].compactMap { $0 } + failures).joined(separator: "; ")
        } else if error == nil {
            return dismiss()
        }
        apply()
    }
}

// MARK: Pieces

/// A column of views, each `gap` below the one before; heights come from each view's own measure.
final class ThemeImportColumn: DSView {
    var rows: [(view: NSView, gap: CGFloat)] = [] {
        didSet {
            for (v, _) in oldValue where !rows.contains(where: { $0.view === v }) { v.removeFromSuperview() }
            for (v, _) in rows where v.superview !== self { addSubview(v) }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    static func height(_ v: NSView, _ width: CGFloat) -> CGFloat {
        if let t = v as? TextBlockView { return t.height(forWidth: width) }
        if let t = v as? TextareaView { return t.height(forWidth: width) }
        if let g = v as? ThemeImportGrid { return g.height(forWidth: width) }
        if let a = v as? AlertView { v.setFrameSize(NSSize(width: width, height: v.frame.height)); return a.intrinsicContentSize.height }
        let h = v.intrinsicContentSize.height
        return h > 0 ? h : 20
    }

    override var intrinsicContentSize: NSSize {
        let w = bounds.width > 0 ? bounds.width : 720
        return NSSize(width: NSView.noIntrinsicMetric, height: rows.reduce(0) { $0 + $1.gap + Self.height($1.view, w) })
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for (v, gap) in rows {
            y += gap
            let h = Self.height(v, bounds.width)
            let w = v is ButtonView ? min(bounds.width, v.intrinsicContentSize.width) : bounds.width
            v.frame = CGRect(x: 0, y: y, width: w, height: h)
            y += h
        }
    }
}

/// A row of buttons with 6px gaps (`gap-1.5`), from the start or, with `trailing`, from the end; an optional view at
/// the far end.
final class ThemeImportRow: DSView {
    var items: [NSView] = [] { didSet { swap(oldValue, items) } }
    var trailingView: NSView? { didSet { swap([oldValue].compactMap { $0 }, [trailingView].compactMap { $0 }) } }
    private let trailing: Bool
    init(trailing: Bool = false) { self.trailing = trailing; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private func swap(_ old: [NSView], _ new: [NSView]) {
        old.forEach { $0.removeFromSuperview() }
        new.forEach { addSubview($0) }
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: (items + [trailingView].compactMap { $0 }).map(\.intrinsicContentSize.height).max() ?? 0)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let gap: CGFloat = trailing ? 8 : 6
        var x: CGFloat = 0
        let sizes = items.map(\.intrinsicContentSize)
        if trailing { x = bounds.width - sizes.reduce(0) { $0 + $1.width } - gap * CGFloat(max(0, sizes.count - 1)) }
        for (v, s) in zip(items, sizes) {
            v.frame = CGRect(x: x, y: (h - s.height) / 2, width: s.width, height: s.height)
            x += s.width + gap
        }
        if let t = trailingView {
            let s = NSSize(width: t.frame.width > 0 ? t.frame.width : t.intrinsicContentSize.width, height: 28)
            t.frame = CGRect(x: bounds.width - s.width, y: (h - s.height) / 2, width: s.width, height: s.height)
        }
    }
}

/// The dashed file box: `rounded-xl border border-dashed px-3 py-3`, tinted while a file hovers over it.
/// A `border-dashed` box: CSS draws 3px dashes with 3px gaps for a 1px border.
class ThemeImportDashedBox: DSView {
    private let shape = CAShapeLayer()
    var radius: CGFloat = 12
    var fill: NSColor? { didSet { needsDisplay = true } }
    var stroke: NSColor = Themed.color(\.border) { didSet { needsDisplay = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        shape.lineWidth = 1
        shape.lineDashPattern = [3, 3]
        shape.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
        layer?.addSublayer(shape)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        shape.frame = bounds
        shape.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5, cornerHeight: radius - 0.5, transform: nil)
    }
    override func updateLayer() {
        super.updateLayer()
        shape.fillColor = fill?.cgColor(in: self) ?? .clear
        shape.strokeColor = stroke.cgColor(in: self)
    }
}

final class ThemeImportDropZone: ThemeImportDashedBox {
    let choose = ButtonView("Choose files", variant: .outline, size: .sm)
    var onDrop: (([URL]) -> Void)?
    var fileText = "" { didSet { detail.text = fileText } }
    private let title = LabelView("Theme file", font: DSFont.ui(14, weight: .medium))
    private let detail = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var targeted = false { didSet { restyleBox() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        detail.truncates = true
        choose.icon = .download
        [title, detail, choose].forEach(addSubview)
        registerForDraggedTypes([.fileURL])
        restyleBox()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func restyleBox() {
        fill = targeted ? Themed.color(\.accent, 0.2) : Themed.color(\.muted, 0.2)
        stroke = targeted ? Themed.color(\.ring) : Themed.color(\.border, 0.8)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 64) }

    override func layout() {
        super.layout()
        let b = choose.intrinsicContentSize
        choose.frame = CGRect(x: bounds.width - 12 - b.width, y: (bounds.height - b.height) / 2, width: b.width, height: b.height)
        let w = max(0, choose.frame.minX - 24)
        title.frame = CGRect(x: 12, y: 12, width: w, height: 20)
        detail.frame = CGRect(x: 12, y: 32, width: w, height: 16)
    }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !urls(sender).isEmpty else { return [] }
        targeted = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        targeted = false
        let list = urls(sender)
        guard !list.isEmpty else { return false }
        onDrop?(list)
        return true
    }
}

/// "Already installed" with the conflicting names: `rounded-xl border border-border/70 bg-muted/20 p-3`.
final class ThemeImportConflictBox: BoxView {
    var names = "" { didSet { detail.text = names; invalidateIntrinsicContentSize() } }
    private let title = LabelView("Already installed", font: DSFont.ui(14, weight: .medium))
    private let detail = TextBlockView("", font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        var s = BoxStyle()
        s.fill = Themed.color(\.muted, 0.2); s.border = Themed.color(\.border, 0.7); s.radius = 12
        boxStyle = s
        [title, detail].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let w = (bounds.width > 0 ? bounds.width : 720) - 24
        return NSSize(width: NSView.noIntrinsicMetric, height: 12 + 20 + 4 + detail.height(forWidth: w) + 12)
    }
    override func layout() {
        super.layout()
        let w = bounds.width - 24
        title.frame = CGRect(x: 12, y: 12, width: w, height: 20)
        detail.frame = CGRect(x: 12, y: 36, width: w, height: detail.height(forWidth: w))
    }
}

/// Search results, two to a row (`grid gap-2 sm:grid-cols-2`).
final class ThemeImportGrid: DSView {
    var results: [OpenVsxThemes.Extension] = [] { didSet { rebuild() } }
    var installed: Set<String> = []
    var installingId: String?
    var onInstall: ((OpenVsxThemes.Extension) -> Void)?
    private var cards: [ThemeImportCard] = []
    private let empty = ThemeImportEmpty()

    private func rebuild() {
        cards.forEach { $0.removeFromSuperview() }
        empty.removeFromSuperview()
        cards = results.map { ext in
            let card = ThemeImportCard(ext, installed: installed.contains(ext.collectionId), installing: installingId == ext.id,
                                       busy: installingId != nil)
            card.install.action = { [weak self] in self?.onInstall?(ext) }
            addSubview(card)
            return card
        }
        if results.isEmpty { addSubview(empty) }
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        results.isEmpty ? 160 : CGFloat((results.count + 1) / 2) * (ThemeImportCard.height + 8) - 8
    }

    override func layout() {
        super.layout()
        empty.frame = bounds
        let w = (bounds.width - 8) / 2
        for (i, card) in cards.enumerated() {
            card.frame = CGRect(x: CGFloat(i % 2) * (w + 8), y: CGFloat(i / 2) * (ThemeImportCard.height + 8), width: w, height: ThemeImportCard.height)
        }
    }
}

final class ThemeImportEmpty: ThemeImportDashedBox {
    private let title = LabelView("No supported open-source themes found", font: DSFont.ui(14, weight: .medium))
    private let detail = LabelView("Try a broader search.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        radius = 16
        [title, detail].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let t = title.intrinsicContentSize, d = detail.intrinsicContentSize
        let top = (bounds.height - 20 - 4 - 16) / 2
        title.frame = CGRect(x: (bounds.width - t.width) / 2, y: top, width: t.width, height: 20)
        detail.frame = CGRect(x: (bounds.width - d.width) / 2, y: top + 24, width: d.width, height: 16)
    }
}

/// One extension: icon, name, publisher and downloads, two lines of description, a source link and Install or Update.
final class ThemeImportCard: BoxView {
    static let height: CGFloat = 12 + 40 + 12 + 32 + 12 + 24 + 12
    let install: ButtonView
    private let icon = IconView(name: .palette, size: 16, strokeColor: Themed.color(\.mutedForeground))
    private let iconBox = BoxView()
    private let name: LabelView
    private let meta: LabelView
    private let detail: TextBlockView
    private var source: ButtonView?
    private var iconTask: Task<Void, Never>?

    init(_ ext: OpenVsxThemes.Extension, installed: Bool, installing: Bool, busy: Bool) {
        name = LabelView(ext.name, font: DSFont.ui(14, weight: .medium))
        let count = ext.downloadCount.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        meta = LabelView("\(ext.publisher) · \(count) download\(ext.downloadCount == 1 ? "" : "s")", font: DSFont.ui(12),
                         color: Themed.color(\.mutedForeground))
        detail = TextBlockView(ext.description.isEmpty ? "A community color theme for your editor." : ext.description,
                               font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
        let action = installed ? "Update" : "Install"
        install = ButtonView(installing ? (installed ? "Updating..." : "Installing...") : action, variant: .outline, size: .xs)
        super.init(frame: .zero)
        var s = BoxStyle()
        s.fill = Themed.color(\.card, 0.6); s.border = Themed.color(\.border, 0.7); s.radius = 12
        boxStyle = s
        name.truncates = true
        meta.truncates = true
        detail.maxLines = 2
        install.icon = installing ? nil : installed ? .refreshCw : .packagePlus
        install.isEnabled = !busy
        install.setAccessibilityLabel("\(installing ? (installed ? "Updating" : "Installing") : action) \(ext.name)")
        var b = BoxStyle()
        b.fill = Themed.color(\.muted); b.radius = 8
        iconBox.boxStyle = b
        iconBox.layer?.masksToBounds = true
        iconBox.layer?.cornerRadius = 8
        iconBox.addSubview(icon)
        [iconBox, name, meta, detail, install].forEach(addSubview)
        if let url = ext.sourceURL {
            let b = ButtonView(nil, icon: .externalLink, variant: .ghostMuted, size: .iconMicro)
            b.setAccessibilityLabel("View source for \(ext.name)")
            b.action = { NSWorkspace.shared.open(url) }
            addSubview(b)
            source = b
        }
        if let iconURL = ext.iconURL { loadIcon(iconURL) }
    }
    required init?(coder: NSCoder) { fatalError() }
    isolated deinit { iconTask?.cancel() }

    /// The extension's icon from open-vsx.org, at most 256 KB; a failure keeps the palette glyph.
    private func loadIcon(_ url: URL) {
        iconTask = Task { @MainActor [weak self] in
            guard let reply = try? await OpenVsxThemes.liveFetch(url, false, 256 * 1024, "icon"), (200..<300).contains(reply.status),
                  let image = NSImage(data: reply.body), let self else { return }
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.frame = self.iconBox.bounds
            view.autoresizingMask = [.width, .height]
            self.icon.removeFromSuperview()
            self.iconBox.addSubview(view)
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        iconBox.frame = CGRect(x: 12, y: 12, width: 40, height: 40)
        icon.frame = CGRect(x: 12, y: 12, width: 16, height: 16)
        name.frame = CGRect(x: 64, y: 14, width: w - 76, height: 20)
        meta.frame = CGRect(x: 64, y: 34, width: w - 76, height: 16)
        detail.frame = CGRect(x: 12, y: 64, width: w - 24, height: 32)
        let s = install.intrinsicContentSize
        install.frame = CGRect(x: w - 12 - s.width, y: 108, width: s.width, height: 24)
        source?.frame = CGRect(x: 12, y: 110, width: 20, height: 20)
    }
}
