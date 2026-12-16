import AppKit
import DesignSystem
import T3Protocol
import T3Store

extension SidebarRowLayoutEditor {
    /// One sample thread (6316 client-runtime/threadRowPreviewThreads.ts:75-165), a fixed set covering every status.
    struct Sample {
        var title: String
        var kind: SidebarPreview.Kind
        var project: Int
        var branch: String?
        var pullRequest: (number: Int, tone: PullRequestStateTone)?
        var issues: Int
        var minutesAgo: Double
        var remote: Bool
        var subagents: Int
        var pinned = false
    }

    static let samples: [Sample] = [
        Sample(title: "Add dynamic workflows to mobile", kind: .working, project: 0, branch: "t3/mobile-workflows",
               pullRequest: (18642, .open), issues: 2, minutesAgo: 4, remote: false, subagents: 0, pinned: true),
        Sample(title: "Rename the settings sections", kind: .input, project: 1, branch: "feature/settings-rename",
               pullRequest: nil, issues: 0, minutesAgo: 12, remote: true, subagents: 0),
        Sample(title: "Fix the flaky deploy check", kind: .done, project: 0, branch: "fix/deploy-check",
               pullRequest: (18630, .merged), issues: 1, minutesAgo: 35, remote: false, subagents: 0),
        Sample(title: "Upgrade the editor to the new API", kind: .approval, project: 0, branch: "perf/build-cache",
               pullRequest: (18660, .draft), issues: 0, minutesAgo: 50, remote: true, subagents: 0),
        Sample(title: "Review the onboarding copy", kind: .read, project: 1, branch: nil,
               pullRequest: nil, issues: 0, minutesAgo: 180, remote: false, subagents: 0),
        Sample(title: "Speed up the build cache", kind: .waiting, project: 0, branch: "perf/build-cache",
               pullRequest: nil, issues: 3, minutesAgo: 9, remote: true, subagents: 2),
        Sample(title: "Find out why the sidebar jumps when the window is resized in split view", kind: .failed, project: 1,
               branch: "fix/sidebar-jumps-when-the-window-is-resized-in-split-view", pullRequest: (18501, .closed), issues: 0,
               minutesAgo: 300, remote: false, subagents: 0),
        Sample(title: "Quick question about the sidebar", kind: .read, project: 0, branch: nil,
               pullRequest: nil, issues: 0, minutesAgo: 2880, remote: false, subagents: 0),
    ]

    static let titles = [
        "Add dynamic workflows to mobile", "Quick question about the sidebar", "Fix the flaky deploy check",
        "Rename the settings sections", "Speed up the build cache", "Review the onboarding copy",
        "Upgrade the editor to the new API", "Find out why the sidebar jumps when the window is resized in split view",
    ]
    static let branches = ["t3/mobile-workflows", "fix/deploy-check", "feature/settings-rename", "perf/build-cache",
                           "fix/sidebar-jumps-when-the-window-is-resized-in-split-view"]

    /// `seededPreviewRandom` (threadRowPreviewThreads.ts:190-199), Mulberry32: one seed gives one mix.
    struct Mulberry32 {
        var state: UInt32
        mutating func next() -> Double {
            state &+= 0x6d2b79f5
            var t = (state ^ (state >> 15)) &* (state | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4294967296
        }
    }

    /// `randomSpecs` (threadRowPreviewThreads.ts:202-236): each title once in a shuffled order, the rest drawn at random.
    /// woke and idle both draw as a read row here, as the fixed samples do.
    static func randomSamples(seed: UInt32) -> [Sample] {
        var random = Mulberry32(state: seed)
        func pick<T>(_ values: [T]) -> T { values[Int(random.next() * Double(values.count))] }
        var order = Array(titles.indices)
        for index in stride(from: order.count - 1, to: 0, by: -1) {
            order.swapAt(index, Int(random.next() * Double(index + 1)))
        }
        let statuses: [SidebarPreview.Kind] = [.working, .waiting, .input, .approval, .failed, .done, .read, .read, .read]
        return order.map { title in
            let kind = pick(statuses)
            let running = [.working, .waiting, .input, .approval].contains(kind)
            let project = random.next() < 0.6 ? 0 : 1
            let branch: String? = random.next() < 0.7 ? pick(branches) : nil
            var pullRequest: (number: Int, tone: PullRequestStateTone)?
            if random.next() < 0.5 {
                let number = 18000 + Int(random.next() * 900)
                let state = pick([PullRequestStateTone.open, .open, .merged, .closed])
                pullRequest = (number, random.next() < 0.2 && state == .open ? .draft : state)
            }
            let issues = random.next() < 0.4 ? 1 + Int(random.next() * 3) : 0
            let minutes = running ? 1 + (random.next() * 45).rounded(.down) : (2 + random.next() * 4000).rounded(.down)
            let remote = random.next() < 0.4
            let subagents = kind == .waiting ? 1 + Int(random.next() * 3) : 0
            return Sample(title: titles[title], kind: kind, project: project, branch: branch, pullRequest: pullRequest,
                          issues: issues, minutesAgo: minutes, remote: remote, subagents: subagents,
                          pinned: random.next() < 0.15)
        }
    }

    /// The preview's row models, drawn by the sidebar's own card so the preview cannot drift from the sidebar.
    static func previewRows(_ layout: SidebarRowLayout, several: Bool, selected: String?, seed: UInt32? = nil,
                            cardWidth: CGFloat = 0) -> [SidebarRowModel] {
        let samples = seed.map(randomSamples) ?? samples
        let local = "preview-local", remote = "preview-remote"
        let projects = [SidebarPreview.project("app", "app"), SidebarPreview.project("site", "website")]
        let snapshot = SidebarPreview.snapshot(projects: projects, threads: samples.enumerated().map { i, s in
            var extra: [String: Any] = ["branch": s.branch ?? NSNull(), "runningSubagentCount": s.subagents]
            if s.pinned { extra["pinnedAt"] = SidebarPreview.iso(s.minutesAgo) }
            return SidebarPreview.thread("sample-\(i)", s.title, project: s.project == 0 ? "app" : "site", kind: s.kind,
                                         minutesAgo: s.minutesAgo, extra: extra)
        })
        var state = SidebarListState(activeThreadId: selected.map { ThreadId($0) })
        state.rowLayout = layout
        state.environments = SidebarEnvironments(primaryId: local, labels: [local: "This Mac", remote: "Studio Mac"],
                                                 machines: [local: "laptop", remote: "laptop"])
        let nowMs = Int64(SidebarPreview.referenceNow.timeIntervalSince1970 * 1000)
        return zip(samples, snapshot.threads).map { sample, shell in
            let env = several && sample.remote ? remote : local
            let scoped = EnvironmentScope.scope(shell, env)
            let project = snapshot.projects.first { $0.id == shell.projectId }.map { EnvironmentScope.scope($0, env) }
            var model = SidebarListBuilder.rowModel(SidebarThread(scoped), section: .active, project: project, group: nil,
                                                    state: state, nowMs: nowMs)
            model.isActive = scoped.id.rawValue == selected
            if let pr = sample.pullRequest {
                model.pullRequestBadge = SidebarPullRequestBadge(glyph: .state(pr.tone), tone: pr.tone, text: "\(pr.number)",
                                                                 label: "PR #\(pr.number) - \(pr.tone.label)", opensList: false)
            }
            if sample.issues > 0 {
                model.issueBadge = SidebarIssueBadge(text: sample.issues == 1 ? "412" : "\(sample.issues)",
                                                     label: sample.issues == 1 ? "Issue #412" : "\(sample.issues) linked issues")
            }
            let m = model
            let fits = SidebarCardLines.titleGrows(layout) && cardWidth > 0
                ? SidebarCardLines.titleFitsOneLine(m, layout: layout, cardWidth: cardWidth) : nil
            model.cardLines = SidebarCardLines.resolve(layout, titleFitsOneLine: fits) { m.hasContent($0) }
            return model
        }
    }

    /// The preview: "One environment" or "Multiple environments", then the sample rows at the sidebar's width in a box
    /// that scrolls past 384pt, with a handle on the column's right edge (:697-846).
    final class PreviewView: DSView {
        var onSelect: (() -> Void)?
        private let title = LabelView("Preview", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        private let one = ButtonView("One environment", variant: .secondary, size: .xs)
        private let multiple = ButtonView("Multiple environments", variant: .ghostMuted, size: .xs)
        private let column = ColumnView()
        private lazy var scroll = ScrollAreaView(documentView: column)
        private let handle = WidthHandle()
        private var several = false { didSet { restyleChoice() } }
        private var selected: String?
        private let randomize = ButtonView("Randomize", icon: .shuffle, variant: .ghostMuted, size: .xs)
        private var seed: UInt32?
        private var layoutShown = SidebarRowLayout()
        static let minimumWidth: CGFloat = SidebarMetrics.minWidth
        /// `readSidebarWidth` (SidebarRowLayoutRow.tsx:639-647): the sidebar's stored width raised to its minimum, so the
        /// preview wraps and truncates where the sidebar does.
        static var sidebarWidth: CGFloat {
            SidebarWidth.load().map { max(SidebarMetrics.minWidth, $0) } ?? SidebarMetrics.defaultWidth
        }
        var columnWidth: CGFloat = PreviewView.sidebarWidth {
            didSet {
                needsLayout = true
                if columnWidth != oldValue, SidebarCardLines.titleGrows(layoutShown) { rebuild(layoutShown) }
            }
        }
        /// The sample cards' width inside the column's `p-1`.
        private var cardWidth: CGFloat { (bounds.width > 0 ? min(columnWidth, bounds.width - 32) : columnWidth) - 8 }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            title.lineHeight = 16
            [title, one, multiple, randomize].forEach(addSubview)
            randomize.action = { [weak self] in
                guard let self else { return }
                self.seed = UInt32.random(in: .min ... .max)
                self.rebuild(self.layoutShown)
            }
            addSubview(scroll)
            column.addSubview(handle)
            one.action = { [weak self] in self?.setSeveral(false) }
            multiple.action = { [weak self] in self?.setSeveral(true) }
            column.onPick = { [weak self] id in
                guard let self else { return }
                self.selected = self.selected == id ? nil : id
                self.rebuild(self.layoutShown)
            }
            handle.onResize = { [weak self] width in
                guard let self else { return }
                // The column cannot outgrow the preview box.
                self.columnWidth = max(Self.minimumWidth, min(width.rounded(), self.bounds.width - 32))
            }
            handle.currentWidth = { [weak self] in self?.columnWidth ?? 0 }
            handle.onReset = { [weak self] in self?.columnWidth = PreviewView.sidebarWidth }
            restyleChoice()
        }

        private func setSeveral(_ on: Bool) {
            several = on
            rebuild(layoutShown)
        }

        private func restyleChoice() {
            one.variant = several ? .ghostMuted : .secondary
            multiple.variant = several ? .secondary : .ghostMuted
            one.setAccessibilityValue(!several)
            multiple.setAccessibilityValue(several)
        }

        func rebuild(_ layout: SidebarRowLayout) {
            layoutShown = layout
            column.set(SidebarRowLayoutEditor.previewRows(layout, several: several, selected: selected, seed: seed,
                                                          cardWidth: cardWidth))
            needsLayout = true
        }

        private var boxHeight: CGFloat { min(384, column.contentHeight + 24) }

        func height(forWidth width: CGFloat) -> CGFloat { 24 + 8 + boxHeight }

        override func layout() {
            super.layout()
            let w = bounds.width
            title.frame = NSRect(x: 0, y: 4, width: 100, height: 16)
            // `flex gap-1`: One environment, Multiple environments, Randomize.
            let rw = randomize.intrinsicContentSize.width
            let mw = multiple.intrinsicContentSize.width, ow = one.intrinsicContentSize.width
            randomize.frame = NSRect(x: w - rw, y: 0, width: rw, height: 24)
            multiple.frame = NSRect(x: randomize.frame.minX - 4 - mw, y: 0, width: mw, height: 24)
            one.frame = NSRect(x: multiple.frame.minX - 4 - ow, y: 0, width: ow, height: 24)
            scroll.frame = NSRect(x: 0, y: 32, width: w, height: boxHeight)
            let cw = min(columnWidth, w - 32)
            column.frame = NSRect(x: 0, y: 0, width: w, height: column.contentHeight + 24)
            column.columnRect = NSRect(x: (w - cw) / 2, y: 12, width: cw, height: column.contentHeight)
            handle.frame = NSRect(x: column.columnRect.maxX - 6, y: 12, width: 12, height: column.contentHeight)
        }

        /// `rounded-lg border border-border/60 bg-muted/60`.
        override func draw(_ dirtyRect: NSRect) {
            let box = NSBezierPath(roundedRect: scroll.frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            Themed.color(\.muted, 0.6).setFill(); box.fill()
            Themed.color(\.border, 0.6).setStroke(); box.stroke()
        }
        override var wantsUpdateLayer: Bool { false }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }

    /// The sample rows on `bg-sidebar`, `p-1` with the list's 1pt gap. Rows hover like the sidebar's, but a click only
    /// selects one: Settle, Snooze and the badges never act on a sample thread.
    final class ColumnView: DSView {
        var onPick: ((String) -> Void)?
        private var rows: [SidebarCardRowView] = []
        var columnRect = NSRect.zero { didSet { if columnRect != oldValue { needsLayout = true; needsDisplay = true } } }
        private(set) var contentHeight: CGFloat = 0

        func set(_ models: [SidebarRowModel]) {
            while rows.count < models.count {
                let row = SidebarCardRowView()
                addSubview(row, positioned: .below, relativeTo: subviews.first { $0 is WidthHandle })
                rows.append(row)
            }
            while rows.count > models.count { rows.removeLast().removeFromSuperview() }
            for (row, model) in zip(rows, models) {
                row.item = .row(model)
                // The samples' clock, so Working reads its sample minutes; nothing ticks.
                row.nowMs = Int64(SidebarPreview.referenceNow.timeIntervalSince1970 * 1000)
                row.refresh()
            }
            contentHeight = 8 + models.map { SidebarItem.row($0).height }.reduce(0, +) + CGFloat(max(0, models.count - 1))
            needsLayout = true
        }

        override func layout() {
            super.layout()
            var y = columnRect.minY + 4
            for row in rows {
                guard case .row(let model)? = row.item else { continue }
                let h = SidebarItem.row(model).height
                row.frame = NSRect(x: columnRect.minX + 4, y: y, width: max(0, columnRect.width - 8), height: h)
                row.needsLayout = true
                y += h + 1
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let hit = super.hitTest(point) else { return nil }
            return hit is WidthHandle ? hit : bounds.contains(convert(point, from: superview)) ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let row = rows.first(where: { $0.frame.contains(point) }), case .row(let model)? = row.item else { return }
            onPick?(model.id.rawValue)
        }

        override func rightMouseDown(with event: NSEvent) {}

        override func draw(_ dirtyRect: NSRect) {
            // `rounded-md bg-sidebar`.
            SB.c(\.sidebar).setFill()
            NSBezierPath(roundedRect: columnRect, xRadius: 6, yRadius: 6).fill()
        }
        override var wantsUpdateLayer: Bool { false }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }

    /// `PreviewWidthHandle` (:651-695): drags like the sidebar's resize handle, growing the centred column by twice the
    /// pointer's travel. Arrow keys step 16, double-click resets.
    final class WidthHandle: ControlView {
        var onResize: ((CGFloat) -> Void)?
        var onReset: (() -> Void)?
        var currentWidth: (() -> CGFloat)?
        private var start: (x: CGFloat, width: CGFloat)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            scalesWhenPressed = false
            setAccessibilityElement(true)
            setAccessibilityRole(.splitter)
            setAccessibilityLabel("Preview width")
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            if event.clickCount == 2 { onReset?(); return }
            start = (event.locationInWindow.x, currentWidth?() ?? 0)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            onResize?(start.width + (event.locationInWindow.x - start.x) * 2)
        }

        override func mouseUp(with event: NSEvent) { super.mouseUp(with: event); start = nil }

        override func keyDown(with event: NSEvent) {
            guard event.keyCode == 123 || event.keyCode == 124 else { return super.keyDown(with: event) }
            onResize?((currentWidth?() ?? 0) + (event.keyCode == 124 ? 16 : -16))
        }

        override func accessibilityValue() -> Any? { currentWidth?() }

        /// `after:w-0.5 after:bg-border`, `hover:after:bg-primary/60`, focused `bg-primary`.
        override func draw(_ dirtyRect: NSRect) {
            let color = state.focusVisible ? Themed.color(\.primary) : state.hovered || start != nil ? Themed.color(\.primary, 0.6) : Themed.color(\.border)
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1, y: 8, width: 2, height: max(0, bounds.height - 16)), xRadius: 1, yRadius: 1).fill()
        }
        override var wantsUpdateLayer: Bool { false }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
    }
}
