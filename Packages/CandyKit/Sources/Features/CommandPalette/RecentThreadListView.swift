import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The list over the window, placed as the palette is; a press outside it cancels (`fixed inset-0` backdrop).
public final class RecentThreadOverlay: DSView {
    public let list = RecentThreadListView()
    public var onCancel: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(list)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public func present(in window: NSWindow) {
        guard let container = window.contentView else { return }
        frame = container.bounds
        autoresizingMask = [.width, .height]
        container.addSubview(self)
    }

    public override func layout() {
        super.layout()
        let width = min(CommandPaletteView.width, bounds.width - 32)
        let (top, bottom) = CommandPaletteOverlay.insets(size: bounds.size, titlebar: window.map { $0.frame.height - $0.contentLayoutRect.height } ?? 0)
        let height = min(list.intrinsicContentSize.height, bounds.height - top - bottom)
        list.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: height)
    }

    public override func mouseDown(with event: NSEvent) {
        if !list.frame.contains(convert(event.locationInWindow, from: nil)) { onCancel?() }
    }

    public override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
    public override func scrollWheel(with event: NSEvent) {}
}

/// Ctrl+Tab's "Recent threads" list (6316 web/components/recentThreads/RecentThreadSwitcher.tsx:232-440): the palette's
/// surface with a heading, one row per thread and the footer hints "⌃ Release to open" and "Esc Cancel". Focus stays
/// where it was; the owner sends the keys.
public final class RecentThreadListView: DSView {
    public struct Row: Equatable {
        public var title: String
        public var projectTitle: String?
        public var projectIcon: ProjectIconSource?
        public var environmentLabel: String?
        public var machineKind: String
        public var status: SidebarTopStatus?
        public var statusLabel: String?
        /// The thread on screen, shown as "Current" when it has no status.
        public var current: Bool
        public var timeLabel: String
        /// The drivers that ran the thread, the current one first (`SidebarListBuilder.providerStack`).
        public var providers: [String]
        public init(title: String, projectTitle: String?, projectIcon: ProjectIconSource?, environmentLabel: String?, machineKind: String = "server",
                    status: SidebarTopStatus?, statusLabel: String?, current: Bool, timeLabel: String, providers: [String] = []) {
            self.title = title; self.projectTitle = projectTitle; self.projectIcon = projectIcon; self.environmentLabel = environmentLabel
            self.machineKind = machineKind; self.status = status; self.statusLabel = statusLabel; self.current = current; self.timeLabel = timeLabel
            self.providers = providers
        }
    }

    public var rows: [Row] = [] { didSet { if rows != oldValue { rebuild() } } }
    public var highlight = 0 { didSet { if highlight != oldValue { restyleRows(); scrollToHighlight() } } }
    /// A click picks a row.
    public var onChoose: ((Int) -> Void)?

    private let decoration = BoxDecorationLayer()
    private let footerLayer = BoxDecorationLayer()
    private let heading = LabelView("Recent threads", font: DSFont.ui(12, weight: .medium))
    private let scroll: ScrollAreaView
    private let document = FlippedDocument()
    private var rowViews: [RowView] = []
    private var hints: [NSView] = []
    static let rowHeight: CGFloat = 48
    static let footerHeight: CGFloat = 45

    public override init(frame frameRect: NSRect) {
        scroll = ScrollAreaView(documentView: document, scrollFade: true)
        super.init(frame: frameRect)
        decoration.host = self
        footerLayer.host = self
        layer?.addSublayer(decoration)
        layer?.addSublayer(footerLayer)
        heading.lineHeight = 16
        addSubview(heading)
        addSubview(scroll)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Recent threads")
        rebuildHints()
        restyle()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    final class FlippedDocument: NSView { override var isFlipped: Bool { true } }

    private func rebuildHints() {
        hints.forEach { $0.removeFromSuperview() }
        func hint(_ key: String, _ text: String) -> NSView {
            let k = KbdView(key)
            k.fillOverride = Themed.color(\.contrastForeground, 0.08)
            k.textOverride = Themed.color(\.contrastForeground)
            let group = KbdGroupView([k])
            let l = LabelView(text, font: DSFont.ui(14, weight: .medium), color: Themed.color(\.contrastMutedForeground))
            l.lineHeight = 20
            let v = NSView()
            v.addSubview(group)
            v.addSubview(l)
            let gw = group.intrinsicContentSize.width
            group.frame = NSRect(x: 0, y: 0, width: gw, height: 20)
            l.frame = NSRect(x: gw + 6, y: 0, width: ceil(l.textWidth) + 1, height: 20)
            v.frame.size = NSSize(width: gw + 6 + ceil(l.textWidth) + 1, height: 20)
            return v
        }
        hints = [hint("⌃", "Release to open"), hint("Esc", "Cancel")]
        hints.forEach(addSubview)
    }

    private func rebuild() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = rows.enumerated().map { i, row in
            let v = RowView(row)
            v.onClick = { [weak self] in self?.onChoose?(i) }
            document.addSubview(v)
            return v
        }
        restyleRows()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func restyleRows() {
        for (i, v) in rowViews.enumerated() { v.selected = i == highlight }
        if rowViews.indices.contains(highlight) {
            setAccessibilityValue(rowViews[highlight].spoken(position: highlight + 1, count: rows.count))
        }
    }

    private func scrollToHighlight() {
        guard rowViews.indices.contains(highlight), scroll.frame.height > 0 else { return }
        let f = rowViews[highlight].frame
        let visible = scroll.scrollView.contentView.bounds
        var y = visible.minY
        if f.minY < visible.minY { y = f.minY } else if f.maxY > visible.maxY { y = f.maxY - visible.height }
        if y != visible.minY { scroll.scroll(to: NSPoint(x: 0, y: y)) }
    }

    /// `p-2`, the heading (`px-2 py-1.5`), the rows, then the footer.
    public override var intrinsicContentSize: NSSize {
        NSSize(width: CommandPaletteView.width, height: 8 + 28 + CGFloat(rows.count) * Self.rowHeight + 8 + Self.footerHeight)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    private func restyle() {
        var box = BoxStyle()
        box.radius = DesignGeometry.radius(18, in: self)
        box.fill = WindowGlass.floating(stock: Themed.color(\.background))
        box.border = Themed.pick(light: Themed.color(\.contrastForeground, 0.1), dark: Themed.white(0.08))
        box.shadows = [
            BoxShadow(y: 1, color: Themed.pick(light: .clear, dark: Themed.white(0.04)), inset: true),
            BoxShadow(y: 24, blur: 64, spread: -24, color: Themed.pick(light: Themed.black(0.65), dark: .clear)),
            BoxShadow(y: 24, blur: 72, spread: -20, color: Themed.pick(light: .clear, dark: Themed.black(0.9))),
        ]
        decoration.boxStyle = box
        var footer = BoxStyle()
        footer.fill = Themed.color(\.contrastForeground, 0.025)
        footer.radius = DesignGeometry.radius(17, in: self)
        footer.corners = .bottom
        footerLayer.boxStyle = footer
        heading.color = Themed.color(\.mutedForeground)
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        decoration.layout(boxSize: bounds.size)
        let inner = bounds.insetBy(dx: 1, dy: 1)
        footerLayer.layout(boxSize: CGSize(width: inner.width, height: Self.footerHeight))
        footerLayer.frame.origin = CGPoint(x: inner.minX - footerLayer.outset, y: inner.maxY - Self.footerHeight - footerLayer.outset)
        heading.frame = NSRect(x: 16, y: 8 + 6, width: bounds.width - 32, height: 16)
        let listTop: CGFloat = 8 + 28
        let listHeight = max(0, bounds.height - listTop - 8 - Self.footerHeight)
        scroll.frame = NSRect(x: 8, y: listTop, width: bounds.width - 16, height: listHeight)
        document.frame = NSRect(x: 0, y: 0, width: scroll.frame.width, height: CGFloat(rowViews.count) * Self.rowHeight)
        for (i, v) in rowViews.enumerated() { v.frame = NSRect(x: 0, y: CGFloat(i) * Self.rowHeight, width: document.frame.width, height: Self.rowHeight) }
        // `CommandFooter`: `px-4 py-3`, hints `gap-x-3`.
        var x: CGFloat = 16
        let y = bounds.height - Self.footerHeight + 12
        for h in hints { h.frame.origin = NSPoint(x: x, y: y); x += h.frame.width + 12 }
        scrollToHighlight()
    }

    /// `flex items-center gap-2.5 rounded-sm px-2 py-1.5 text-sm`, `aria-selected:bg-accent`: the project icon (16),
    /// the title in medium with the status, "Current" or the age at its end, then project · machine on a 12px line.
    final class RowView: DSView {
        let row: Row
        var selected = false { didSet { if selected != oldValue { needsDisplay = true; updateLayer() } } }
        var onClick: (() -> Void)?
        private let icon = ProjectMonogramView()
        private let title = LabelView()
        private let trailing = LabelView()
        private let status = StatusIconSlot()
        private let meta = LabelView()
        private let dot = LabelView("·")
        private let environment = LabelView()
        private let machine: IconView
        /// `SidebarProviderStack` at the second line's end, as in the sidebar row.
        let providers = ProviderStackView()

        init(_ row: Row) {
            self.row = row
            machine = EnvironmentMachineIcon.view(row.machineKind, size: 14, color: Themed.color(\.iconMuted))
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 4
            icon.projectTitle = row.projectTitle ?? ""
            icon.source = row.projectIcon
            icon.isHidden = row.projectTitle == nil
            title.text = row.title
            title.font = DSFont.ui(14, weight: .medium)
            title.lineHeight = 20
            title.truncates = true
            trailing.font = DSFont.ui(12, weight: row.status == nil ? .regular : .medium)
            trailing.lineHeight = 16
            if let s = row.status {
                trailing.text = row.statusLabel ?? ""
                trailing.color = SB.status(s)
                // Redesign keeps its outline glyphs, as in the sidebar.
                if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) { status.set(SB.statusIcon(s), color: SB.status(s)) }
                else { status.set(status: s, color: SB.status(s)) }
            } else {
                trailing.text = row.current ? "Current" : row.timeLabel
                trailing.color = Themed.color(\.mutedForeground)
                status.isHidden = true
            }
            for l in [meta, dot, environment] {
                l.font = DSFont.ui(12)
                l.lineHeight = 16
                l.truncates = true
                l.color = Themed.color(\.secondaryLabel)
            }
            dot.color = Themed.color(\.mutedForeground, 0.7)
            meta.text = row.projectTitle ?? ""
            environment.text = row.environmentLabel ?? ""
            dot.isHidden = row.projectTitle == nil || row.environmentLabel == nil
            machine.isHidden = row.environmentLabel == nil
            providers.set(row.providers, dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark))
            providers.isHidden = row.providers.isEmpty
            for v in [icon, title, trailing, status, meta, dot, machine, environment, providers] as [NSView] { addSubview(v) }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func spoken(position: Int, count: Int) -> String {
            [row.title, row.projectTitle, row.environmentLabel, row.statusLabel, row.current ? "current" : nil, "\(position) of \(count)"]
                .compactMap { $0 }.joined(separator: ", ")
        }

        override func updateLayer() {
            layer?.backgroundColor = selected ? Themed.color(\.accent).cgColor(in: self) : nil
            title.color = Themed.color(\.foreground)
        }

        override func mouseDown(with event: NSEvent) { onClick?() }
        /// On macOS a click with Ctrl held, as the list is, is a context menu.
        override func rightMouseDown(with event: NSEvent) { onClick?() }
        override func menu(for event: NSEvent) -> NSMenu? { nil }

        override func layout() {
            super.layout()
            var x: CGFloat = 8
            if !icon.isHidden { icon.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16); x += 16 + 10 }
            let right = bounds.width - 8
            let tw = ceil(trailing.textWidth) + 1
            trailing.frame = NSRect(x: right - tw, y: 8, width: tw, height: 16)
            var titleRight = trailing.frame.minX - 6
            if !status.isHidden { status.frame = NSRect(x: titleRight + 2 - 14, y: 9, width: 14, height: 14); titleRight -= 18 }
            title.frame = NSRect(x: x, y: 6, width: max(0, titleRight - x), height: 20)
            // Second line: the project at most 40% wide, then `·`, the machine glyph and its name.
            let lineY: CGFloat = 26
            var mx = x
            // The provider stack ends the line; the machine's name gives way to it (`flex-1`, `gap-1.5`).
            var lineRight = right
            if !providers.isHidden {
                let pw = providers.preferredWidth
                providers.frame = NSRect(x: right - pw, y: lineY, width: pw, height: 16)
                lineRight = providers.frame.minX - 6
            }
            if !meta.text.isEmpty {
                let mw = min(ceil(meta.textWidth) + 1, (right - x) * 0.4)
                meta.frame = NSRect(x: mx, y: lineY, width: mw, height: 16)
                mx += mw + 6
            }
            if !dot.isHidden { dot.frame = NSRect(x: mx, y: lineY, width: 4, height: 16); mx += 4 + 6 }
            if !machine.isHidden {
                machine.frame = NSRect(x: mx, y: lineY + 1, width: 14, height: 14)
                mx += 14 + 6
                environment.frame = NSRect(x: mx, y: lineY, width: max(0, lineRight - mx), height: 16)
            }
        }
    }
}
