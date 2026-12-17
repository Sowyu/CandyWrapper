import AppKit
import DesignSystem

/// An archive's listing (BinaryViewer.tsx at 6347): a header with the parent-folder button, the folder and the entry
/// count, then Name, Size and Modified rows. A folder row opens the folder; a file row opens the entry as text or an
/// image, which Back leaves. The download and parsing run off the main thread, within T3's limits.
final class ArchiveFileView: DSView {
    struct Row: Equatable {
        var name: String
        var path: String
        var entryPath: String
        var directory: Bool
        var size: Int
        var modified: Date?
        var link: String?
    }

    /// What the listing reads entries from: an archive held in memory, or a disk image read by range.
    private enum Source: Sendable {
        case archive(Archive), disk(DiskImage.Listing)
        var entries: [Archive.Entry] {
            switch self { case .archive(let archive): archive.entries; case .disk(let listing): listing.entries }
        }
        func read(_ path: String) async -> Result<Data, FailureMessage> {
            switch self {
            case .archive(let archive):
                do throws(Archive.Failure) { return .success(try archive.entry(path)) } catch { return .failure(.init(error.message)) }
            case .disk(let listing):
                do throws(DiskImage.Failure) { return .success(try await listing.readFile(path, limit: Archive.entryMaxBytes)) }
                catch { return .failure(.init(error.message)) }
            }
        }
    }
    struct FailureMessage: Error { let text: String; init(_ text: String) { self.text = text } }

    private let back = ButtonView(nil, icon: .chevronLeft, variant: .ghost, size: .iconXs)
    private let heading = LabelView("Archive contents", font: DSFont.ui(12))
    private let count = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let headerLine = CALayer()
    private let scroll = NSScrollView()
    private let rows = ArchiveRowsView()
    private let tableHeader = ArchiveHeaderView()
    private let empty = LabelView("This folder is empty.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var source: Source?
    /// A disk image's volume name, which heads its top folder.
    private var volume: String?
    private var folder = ""
    private var selected: String?
    private var entryView: NSView?
    private var notice: LabelView?
    private var body: NSView?
    private var tasks: [Task<Void, Never>] = []
    private var entryTask: Task<Void, Never>?
    private let name: String

    init(url: URL, name: String) {
        self.name = name
        super.init(frame: .zero)
        heading.lineHeight = 16
        count.lineHeight = 16
        empty.lineHeight = 16
        headerLine.actions = ["frame": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(headerLine)
        back.setTooltip("Parent folder")
        back.setAccessibilityLabel("Parent folder")
        back.isEnabled = false
        back.action = { [weak self] in self?.goBack() }
        rows.onOpen = { [weak self] row in self?.open(row) }
        scroll.documentView = rows
        scroll.useT3Scrollbars(.overlay)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        empty.isHidden = true
        [tableHeader, scroll, back, heading, count, empty].forEach(addSubview)
        [scroll, tableHeader, back, heading, count].forEach { $0.isHidden = true }
        headerLine.isHidden = true
        load(url, allowLarge: false)
    }

    private func load(_ url: URL, allowLarge: Bool) {
        let name = name
        show(Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20)))
        enum Outcome: Sendable { case opened(Source, Int), fetch(FetchFailure), failed(String) }
        let limit = allowLarge ? Int.max : Archive.maxBytes
        let work: Task<Outcome, Never>
        let timeout: Task<Void, Never>?
        if DiskImage.handles(name) {
            // BinaryViewer.tsx streams a disk image by range, so only its metadata downloads.
            work = Task.detached(priority: .userInitiated) { () -> Outcome in
                do throws(DiskImage.Failure) {
                    let bytes = try await DiskImage.HTTP.open(url, fullDownloadLimit: limit)
                    return .opened(.disk(try await DiskImage.list(bytes)), bytes.size)
                } catch {
                    if case .documentTooLarge(let size) = error { return .fetch(.tooLarge(sizeBytes: size)) }
                    return .failed(error.message)
                }
            }
            // T3 gives a disk image 30 seconds, since range reads of a slow image can run on.
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                work.cancel()
                self.show(FileFailureView(message: "This file took too long to preview. Close it and try again.", attemptedPath: nil, cwd: nil))
            }
            tasks.append(timeout!)
        } else {
            timeout = nil
            work = Task.detached(priority: .userInitiated) { () -> Outcome in
                switch await Self.fetch(url, limit: limit) {
                case .failure(let failure): return .fetch(failure)
                case .success(let data):
                    do throws(Archive.Failure) { return .opened(.archive(try Archive.open(data, name: name, allowLarge: allowLarge)), data.count) }
                    catch { return .failed(error.message) }
                }
            }
        }
        tasks.append(Task { [weak self] in
            // Leaving the file cancels this task, and the read with it (6360 #12b85feed0).
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, !work.isCancelled, let self else { return }
            timeout?.cancel()
            switch result {
            case .opened(let source, let size):
                self.source = source
                if case .disk(let listing) = source { self.volume = listing.volume.isEmpty ? nil : listing.volume }
                let entries = source.entries.count
                self.count.text = "\(entries.formatted()) \(entries == 1 ? "entry" : "entries") · \(ComposerFileRow.formatSize(size))"
                [self.scroll, self.tableHeader, self.back, self.heading, self.count].forEach { $0.isHidden = false }
                self.headerLine.isHidden = false
                self.show(nil)
                self.showFolder()
            case .fetch(let failure):
                self.show(Self.fetchFailure(failure, tooLarge: Archive.Failure.tooLarge.message) { [weak self] in self?.load(url, allowLarge: true) })
            case .failed(let message):
                self.show(FileFailureView(message: message, attemptedPath: nil, cwd: nil))
            }
        })
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        tasks.forEach { $0.cancel() }
        entryTask?.cancel()
    }

    /// The file's bytes, or nil when it can't be read or passes `limit`.
    nonisolated static func download(_ url: URL, limit: Int) async -> Data? { try? await fetch(url, limit: limit).get() }

    enum FetchFailure: Error { case unreadable, tooLarge(sizeBytes: Int?) }

    /// The file's bytes, or why not: the server's size when it passes `limit`, which Load anyway lifts.
    nonisolated static func fetch(_ url: URL, limit: Int) async -> Result<Data, FetchFailure> {
        guard let (bytes, response) = try? await URLSession.shared.bytes(from: url),
              ((response as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 else { return .failure(.unreadable) }
        let expected = response.expectedContentLength
        let size = expected > 0 && expected <= Int64(Int.max) ? Int(expected) : nil
        guard expected <= Int64(limit) else { return .failure(.tooLarge(sizeBytes: size)) }
        var data = Data()
        // Load anyway has no limit, and a size a server only claims must not reserve memory for it.
        if let size { data.reserveCapacity(min(size, Archive.maxBytes)) }
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { return .failure(.tooLarge(sizeBytes: size)) }
            }
        } catch { return .failure(.unreadable) }
        return .success(data)
    }

    /// The failure view for `fetch`: past the limit it offers Load anyway (6360 BinaryViewer.tsx, #49470).
    static func fetchFailure(_ failure: FetchFailure, tooLarge: String, loadAnyway: @escaping @MainActor () -> Void) -> FileFailureView {
        switch failure {
        case .unreadable: FileFailureView(message: "Could not read this file.", attemptedPath: nil, cwd: nil)
        case .tooLarge(let size): FileFailureView(message: tooLarge, attemptedPath: nil, cwd: nil, loadAnyway: (size, loadAnyway))
        }
    }

    /// The rows of `folder`: its files, and its subfolders with the size of everything under them.
    static func rows(_ entries: [Archive.Entry], folder: String) -> [Row] {
        var byKey: [String: Row] = [:]
        for item in entries {
            let name = item.path
            guard name.hasPrefix(folder) else { continue }
            let rest = name.dropFirst(folder.count)
            guard !rest.isEmpty else { continue }
            let slash = rest.firstIndex(of: "/")
            let directory = slash != nil || item.directory
            let path = slash.map { folder + rest[..<$0] } ?? name
            let key = (directory ? "d:" : "f:") + path
            if directory, var previous = byKey[key] {
                previous.size += item.size
                if slash == nil { previous.modified = item.modified }
                byKey[key] = previous
            } else {
                byKey[key] = Row(name: String(path.dropFirst(folder.count)), path: path, entryPath: item.path, directory: directory,
                                 size: item.size, modified: slash == nil ? item.modified : nil, link: directory ? nil : item.link)
            }
        }
        // `compareArchiveRows`: folders first, then names in numeric, case-insensitive order.
        return byKey.values.sorted { a, b in
            if a.directory != b.directory { return a.directory }
            return a.path.compare(b.path, options: [.numeric, .caseInsensitive]) == .orderedAscending
        }
    }

    private func showFolder() {
        guard let source else { return }
        let list = Self.rows(source.entries, folder: folder)
        rows.rows = list
        empty.isHidden = !list.isEmpty
        heading.text = folder.isEmpty ? volume ?? "Archive contents" : folder
        back.isEnabled = !folder.isEmpty
        back.setTooltip("Parent folder")
        back.setAccessibilityLabel("Parent folder")
        scroll.isHidden = false; tableHeader.isHidden = false
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
    }

    private func open(_ row: Row) {
        if row.directory {
            folder = row.path + "/"
            showFolder()
            return
        }
        guard let source else { return }
        selected = row.path
        heading.text = row.path
        back.isEnabled = true
        back.setTooltip("Back to archive")
        back.setAccessibilityLabel("Back to archive")
        scroll.isHidden = true; tableHeader.isHidden = true
        empty.isHidden = true
        let spinner = Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20))
        show(spinner)
        let path = row.entryPath
        entryTask?.cancel()
        entryTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { await source.read(path) }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.selected == row.path else { return }
            switch result {
            case .success(let data): self.show(self.entryView(path: row.path, data: data))
            case .failure(let failure): self.show(FileFailureView(message: failure.text, attemptedPath: nil, cwd: nil))
            }
        }
    }

    /// `ArchiveFile`: an image, or UTF-8 text up to 1 MB in the read-only source view.
    private func entryView(path: String, data: Data) -> NSView {
        let kind = FilePreviewKind.of(path)
        if kind == .image, let image = NSImage(data: data), image.isValid {
            let view = NSImageView()
            view.image = image
            view.imageScaling = .scaleProportionallyDown
            view.setAccessibilityLabel(path)
            return Centered(view, size: nil, padding: 16)
        }
        guard ![.image, .video, .audio, .pdf].contains(kind), let (text, truncated) = Self.text(data) else {
            return FileFailureView(message: "Only UTF-8 text and images can be opened inside an archive.", attemptedPath: nil, cwd: nil)
        }
        let code = CodeFileView()
        code.setText(text, path: path)
        code.isEditable = false
        guard truncated else { return code }
        let box = DSView()
        let notice = LabelView("Preview limited to the first 1 MB.", font: DSFont.ui(11), color: Themed.color(\.warningForeground))
        notice.lineHeight = 15
        notice.wantsLayer = true
        notice.layer?.backgroundColor = Themed.color(\.warningSurface).cgColor(in: box)
        box.addSubview(notice)
        box.addSubview(code)
        self.notice = notice
        return box
    }

    /// The first 1 MB as text, or nil for binary data or bytes that are no text encoding T3 reads
    /// (`decodeFilePreviewText`).
    static func text(_ data: Data) -> (String, truncated: Bool)? {
        guard case .success(let decoded) = FilePreviewText.decode(data) else { return nil }
        return (decoded.text, decoded.truncated)
    }

    private func goBack() {
        if selected != nil {
            // Back stops a disk image read still running for the entry (BinaryViewer.tsx `cancel-entry`).
            entryTask?.cancel()
            selected = nil
            notice = nil
            show(nil)
            showFolder()
        } else if !folder.isEmpty {
            var parts = folder.split(separator: "/")
            parts.removeLast()
            folder = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
            showFolder()
        }
    }

    private func show(_ view: NSView?) {
        body?.removeFromSuperview()
        body = view
        if let view { addSubview(view) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let listed = source != nil
        let top: CGFloat = listed ? 40 : 0
        if listed {
            back.frame = NSRect(x: 8, y: 8, width: 24, height: 24)
            let countWidth = ceil(count.textWidth)
            count.frame = NSRect(x: w - 12 - countWidth, y: 12, width: countWidth, height: 16)
            heading.frame = NSRect(x: 40, y: 12, width: max(0, w - 40 - countWidth - 20), height: 16)
            headerLine.frame = CGRect(x: 0, y: 39, width: w, height: 1)
        }
        let rest = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
        tableHeader.frame = NSRect(x: 0, y: top, width: w, height: 32)
        scroll.frame = NSRect(x: 0, y: top + 32, width: w, height: max(0, rest.height - 32))
        rows.frame = NSRect(x: 0, y: 0, width: w, height: max(scroll.frame.height, rows.contentHeight))
        empty.frame = NSRect(x: 24, y: top + 32 + 24, width: max(0, w - 48), height: 16)
        if let body {
            if let notice, body.subviews.count == 2, let code = body.subviews.last {
                body.frame = rest
                notice.frame = NSRect(x: 0, y: 0, width: w, height: 28)
                code.frame = NSRect(x: 0, y: 28, width: w, height: max(0, rest.height - 28))
            } else {
                body.frame = rest
            }
        }
    }

    override func updateLayer() {
        super.updateLayer()
        headerLine.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
        notice?.layer?.backgroundColor = Themed.color(\.warningSurface).cgColor(in: self)
    }
}


/// The table rows (`px-3 py-2 text-xs`, `border-b border-border/60`, `hover:bg-muted/40`), text drawn for what shows.
// ponytail: one IconView per row, at most 2,048 (ARCHIVE_MAX_ENTRIES); draw the two glyphs instead if big folders cost too much.
final class ArchiveRowsView: NSView {
    var rows: [ArchiveFileView.Row] = [] {
        didSet {
            hovered = nil
            icons.forEach { $0.removeFromSuperview() }
            icons = rows.map { IconView(name: $0.directory ? .folder : .file, size: 16, strokeColor: Themed.color(\.mutedForeground)) }
            icons.forEach(addSubview)
            needsDisplay = true
            needsLayout = true
        }
    }
    var onOpen: ((ArchiveFileView.Row) -> Void)?
    private var icons: [IconView] = []
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    static let rowHeight: CGFloat = 33
    var contentHeight: CGFloat { CGFloat(rows.count) * Self.rowHeight }
    override var isFlipped: Bool { true }

    static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("yMd")
        return f
    }()

    override func layout() {
        super.layout()
        for (i, icon) in icons.enumerated() { icon.frame = NSRect(x: 12, y: CGFloat(i) * Self.rowHeight + 8, width: 16, height: 16) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { hovered = row(at: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if let i = row(at: event) { onOpen?(rows[i]) }
    }
    private func row(at event: NSEvent) -> Int? {
        let i = Int(convert(event.locationInWindow, from: nil).y / Self.rowHeight)
        return rows.indices.contains(i) ? i : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let h = Self.rowHeight, w = bounds.width
        let font = DSFont.ui(12)
        let muted = Themed.color(\.mutedForeground), fg = Themed.color(\.foreground)
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        let clip = NSMutableParagraphStyle()
        clip.lineBreakMode = .byTruncatingTail
        let modifiedX = w - 112, sizeX = modifiedX - 80
        let first = max(0, Int(dirtyRect.minY / h)), last = min(rows.count - 1, Int(dirtyRect.maxY / h))
        guard first <= last else { return }
        for i in first...last {
            let y = CGFloat(i) * h
            let item = rows[i]
            if hovered == i {
                Themed.color(\.muted, 0.4).setFill()
                NSRect(x: 0, y: y, width: w, height: h - 1).fill(using: .sourceOver)
            }
            Themed.color(\.border, 0.6).setFill()
            NSRect(x: 0, y: y + h - 1, width: w, height: 1).fill(using: .sourceOver)
            // T3's name cell is `max-w-0 truncate`: in a narrow panel it shrinks to nothing rather than run into Size.
            let space = sizeX - 48
            if space >= 8 {
                let nameAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: hovered == i ? Themed.color(\.primary) : fg, .paragraphStyle: clip]
                var nameWidth = space
                if let link = item.link {
                    // The link span is `shrink-[4]` beside the name: past the cell width, it gives up four times as much.
                    let linkText = "→ \(link)" as NSString
                    let linkAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: muted, .paragraphStyle: clip]
                    let wantName = ceil((item.name as NSString).size(withAttributes: nameAttributes).width)
                    let wantLink = ceil(linkText.size(withAttributes: linkAttributes).width)
                    let overflow = max(0, wantName + 8 + wantLink - space)
                    let weight = max(1, wantName + 4 * wantLink)
                    nameWidth = max(0, wantName - overflow * wantName / weight)
                    let linkWidth = max(0, wantLink - overflow * 4 * wantLink / weight)
                    if linkWidth >= 8 {
                        linkText.draw(with: NSRect(x: 36 + nameWidth + 8, y: y + 8, width: linkWidth, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: linkAttributes)
                    }
                }
                (item.name as NSString).draw(with: NSRect(x: 36, y: y + 8, width: nameWidth, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                             attributes: nameAttributes)
            }
            (ComposerFileRow.formatSize(item.size) as NSString).draw(with: NSRect(x: sizeX, y: y + 8, width: 80 - 12, height: 16), options: .usesLineFragmentOrigin,
                                                                     attributes: [.font: font, .foregroundColor: muted, .paragraphStyle: right])
            let date = item.modified.map(Self.dateFormat.string(from:)) ?? "-"
            (date as NSString).draw(with: NSRect(x: modifiedX, y: y + 8, width: 112 - 12, height: 16), options: .usesLineFragmentOrigin,
                                    attributes: [.font: font, .foregroundColor: muted, .paragraphStyle: right])
        }
    }
}

/// The `sticky top-0` header: Name, Size and Modified in muted text.
final class ArchiveHeaderView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, font = DSFont.ui(12), muted = Themed.color(\.mutedForeground)
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        let modifiedX = w - 112, sizeX = modifiedX - 80
        for (title, rect, style) in [("Name", NSRect(x: 12, y: 8, width: 200, height: 16), NSParagraphStyle.default),
                                     ("Size", NSRect(x: sizeX, y: 8, width: 80 - 12, height: 16), right),
                                     ("Modified", NSRect(x: modifiedX, y: 8, width: 112 - 12, height: 16), right)] {
            (title as NSString).draw(with: rect, options: .usesLineFragmentOrigin, attributes: [.font: font, .foregroundColor: muted, .paragraphStyle: style])
        }
    }
}
