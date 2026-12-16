import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The Workflows page (6316 components/workflows/WorkflowsPage.tsx, WorkflowInbox.tsx; T3 #48616 b338d3de25 and its
/// follow-ups). The 52pt header with `Needs you` / `All runs` and Definitions, then one environment's runs as one
/// workspace: the list beside the picked row, a question decided in place. The app's controller owns the
/// subscription and feeds `content`; the page holds only its picks.
public final class WorkflowsPageView: DSView, DitherBandPage {
    /// Redesign: the title, the scope and Definitions sit in the tab band as pills, as on Pull requests and Issues.
    public var bandLeading: DitherStripLeading? { bandTitle }
    public var bandTrailing: NSView? { bandControls }
    private let bandTitle = DitherThreadTitleView()
    private let bandControls = WorkflowsBandControls()
    public enum Content: Equatable {
        case loading
        case failed(String)
        /// `turnedOff` (WorkflowsPage.tsx:74-78): connected servers have workflows off in Labs.
        case off
        /// The connected server has no Workflows switch in Labs at all: its version predates workflows. Redesign
        /// names it and offers its update; the default themes show `off` as T3 does.
        case unsupported(ServerUpdateRoute)
        case noEnvironment
        case runs(WorkflowRunsSnapshot)
    }

    /// The run picked by its address (`search.run`), or nil for the page's own choice.
    public var selectedRunId: String? { didSet { if selectedRunId != oldValue { inbox.selectedRunId = selectedRunId } } }
    public var content: Content = .loading { didSet { if content != oldValue { rebuild() } } }
    /// The detail run's steps (`workflows.get`), nil while they load.
    public var detail: WorkflowRunDetail? { didSet { inbox.detail = detail } }
    public var detailError: String? { didSet { inbox.detailError = detailError } }
    /// Answer, resume and cancel need `orchestration:operate` (clientRpcPermissions.ts:90-92).
    public var canOperate = true { didSet { inbox.canAnswer = canOperate } }
    /// This client's auth session on the run's server, so its own answers read "You" (`isOwnWorkflowAnswer`).
    public var ownSessionId: String? { didSet { inbox.ownSessionId = ownSessionId } }
    /// `view=queue` (WorkflowsPage.tsx:102): Needs you; All runs otherwise, which is where the page opens.
    public var needsYou = false {
        didSet {
            guard needsYou != oldValue else { return }
            scope.selectedIndex = needsYou ? 0 : 1
            bandControls.scope.selectedIndex = scope.selectedIndex
            inbox.allRuns = !needsYou
        }
    }

    public var onSelect: ((String?) -> Void)?
    public var onOpenSettings: (() -> Void)?
    /// The unsupported state's button: update the server, or open Environments.
    public var onUpdateServer: (() -> Void)?
    public var onOpenURL: ((String) -> Void)?
    /// Answers a question; the completion gets an error message on failure.
    public var onAnswer: ((_ runId: String, _ name: String, _ choice: String, _ reason: String?, _ done: @escaping @MainActor (String?) -> Void) -> Void)?
    public var onCancelRun: ((String) -> Void)?
    /// Resumes a paused run (`workflows.resume`); the completion gets an error message on failure.
    public var onResume: ((String, @escaping @MainActor (String?) -> Void) -> Void)?
    /// Opens an agent's or a question's thread.
    public var onOpenThread: ((WorkflowThreadTarget) -> Void)?
    /// Opens the definition files (WorkflowsPage.tsx:335-347); the button shows only while it is set and the page
    /// has an environment.
    public var onOpenDefinitions: (() -> Void)? { didSet { needsLayout = true } }
    /// `<Button size="sm" variant="outline"><FileCode2Icon />Definitions</Button>`.
    private let definitions = ButtonView("Definitions", icon: .fileCode2, variant: .outline, size: .sm)
    /// `<ToggleGroup aria-label="How to show workflows" size="sm">` (WorkflowsPage.tsx:316-334).
    private let scope = ToggleGroupView(variant: .segmented, items: [("Needs you", nil), ("All runs", nil)], selected: 1)

    public let header = SettingsHeaderView()
    public let toasts = ToastViewport()
    /// Escape with nothing of the inbox's own to close (`useEscapeToGoBack`).
    public var onEscape: (() -> Void)? { didSet { inbox.onEscape = onEscape } }
    /// The run whose steps the detail shows changed, so they are read (`workflows.get`).
    public var onShownRunChange: ((String?) -> Void)?
    public var shownRunId: String? { inbox.detailRunId }
    let inbox = WorkflowInboxView()
    private var empty: EmptyView?
    private let loadingLabel = LabelView("Loading workflow runs…", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        header.plainTitle = "Workflows"
        bandTitle.set(project: "", title: "Workflows")
        bandControls.definitions.toggle.action = { [weak self] in self?.onOpenDefinitions?() }
        bandControls.definitions.toggle.setAccessibilityLabel("Definitions")
        for g in [scope, bandControls.scope] {
            g.setAccessibilityLabel("How to show workflows")
            // Clicking the pressed item keeps it: one of the two always shows.
            g.onChange = { [weak self] i in
                guard let self else { return }
                if let i { self.needsYou = i == 0 } else { g.selectedIndex = self.needsYou ? 0 : 1 }
            }
        }
        loadingLabel.lineHeight = 20
        inbox.isHidden = true
        for v in [inbox, loadingLabel, header, toasts] as [NSView] { addSubview(v) }
        header.addSubview(scope)
        header.addSubview(definitions)
        definitions.action = { [weak self] in self?.onOpenDefinitions?() }
        toasts.layer?.zPosition = 3
        inbox.allRuns = true
        inbox.onOpenRun = { [weak self] in self?.onSelect?($0) }
        inbox.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
        inbox.onAnswer = { [weak self] a, b, c, d, e in self?.onAnswer?(a, b, c, d, e) }
        inbox.onCancelRun = { [weak self] in self?.onCancelRun?($0) }
        inbox.onResume = { [weak self] id, done in self?.onResume?(id, done) }
        inbox.onOpenThread = { [weak self] in self?.onOpenThread?($0) }
        inbox.onOpenDefinitions = { [weak self] in self?.onOpenDefinitions?() }
        inbox.onDetailRunChange = { [weak self] in self?.onShownRunChange?($0) }
        rebuild()
    }

    public override var acceptsFirstResponder: Bool { true }
    /// The list takes the keys while it shows.
    public override func becomeFirstResponder() -> Bool {
        if !inbox.isHidden { DispatchQueue.main.async { [weak self] in self?.inbox.focusList() } }
        return true
    }
    public override func cancelOperation(_ sender: Any?) { onEscape?() }

    // MARK: Model

    func rebuild() {
        empty?.removeFromSuperview()
        empty = nil
        loadingLabel.isHidden = content != .loading
        var showList = false
        switch content {
        case .loading: break
        case .failed(let message): showEmpty("Could not load workflow runs", message)
        case .off: showEmpty("Workflows are off", "Turn them on for this server in Settings → Labs.", action: true)
        case .unsupported(let route):
            if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) {
                showEmpty("Workflows need a newer server", route.message(for: "workflows"), update: route)
            } else {
                showEmpty("Workflows are off", "Turn them on for this server in Settings → Labs.", action: true)
            }
        case .noEnvironment: showEmpty("No environment connected", "Connect an environment to see its workflow runs.")
        case .runs(let s):
            if s.runs.isEmpty && s.workflows.isEmpty {
                if selectedRunId != nil { showEmpty("This run is not here", "This environment has no run with that link.") }
                else {
                    showEmpty("No workflow runs yet",
                              "A workflow ties agents, code, schedules and questions to you into one run that survives restarts. Write one under Definitions, or ask an agent to.",
                              guide: true)
                }
            } else {
                showList = true
                inbox.snapshot = s
            }
        }
        inbox.isHidden = !showList
        needsLayout = true
    }

    private func showEmpty(_ title: String, _ message: String, action: Bool = false, guide: Bool = false, update: ServerUpdateRoute? = nil) {
        let e = EmptyView(title: title, message: message, icon: .workflow)
        if let update {
            let b = ButtonView(update.buttonTitle, variant: .outline, size: .sm)
            b.action = { [weak self] in self?.onUpdateServer?() }
            e.content = b
        } else if action {
            let b = ButtonView("Open Settings → Labs", variant: .outline, size: .sm)
            b.action = { [weak self] in self?.onOpenSettings?() }
            e.content = b
        } else if guide {
            let b = ButtonView("Read the guide", variant: .outline, size: .sm)
            b.action = { [weak self] in self?.onOpenURL?(WorkflowRuns.guideURL) }
            e.content = b
        } else if selectedRunId != nil, title == "This run is not here" {
            let b = ButtonView("Back to the runs", variant: .outline, size: .sm)
            b.action = { [weak self] in self?.onSelect?(nil) }
            e.content = b
        }
        addSubview(e, positioned: .below, relativeTo: header)
        empty = e
    }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        // Redesign: the title and the page's controls sit in the tab band above the page, so the page starts at its top.
        let band = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        header.isHidden = band
        header.frame = NSRect(x: 0, y: 0, width: w, height: 52)
        var unsupported = false
        if case .unsupported = content { unsupported = true }
        let hasEnvironment = !(content == .noEnvironment || content == .off || unsupported)
        definitions.isHidden = onOpenDefinitions == nil || !hasEnvironment
        scope.isHidden = !hasEnvironment
        let controlsHidden = !band || !hasEnvironment
        bandControls.definitions.isHidden = definitions.isHidden
        if bandControls.isHidden != controlsHidden { bandControls.isHidden = controlsHidden; bandControls.superview?.needsLayout = true }
        // `WorkspacePageHeader` `gap-2`, its controls at the end.
        var right = w - 20
        if !definitions.isHidden {
            let dw = definitions.fittingSize.width
            definitions.frame = NSRect(x: right - dw, y: (52 - 28) / 2, width: dw, height: 28)
            right -= dw + 8
        }
        let ss = scope.intrinsicContentSize
        scope.frame = NSRect(x: right - ss.width, y: (52 - ss.height) / 2, width: ss.width, height: ss.height)
        toasts.frame = ToastViewport.frame(in: bounds, dither: band)
        // The header's `border-b` is its own last row (WorkspacePageHeader, border-box).
        let top: CGFloat = band ? 0 : 52
        let body = NSRect(x: 0, y: top, width: w, height: max(0, h - top))
        loadingLabel.frame = NSRect(x: 24, y: body.minY + 24, width: max(0, w - 48), height: 20)
        if let empty, band {
            // Redesign's state centers itself in the page. Sized to its fitting width, which has no width to wrap to,
            // it came out a few points wide and drew its button as a 1pt line through the label.
            empty.frame = body
        } else if let empty {
            let size = empty.fittingSize
            empty.frame = NSRect(x: body.midX - min(size.width, w) / 2, y: body.midY - size.height / 2, width: min(size.width, w), height: size.height)
        }
        inbox.frame = body
    }

    public override var wantsUpdateLayer: Bool { false }
    public override func draw(_ dirtyRect: NSRect) {
        // Redesign lies on the art under the pages' scrim, as Pull Requests does, and draws no rule under a header.
        guard !ThemeRuntime.isDither(dark: effectiveAppearance.isDark) else { return }
        Themed.color(\.background).setFill()
        bounds.fill()
        Themed.color(\.border).setFill()
        NSRect(x: 0, y: 51, width: bounds.width, height: 1).fill()
    }
    public override var isFlipped: Bool { true }
    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; needsLayout = true }
}

/// Redesign's band controls: the scope as its segmented control, then the Definitions pill.
final class WorkflowsBandControls: DSView {
    let scope = ToggleGroupView(variant: .segmented, items: [("Needs you", nil), ("All runs", nil)], selected: 1)
    let definitions = DitherBandControls(button: ButtonView("Definitions", icon: .fileCode2, variant: .ghost, size: .xs))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = false
        addSubview(scope)
        addSubview(definitions)
    }

    override var intrinsicContentSize: NSSize {
        let s = scope.intrinsicContentSize, d = definitions.isHidden ? .zero : definitions.intrinsicContentSize
        return NSSize(width: s.width + (definitions.isHidden ? 0 : RedesignTokens.Space.s + d.width), height: DitherTabStripView.tabHeight)
    }

    override func layout() {
        super.layout()
        let s = scope.intrinsicContentSize
        scope.frame = NSRect(x: 0, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        let d = definitions.intrinsicContentSize
        definitions.frame = NSRect(x: s.width + RedesignTokens.Space.s, y: 0, width: d.width, height: bounds.height)
    }
}

final class WorkflowsDocument: DSView {
    override var isFlipped: Bool { true }
    /// A rule the document draws, such as the line over "What the run did".
    var rule: NSRect? { didSet { if rule != oldValue { needsDisplay = true } } }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard let rule else { return }
        (ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        rule.fill()
    }
}

/// `WorkflowChip` (WorkflowRunFeed.tsx:138-161): a 16pt square, two letters at `text-4xs` bold, in one of five tones.
final class WorkflowChipView: DSView {
    static let tones = ["sky", "violet", "amber", "emerald", "rose"]
    private let label = LabelView("", font: DSFont.ui(8, weight: .bold))
    var name = "" { didSet { if name != oldValue { sync() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.alignment = .center
        label.lineHeight = 16
        addSubview(label)
        setAccessibilityElement(false)
    }

    private func sync() { label.text = WorkflowRuns.chip(name).letters; needsDisplay = true }

    override func layout() { super.layout(); label.frame = bounds }
    override var isFlipped: Bool { true }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let tone = Self.tones[WorkflowRuns.chip(name).tone]
        let dark = effectiveAppearance.isDark
        Themed.base("\(tone)-500").withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: DesignGeometry.radius(4, in: self), yRadius: DesignGeometry.radius(4, in: self)).fill()
        label.color = Themed.base("\(tone)-\(dark ? 300 : 700)")
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// `WorkflowStateWord` (WorkflowRunFeed.tsx:163-189): the thread list's colours for the same states.
final class WorkflowStateWordView: DSView {
    private let label = LabelView("", font: DSFont.ui(12, weight: .medium))
    private var tone: WorkflowRunTone = .quiet

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = 16
        // Its right edge is the row's, whatever rounding the width took.
        label.alignment = .right
        addSubview(label)
    }

    func set(_ node: WorkflowRunNode) {
        let s = WorkflowRuns.state(node)
        tone = s.tone
        label.text = s.word
        label.color = Self.color(s.tone)
        setAccessibilityLabel(s.word)
        needsLayout = true
        needsDisplay = true
    }

    static func color(_ tone: WorkflowRunTone) -> NSColor {
        switch tone {
        case .input: Themed.color(\.warningForeground)
        case .failed: Themed.color(\.destructive)
        case .working: Themed.color(\.infoForeground)
        case .quiet: Themed.color(\.mutedForeground)
        case .done: Themed.color(\.successForeground)
        }
    }

    /// `gap-1`, a `size-1.5` dot or `size-3` check before the word.
    private var markWidth: CGFloat { tone == .working ? 6 + 4 : tone == .done ? 12 + 4 : 0 }
    var width: CGFloat { markWidth + ceil(label.textWidth) + 1 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: markWidth, y: (bounds.height - 16) / 2, width: bounds.width - markWidth, height: 16)
    }
    override var isFlipped: Bool { true }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.midY
        switch tone {
        case .working:
            Themed.color(\.info).setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: mid - 3, width: 6, height: 6)).fill()
        case .done:
            Self.color(.done).set()
            let p = NSBezierPath()
            p.lineWidth = 1.5
            p.move(to: NSPoint(x: 2, y: mid))
            p.line(to: NSPoint(x: 4.75, y: mid + 2.75))
            p.line(to: NSPoint(x: 10, y: mid - 2.75))
            p.stroke()
        default: break
        }
    }
}
