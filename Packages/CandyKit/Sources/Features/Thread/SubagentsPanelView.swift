import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The Subagents tab of the right panel (`ThreadSubagentsPanel`, ThreadSubagentsPanel.tsx at 6316, #49751): the thread's
/// subagents as a tree, live ones first, with a footer that sums them up. A row opens its child where "Open subagents and
/// side chats in" says; Stop and Open in main view show on hover. Elapsed times tick only while the panel shows and a row
/// runs, through the shared `LabelClock`, so a hidden panel holds nothing.
public final class SubagentsPanelView: DSView {
    public enum Content: Equatable {
        case loading
        case failed
        case loaded(ThreadSubagentsOverview)
    }

    public var content: Content = .loading { didSet { if content != oldValue { rebuild() } } }
    /// Opens a row's child thread where the setting says (beside the thread or in place of it), or its remote thread.
    public var onOpen: ((ThreadSubagentsOverview.Row) -> Void)?
    /// Opens a child in the main view.
    public var onOpenInMain: ((ThreadId) -> Void)?
    /// Stops a running subagent, or its whole workflow.
    public var onStop: ((ThreadSubagentsOverview.Row) -> Void)?
    public var onRetry: (() -> Void)?
    /// The provider glyph's driver for an instance id; a default instance's id is its driver.
    public var driverForInstance: ((String) -> String?)?

    private let scroll = NSScrollView()
    private let document = SubagentsPanelDocument()
    private(set) var rows: [SubagentPanelRowView] = []
    private let footer = LabelView("", font: TL.tabular(11))
    private let footerRule = FillView()
    private var placeholder: SubagentsPanelPlaceholder?
    static let footerHeight: CGFloat = 28

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        footer.lineHeight = 16
        addSubview(footerRule)
        addSubview(footer)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Subagents")
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var redesign: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }

    private func rebuild() {
        let overview: ThreadSubagentsOverview? = if case .loaded(let o) = content { o } else { nil }
        let list = overview?.rows ?? []
        // Rows keep their views by key, so a status change does not rebuild the list.
        var byKey = Dictionary(rows.map { ($0.row?.key ?? "", $0) }, uniquingKeysWith: { a, _ in a })
        var next: [SubagentPanelRowView] = []
        for row in list {
            let view = byKey.removeValue(forKey: row.key) ?? SubagentPanelRowView()
            if view.superview !== document { document.addSubview(view) }
            view.driver = driverForInstance?(row.providerInstanceId) ?? row.driver
            view.configure(row)
            view.action = { [weak self] in self?.onOpen?(row) }
            view.onOpenInMain = row.childThreadId.map { child in { [weak self] in self?.onOpenInMain?(child) } }
            view.onStop = row.canStop ? { [weak self] in self?.onStop?(row) } : nil
            next.append(view)
        }
        byKey.values.forEach { $0.stop(); $0.removeFromSuperview() }
        rows = next
        footer.text = overview?.footer ?? ""
        footer.isHidden = overview == nil || list.isEmpty
        footerRule.isHidden = footer.isHidden
        let state: SubagentsPanelPlaceholder.State? = switch content {
        case .loading: .loading
        case .failed: .failed
        case .loaded(let o): o.rows.isEmpty ? .empty : nil
        }
        if let state {
            if placeholder == nil { let p = SubagentsPanelPlaceholder(); placeholder = p; addSubview(p) }
            placeholder?.state = state
            placeholder?.onRetry = { [weak self] in self?.onRetry?() }
            placeholder?.isHidden = false
        } else {
            placeholder?.removeFromSuperview(); placeholder = nil
        }
        scroll.isHidden = state != nil
        needsLayout = true
    }

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        footer.color = TL.c(\.mutedForeground)
        footerRule.fill = redesign ? RedesignTokens.Surface.rim(dark: effectiveAppearance.isDark) : TL.c(\.border, 0.6)
    }

    public override func layout() {
        super.layout()
        let footerH = footer.isHidden ? 0 : Self.footerHeight
        // DSView is flipped: the list on top, the footer along the bottom.
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - footerH)
        // `p-1.5`, the rows top down in the flipped document.
        var y: CGFloat = 6
        let width = scroll.contentSize.width
        for row in rows {
            row.frame = NSRect(x: 6, y: y, width: width - 12, height: row.height)
            y += row.height
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 6, scroll.contentSize.height))
        footerRule.frame = NSRect(x: 0, y: bounds.height - footerH, width: bounds.width, height: 1)
        footer.frame = NSRect(x: 10, y: bounds.height - footerH + (footerH - 16) / 2, width: bounds.width - 20, height: 16)
        placeholder?.frame = bounds
    }

}

final class SubagentsPanelDocument: NSView {
    override var isFlipped: Bool { true }
}

/// One subagent in the panel (`SubagentRowLayout`, ThreadSubagentsPanel.tsx:226-330 at 6316): an avatar, the title with
/// its child count, the status or attention and the compact elapsed time at the right; under it the model, the branch and
/// a one-line preview. Children sit one step in per level, at most three.
final class SubagentPanelRowView: ControlView {
    private(set) var row: ThreadSubagentsOverview.Row?
    var driver = ""
    // The actions show only on hover; `restyle` decides.
    var onOpenInMain: (() -> Void)? { didSet { restyle(); needsLayout = true } }
    var onStop: (() -> Void)? { didSet { restyle(); needsLayout = true } }
    private let avatar = FillView()
    private var glyph: NSView?
    private var glyphKey = ""
    private let title = LabelView("", font: TL.font(14, .medium))
    private let fork = IconView(name: .gitFork, size: 12)
    private let childCount = LabelView("", font: TL.tabular(11))
    private let trailing = LabelView("", font: TL.tabular(11))
    private let meta = LabelView("", font: TL.font(11))
    private let elbow = CAShapeLayer()
    private let phases = LabelView("", font: TL.font(11, .medium))
    private let stopButton = IconButtonLike(icon: .square, label: "Stop subagent")
    private let openButton = IconButtonLike(icon: .arrowUpRight, label: "Open in main view")
    /// Redesign's Stop takes two clicks (the user, 2026-10-23, after one stray click stopped a live agent): the square
    /// arms the row and this button stops it. Leaving the row or 3 seconds passing disarms it. T3's panel stops on one.
    let confirmStop = ButtonView("Stop", variant: .destructive, size: .micro)
    private(set) var armed = false
    private var disarmWork: DispatchWorkItem?
    static let armedWindow: TimeInterval = 3
    private var tooltip: TooltipController?
    private var redesign: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scalesWhenPressed = false
        wantsLayer = true
        layer?.addSublayer(elbow)
        avatar.radius = 12
        title.lineHeight = 20; meta.lineHeight = 16; trailing.lineHeight = 16; childCount.lineHeight = 16
        phases.lineHeight = 16
        for v in [avatar, title, fork, childCount, trailing, meta, phases, stopButton, openButton, confirmStop] as [NSView] { addSubview(v) }
        stopButton.isHidden = true; openButton.isHidden = true; confirmStop.isHidden = true
        stopButton.action = { [weak self] in self?.pressStop() }
        confirmStop.action = { [weak self] in self?.arm(false); self?.onStop?() }
        openButton.action = { [weak self] in self?.onOpenInMain?() }
        tooltip = TooltipController.attach(to: self, text: "", delay: 0.3)
        tooltip?.content = { [weak self] in
            SubagentCardHoverView(self?.row.map { SubagentCardPresentation(overview: $0, driver: self?.driver ?? $0.driver) })
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The second line's parts, `·` joined: the model, the branch and the preview.
    var metaText: String {
        guard let row else { return "" }
        return [row.model.map(ThreadRelationships.modelSlugName), row.branch, row.preview].compactMap { $0 }.joined(separator: " · ")
    }
    /// The workflow's phases, one line: "Plan 2/2 · Build 1/3".
    var phaseText: String {
        guard let w = row?.workflow else { return "" }
        return w.phases.filter { !$0.members.isEmpty }.map { "\($0.title) \($0.settledCount)/\($0.members.count)" }.joined(separator: " · ")
    }
    var height: CGFloat { 6 + 20 + (metaText.isEmpty ? 0 : 16) + (phaseText.isEmpty ? 0 : 16) + 6 }
    private var depth: CGFloat { CGFloat(min(row?.depth ?? 0, 3)) }

    /// `SubagentRowTrailing` (:186-224): the status while it runs, fails or waits, else only the elapsed time.
    static func trailingText(_ row: ThreadSubagentsOverview.Row, nowMs: Int64) -> String {
        let attention: String? = switch row.request {
        case .approval?: "Needs approval"
        case .userInput?: "Needs input"
        case nil: nil
        }
        let ms = ThreadRelationships.subagentElapsedMs(status: row.status, startedAt: row.startedAt, completedAt: row.completedAt, nowMs: nowMs)
        let failed = row.status == "failed"
        let label = attention ?? ThreadRelationships.statusLabel(row.status)
        let showLabel = row.active || failed || row.status == "waiting" || attention != nil || ms == nil
        let time = ms.map { ThreadRelationships.compactElapsed(seconds: Double($0) / 1000) }
        return [showLabel ? label : nil, time].compactMap { $0 }.joined(separator: " · ")
    }

    func configure(_ row: ThreadSubagentsOverview.Row) {
        self.row = row
        title.text = row.title
        childCount.text = row.childCount > 0 ? "\(row.childCount)" : ""
        fork.isHidden = row.childCount == 0
        meta.text = metaText
        phases.text = phaseText
        setAccessibilityRole(row.childThreadId == nil ? .group : .button)
        setAccessibilityLabel(row.childThreadId == nil ? row.title : "Open \(row.title)")
        setAccessibilityHelp(Self.trailingText(row, nowMs: SubagentClock.nowMs))
        restyle(); tick(); needsLayout = true
    }

    func stop() { LabelClock.shared.cancel(self); tooltip?.hide(); arm(false) }
    // Elapsed times run only while the row is in a window and nothing above it is hidden. AppKit sends the hide and
    // unhide calls to every view under the one that changed.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { stop() } else { tick() } }
    override func viewDidHide() { super.viewDidHide(); stop() }
    override func viewDidUnhide() { super.viewDidUnhide(); tick() }

    func pressStop() {
        guard redesign else { onStop?(); return }
        arm(true)
    }

    private func arm(_ on: Bool) {
        disarmWork?.cancel(); disarmWork = nil
        if on {
            let work = DispatchWorkItem { [weak self] in self?.arm(false) }
            disarmWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.armedWindow, execute: work)
        }
        guard armed != on else { return }
        armed = on
        restyle(); needsLayout = true
    }
    /// The trailing text, then a tick when its elapsed time next changes, only while it runs and shows.
    func tick() {
        guard let row else { return }
        let now = SubagentClock.nowMs
        let text = Self.trailingText(row, nowMs: now)
        if trailing.text != text { trailing.text = text; needsLayout = true }
        guard row.active, window != nil, !isHiddenOrHasHiddenAncestor,
              let ms = ThreadRelationships.subagentElapsedMs(status: row.status, startedAt: row.startedAt, completedAt: row.completedAt, nowMs: now)
        else { LabelClock.shared.cancel(self); return }
        LabelClock.shared.schedule(self, in: Double(ThreadRelationships.msUntilElapsedChanges(ms, compact: true)) / 1000) { [weak self] in self?.tick() }
    }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        if !state.hovered { arm(false) }
        restyle(); needsLayout = true
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    override func performAction() { if row?.childThreadId != nil || row?.remote != nil { super.performAction() } }

    private func restyle() {
        guard let row else { return }
        let redesign = redesign
        let key = "\(driver)|\(redesign)"
        if key != glyphKey {
            glyph?.removeFromSuperview()
            let v: NSView = driver.isEmpty ? IconView(name: .bot, size: 14, strokeColor: TL.c(\.mutedForeground))
                : redesign ? ProviderIcon.make(driver: driver, displayName: driver, size: 16, color: TL.c(\.mutedForeground), model: true)
                : ProviderIcon.make(driver: driver, displayName: driver, size: 14)
            glyph = v; glyphKey = key; addSubview(v)
        }
        // Redesign draws the glyph bare, without T3's disc (the user, 2026-10-22).
        avatar.isHidden = redesign
        avatar.fill = TL.c(\.muted); avatar.border = TL.c(\.border, 0.7)
        title.font = TL.font(14, redesign ? .regular : .medium)
        title.color = TL.c(\.foreground)
        childCount.color = TL.c(\.mutedForeground); fork.strokeColor = TL.c(\.mutedForeground)
        let failed = row.status == "failed"
        trailing.color = row.request != nil || row.active ? (redesign ? TL.c(\.mutedForeground) : TL.c(\.info))
            : failed ? TL.c(\.destructive) : TL.c(\.mutedForeground)
        if row.request != nil { trailing.color = TL.c(\.warningForeground) }
        meta.color = failed ? TL.c(\.destructive, 0.9) : TL.c(\.mutedForeground, 0.85)
        phases.color = TL.c(\.mutedForeground)
        elbow.fillColor = nil
        elbow.strokeColor = TL.c(\.border, 0.7).cgColor(in: self)
        elbow.lineWidth = 1
        let lit = state.hovered && row.childThreadId != nil
        if redesign {
            layer?.cornerRadius = RedesignTokens.Radius.control
            layer?.backgroundColor = lit ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: effectiveAppearance.isDark).cgColor : nil
        } else {
            layer?.cornerRadius = 6
            layer?.backgroundColor = lit ? TL.c(\.accent, 0.5).cgColor(in: self) : nil
        }
        // The actions take the trailing text's place while the pointer is over the row.
        let actions = state.hovered && (onStop != nil || onOpenInMain != nil)
        trailing.isHidden = actions
        confirmStop.isHidden = !(armed && onStop != nil)
        stopButton.isHidden = !(state.hovered && onStop != nil) || armed
        openButton.isHidden = !(state.hovered && onOpenInMain != nil)
        if armed { layer?.backgroundColor = TL.c(\.destructive, 0.08).cgColor(in: self) }
    }

    override func layout() {
        super.layout()
        // `paddingLeft: 0.5 + depth * 1.25rem`, then the avatar and `gap-2.5`.
        let left = 8 + depth * 20
        avatar.frame = NSRect(x: left, y: 6, width: 24, height: 24)
        glyph?.frame = redesign ? NSRect(x: left + 4, y: 10, width: 16, height: 16) : NSRect(x: left + 5, y: 11, width: 14, height: 14)
        let textX = left + 24 + 10
        var right = bounds.width - 8
        if !confirmStop.isHidden {
            let w = ceil(confirmStop.fittingSize.width)
            confirmStop.frame = NSRect(x: right - w, y: 6, width: w, height: 20); right -= w + 2
        }
        for b in [openButton, stopButton] where !b.isHidden { b.frame = NSRect(x: right - 20, y: 6, width: 20, height: 20); right -= 22 }
        let tw = ceil(trailing.textWidth)
        trailing.frame = NSRect(x: bounds.width - 8 - tw, y: 8, width: tw, height: 16)
        if !trailing.isHidden { right = min(right, trailing.frame.minX - 6) }
        var x = textX
        let countW = fork.isHidden ? 0 : 12 + 2 + ceil(childCount.textWidth) + 6
        let titleW = min(ceil(title.textWidth), max(0, right - x - countW))
        title.frame = NSRect(x: x, y: 6, width: titleW, height: 20)
        x += titleW + 6
        fork.frame = NSRect(x: x, y: 10, width: 12, height: 12)
        childCount.frame = NSRect(x: x + 14, y: 8, width: ceil(childCount.textWidth), height: 16)
        meta.frame = NSRect(x: textX, y: 26, width: max(0, bounds.width - 8 - textX), height: 16)
        phases.frame = NSRect(x: textX, y: meta.text.isEmpty ? 26 : 42, width: max(0, bounds.width - 8 - textX), height: 16)
        // A nested row's elbow back to its parent's column.
        if depth > 0 {
            let x0 = 8 + (depth - 1) * 20 + 12
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x0, y: 0))
            path.addLine(to: CGPoint(x: x0, y: 14))
            path.addLine(to: CGPoint(x: x0 + 8, y: 14))
            elbow.path = path
        } else {
            elbow.path = nil
        }
    }
    override var isFlipped: Bool { true }
}

/// A 20pt icon button for the row's hover actions (`icon-micro`).
final class IconButtonLike: ControlView {
    private let icon: IconView
    init(icon name: IconName, label: String) {
        icon = IconView(name: name, size: name == .square ? 12 : 14)
        super.init(frame: .zero)
        scalesWhenPressed = false
        wantsLayer = true
        addSubview(icon)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        icon.strokeColor = icon.name == .square ? TL.c(\.destructive) : (state.hovered ? TL.c(\.foreground) : TL.c(\.mutedForeground))
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        layer?.cornerRadius = redesign ? RedesignTokens.Radius.control : 4
        layer?.backgroundColor = state.hovered
            ? (redesign ? RedesignTokens.State.fill(RedesignTokens.State.hover, dark: effectiveAppearance.isDark).cgColor : TL.c(\.accent).cgColor(in: self))
            : nil
    }
    override func layout() {
        super.layout()
        let s: CGFloat = icon.name == .square ? 12 : 14
        icon.frame = NSRect(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2, width: s, height: s)
    }
}

/// Loading, empty and failed (ThreadSubagentsPanel.tsx:912-944 at 6316).
final class SubagentsPanelPlaceholder: DSView {
    enum State { case loading, empty, failed }
    var state: State = .loading { didSet { update() } }
    var onRetry: (() -> Void)?
    private let icon = IconView(name: .bot, size: 24)
    private let text = LabelView("", font: TL.font(14, .medium))
    private let retry = ButtonView("Retry", variant: .outline, size: .xs)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        text.lineHeight = 20
        text.alignment = .center
        for v in [icon, text, retry] as [NSView] { addSubview(v) }
        retry.action = { [weak self] in self?.onRetry?() }
        update()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    private func update() {
        icon.isHidden = state == .loading
        text.text = switch state {
        case .loading: "Loading…"
        case .empty: "No subagents yet"
        case .failed: "Could not load subagents"
        }
        text.font = state == .loading ? TL.font(12) : TL.font(14, .medium)
        retry.isHidden = state != .failed
        restyle(); needsLayout = true
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        icon.strokeColor = TL.c(\.mutedForeground, 0.6)
        text.color = state == .loading ? TL.c(\.mutedForeground) : TL.c(\.foreground)
    }
    override func layout() {
        super.layout()
        let total: CGFloat = (icon.isHidden ? 0 : 24 + 8) + 20 + (retry.isHidden ? 0 : 8 + 24)
        // DSView is flipped: icon, text and Retry run top down.
        var y = (bounds.height - total) / 2
        if !icon.isHidden { icon.frame = NSRect(x: (bounds.width - 24) / 2, y: y, width: 24, height: 24); y += 24 + 8 }
        text.frame = NSRect(x: 12, y: y, width: bounds.width - 24, height: 20)
        y += 20 + 8
        if !retry.isHidden {
            let w = retry.intrinsicContentSize.width
            retry.frame = NSRect(x: (bounds.width - w) / 2, y: y, width: w, height: 24)
        }
    }
}

extension SubagentCardPresentation {
    /// The panel row's hover card: the same card the timeline shows.
    init(overview row: ThreadSubagentsOverview.Row, driver: String) {
        self.init(agent: ProjectedSubagent(id: row.recordId ?? row.key, childThreadId: row.childThreadId, origin: "app_owned", driver: driver,
                                           providerInstanceId: row.providerInstanceId, title: row.title, model: row.model,
                                           status: row.status, progress: row.preview, result: row.preview,
                                           startedAt: row.startedAt, completedAt: row.completedAt), title: row.title)
    }
}
