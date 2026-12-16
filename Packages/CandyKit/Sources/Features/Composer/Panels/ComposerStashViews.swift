import AppKit
import DesignSystem
import T3Store

/// The stash count tab on the right of the composer's dock (chat/ComposerStashBadge.tsx):
/// `ComposerBanner.Root density="comfortable" width="content"`, one row that is a button with the
/// bookmark icon, "Stash" and the count. It hides at zero. After a stash it lifts to full
/// opacity and the count turns `text-primary` for 1.2 s (`pulsing`).
public final class ComposerStashBadgeView: ComposerBannerView {
    public var count = 0 { didSet { if count != oldValue { countLabel.text = "\(count)"; needsLayout = true; restyle() } } }
    public var menuOpen = false { didSet { if menuOpen != oldValue { restyle() } } }
    public var pulsing = false { didSet { if pulsing != oldValue { restyle() } } }
    public var onToggleMenu: (() -> Void)?

    /// A stash: the badge lifts and the count remounts (`key={pulseKey}`), so its `starting:` style
    /// replays: up from 2pt lower and in from transparent, 180 ms ease-out (ComposerStashBadge.tsx:24-34).
    /// One animation per stash, nothing while idle.
    public func pulse() {
        pulsing = true
        animateCount()
    }

    /// The count's lift alone, without the highlight: Redesign's Queued pill when a message joins the queue.
    public func animateCount() {
        guard window != nil, !Motion.reduced, let layer = countLabel.layer else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = 2
        rise.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        for a in [rise, fade] {
            a.duration = 0.18
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1)
            layer.add(a, forKey: "pulse." + a.keyPath!)
        }
    }

    static let padY: CGFloat = 5, padX: CGFloat = 4, row: CGFloat = 24
    private let row = BannerRowButton()
    private let icon: IconView
    private let title: LabelView
    private let describe: (Int) -> String
    /// Redesign drops the label to just the glyph and the count when the row is short of room.
    public var showsTitle = true { didSet { if showsTitle != oldValue { title.isHidden = !showsTitle; needsLayout = true } } }
    /// Off for a pill with no count, Redesign's Scroll to end.
    public var showsCount = true { didSet { if showsCount != oldValue { countLabel.isHidden = !showsCount; needsLayout = true } } }
    private let countLabel = glassLabel("0", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground), lineHeight: 16)

    /// Redesign's new-thread page: Stash is one of the context row's quiet controls (`DitherPill.quietPatch`) beside
    /// the project, the machine and the notices, not a raised pill on a row of its own (the user, 2026-11-26: "whys
    /// the stash so weird"). A 14pt glyph and 13pt text at the quiet strength, the count in muted tabular figures,
    /// the patch filled on hover and while the stash list is open.
    public var quiet = false {
        didSet {
            guard quiet != oldValue else { return }
            bare = quiet
            quietSurface.isHidden = !quiet
            quietIcon.isHidden = !quiet
            icon.isHidden = quiet
            title.font = quiet ? DSFont.ui(13) : DSFont.ui(12)
            countLabel.font = quiet ? TL.tabular(13) : DSFont.ui(12, weight: .medium)
            title.lineHeight = 16; countLabel.lineHeight = 16
            restyle(); needsLayout = true
        }
    }
    private let quietSurface: DitherPillSurface = { let s = DitherPillSurface(); s.quiet = true; s.isHidden = true; return s }()
    private let quietFill = CALayer()
    private let quietIcon: IconView

    /// The stash's badge by default; Redesign's Queued pill passes the queue's glyph, title and spoken label.
    public init(icon: IconName = .bookmark, title: String = "Stash",
                describe: @escaping (Int) -> String = { "Stashed prompts: \($0). Open stash." }) {
        quietIcon = IconView(name: icon, size: 14)
        quietIcon.isHidden = true
        self.icon = IconView(name: icon, size: 12, strokeColor: Themed.color(\.mutedForeground))
        self.title = glassLabel(title, font: DSFont.ui(12), color: Themed.color(\.mutedForeground), lineHeight: 16)
        self.describe = describe
        super.init(variant: .neutral)
        addSubview(quietSurface)
        quietFill.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        row.wantsLayer = true
        row.layer?.addSublayer(quietFill)
        row.addSubview(quietIcon)
        row.addSubview(self.icon)
        row.addSubview(self.title)
        row.addSubview(countLabel)
        row.action = { [weak self] in self?.onToggleMenu?() }
        row.onHover = { [weak self] _ in self?.restyle() }
        addSubview(row)
        restyle()
    }

    /// The quiet form's width: the glyph, the title when shown, the count, on the row's padding (`DitherPill`).
    private func quietWidth(showingTitle: Bool) -> CGFloat {
        var w = DitherPill.pad + DitherPill.glyph
        if showingTitle { w += DitherPill.glyphGap + ceil(title.textWidth) }
        if showsCount { w += (showingTitle ? DitherPill.glyphGap : RedesignTokens.Space.xs) + ceil(countLabel.textWidth) }
        return w + DitherPill.pad
    }

    /// `w-fit`: padding, the 24pt icon column, `gap-x-1`, the label, `gap-x-1`, the count.
    public var preferredWidth: CGFloat { width(showingTitle: showsTitle) }
    public func width(showingTitle: Bool) -> CGFloat {
        if quiet { return quietWidth(showingTitle: showingTitle) }
        sizeForPill()
        let label = showingTitle ? ceil(title.textWidth) + 4 : 0
        guard showsCount else { return padX * 2 + Self.row + (showingTitle ? 4 + label : 0) }
        return padX * 2 + Self.row + 4 + label + max(Self.row, ceil(countLabel.textWidth))
    }
    /// Redesign's 32pt pill: 13pt text and 6 a side, like the context pills beside it.
    private var padX: CGFloat { ditherFloating ? 6 : Self.padX }
    private func sizeForPill() {
        let size: CGFloat = 12
        guard !quiet, title.font.pointSize != size else { return }
        title.font = DSFont.ui(size)
        countLabel.font = DSFont.ui(size, weight: .medium)
    }
    public var preferredHeight: CGFloat { Self.padY * 2 + Self.row + Self.overlap }

    private func restyle() {
        let strong = menuOpen || pulsing || row.state.hovered
        // `transition-colors duration-200` on the row (ComposerStashBadge.tsx:49).
        Motion.transitioning(window == nil ? [] : .colors, duration: 0.2) {
            title.color = strong ? Themed.color(\.foreground) : Themed.color(\.mutedForeground)
        }
        // The count has its own color class outside the row's `transition-colors`: it switches at once.
        countLabel.color = pulsing ? Themed.color(\.primary) : Themed.color(\.mutedForeground)
        row.setAccessibilityLabel(describe(count))
        if quiet {
            let lit = menuOpen || row.state.hovered
            title.color = lit ? Themed.color(\.foreground) : Themed.color(\.foreground, RedesignTokens.Text.quiet)
            quietIcon.strokeColor = lit ? Themed.color(\.foreground, 0.85) : Themed.color(\.foreground, RedesignTokens.Text.quiet)
            let dark = effectiveAppearance.isDark
            CATransaction.begin(); CATransaction.setDisableActions(true)
            quietFill.backgroundColor = menuOpen ? RedesignTokens.State.fill(RedesignTokens.State.pressed, dark: dark).cgColor
                : row.state.hovered ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark).cgColor : nil
            CATransaction.commit()
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if quiet { restyle() }
    }

    public override func layout() {
        super.layout()
        if quiet {
            // One of the new-thread row's quiet controls: the glyph in the machine control's glyph box, the text at
            // its text column, the count after it, all on one 16pt line.
            quietSurface.frame = bounds
            row.frame = bounds
            let midY = bounds.height / 2
            CATransaction.begin(); CATransaction.setDisableActions(true)
            DitherPill.placeFill(quietFill, in: row.bounds, quiet: true)
            CATransaction.commit()
            quietIcon.frame = NSRect(x: DitherPill.pad, y: midY - DitherPill.glyph / 2, width: DitherPill.glyph, height: DitherPill.glyph)
            var x = DitherPill.pad + DitherPill.glyph
            title.isHidden = !showsTitle
            if showsTitle {
                title.frame = NSRect(x: x + DitherPill.glyphGap, y: midY - 8, width: ceil(title.textWidth), height: 16)
                x = title.frame.maxX + DitherPill.glyphGap
            } else {
                x += RedesignTokens.Space.xs
            }
            countLabel.frame = NSRect(x: x, y: midY - 8, width: ceil(countLabel.textWidth) + 1, height: 16)
            return
        }
        // Floating (Redesign's pill) the row sits in the middle.
        sizeForPill()
        let padY = placement == .floating ? ((bounds.height - Self.row) / 2).rounded() : Self.padY
        row.frame = NSRect(x: padX, y: padY, width: max(0, bounds.width - 2 * padX), height: Self.row)
        icon.frame = NSRect(x: 6, y: 6, width: 12, height: 12)
        title.frame = NSRect(x: 28, y: 4, width: ceil(title.textWidth), height: 16)
        let cw = ceil(countLabel.textWidth), box = max(Self.row, cw)
        countLabel.frame = NSRect(x: row.bounds.width - box + (box - cw) / 2, y: 4, width: cw, height: 16)
    }
}

/// A banner row that is a whole button (`ComposerBanner.Row render={<button/>}`): no fill of its own.
final class BannerRowButton: ControlView {
    var onHover: ((Bool) -> Void)?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        setAccessibilityRole(.button)
    }
    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        if old.hovered != state.hovered { onHover?(state.hovered) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The stash list (chat/ComposerStashMenu.tsx), docked on the composer's top edge where the `/`
/// menu goes: a header row ("Stash", the count, the open chevron) that closes it, then one row per
/// entry with the snippet, image and file markers, the relative time and a delete button. The
/// highlighted row is `bg-accent`; the mouse moves the highlight.
public final class ComposerStashMenuView: ComposerBannerView {
    public var entries: [PromptStashEntry] = [] { didSet { if entries != oldValue { rebuild() } } }
    public private(set) var highlightedId: String?
    /// `composer.stash` as a label for the empty text, or nil when unbound.
    public var shortcutLabel: String? { didSet { rebuild() } }
    /// Rebuilds the rows (relative times) when the menu opens.
    public func reload() { rebuild() }
    /// The stash's own directory, for the 16pt image markers.
    public var imageURL: ((PromptStashEntry.Image) -> URL)?
    public var onRestore: ((PromptStashEntry) -> Void)?
    public var onDelete: ((PromptStashEntry) -> Void)?
    public var onClose: (() -> Void)?
    /// Clock for the relative times (tests pin it).
    public var nowMs: () -> Int64 = { TimestampFormat.nowMs() }

    static let pad: CGFloat = 4, row: CGFloat = 24, maxList: CGFloat = 384

    private let header = BannerRowButton()
    private let headerIcon = IconView(name: .bookmark, size: 12, strokeColor: Themed.color(\.mutedForeground))
    private let headerTitle = glassLabel("Stash", font: DSFont.ui(12), color: Themed.color(\.mutedForeground), lineHeight: 16)
    private let headerCount = glassLabel("0", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground), lineHeight: 16)
    private let chevron = IconView(name: .chevronDown, size: 14, strokeColor: Themed.color(\.contrastMutedForeground))
    private let list = StashListDocument()
    private lazy var scroll = ScrollAreaView(documentView: list, scrollFade: true)
    private var rows: [StashRowView] = []
    private let empty = glassLabel(font: DSFont.ui(12), color: Themed.color(\.mutedForeground), lineHeight: 16)

    public init() {
        super.init(variant: .neutral)
        header.addSubview(headerIcon)
        header.addSubview(headerTitle)
        header.addSubview(headerCount)
        header.addSubview(chevron)
        header.setAccessibilityLabel("Close stash")
        header.action = { [weak self] in self?.onClose?() }
        addSubview(header)
        scroll.scrollView.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
        list.addSubview(empty)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Stashed prompts")
    }

    private var listHeight: CGFloat {
        let n = CGFloat(max(1, entries.count))
        return entries.isEmpty ? 20 : n * Self.row + (n - 1)
    }

    /// Height with the 17pt overlap; the list scrolls past `min(24rem, 40dvh)`.
    public func preferredHeight(maxList: CGFloat = 384) -> CGFloat {
        Self.pad * 2 + Self.row + min(maxList, listHeight) + Self.overlap
    }

    private func rebuild() {
        headerCount.text = "\(entries.count)"
        rows.forEach { $0.removeFromSuperview() }
        rows = entries.map { entry in
            let row = StashRowView(entry: entry, imageURL: imageURL, nowMs: nowMs())
            row.onHover = { [weak self] in self?.highlight(entry.id) }
            row.onRestore = { [weak self] in self?.onRestore?(entry) }
            row.onDelete = { [weak self] in self?.onDelete?(entry) }
            list.addSubview(row)
            return row
        }
        empty.isHidden = !entries.isEmpty
        empty.text = "Nothing stashed yet." + (shortcutLabel.map { " Press \($0) with a prompt in the composer to stash it." } ?? "")
        if highlightedId == nil || !entries.contains(where: { $0.id == highlightedId }) { highlightedId = entries.first?.id }
        updateHighlight()
        needsLayout = true
        // The host sizes the menu from `preferredHeight`, so a deleted entry must shrink it there too.
        superview?.needsLayout = true
    }

    func highlight(_ id: String) {
        guard id != highlightedId else { return }
        highlightedId = id
        updateHighlight()
    }

    private func updateHighlight() { for row in rows { row.highlighted = row.entry.id == highlightedId } }

    /// The menu's keys (`ComposerStashMenu` capture listener): arrows wrap, Return restores,
    /// Cmd+Backspace deletes, Escape closes. Returns true when used.
    public func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch event.keyCode {
        case 53: onClose?(); return true
        case 125, 126:
            guard !entries.isEmpty else { return false }
            let current = entries.firstIndex { $0.id == highlightedId }
            let offset = event.keyCode == 125 ? 1 : -1
            let base = current ?? (offset == 1 ? -1 : 0)
            let next = (base + offset + entries.count) % entries.count
            highlight(entries[next].id)
            if let row = rows[safe: next] { scroll.scrollView.contentView.scrollToVisible(row.frame) }
            return true
        // Holding the restore or delete key acts once, and the repeats stay claimed (6316 #46493, #46506).
        case 36, 76:
            if event.isARepeat { return true }
            guard let entry = entries.first(where: { $0.id == highlightedId }) ?? entries.first else { return false }
            onRestore?(entry)
            return true
        case 51 where !mods.intersection([.command, .control]).isEmpty:
            if event.isARepeat { return true }
            guard let entry = entries.first(where: { $0.id == highlightedId }) ?? entries.first else { return false }
            onDelete?(entry)
            return true
        default: return false
        }
    }

    public override func layout() {
        super.layout()
        let w = bounds.width, inner = max(0, w - 2 * Self.pad)
        header.frame = NSRect(x: Self.pad, y: Self.pad, width: inner, height: Self.row)
        headerIcon.frame = NSRect(x: 6, y: 6, width: 12, height: 12)
        headerTitle.frame = NSRect(x: 28, y: 4, width: ceil(headerTitle.textWidth), height: 16)
        // Actions (`gap-1`): the count centered in 24, then the 24pt toggle box with its 14pt chevron.
        let cw = ceil(headerCount.textWidth)
        headerCount.frame = NSRect(x: inner - 24 - 4 - 24 + (24 - cw) / 2, y: 4, width: cw, height: 16)
        chevron.frame = NSRect(x: inner - 24 + 5, y: 5, width: 14, height: 14)
        let visible = max(0, bounds.height - tail - Self.pad * 2 - Self.row)
        scroll.frame = NSRect(x: Self.pad, y: Self.pad + Self.row, width: inner, height: visible)
        list.frame = NSRect(x: 0, y: 0, width: inner, height: listHeight)
        empty.frame = NSRect(x: 28, y: 2, width: max(0, inner - 28 - 8), height: 16)
        for (i, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(i) * (Self.row + 1), width: inner, height: Self.row)
        }
    }
}

private final class StashListDocument: NSView {
    override var isFlipped: Bool { true }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// One stash row: the file-text icon, the snippet (`text-foreground/80`, truncated), then
/// `saving N images…` or `N images dropped` (`text-warning-foreground`), up to three 16pt image
/// markers overlapping by 6, the file count, the relative time and the delete button.
private final class StashRowView: DSView {
    let entry: PromptStashEntry
    var highlighted = false { didSet { if highlighted != oldValue { needsDisplay = true } } }
    var onHover: (() -> Void)?
    var onRestore: (() -> Void)?
    var onDelete: (() -> Void)?
    private let icon = IconView(name: .fileText, size: 12, strokeColor: Themed.color(\.mutedForeground))
    private let snippet = glassLabel(font: DSFont.ui(12), color: Themed.color(\.foreground, 0.8), lineHeight: 16)
    private let note = glassLabel(font: DSFont.ui(12), color: Themed.color(\.mutedForeground), lineHeight: 16)
    private var thumbs: [AsyncImageView] = []
    private let fileIcon = IconView(name: .file, size: 12, strokeColor: Themed.color(\.mutedForeground))
    private let fileCount = glassLabel(font: DSFont.ui(12), color: Themed.color(\.mutedForeground), lineHeight: 16)
    private let time = glassLabel(font: TL.tabular(12), color: Themed.color(\.mutedForeground), lineHeight: 16)
    /// Dither: the prompt's line count beside the time, fainter than it.
    private let lines = glassLabel(font: TL.tabular(12), color: Themed.color(\.mutedForeground, 0.7), lineHeight: 16)
    private let delete = ButtonView(nil, icon: .x, variant: .ghost, size: .iconXs)
    private var trackingArea: NSTrackingArea?

    init(entry: PromptStashEntry, imageURL: ((PromptStashEntry.Image) -> URL)?, nowMs: Int64) {
        self.entry = entry
        super.init(frame: .zero)
        layer?.cornerRadius = 4
        snippet.text = entry.snippet
        if let pending = entry.pendingImageCount, pending > 0 {
            note.text = "saving \(pending) image\(pending == 1 ? "" : "s")…"
        } else if entry.missingImageCount > 0 {
            let n = entry.missingImageCount
            note.text = "\(n) image\(n == 1 ? "" : "s") dropped"
            note.color = Themed.color(\.warningForeground)
        }
        note.isHidden = note.text.isEmpty
        for image in entry.attachments.prefix(3) {
            let thumb = AsyncImageView()
            thumb.layer?.cornerRadius = 4
            thumb.layer?.borderWidth = 1
            if let url = imageURL?(image) {
                thumb.set(key: url.path, fallbackText: "") { side in await ComposerImageIO.thumbnail(url, side: side, cover: true) }
            }
            thumbs.append(thumb)
        }
        let files = entry.files?.count ?? 0
        fileIcon.isHidden = files == 0
        fileCount.isHidden = files == 0
        fileCount.text = "\(files)"
        time.text = TimestampFormat.formatRelativeTimeLabel(entry.createdAt, nowMs: nowMs)
        let lineCount = PromptStashEntry.lineCount(entry.prompt)
        lines.text = lineCount == 0 ? "" : "\(lineCount) line\(lineCount == 1 ? "" : "s")"
        delete.iconSize = 14
        delete.smoothsFont = false
        delete.setAccessibilityLabel("Delete stashed prompt")
        delete.action = { [weak self] in self?.onDelete?() }
        [icon, snippet, note, fileIcon, fileCount, time, lines].forEach(addSubview)
        thumbs.forEach(addSubview)  // later markers paint over earlier ones
        addSubview(delete)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Restore stashed prompt: \(entry.snippet)")
    }

    override func updateLayer() {
        layer?.cornerRadius = DesignGeometry.controlRadius(4, in: self)
        layer?.backgroundColor = highlighted ? Themed.color(\.accent).cgColor(in: self) : nil
        for t in thumbs { t.layer?.borderColor = Themed.color(\.border, 0.7).cgColor(in: self) }
    }

    override func layout() {
        super.layout()
        let h = bounds.height, mid = h / 2
        icon.frame = NSRect(x: 6, y: mid - 6, width: 12, height: 12)
        // Actions right to left, `gap-1`.
        var right = bounds.width
        right -= 24
        delete.frame = NSRect(x: right, y: mid - 12, width: 24, height: 24)
        func place(_ v: NSView, _ width: CGFloat, _ height: CGFloat = 16) {
            right -= 4 + width
            v.frame = NSRect(x: right, y: mid - height / 2, width: width, height: height)
        }
        place(time, ceil(time.textWidth))
        lines.isHidden = lines.text.isEmpty || !ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        if !lines.isHidden { right -= 2; place(lines, ceil(lines.textWidth)) }
        if !fileCount.isHidden {
            let w = 12 + 4 + ceil(fileCount.textWidth)
            place(fileCount, w)
            fileIcon.frame = NSRect(x: fileCount.frame.minX, y: mid - 6, width: 12, height: 12)
            fileCount.frame = NSRect(x: fileCount.frame.minX + 16, y: mid - 8, width: ceil(fileCount.textWidth), height: 16)
        }
        if !thumbs.isEmpty {
            let w = CGFloat(thumbs.count) * 16 - CGFloat(thumbs.count - 1) * 6
            right -= 4 + w
            for (i, t) in thumbs.enumerated() { t.frame = NSRect(x: right + CGFloat(i) * 10, y: mid - 8, width: 16, height: 16) }
        }
        if !note.isHidden { place(note, ceil(note.textWidth)) }
        // Content in the 24pt icon column's neighbor, `gap-x-1` on each side.
        snippet.frame = NSRect(x: 28, y: mid - 8, width: max(0, right - 4 - 28), height: 16)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) { if !highlighted { onHover?() } }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onRestore?() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The sync row (chat/ComposerActivityStatus.tsx, `threadSyncLabel`): the spinner and
/// "Loading messages..." or "Syncing messages..." in an attached banner over the composer.
public final class ComposerActivityRowView: ComposerBannerView {
    public enum Phase: Equatable, Sendable { case loading, syncing }
    public var phase = Phase.loading { didSet { label.text = phase == .loading ? "Loading messages..." : "Syncing messages..." } }
    private let spinner = SpinnerView(size: .xs, tone: .muted)
    private let label = glassLabel("Loading messages...", font: DSFont.ui(12), color: Themed.color(\.mutedForeground), lineHeight: 16)

    public init() {
        super.init(variant: .neutral)
        addSubview(spinner)
        addSubview(label)
        label.setAccessibilityRole(.staticText)
    }

    public var preferredHeight: CGFloat { 4 + 24 + 4 + Self.overlap }
    /// Redesign's pill: the spinner, the label and 10 after it.
    public var pillWidth: CGFloat { 4 + 28 + ceil(label.textWidth) + 10 }

    public override func layout() {
        super.layout()
        let rowY: CGFloat = placement == .floating ? ((bounds.height - 24) / 2).rounded() : 4
        spinner.frame = NSRect(x: 4 + 6, y: rowY + 6, width: 12, height: 12)
        label.frame = NSRect(x: 4 + 28, y: rowY + 4, width: max(0, bounds.width - 40), height: 16)
    }
}
