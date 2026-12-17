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
        /// The environment picked in the select is not connected (WorkflowsPage.tsx:381-385).
        case away(String)
        case runs(WorkflowRunsSnapshot)
    }

    /// The run picked by its address (`search.run`), or nil for the page's own choice.
    public var selectedRunId: String? { didSet { if selectedRunId != oldValue { inbox.selectedRunId = selectedRunId } } }
    public var content: Content = .loading { didSet { if content != oldValue { rebuild() } } }
    /// The detail run's steps (`workflows.get`), nil while they load.
    public var detail: WorkflowRunDetail? { didSet { inbox.detail = detail } }
    public var detailError: String? { didSet { inbox.detailError = detailError } }
    /// The shown run's parent when the listing lacks it, as an older parent drops out (6360 WorkflowRunFeed.tsx, #49903).
    public var unlistedParent: WorkflowRun? { didSet { inbox.unlistedParent = unlistedParent } }
    /// Answer, resume and cancel need `orchestration:operate` (clientRpcPermissions.ts:90-92).
    public var canOperate = true { didSet { inbox.canAnswer = canOperate } }
    /// This client's auth session on the run's server, so its own answers read "You" (`isOwnWorkflowAnswer`).
    public var ownSessionId: String? { didSet { inbox.ownSessionId = ownSessionId } }
    /// An agent step's provider and model, from its thread's shell.
    public var agentModel: ((WorkflowThreadTarget) -> WorkflowAgentModel?)? { didSet { inbox.agentModel = agentModel } }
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
    /// The issue's or pull request's own view, shown over the run (WorkflowReferences.tsx:150-204); nil shows the
    /// card for a kind with no view (:177-203).
    public var linkedView: ((WorkflowRunSubject) -> NSView?)? { get { inbox.linkedView } set { inbox.linkedView = newValue } }
    /// An agent's thread over the run (WorkflowThreadPane.tsx); nil opens it with `onOpenThread`.
    public var threadView: ((WorkflowThreadTarget) -> NSView?)? { get { inbox.threadView } set { inbox.threadView = newValue } }
    /// "Open on its own page" for an item over the run (WorkflowReferences.tsx:101-151), nil for a kind with no page.
    public var linkedPage: ((WorkflowRunSubject) -> (() -> Void)?)? { get { inbox.linkedPage } set { inbox.linkedPage = newValue } }
    public var onCloseLinked: (() -> Void)? { get { inbox.onCloseLinked } set { inbox.onCloseLinked = newValue } }
    public func closeLinked() { inbox.closeLinked() }
    /// Opens the definition files (WorkflowsPage.tsx:335-347); the button shows only while it is set and the page
    /// has an environment.
    public var onOpenDefinitions: (() -> Void)? { didSet { needsLayout = true } }
    /// A right click on the open definition file's name: (file, the name's view, the event).
    public var onFileMenu: ((String, NSView, NSEvent) -> Void)?
    /// `<Button size="sm" variant="outline"><FileCode2Icon />Definitions</Button>`.
    private let definitions = ButtonView("Definitions", icon: .fileCode2, variant: .outline, size: .sm)
    /// `<ToggleGroup aria-label="How to show workflows" size="sm">` (WorkflowsPage.tsx:316-334).
    private let scope = ToggleGroupView(variant: .segmented, items: [("Needs you", nil), ("All runs", nil)], selected: 1)

    public let header = SettingsHeaderView()
    public let toasts = ToastViewport()
    /// Escape with nothing of the inbox's own to close (`useEscapeToGoBack`).
    public var onEscape: (() -> Void)? { didSet { inbox.onEscape = onEscape } }

    /// The runs, or the definition files (`search.definitions`, `search.file`, WorkflowsPage.tsx:50-52).
    public enum Mode: Equatable, Sendable { case runs, definitions(file: String?) }
    public private(set) var mode: Mode = .runs
    /// The page moved between the runs, the file list and a file; the controller reads the files for it.
    public var onModeChange: ((Mode) -> Void)?
    public let definitionsView = WorkflowDefinitionsView()
    private let crumbs = WorkflowsCrumbsView()
    /// The environment select (WorkflowsPage.tsx:265-297): connected servers with workflows on, shown when there is
    /// more than one, or when the one asked for is away or has them off.
    public var environmentChoices: [(id: String, label: String)] = [] { didSet { syncEnvironment() } }
    /// The value the select shows: the environment's name, or the away or turned-off one's.
    public var environmentLabel: String? { didSet { syncEnvironment() } }
    public var showsEnvironment = false { didSet { syncEnvironment() } }
    public var onPickEnvironment: ((String) -> Void)?
    private let environment = SelectView(options: [], size: .sm)
    private let bandEnvironment = SelectView(options: [], variant: .ghost, size: .xs)
    private var editing: Bool { if case .definitions = mode { true } else { false } }
    private var openFile: String? { if case .definitions(let f) = mode { f } else { nil } }

    /// Moves between the runs, the file list and a file. Leaving a changed file asks first (`useBlocker`, :259-268).
    /// `confirmed`: the caller asked already (`leave`).
    public func go(_ next: Mode, confirmed: Bool = false) {
        guard next != mode else { return }
        if confirmed { setMode(next) } else { leave { [weak self] in self?.setMode(next) } }
    }

    /// Runs `then` once any unsaved draft may be dropped: at once without one, after the confirm with one.
    public func leave(_ then: @escaping @MainActor () -> Void) {
        guard definitionsView.hasDraft, let window else { return then() }
        ConfirmCopy.present("Leave without saving? Your changes to this file are lost.", destructive: true, in: window) { yes in
            if yes { then() }
        }
    }

    private func setMode(_ next: Mode) {
        guard next != mode else { return }
        mode = next
        definitionsView.show(file: openFile)
        onModeChange?(next)
        rebuild()
    }

    private func syncEnvironment() {
        let labels = environmentChoices.map(\.label)
        for s in [environment, bandEnvironment] {
            if s.options != labels { s.options = labels }
            s.selectedIndex = environmentChoices.firstIndex { $0.label == environmentLabel }
            s.valueLabels = nil
            if s.selectedIndex == nil { s.placeholder = environmentLabel ?? "" }
        }
        needsLayout = true
        bandControls.showsEnvironment = showsEnvironment
    }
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
        definitionsView.isHidden = true
        addSubview(definitionsView, positioned: .below, relativeTo: header)
        header.addSubview(crumbs)
        crumbs.onRuns = { [weak self] in self?.go(.runs) }
        crumbs.onDefinitions = { [weak self] in self?.go(.definitions(file: nil)) }
        crumbs.onFileMenu = { [weak self] view, event in
            if let self, let file = self.openFile { self.onFileMenu?(file, view, event) }
        }
        definitionsView.onOpen = { [weak self] file in self?.go(.definitions(file: file)) }
        definitionsView.onActionsChange = { [weak self] in self?.placeActions() }
        environment.setAccessibilityLabel("Environment")
        bandEnvironment.setAccessibilityLabel("Environment")
        header.addSubview(environment)
        for s in [environment, bandEnvironment] {
            s.onChange = { [weak self] i in
                guard let self, self.environmentChoices.indices.contains(i) else { return }
                let id = self.environmentChoices[i].id
                self.leave { [weak self] in self?.onPickEnvironment?(id) }
            }
        }
        bandControls.environment.addSubview(bandEnvironment)
        bandControls.environmentControl = bandEnvironment
        bandControls.back.toggle.action = { [weak self] in self?.goUp() }
        syncEnvironment()
        rebuild()
    }

    /// One level up: a file to the list, the list to the runs.
    private func goUp() {
        switch mode {
        case .runs: break
        case .definitions(nil): go(.runs)
        case .definitions: go(.definitions(file: nil))
        }
    }

    /// The open file's status and buttons sit in the header (default themes) or the band (Redesign).
    private func placeActions() {
        let band = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let actions = definitionsView.editor?.actions
        actions?.band = band
        if band { bandControls.fileActions = actions; bandControls.resized() } else {
            bandControls.fileActions = nil
            if let actions, actions.superview !== header { header.addSubview(actions) }
        }
        needsLayout = true
    }

    public override var acceptsFirstResponder: Bool { true }
    /// The list takes the keys while it shows.
    public override func becomeFirstResponder() -> Bool {
        if !inbox.isHidden { DispatchQueue.main.async { [weak self] in self?.inbox.focusList() } }
        return true
    }
    public override func cancelOperation(_ sender: Any?) { if editing { goUp() } else { onEscape?() } }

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
        case .away(let name): showEmpty("\(name) is not connected", "Its workflows show again when it reconnects. Pick another environment to see its runs.")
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
        // The files show in place of whatever the runs would (WorkflowsPage.tsx:363-378); an open file stays while its
        // environment is away, so a draft in it is not lost.
        let files = editing && (hasEnvironment || openFile != nil)
        if files {
            empty?.removeFromSuperview()
            empty = nil
            loadingLabel.isHidden = true
            showList = false
        }
        definitionsView.isHidden = !files
        let appeared = inbox.isHidden && showList
        inbox.isHidden = !showList
        // The keys work in the list, so it takes focus when it appears and no field has it (WorkflowInbox.tsx:944-960).
        if appeared, let window {
            let first = window.firstResponder
            let view = first as? NSView
            if first == nil || first === window || (view?.isDescendant(of: self) == true && !(view is NSText)) { inbox.focusList() }
        }
        crumbs.set(file: openFile, editing: editing)
        header.plainTitle = editing ? "" : "Workflows"
        bandTitle.set(project: editing ? (openFile == nil ? "Workflows" : "Definitions") : "", title: openFile ?? (editing ? "Definitions" : "Workflows"))
        bandControls.back.toggle.title = openFile == nil ? "Workflows" : "Definitions"
        bandControls.editing = editing
        if !editing { definitionsView.editor?.actions.removeFromSuperview(); bandControls.fileActions = nil } else { placeActions() }
        needsLayout = true
    }

    private var hasEnvironment: Bool {
        switch content {
        case .unsupported, .away, .noEnvironment, .off: return false
        default: return true
        }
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
        definitions.isHidden = onOpenDefinitions == nil || !hasEnvironment || editing
        scope.isHidden = !hasEnvironment || editing
        let controlsHidden = !band || !(hasEnvironment || editing)
        bandControls.showsDefinitions = !definitions.isHidden
        bandControls.showsScope = !scope.isHidden
        if bandControls.isHidden != controlsHidden { bandControls.isHidden = controlsHidden; bandControls.superview?.needsLayout = true }
        // `WorkspacePageHeader` `gap-2`, its controls at the end: the select, the file's actions, the scope, Definitions.
        var right = w - 20
        if !definitions.isHidden {
            let dw = definitions.fittingSize.width
            definitions.frame = NSRect(x: right - dw, y: (52 - 28) / 2, width: dw, height: 28)
            right -= dw + 8
        }
        if !scope.isHidden {
            let ss = scope.intrinsicContentSize
            scope.frame = NSRect(x: right - ss.width, y: (52 - ss.height) / 2, width: ss.width, height: ss.height)
            right -= ss.width + 8
        }
        if let actions = definitionsView.editor?.actions, actions.superview === header, editing, !band {
            let aw = actions.intrinsicContentSize.width
            actions.frame = NSRect(x: right - aw, y: (52 - 28) / 2, width: aw, height: 28)
            right -= aw + 8
        }
        environment.isHidden = !showsEnvironment
        if showsEnvironment {
            // `w-auto max-w-72`.
            let ew = min(288, environment.intrinsicContentSize.width)
            environment.frame = NSRect(x: right - ew, y: (52 - 28) / 2, width: ew, height: 28)
            right -= ew + 8
        }
        crumbs.isHidden = !editing
        let cx = header.contentStart
        crumbs.frame = NSRect(x: cx, y: (52 - 28) / 2, width: max(0, right - 4 - cx), height: 28)
        definitionsView.frame = NSRect(x: 0, y: band ? 0 : 52, width: w, height: max(0, h - (band ? 0 : 52)))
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
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if editing { placeActions() }
        needsDisplay = true
        needsLayout = true
    }
}

/// Redesign's band controls. On the runs: the scope as its segmented control, then the Definitions pill. On the
/// files: a pill back up a level, then the open file's status, Delete and Save in one pill. The environment select
/// leads either, in its own pill, when there is more than one environment to pick.
final class WorkflowsBandControls: DSView {
    let scope = ToggleGroupView(variant: .segmented, items: [("Needs you", nil), ("All runs", nil)], selected: 1)
    let definitions = DitherBandControls(button: ButtonView("Definitions", icon: .fileCode2, variant: .ghost, size: .xs))
    /// The band title can't be clicked, so the level above is this pill.
    let back = DitherBandControls(button: ButtonView("Workflows", icon: .chevronLeft, variant: .ghost, size: .xs))
    let environment = WorkflowBandPill()
    weak var environmentControl: SelectView?
    private let actionsPill = WorkflowBandPill()
    var fileActions: WorkflowFileActionsView? {
        didSet {
            guard fileActions !== oldValue else { return }
            if oldValue?.superview === actionsPill { oldValue?.removeFromSuperview() }
            if let fileActions { actionsPill.addSubview(fileActions) }
            resized()
        }
    }
    var editing = false { didSet { if editing != oldValue { resized() } } }
    var showsScope = true { didSet { if showsScope != oldValue { resized() } } }
    var showsDefinitions = true { didSet { if showsDefinitions != oldValue { resized() } } }
    var showsEnvironment = false { didSet { if showsEnvironment != oldValue { resized() } } }
    /// The strip sizes this from its intrinsic width.
    func resized() { invalidateIntrinsicContentSize(); needsLayout = true; superview?.needsLayout = true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = false
        for v in [environment, scope, definitions, back, actionsPill] as [NSView] { addSubview(v) }
        back.toggle.setAccessibilityLabel("Up one level")
    }

    /// The shown parts, left to right, with their widths.
    private var parts: [(NSView, CGFloat)] {
        var out: [(NSView, CGFloat)] = []
        if showsEnvironment, let s = environmentControl { out.append((environment, min(288, s.intrinsicContentSize.width) + 4)) }
        if editing {
            out.append((back, back.intrinsicContentSize.width))
            if let a = fileActions, a.intrinsicContentSize.width > 0 { out.append((actionsPill, a.intrinsicContentSize.width + 4 + 8)) }
        } else {
            if showsScope { out.append((scope, scope.intrinsicContentSize.width)) }
            if showsDefinitions { out.append((definitions, definitions.intrinsicContentSize.width)) }
        }
        return out
    }

    override var intrinsicContentSize: NSSize {
        let p = parts
        return NSSize(width: p.reduce(0) { $0 + $1.1 } + CGFloat(max(0, p.count - 1)) * RedesignTokens.Space.s, height: DitherTabStripView.tabHeight)
    }

    override func layout() {
        super.layout()
        let p = parts
        for v in [environment, scope, definitions, back, actionsPill] as [NSView] { v.isHidden = !p.contains { $0.0 === v } }
        var x: CGFloat = 0
        for (v, w) in p {
            if v === scope {
                let s = scope.intrinsicContentSize
                v.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: w, height: s.height)
            } else {
                v.frame = NSRect(x: x, y: 0, width: w, height: bounds.height)
            }
            x += w + RedesignTokens.Space.s
        }
        if let s = environmentControl { s.frame = NSRect(x: 2, y: ((bounds.height - 24) / 2).rounded(), width: environment.bounds.width - 4, height: 24) }
        if let a = fileActions { a.frame = NSRect(x: 6, y: ((bounds.height - 24) / 2).rounded(), width: a.intrinsicContentSize.width, height: 24) }
    }
}

/// A frosted pill in the tab band that holds the caller's controls, as `DitherBandControls` holds one button.
final class WorkflowBandPill: DSView {
    private let frost = DitherPillSurface()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = false
        frost.radius = RedesignTokens.Radius.control
        addSubview(frost)
    }
    override func layout() { super.layout(); frost.frame = bounds }
}

/// `WorkspaceBreadcrumb` while the files show (WorkflowsPage.tsx:184-250): "Workflows / Definitions / file", 14pt
/// medium with `gap-3`, the levels above as buttons in the muted color that turn to the text color on hover, the
/// current one in the text color, a file name in mono.
final class WorkflowsCrumbsView: DSView {
    var onRuns: (() -> Void)?
    var onDefinitions: (() -> Void)?
    /// A right click on the open file's name (`showFileMenu`, 6360 WorkflowsPage.tsx:155-187).
    var onFileMenu: ((NSView, NSEvent) -> Void)?
    private let runs = WorkflowCrumbButton("Workflows")
    private let definitions = WorkflowCrumbButton("Definitions")
    private let file = LabelView("", font: DSFont.mono(14, weight: .medium), color: Themed.color(\.foreground))
    private let slashes = [LabelView("/", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.iconMuted)),
                           LabelView("/", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.iconMuted))]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        file.lineHeight = 20
        file.truncation = .middle
        for s in slashes { s.lineHeight = 20 }
        for v in [runs, definitions, file] + slashes as [NSView] { addSubview(v) }
        runs.onClick = { [weak self] in self?.onRuns?() }
        definitions.onClick = { [weak self] in self?.onDefinitions?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Workflows breadcrumb")
    }

    func set(file name: String?, editing: Bool) {
        file.text = name ?? ""
        file.isHidden = name == nil
        slashes[1].isHidden = name == nil
        definitions.current = name == nil
        runs.current = !editing
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let y = ((bounds.height - 20) / 2).rounded()
        var x: CGFloat = 0
        var items: [NSView] = [runs, slashes[0], definitions]
        if !file.isHidden { items += [slashes[1], file] }
        for v in items {
            let w: CGFloat
            if let b = v as? WorkflowCrumbButton { w = b.width } else if let l = v as? LabelView, l !== file { w = ceil(l.textWidth) + 1 } else {
                w = max(40, min(ceil(file.textWidth) + 1, bounds.width - x))
            }
            v.frame = NSRect(x: x, y: y, width: w, height: 20)
            x += w + 12
        }
    }
    override var isFlipped: Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        guard !file.isHidden, let onFileMenu, file.frame.contains(convert(event.locationInWindow, from: nil)) else {
            return super.rightMouseDown(with: event)
        }
        onFileMenu(file, event)
    }
}

/// A level above the current one: `text-muted-foreground hover:text-foreground`, a pointer and a press.
final class WorkflowCrumbButton: DSView {
    var onClick: (() -> Void)?
    private let label: LabelView
    var current = false { didSet { restyle() } }
    private var hovered = false { didSet { if hovered != oldValue { restyle() } } }

    init(_ text: String) {
        label = LabelView(text, font: DSFont.ui(14, weight: .medium))
        super.init(frame: .zero)
        label.lineHeight = 20
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityLabel(text)
        restyle()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var width: CGFloat { ceil(label.textWidth) + 1 }
    private func restyle() {
        label.color = Themed.color(current || hovered ? \.foreground : \.mutedForeground)
        setAccessibilityRole(current ? .staticText : .button)
    }
    override func layout() { super.layout(); label.frame = bounds }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { if !current { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) } }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { if current { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) {
        if !current, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { if !current { onClick?() }; return true }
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
