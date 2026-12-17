import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The pull request's Guide tab (6360 PullRequestGuideTab.tsx, guide/GuideTour.tsx, GuideRail.tsx, GuideStop.tsx):
/// a written guide's tour, one stop at a time, or the state of the run that writes it. Nothing here talks to a server.
// ponytail: excerpts take no review comments and expand no context, and questions don't hand off to an agent.
// Port GuideExcerpt's commenting and the ask handoff if users review from the guide.
public final class PullRequestGuideView: DSView {
    /// The last `pullRequests.reviewGuide` answer, nil before the first one.
    public var result: PullRequestReviewGuideResult? { didSet { if result != oldValue { rebuild(); reportTourShown() } } }
    /// A loaded tour came on screen (`onTourShown`, PullRequestGuideTab.tsx:86-91 at 6360). The Pull requests page maximizes.
    public var onTourShown: (() -> Void)?
    private var tourShown = false
    private func reportTourShown() {
        let shown = active && guide != nil
        defer { tourShown = shown }
        if shown, !tourShown { onTourShown?() }
    }
    /// A failed read's message; the last good answer stays.
    public var readError: String? { didSet { if readError != oldValue { rebuild() } } }
    /// `generateReviewGuide.permissionAtom`.
    public var canWrite = false { didSet { if canWrite != oldValue { rebuild() } } }
    /// The write was asked for and the server hasn't answered yet.
    public var starting = false { didSet { if starting != oldValue { rebuild() } } }
    /// The pull request's loaded diff, from the Code tab; excerpts and file rows read it.
    public var diff = UnifiedDiff("") { didSet { diffGeneration += 1; if guide != nil { rebuildStop() } } }
    public var diffLoading = false { didSet { if diffLoading != oldValue, guide != nil { rebuildStop() } } }
    /// The tab is on screen: J and K step only then. T3 listens on the whole document, so the keys work wherever the
    /// focus is in this window; the monitor lives only while the tab shows.
    public var active = false {
        didSet {
            guard active != oldValue else { return }
            reportTourShown()
            if active {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, event.window === self.window else { return event }
                    return MainActor.assumeIsolated { self.handleTourKey(event) } ? nil : event
                }
            } else if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil
            }
        }
    }
    private var keyMonitor: Any?
    public var onWrite: (() -> Void)?
    public var onOpenFile: ((String) -> Void)?
    /// Finish review: the review composer. Nil when the reader can give no verdict.
    public var onFinish: (() -> Void)? { didSet { if (oldValue == nil) != (onFinish == nil) { rebuildStop() } } }

    var guide: PullRequestReviewGuide? { result?.guide }
    var running: Bool { starting || (readError == nil && result?.running == true) }
    private var diffGeneration = 0

    /// Tour progress per guide (`guideRunStore` progress by run key and head), kept for the session.
    struct Progress { var position = 0; var seen = Set<Int>() }
    static var progress: [String: Progress] = [:]
    /// The pull request and head the progress belongs to; set with the reference.
    public var progressKey = "" { didSet { if progressKey != oldValue { rebuildStop() } } }
    private var key: String { "\(progressKey)|\(guide?.headSha ?? "")" }
    private var tour: Progress {
        get { Self.progress[key] ?? Progress() }
        set { Self.progress[key] = newValue }
    }
    var position: Int { max(min(tour.position, (guide?.stops.count ?? 1) - 1), 0) }

    let stack = StackScrollView()
    private let rail = GuideRailView()
    private let empty = StackDocument()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.document.insets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.document.spacing = 20
        stack.document.maxWidth = 960 // `max-w-[60rem]` keeps prose readable on a wide page
        empty.spacing = 8
        rail.onSelect = { [weak self] in self?.go(to: $0) }
        [rail, stack, empty].forEach(addSubview)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Stepping

    /// `goTo`: the stop before is marked read when moving forward, and the new stop starts at the top.
    func go(to next: Int) {
        let current = position
        var t = tour
        t.position = next
        if next > current { t.seen.insert(current) }
        tour = t
        rebuildStop()
        stack.scroll(toTop: 0)
    }

    func step(_ delta: Int) { go(to: PullRequestGuideLogic.step(position, delta, stopCount: guide?.stops.count ?? 0)) }

    /// J and K step the tour while the tab shows, unless a text field, a menu or a dialog has the keys (GuideTour.tsx,
    /// #43939). The keys reach the guide in any window it is in, a popped-out thread's included (#57321).
    @discardableResult public func handleTourKey(_ event: NSEvent) -> Bool {
        guard active, guide != nil, window?.isKeyWindow == true, event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let key = event.charactersIgnoringModifiers?.lowercased(), key == "j" || key == "k" else { return false }
        if let responder = window?.firstResponder as? NSTextView, responder.isEditable { return false }
        if PopupHost.hasOpenLayer(in: window) || window?.attachedSheet != nil { return false }
        step(key == "j" ? 1 : -1)
        return true
    }
    public override func keyDown(with event: NSEvent) { if !handleTourKey(event) { super.keyDown(with: event) } }

    // MARK: Building

    private func rebuild() {
        let showsTour = guide != nil
        empty.isHidden = showsTour
        stack.isHidden = !showsTour
        rail.isHidden = !showsTour
        if showsTour { rebuildStop() } else { rebuildEmpty() }
        needsLayout = true
    }

    private func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, muted: Bool = false, center: Bool = false) -> GuideTextItem {
        let item = GuideTextItem(string, font: DSFont.ui(size, weight: weight), color: muted ? Themed.color(\.mutedForeground) : Themed.color(\.foreground))
        item.block.alignment = center ? .center : .left
        return item
    }

    private func writeButton(_ label: String, size: ButtonView.Size) -> GuideControlItem? {
        guard canWrite else { return nil }
        let button = ButtonView(running ? "Reading the change..." : label, icon: running ? nil : .fileText, variant: .outline, size: size)
        button.isEnabled = !running
        button.action = { [weak self] in self?.onWrite?() }
        return GuideControlItem(button, center: true)
    }

    /// No guide yet: loading, writing, failed or never asked for.
    private func rebuildEmpty() {
        if result == nil, readError == nil {
            empty.items = [GuideControlItem(SpinnerView(), center: true)]
            return
        }
        let failure = result?.failure
        let title = running ? "Writing a review guide" : failure == nil ? "No review guide yet" : "Could not write a review guide"
        let body = running
            ? readError ?? "An agent is reading the change. A large one takes a few minutes. You can leave; you will be told when it is ready."
            : failure == nil
                ? readError ?? "A guide is a tour of the change: stops through the code in reading order, with the calls only a maintainer can make."
                : "Check the review guide model in Settings → Source control & issues."
        var items: [StackItem] = [text(title, size: 14, weight: .medium, center: true), text(body, size: 12, muted: true, center: true)]
        if let button = writeButton(failure == nil ? "Write guide" : "Try again", size: .sm) { items.append(button) }
        if let failure, !running { items.append(text(failure, size: 12, muted: true, center: true)) }
        empty.items = items
    }

    private func rebuildStop() {
        guard let guide else { return }
        let stops = Array(guide.stops.prefix(PullRequestGuideLogic.cap))
        rail.set(stops: stops, position: position, seen: tour.seen)
        var items: [StackItem] = []
        if let banner { items.append(banner) }
        guard stops.indices.contains(position) else {
            items.append(text("This change has no files to tour.", size: 14, muted: true))
            stack.document.items = items
            return
        }
        let stop = stops[position]
        let header = GuideHeaderItem(index: position, count: stops.count)
        header.onStep = { [weak self] in self?.step($0) }
        items.append(header)
        items.append(text(stop.title, size: 18, weight: RedesignTokens.Weight.chrome(.semibold, dark: effectiveAppearance.isDark)))
        if !stop.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let summary = MarkdownItem()
            summary.view.setMarkdown(String(stop.summary.prefix(20_000)))
            items.append(summary)
        }
        if let attention = stop.attention {
            let alert = AlertView(PullRequestGuideLogic.attentionLabel(attention.kind), message: attention.note, icon: .eye)
            alert.controlAlignment = .firstLine
            items.append(GuideAlertItem(alert))
        }
        let notes = PullRequestGuideLogic.letteredNotes(stop)
        for (i, excerpt) in stop.excerpts.prefix(PullRequestGuideLogic.cap).enumerated() {
            let item = GuideExcerptItem(excerpt: excerpt, diff: diff, loading: diffLoading, markers: notes.byExcerpt[i])
            item.onOpenFile = { [weak self] in self?.onOpenFile?($0) }
            items.append(item)
        }
        if !notes.lettered.isEmpty {
            items.append(text("Notes on this stop" + "  ·  " + (notes.lettered.count == 1 ? "1 note" : "\(notes.lettered.count) notes"), size: 12, weight: .medium))
            for (marker, note) in notes.lettered {
                let name = (note.path as NSString).lastPathComponent
                items.append(text("\(marker)  \(note.title)  \(name):\(note.line)" + (note.body.isEmpty ? "" : "\n\(note.body)"), size: 12, muted: true))
            }
        }
        let excerptPaths = Set(stop.excerpts.map(\.path))
        let others = stop.files.prefix(PullRequestGuideLogic.cap).filter { !excerptPaths.contains($0.path) }
        if !others.isEmpty {
            items.append(text(stop.excerpts.isEmpty ? "Files in this stop" : "Also in this stop", size: 12, weight: .medium, muted: true))
            for file in others {
                let row = GuideFileItem(file: file, diff: diff, loading: diffLoading)
                row.onToggle = { [weak self] in self?.stack.reload() }
                items.append(row)
            }
        }
        if !stop.questions.isEmpty {
            items.append(text("Questions to consider", size: 12, weight: .medium, muted: true))
            for question in stop.questions.prefix(PullRequestGuideLogic.cap) { items.append(text(question, size: 14)) }
        }
        if position + 1 < stops.count {
            let next = ButtonView("Next: \(stops[position + 1].title)", icon: nil, variant: .default, size: .default)
            next.trailingIcon = .arrowRight
            next.action = { [weak self] in self?.step(1) }
            items.append(GuideControlItem(next, trailing: true))
        } else if onFinish != nil {
            let finish = ButtonView("Finish review", icon: .messageSquare, variant: .default, size: .default)
            finish.action = { [weak self] in
                guard let self else { return }
                var t = self.tour; t.seen.insert(self.position); self.tour = t
                self.rail.set(stops: stops, position: self.position, seen: t.seen)
                self.onFinish?()
            }
            items.append(GuideControlItem(finish, trailing: true))
        }
        stack.document.items = items
        stack.reload()
    }

    /// The banner over a written guide: rewriting, written before the latest push, or a failed rewrite.
    private var banner: GuideAlertItem? {
        guard let result else { return nil }
        let failure = result.failure
        guard result.stale || failure != nil || running else { return nil }
        let alert = AlertView(nil, message: running ? "Rewriting this guide. You will be told when the new one is ready."
                              : failure == nil ? "Written before the latest push."
                              : "Could not rewrite this guide. Check the review guide model in Settings → Source control.\n\(failure ?? "")",
                              icon: running ? nil : .triangleAlert, variant: running ? .info : .warning)
        if !running, canWrite {
            let rewrite = ButtonView("Rewrite", icon: .fileText, variant: .outline, size: .xs)
            rewrite.action = { [weak self] in self?.onWrite?() }
            alert.actions = [rewrite]
        }
        return GuideAlertItem(alert)
    }

    public override func layout() {
        super.layout()
        // `@min-[56rem]/guide:grid-cols-[16rem_minmax(0,1fr)]`: the rail beside the stop on a wide tab.
        let wide = bounds.width >= 896
        rail.isHidden = guide == nil || !wide
        if wide {
            rail.frame = NSRect(x: 16, y: 16, width: 256, height: min(bounds.height - 32, rail.height(forWidth: 256)))
            stack.frame = NSRect(x: 16 + 256 + 8, y: 0, width: bounds.width - 280, height: bounds.height)
        } else {
            stack.frame = bounds
        }
        let h = empty.height(forWidth: min(448, bounds.width - 32))
        empty.frame = NSRect(x: (bounds.width - min(448, bounds.width - 32)) / 2, y: max(40, (bounds.height - h) / 2),
                             width: min(448, bounds.width - 32), height: h)
    }

    public override var isFlipped: Bool { true }
}

// MARK: Items

/// Wrapping text.
final class GuideTextItem: DSView, StackItem {
    let block: TextBlockView
    init(_ text: String, font: NSFont, color: NSColor) {
        block = TextBlockView(text, font: font, color: color)
        super.init(frame: .zero)
        addSubview(block)
    }
    required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { block.height(forWidth: width) }
    override func layout() { super.layout(); block.frame = bounds }
}

/// A control at its own size, centered or at the trailing edge.
final class GuideControlItem: DSView, StackItem {
    let control: NSView
    let center: Bool, trailing: Bool
    init(_ control: NSView, center: Bool = false, trailing: Bool = false) {
        self.control = control; self.center = center; self.trailing = trailing
        super.init(frame: .zero)
        addSubview(control)
    }
    required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { max(control.intrinsicContentSize.height, 16) }
    override func layout() {
        super.layout()
        let size = control.intrinsicContentSize
        let w = min(bounds.width, size.width > 0 ? size.width : 16)
        control.frame = NSRect(x: center ? (bounds.width - w) / 2 : trailing ? bounds.width - w : 0, y: 0, width: w, height: bounds.height)
    }
}

final class GuideAlertItem: DSView, StackItem {
    let alert: AlertView
    init(_ alert: AlertView) { self.alert = alert; super.init(frame: .zero); addSubview(alert) }
    required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { alert.height(forWidth: width) }
    override func layout() { super.layout(); alert.frame = bounds }
}

/// "Stop n of m", previous and next, and the J K hint (GuideStop.tsx header).
final class GuideHeaderItem: DSView, StackItem {
    var onStep: ((Int) -> Void)?
    private let label: LabelView
    private let previous = ButtonView(nil, icon: .chevronUp, variant: .outline, size: .iconXs)
    private let next = ButtonView(nil, icon: .chevronDown, variant: .outline, size: .iconXs)
    private let keys = KbdGroupView([KbdView("J"), KbdView("K")])
    init(index: Int, count: Int) {
        label = LabelView("Stop \(index + 1) of \(count)", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        previous.setAccessibilityLabel("Previous stop"); next.setAccessibilityLabel("Next stop")
        previous.isEnabled = index > 0; next.isEnabled = index < count - 1
        previous.action = { [weak self] in self?.onStep?(-1) }
        next.action = { [weak self] in self?.onStep?(1) }
        [label, previous, next, keys].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { 24 }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 4, width: bounds.width / 2, height: 16)
        // `@max-[30rem]/guide:hidden`: no key hint on a narrow tab.
        keys.isHidden = bounds.width < 480
        let kw = keys.isHidden ? 0 : keys.intrinsicContentSize.width + 4
        keys.frame = NSRect(x: bounds.width - kw + 4, y: (24 - keys.intrinsicContentSize.height) / 2, width: max(0, kw - 4), height: keys.intrinsicContentSize.height)
        next.frame = NSRect(x: bounds.width - kw - 24, y: 0, width: 24, height: 24)
        previous.frame = NSRect(x: next.frame.minX - 28, y: 0, width: 24, height: 24)
    }
}

/// One excerpt: its caption, the lines it quotes from the loaded diff and how many of the file's diff lines those are.
final class GuideExcerptItem: DSView, StackItem {
    var onOpenFile: ((String) -> Void)?
    private let excerpt: PullRequestReviewGuide.Excerpt
    private let caption: TextBlockView?
    private let meta: LabelView
    private let open = ButtonView(nil, icon: .arrowUpRight, variant: .ghostMuted, size: .iconXs)
    private let list: DiffListView?
    private let missing: TextBlockView?

    init(excerpt: PullRequestReviewGuide.Excerpt, diff: UnifiedDiff, loading: Bool, markers: [(line: Int, markers: [(marker: String, title: String)])]) {
        self.excerpt = excerpt
        let trimmed = excerpt.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        caption = trimmed.isEmpty ? nil : TextBlockView(trimmed, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        let file = diff.files.first { $0.path == excerpt.path }
        let slice = file.map { PullRequestGuideLogic.excerptRows(diff, file: $0, side: excerpt.side, start: excerpt.start, end: excerpt.end) }
        if let file, let slice, !slice.rows.isEmpty {
            let list = DiffListView()
            list.setDiff(PullRequestGuideLogic.excerptDiff(diff, file: file, rows: slice.rows), collapsedByDefault: false)
            // Note markers sit under the lines they name.
            list.annotations = markers.map { DiffAnnotation(path: excerpt.path, right: excerpt.side == "new", line: $0.line,
                                                             id: "note:\($0.line):" + $0.markers.map(\.marker).joined()) }
            let byId = Dictionary(uniqueKeysWithValues: markers.map { ("note:\($0.line):" + $0.markers.map(\.marker).joined(), $0.markers) })
            list.annotationView = { annotation in byId[annotation.id].map { GuideNoteMarkersView($0) } }
            self.list = list
            missing = nil
            meta = LabelView(PullRequestGuideLogic.excerptHeader(side: excerpt.side, shown: slice.rows.count, total: slice.total),
                             font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        } else {
            list = nil
            missing = TextBlockView(loading ? "Loading \(excerpt.path)..." : "\(excerpt.path) lines \(excerpt.start)-\(excerpt.end) are not in the loaded diff.",
                                    font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            meta = LabelView("", font: DSFont.ui(12))
        }
        super.init(frame: .zero)
        open.setAccessibilityLabel("Open \(excerpt.path) in Code")
        open.action = { [weak self] in guard let self else { return }; self.onOpenFile?(self.excerpt.path) }
        [caption, meta, open, list, missing].compactMap { $0 }.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func listHeight(_ width: CGFloat) -> CGFloat {
        guard let list else { return 0 }
        if list.frame.width != width { list.frame.size.width = width; list.layoutSubtreeIfNeeded() }
        return list.contentHeight
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let captionHeight = caption.map { $0.height(forWidth: width) + 6 } ?? 0
        if let missing { return captionHeight + missing.height(forWidth: width - 24) + 16 }
        return captionHeight + 24 + listHeight(width)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        if let caption { let h = caption.height(forWidth: bounds.width); caption.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h); y = h + 6 }
        if let missing {
            missing.frame = NSRect(x: 12, y: y + 8, width: bounds.width - 24, height: missing.height(forWidth: bounds.width - 24))
            open.isHidden = true; meta.isHidden = true
            return
        }
        meta.frame = NSRect(x: 0, y: y + 4, width: bounds.width - 28, height: 16)
        meta.alignment = .right
        open.frame = NSRect(x: bounds.width - 24, y: y, width: 24, height: 24)
        list?.frame = NSRect(x: 0, y: y + 24, width: bounds.width, height: listHeight(bounds.width))
    }
}

/// The lettered note markers under an excerpt line (`GuideNoteMarker`).
final class GuideNoteMarkersView: DSView, DiffAnnotationContent {
    private let label: LabelView
    init(_ markers: [(marker: String, title: String)]) {
        label = LabelView(markers.map { "(\($0.marker)) \($0.title)" }.joined(separator: "   "), font: DSFont.ui(12), color: Themed.color(\.foreground))
        super.init(frame: .zero)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { 24 }
    override func layout() { super.layout(); label.frame = NSRect(x: 12, y: 4, width: bounds.width - 24, height: 16) }
}

/// A file of the stop without an excerpt: its path, note and line counts, and its diff when opened. Opened, the path
/// shows whole and the note wraps under it (#50544).
final class GuideFileItem: DSView, StackItem {
    var onToggle: (() -> Void)?
    private let file: PullRequestReviewGuide.File
    private let chevron = IconView(name: .chevronRight, size: 14)
    private let path: LabelView
    private let fullPath: TextBlockView
    private let note: TextBlockView?
    private let stat: LabelView
    private let list: DiffListView?
    private let unavailable: LabelView
    private var open = false

    init(file: PullRequestReviewGuide.File, diff: UnifiedDiff, loading: Bool) {
        self.file = file
        path = LabelView(file.path, font: DSFont.mono(12), color: Themed.color(\.foreground))
        path.truncation = .middle
        fullPath = TextBlockView(file.path, font: DSFont.mono(12), color: Themed.color(\.foreground))
        let trimmed = file.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        note = trimmed.isEmpty ? nil : TextBlockView(trimmed, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        let match = diff.files.first { $0.path == file.path }
        stat = LabelView(match.map { "+\($0.additions) −\($0.deletions)" } ?? "", font: DSFont.mono(12), color: Themed.color(\.mutedForeground))
        if let match, let index = diff.files.firstIndex(of: match) {
            let list = DiffListView()
            var single = diff
            single.files = [diff.files[index]]
            list.setDiff(single, collapsedByDefault: false)
            self.list = list
        } else { list = nil }
        unavailable = LabelView(loading ? "Loading the diff..." : "This file is not in the loaded diff.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        chevron.strokeColor = Themed.color(\.mutedForeground)
        setAccessibilityRole(.button)
        setAccessibilityLabel(file.path)
        [chevron, path, fullPath, note, stat, list, unavailable].compactMap { $0 }.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        guard convert(event.locationInWindow, from: nil).y < headerHeight(bounds.width) else { return super.mouseDown(with: event) }
        open.toggle()
        onToggle?()
    }

    private func headerHeight(_ width: CGFloat) -> CGFloat {
        guard open else { return 32 }
        let text = width - 44 - 80
        return 8 + fullPath.height(forWidth: text) + (note.map { $0.height(forWidth: width - 44) + 4 } ?? 0) + 8
    }

    private func bodyHeight(_ width: CGFloat) -> CGFloat {
        guard open else { return 0 }
        guard let list else { return 32 }
        if list.frame.width != width { list.frame.size.width = width; list.layoutSubtreeIfNeeded() }
        return list.contentHeight
    }

    func height(forWidth width: CGFloat) -> CGFloat { headerHeight(width) + bodyHeight(width) }

    override func layout() {
        super.layout()
        let w = bounds.width
        chevron.frame = NSRect(x: 12, y: 9, width: 14, height: 14)
        chevron.layer?.setAffineTransform(open ? CGAffineTransform(rotationAngle: .pi / 2) : .identity)
        let statWidth = min(80, stat.intrinsicContentSize.width)
        stat.frame = NSRect(x: w - 12 - statWidth, y: 8, width: statWidth, height: 16)
        path.isHidden = open; fullPath.isHidden = !open
        if open {
            let h = fullPath.height(forWidth: w - 44 - 80)
            fullPath.frame = NSRect(x: 32, y: 8, width: w - 44 - 80, height: h)
            if let note { note.isHidden = false; note.frame = NSRect(x: 44, y: 8 + h + 4, width: w - 44 - 12, height: note.height(forWidth: w - 44)) }
        } else {
            // `@max-[30rem]/guide`: a narrow tab drops the note from the closed row.
            let noteWidth = note == nil || w < 480 ? 0 : (w - 44 - statWidth) * 0.4
            path.frame = NSRect(x: 32, y: 8, width: w - 44 - statWidth - noteWidth - 8, height: 16)
            note?.isHidden = noteWidth == 0
            note?.maxLines = 1
            note?.frame = NSRect(x: path.frame.maxX + 8, y: 8, width: noteWidth, height: 16)
        }
        let top = headerHeight(w)
        list?.isHidden = !open
        unavailable.isHidden = !open || list != nil
        list?.frame = NSRect(x: 0, y: top, width: w, height: bodyHeight(w))
        unavailable.frame = NSRect(x: 12, y: top + 8, width: w - 24, height: 16)
    }

    override func updateLayer() {
        layer?.borderWidth = 1
        layer?.cornerRadius = 8
        layer?.borderColor = Themed.color(\.border, 0.6).cgColor(in: self)
    }
}

/// The stop list (`GuideRail`): how many stops were read, then each stop's number or check, title and subline.
final class GuideRailView: DSView {
    var onSelect: ((Int) -> Void)?
    private let count = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var rows: [GuideRailRow] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Review tour")
        addSubview(count)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(stops: [PullRequestReviewGuide.Stop], position: Int, seen: Set<Int>) {
        count.text = "\(seen.count) of \(stops.count) read"
        rows.forEach { $0.removeFromSuperview() }
        rows = stops.enumerated().map { i, stop in
            let row = GuideRailRow(number: i + 1, title: stop.title, detail: PullRequestGuideLogic.subline(stop),
                                   attention: stop.attention != nil, seen: seen.contains(i), active: i == position)
            row.onClick = { [weak self] in self?.onSelect?(i) }
            return row
        }
        rows.forEach(addSubview)
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { 16 + 16 + rows.map { $0.height(forWidth: width) + 2 }.reduce(0, +) }

    override func layout() {
        super.layout()
        count.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 16)
        var y: CGFloat = 32
        for row in rows { let h = row.height(forWidth: bounds.width); row.frame = NSRect(x: 0, y: y, width: bounds.width, height: h); y += h + 2 }
    }
}

final class GuideRailRow: DSView {
    var onClick: (() -> Void)?
    private let bullet: LabelView
    private let check = IconView(name: .check, size: 12)
    private let title: TextBlockView
    private let detail: LabelView
    private let active: Bool, seen: Bool
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    init(number: Int, title: String, detail: String, attention: Bool, seen: Bool, active: Bool) {
        self.active = active; self.seen = seen
        bullet = LabelView("\(number)", font: DSFont.ui(10), color: Themed.color(\.mutedForeground))
        bullet.alignment = .center
        self.title = TextBlockView(title, font: DSFont.ui(14), color: Themed.color(\.foreground))
        self.detail = LabelView((attention ? "Look closely · " : "") + detail, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        check.strokeColor = Themed.color(\.successForeground)
        bullet.isHidden = seen; check.isHidden = !seen
        setAccessibilityRole(.button)
        setAccessibilityLabel(seen ? "Stop \(number), read. \(title)" : "Stop \(number). \(title)")
        [bullet, check, self.title, self.detail].forEach(addSubview)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat) -> CGFloat { 6 + title.height(forWidth: width - 36) + 2 + 16 + 6 }
    override func layout() {
        super.layout()
        bullet.frame = NSRect(x: 8, y: 8, width: 20, height: 20)
        check.frame = NSRect(x: 12, y: 12, width: 12, height: 12)
        let h = title.height(forWidth: bounds.width - 36)
        title.frame = NSRect(x: 36, y: 6, width: bounds.width - 44, height: h)
        detail.frame = NSRect(x: 36, y: 6 + h + 2, width: bounds.width - 44, height: 16)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.backgroundColor = (active ? Themed.color(\.accent) : hovered ? Themed.color(\.accent, 0.5) : .clear).cgColor(in: self)
        bullet.layer?.cornerRadius = 10
        bullet.layer?.borderWidth = seen ? 0 : 1
        bullet.layer?.borderColor = Themed.color(\.border).cgColor(in: self)
    }
}

extension PullRequestGuideView {
    /// A view that leaves its window stops listening for J and K.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { active = false }
    }
}
