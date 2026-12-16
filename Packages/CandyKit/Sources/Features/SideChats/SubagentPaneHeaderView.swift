import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// A subagent tab's header (`SubagentPaneHeader`, 6316 SideThreadPane.tsx:69-120, 389-470): Back to subagents, the
/// provider glyph with its status dot, the title, the status and compact elapsed time, Stop, Open in main view and
/// Close, in `h-9 gap-1.5 pr-1.5 pl-2`. The elapsed time ticks only while it runs and shows. Redesign's Stop takes
/// two clicks, as in the Subagents panel: the square arms it and a "Stop" button stops it.
public final class SubagentPaneHeaderView: DSView {
    public struct State: Equatable {
        public var title: String
        public var driver: String?
        public var providerName: String
        /// The normalized subagent status (`normalizeSubagentStatus`), nil when nothing says it.
        public var status: String?
        public var startedAt: T3Timestamp?
        public var completedAt: T3Timestamp?
        /// `resolvePanelSubagentStopTarget` gave a target and the user may operate.
        public var canStop: Bool
        public var stopsWorkflow: Bool
        public var stopping: Bool
        public var canOpenInMain: Bool
        public var canGoBack: Bool
        public init(title: String, driver: String? = nil, providerName: String = "", status: String? = nil,
                    startedAt: T3Timestamp? = nil, completedAt: T3Timestamp? = nil, canStop: Bool = false,
                    stopsWorkflow: Bool = false, stopping: Bool = false, canOpenInMain: Bool = false, canGoBack: Bool = true) {
            self.title = title; self.driver = driver; self.providerName = providerName; self.status = status
            self.startedAt = startedAt; self.completedAt = completedAt; self.canStop = canStop
            self.stopsWorkflow = stopsWorkflow; self.stopping = stopping; self.canOpenInMain = canOpenInMain; self.canGoBack = canGoBack
        }
        var running: Bool { status.map(ThreadRelationships.isWorkActive) ?? false }

        /// SideThreadPane.tsx:250-333 at 6316: the parent's subagent record when it has one (`reconcileProjectedSubagentWithShell`
        /// through the panel's row), else the child's own shell (`projectionToTimingSource`), whose queued status reads as pending.
        /// `projection` stands in for a shell the list left out (`thread = shell ?? projection?.thread`).
        public static func make(shell: ThreadShell?, projection: ThreadProjection? = nil, row: ThreadSubagentsOverview.Row?,
                                providers: [ServerProvider], canOperate: Bool, stopping: Bool, canGoBack: Bool) -> State {
            let threadTitle = SideChats.pane(shell: shell, projection: projection, deleted: false).title
            let title = threadTitle.map(ThreadRelationships.subagentDisplayTitle) ?? row?.title ?? "Subagent"
            let instance = shell?.modelSelection.instanceId.rawValue ?? projection?.thread.providerInstanceId?.rawValue ?? row?.providerInstanceId
            let provider = providers.first { $0.instanceId.rawValue == instance }
            let driver = provider?.driver ?? row.flatMap { $0.driver.isEmpty ? nil : $0.driver }
            var status: String?, started: T3Timestamp?, completed: T3Timestamp?
            if let row {
                status = row.status; started = row.startedAt; completed = row.completedAt
            } else if let shell {
                let raw = shell.activityRunStatus?.rawValue ?? (shell.status == .queued ? "pending" : shell.status.rawValue)
                status = ThreadSubagentsOverview.normalize(raw)
                started = shell.activityRunStartedAt.value ?? shell.latestRunStartedAt
                completed = shell.latestRunCompletedAt.value
            }
            let running = status.map(ThreadRelationships.isWorkActive) ?? false
            return State(title: title, driver: driver, providerName: provider?.displayName ?? driver ?? "", status: status,
                         startedAt: started, completedAt: running ? nil : completed,
                         canStop: canOperate && running && (row?.canStop ?? (shell?.activeRunId != nil)),
                         stopsWorkflow: row?.workflow != nil, stopping: stopping, canOpenInMain: shell != nil || projection != nil,
                         canGoBack: canGoBack)
        }
    }

    public var onBack: (() -> Void)?
    public var onStop: (() -> Void)?
    public var onOpenInMain: (() -> Void)?
    public var onClose: (() -> Void)?

    let back = ButtonView(nil, icon: .arrowLeft, variant: .ghostMuted, size: .iconXs)
    let glyph = ThreadRelationshipIconView()
    let titleLabel = LabelView("", font: DSFont.ui(12, weight: .medium))
    let statusLabel = LabelView("", font: TL.tabular(10))
    let stop = ButtonView(nil, icon: .square, variant: .ghostMuted, size: .iconXs)
    /// Redesign's second click.
    let confirmStop = ButtonView("Stop", variant: .destructive, size: .micro)
    let openInMain = ButtonView(nil, icon: .arrowUpRight, variant: .ghostMuted, size: .iconXs)
    let close = ButtonView(nil, icon: .x, variant: .ghostMuted, size: .iconXs)
    private let border = CALayer()
    public private(set) var state = State(title: "Subagent")
    private(set) var armed = false
    private var disarmWork: DispatchWorkItem?
    private var glyphKey = ""
    private var redesign: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.lineHeight = 16
        statusLabel.lineHeight = 16
        stop.iconSize = 12
        stop.fillsIcon = true
        confirmStop.isHidden = true
        back.setAccessibilityLabel("Back to subagents"); back.setTooltip("Back to subagents")
        openInMain.setAccessibilityLabel("Open in main view"); openInMain.setTooltip("Open in main view")
        close.setAccessibilityLabel("Close")
        back.action = { [weak self] in self?.onBack?() }
        openInMain.action = { [weak self] in self?.onOpenInMain?() }
        close.action = { [weak self] in self?.onClose?() }
        stop.action = { [weak self] in self?.pressStop() }
        confirmStop.action = { [weak self] in self?.arm(false); self?.onStop?() }
        border.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(border)
        [back, glyph, titleLabel, statusLabel, stop, confirmStop, openInMain, close].forEach(addSubview)
        apply(state)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public func apply(_ state: State) {
        let old = self.state
        self.state = state
        if !state.canStop || state.stopping { arm(false) }
        titleLabel.text = state.title
        let key = "\(state.driver ?? "")|\(state.status ?? "")"
        if key != glyphKey || old.providerName != state.providerName {
            glyphKey = key
            glyph.configure(driver: state.driver, displayName: state.providerName, fallback: .bot, status: state.status)
        }
        back.isHidden = !state.canGoBack
        openInMain.isHidden = !state.canOpenInMain
        stop.isHidden = !state.canStop
        stop.showsSpinner = state.stopping
        stop.isEnabled = !state.stopping
        let stopLabel = state.stopsWorkflow ? "Stop entire workflow" : "Stop subagent"
        stop.setAccessibilityLabel(stopLabel); stop.setTooltip(stopLabel)
        restyle()
        tick()
        needsLayout = true
    }

    /// "Running · 2m", or the label alone while the timing is unknown.
    static func statusText(_ state: State, nowMs: Int64) -> String {
        guard let status = state.status else { return "" }
        let ms = ThreadRelationships.subagentElapsedMs(status: status, startedAt: state.startedAt,
                                                       completedAt: state.running ? nil : state.completedAt, nowMs: nowMs)
        let time = ms.map { ThreadRelationships.compactElapsed(seconds: Double($0) / 1000) }
        return [ThreadRelationships.statusLabel(status), time].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Stop

    func pressStop() {
        guard redesign else { onStop?(); return }
        arm(true)
    }

    private func arm(_ on: Bool) {
        disarmWork?.cancel(); disarmWork = nil
        if on {
            let work = DispatchWorkItem { [weak self] in self?.arm(false) }
            disarmWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + SubagentPanelRowView.armedWindow, execute: work)
        }
        guard armed != on else { return }
        armed = on
        confirmStop.isHidden = !on
        stop.isHidden = on || !state.canStop
        needsLayout = true
    }

    // MARK: Clock

    /// The status text, then a tick when its elapsed time next changes, only while it runs and shows.
    func tick() {
        let now = SubagentClock.nowMs
        let text = Self.statusText(state, nowMs: now)
        if statusLabel.text != text { statusLabel.text = text; needsLayout = true }
        guard state.running, window != nil, !isHiddenOrHasHiddenAncestor, let status = state.status,
              let ms = ThreadRelationships.subagentElapsedMs(status: status, startedAt: state.startedAt, completedAt: nil, nowMs: now)
        else { LabelClock.shared.cancel(self); return }
        LabelClock.shared.schedule(self, in: Double(ThreadRelationships.msUntilElapsedChanges(ms, compact: true)) / 1000) { [weak self] in self?.tick() }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { LabelClock.shared.cancel(self); arm(false) } else { tick() }
    }
    public override func viewDidHide() { super.viewDidHide(); LabelClock.shared.cancel(self); arm(false) }
    public override func viewDidUnhide() { super.viewDidUnhide(); tick() }

    // MARK: Look

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        let redesign = redesign
        titleLabel.font = DSFont.ui(12, weight: redesign ? .regular : .medium)
        titleLabel.color = TL.c(\.foreground)
        // `text-info` while it runs, `text-destructive` when it failed, else muted. Redesign keeps a running one muted.
        statusLabel.color = state.running ? (redesign ? TL.c(\.mutedForeground) : TL.c(\.info))
            : state.status == "failed" ? TL.c(\.destructive) : TL.c(\.mutedForeground)
        stop.iconColor = TL.c(\.destructive)
        needsDisplay = true
    }

    public override var wantsUpdateLayer: Bool { true }
    public override func updateLayer() {
        // `border-b border-border/60`; Redesign's rim.
        border.backgroundColor = (redesign ? RedesignTokens.Surface.rim(dark: effectiveAppearance.isDark) : TL.c(\.border, 0.6)).cgColor(in: self)
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let cy = (h - 1 - 24) / 2
        var x: CGFloat = 8
        if !back.isHidden { back.frame = NSRect(x: x, y: cy, width: 24, height: 24); x += 24 + 6 }
        glyph.frame = NSRect(x: x, y: (h - 1 - 16) / 2, width: 16, height: 16)
        x += 16 + 6
        var right = bounds.width - 6
        for b in [close, openInMain, stop] where !b.isHidden {
            b.frame = NSRect(x: right - 24, y: cy, width: 24, height: 24)
            right -= 24 + 6
        }
        if !confirmStop.isHidden {
            let w = ceil(confirmStop.fittingSize.width)
            confirmStop.frame = NSRect(x: right - w, y: (h - 1 - 20) / 2, width: w, height: 20)
            right -= w + 6
        }
        if !statusLabel.text.isEmpty {
            let w = ceil(statusLabel.textWidth)
            statusLabel.frame = NSRect(x: right - w, y: (h - 1 - 16) / 2, width: w, height: 16)
            right -= w + 6
        } else {
            statusLabel.frame = .zero
        }
        titleLabel.frame = NSRect(x: x, y: (h - 1 - 16) / 2, width: max(0, right - x), height: 16)
        border.frame = CGRect(x: 0, y: h - 1, width: bounds.width, height: 1)
    }
}
