import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// One environment's live task list (`scheduledTasks.subscribe`).
public enum ScheduledTaskListLoad: Equatable, Sendable {
    case loading
    case loaded([ScheduledTask])
    case failed(String)
}

/// `matchesScheduledTaskScope`: tasks of the scope's environments, and at a project scope only the selected checkouts' tasks.
public enum ScheduledTaskScope {
    public static func matches(_ scope: SettingsScopeState, environmentId: String, projectId: String) -> Bool {
        if case .unavailable = scope.kind { return false }
        guard scope.environmentIds.contains(environmentId) else { return false }
        if scope.isProjectScope { return scope.members.contains { $0.environmentId == environmentId && $0.projectId == projectId } }
        return true
    }
}

/// Settings > Scheduled Tasks (ScheduledTasksSettings.tsx): "Scheduled tasks" with New task, then per environment
/// the task rows (title, prompt, schedule and next run, last run badge, enable switch, the actions menu).
public final class ScheduledTasksSettingsView: ScopedSettingsPage {
    private let list = ScheduledTasksListView()
    /// A task to open once its list arrives (`taskId` from the thread automations panel).
    public var linkedTask: (environmentId: String, taskId: String)?
    private var busy: Set<String> = []
    private weak var activeEditor: ScheduledTaskEditor?

    public init(context: SettingsPageContext) {
        super.init(context: context)
        list.newTask.action = { [weak self] in self?.openEditor(environmentId: nil, task: nil) }
        body = [list]
        anchors["scheduled-tasks"] = list
        binder.add { [weak self] in self?.update() }
    }

    public override func didShow() { context.watchScheduledTasks?(true) }

    private func update() {
        let scope = context.scope
        let environments = scope.environments.filter { scope.environmentIds.contains($0.id) }
        let defaultEnv = scope.representative
        list.newTask.isEnabled = defaultEnv != nil
        let nowMs = TimestampFormat.nowMs()
        if case .unavailable(let message) = scope.kind {
            list.sections = [SettingsSectionView(title: "Unavailable selection", rows: [SettingsRowView(title: message)])]
        } else if environments.isEmpty {
            let empty = EmptyView(title: "No environments available", message: "Connect an environment to manage scheduled tasks.", icon: .clock3)
            list.sections = [UsageEmptyRow(empty)]
        } else {
            list.sections = environments.flatMap { env -> [NSView & SettingsGroupRow] in
                var rows: [any SettingsGroupRow] = []
                var none = false
                let connected = env.connected && env.settings != nil
                switch context.scheduledTasks[env.id] {
                case _ where !connected:
                    rows = [SettingsRowView(title: "Environment disconnected", detail: "Reconnect \(env.label) to view its scheduled tasks.")]
                case .failed(let error):
                    rows = [SettingsRowView(title: "Could not load scheduled tasks", detail: error)]
                case .loaded(let all):
                    let tasks = all.filter { ScheduledTaskScope.matches(scope, environmentId: env.id, projectId: $0.projectId) }
                    if let link = linkedTask, link.environmentId == env.id {
                        if let t = tasks.first(where: { $0.id == link.taskId }) {
                            linkedTask = nil
                            // T3 3814 ScheduledTasksSettings.tsx:385-391: the user's existing editor wins.
                            DispatchQueue.main.async { [weak self] in
                                guard let self, activeEditor == nil else { return }
                                openEditor(environmentId: env.id, task: t)
                            }
                        } else {
                            rows.append(SettingsRowView(title: "Task unavailable", detail: "This task was deleted or belongs to a different project. Check your project filter."))
                        }
                    }
                    if all.isEmpty {
                        // 6316 ScheduledTasksSettings.tsx:802-812 (#53221): an environment with no task at all.
                        none = true
                        let empty = PageEmptyStateView(icon: .calendarClock, title: "No scheduled tasks yet",
                                                       detail: "A task runs a prompt on a schedule, in a project checkout or a new worktree, and shows up in the sidebar as a thread when it runs.")
                        empty.topPadding = 32  // `py-8`
                        empty.bottomPadding = 32
                        rows.append(empty)
                    } else if tasks.isEmpty {
                        rows.append(SettingsRowView(title: "No scheduled tasks", detail: "No tasks match this environment and project selection."))
                    } else {
                        rows += tasks.map { taskRow(env.id, $0, nowMs: nowMs) }
                    }
                default:
                    rows = [SettingsRowView(title: "Loading scheduled tasks…")]
                }
                // 6316 ScheduledTasksSettings.tsx:819-824: examples, then how a run works, under an empty environment.
                let tail: [NSView & SettingsGroupRow] = none ? self.emptyTiles(env.id) : []
                // `hideTitle` with one environment: the card alone.
                if environments.count <= 1 { return [SettingsGroupView(rows: rows) as NSView & SettingsGroupRow] + tail }
                let s = SettingsSectionView(title: env.label, rows: rows)
                let icon = IconView(name: EnvironmentMachineGlyph.icon(env.machine), size: 14, strokeColor: Themed.color(\.foreground, 0.7))
                icon.frame.size = NSSize(width: 14, height: 14)
                s.icon = icon
                return [s as NSView & SettingsGroupRow] + tail
            }
        }
    }

    /// `ScheduledTaskTemplates` and `ScheduledTaskRunTiles` (6316 ScheduledTasksSettings.tsx:239-262, 830-890).
    private func emptyTiles(_ env: String) -> [NSView & SettingsGroupRow] {
        let width = window?.frame.width ?? 1024
        let examples = PageEmptyTilesView(title: "Start from an example", tiles: ScheduledTaskTemplate.all.map { t in
            PageEmptyStateView.Tile(icon: t.icon, title: t.title, detail: t.description, badge: t.badge,
                                    action: ("Use template", { [weak self] in self?.openEditor(environmentId: env, task: nil, template: t.apply) }))
        })
        let runs = PageEmptyTilesView(title: "How a run works", tiles: [
            .init(icon: .alarmClock, title: "On schedule", detail: "The task starts at its time as long as the environment is running."),
            .init(icon: .gitBranch, title: "In its workspace", detail: "A project checkout or a fresh worktree, with the model you chose."),
            .init(icon: .messageSquare, title: "As a thread", detail: "It lands in the sidebar as a thread, like any other run."),
        ])
        examples.viewportWidth = width
        runs.viewportWidth = width
        return [examples, runs]
    }

    private func taskRow(_ env: String, _ t: ScheduledTask, nowMs: Int64) -> NSView & SettingsGroupRow {
        let toggle = SwitchView(isOn: t.enabled)
        toggle.setAccessibilityLabel("Enable \(t.title)")
        toggle.isEnabled = !busy.contains(t.id)
        toggle.onChange = { [weak self] _ in self?.act(env, t, "scheduledTasks.setEnabled", .object(["id": .string(t.id), "enabled": .bool(!t.enabled)])) }
        let more = ButtonView(nil, icon: .ellipsis, variant: .ghost, size: .iconSm).menuTrigger()
        more.setAccessibilityLabel("Actions for \(t.title)")
        more.isEnabled = !busy.contains(t.id)
        more.action = { [weak self, weak more] in
            guard let self, let more else { return }
            var items = [MenuItem("Edit", icon: .pencil) { [weak self] in self?.openEditor(environmentId: env, task: t) }]
            if t.schedule.isWebhook {
                items.append(MenuItem("Deliveries", icon: .inbox) { [weak self] in self?.openDeliveries(env, t) })
            } else {
                items.append(MenuItem("Run now", icon: .play) { [weak self] in self?.act(env, t, "scheduledTasks.runNow", .object(["id": .string(t.id)])) })
            }
            items.append(.separator)
            // Deleting asks first (ScheduledTasksSettings.tsx:810-816, #23578).
            items.append(MenuItem("Delete", icon: .trash2) { [weak self] in
                guard let self else { return }
                let delete: @MainActor () -> Void = { [weak self] in self?.act(env, t, "scheduledTasks.delete", .object(["id": .string(t.id)])) }
                guard let confirm = self.context.confirm else { return delete() }
                confirm("Delete \"\(t.title)\"?\nThis cannot be undone.", true, delete)
            })
            MenuPopupView.show(items, from: more, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none))
        }
        let controls = DSView()
        controls.addSubview(toggle)
        controls.addSubview(more)
        let ts = toggle.intrinsicContentSize
        controls.frame.size = NSSize(width: ts.width + 8 + 28, height: 28)
        toggle.frame = NSRect(x: 0, y: (28 - ts.height) / 2, width: ts.width, height: ts.height)
        more.frame = NSRect(x: ts.width + 8, y: 0, width: 28, height: 28)
        let row = SettingsRowView(title: t.title, detail: nil, control: UsageFixedSizeView(controls))
        // A task bound to a thread links to it (ScheduledTasksSettings.tsx:792-794, 855-873, #31764).
        var link: ScheduledTaskThreadLink?
        if let threadId = t.threadId, t.effectiveThreadMode != "new_thread" {
            let title = context.schedulableThreads?(env).first { $0.id == threadId }?.title.trimmingCharacters(in: .whitespaces) ?? ""
            let l = ScheduledTaskThreadLink(title.isEmpty ? "Open thread" : title)
            l.action = { [weak self] in self?.context.openThread?(env, threadId) }
            link = l
        }
        row.detailView = ScheduledTaskDetailView(task: t, nowMs: nowMs, link: link)
        return row
    }

    /// `act`: toggle, run or delete, with T3's failure toast.
    private func act(_ env: String, _ t: ScheduledTask, _ method: String, _ payload: JSONValue) {
        guard let request = context.request, !busy.contains(t.id) else { return }
        busy.insert(t.id)
        update()
        Task { [weak self] in
            do { _ = try await request(env, method, payload) } catch {
                self?.context.toast?("Could not update scheduled task", ScheduledTaskErrorText.message(error), .error)
            }
            self?.busy.remove(t.id)
            self?.refresh()
        }
    }

    // MARK: Dialogs

    func openEditor(environmentId: String?, task: ScheduledTask?, template: ((inout ScheduledTaskDraft) -> Void)? = nil) {
        guard let env = environmentId ?? context.scope.representative?.id else { return }
        let editor = ScheduledTaskEditor(context: context, environmentId: env, task: task, template: template)
        activeEditor = editor
        editor.present()
    }

    private func openDeliveries(_ env: String, _ t: ScheduledTask) {
        ScheduledTaskDeliveriesDialog(context: context, environmentId: env, task: t).present()
    }
}

/// `TASK_TEMPLATES` (6316 ScheduledTasksSettings.tsx:239-262): starting points while an environment has no tasks.
/// Each opens the editor with its title, its description as the prompt, and its schedule.
@MainActor
struct ScheduledTaskTemplate {
    var icon: IconName, badge: String, title: String, description: String
    var schedule: (inout ScheduledTaskDraft) -> Void

    func apply(_ d: inout ScheduledTaskDraft) {
        schedule(&d)
        d.title = title
        d.prompt = description
    }

    static let all: [ScheduledTaskTemplate] = [
        .init(icon: .package, badge: "Daily at 02:00", title: "Nightly dependency check",
              description: "Update outdated dependencies and open a PR if tests pass.") { $0.timeOfDay = "02:00"; $0.weekdays = Set(0...6) },
        .init(icon: .inbox, badge: "Weekdays at 09:30", title: "Triage new issues",
              description: "Label and summarize issues opened since yesterday.") { $0.timeOfDay = "09:30" },
        .init(icon: .flaskConical, badge: "Every 6 hours", title: "Watch flaky tests",
              description: "Rerun the flaky suite and report tests that failed twice.") { $0.scheduleMode = .interval; $0.intervalMinutes = "360" },
    ]
}

/// Errors from the server read as their `message` (`squashAtomCommandFailure`).
enum ScheduledTaskErrorText {
    static func message(_ error: Error) -> String {
        if let e = error as? LocalizedError, let d = e.errorDescription { return d }
        return "\(error)"
    }
}

/// The machine glyph of an environment section (`EnvironmentMachineIcon`).
enum EnvironmentMachineGlyph {
    static func icon(_ machine: String) -> IconName {
        switch machine {
        case "laptop", "mac-mini", "mac-studio", "desktop": .monitor
        case "cloud": .cloud
        default: .server
        }
    }
}

/// `Empty` in a page body.
final class UsageEmptyRow: DSView, SettingsGroupRow {
    let empty: EmptyView
    init(_ empty: EmptyView) { self.empty = empty; super.init(frame: .zero); addSubview(empty) }
    func height(forWidth width: CGFloat) -> CGFloat { empty.intrinsicContentSize.height }
    override func layout() { super.layout(); empty.frame = bounds }
}

/// The page's plain section: the "Scheduled tasks" header with New task, then the environment sections `space-y-8`.
final class ScheduledTasksListView: DSView, SettingsGroupRow {
    private let title = LabelView("Scheduled tasks", font: DSFont.ui(14), color: Themed.color(\.foreground, 0.7))
    let newTask = ButtonView("New task", icon: .plus, variant: .ghostMuted, size: .xs)
    var sections: [NSView & SettingsGroupRow] = [] {
        didSet { oldValue.forEach { $0.removeFromSuperview() }; sections.forEach(addSubview); needsLayout = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        newTask.iconSize = 12
        addSubview(title)
        addSubview(newTask)
        restyleTitle()
    }

    /// `SettingsSection`'s heading (settingsLayout.tsx:259, `text-base font-semibold text-foreground`) in the modern
    /// themes. Redesign and classic keep the 14pt, 70% heading they had.
    private func restyleTitle() {
        let modern = !ThemeRuntime.isDither(dark: effectiveAppearance.isDark) && !DesignGeometry.usesClassic(self)
        title.font = modern ? DSFont.ui(16, weight: .semibold) : DSFont.ui(14)
        title.lineHeight = modern ? 24 : 20
        title.color = Themed.color(\.foreground, modern ? 1 : 0.7)
        needsLayout = true
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyleTitle() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); restyleTitle() }

    func height(forWidth width: CGFloat) -> CGFloat {
        28 + 10 + sections.reduce(0) { $0 + $1.height(forWidth: width) } + 32 * CGFloat(max(0, sections.count - 1))
    }

    override func layout() {
        super.layout()
        // The section header's `px-3 sm:px-4`.
        let h = title.lineHeight ?? 20
        title.frame = NSRect(x: 16, y: (28 - h) / 2, width: 200, height: h)
        let s = newTask.intrinsicContentSize
        newTask.frame = NSRect(x: bounds.width - 16 - s.width, y: (28 - s.height) / 2, width: s.width, height: s.height)
        var y: CGFloat = 38
        for sec in sections {
            let h = sec.height(forWidth: bounds.width)
            sec.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h + 32
        }
    }
}

/// The bound thread's title as a link, `underline underline-offset-2 hover:text-foreground` in the
/// row's muted 12pt (ScheduledTasksSettings.tsx:855-873).
final class ScheduledTaskThreadLink: ControlView {
    private let label: LabelView

    init(_ title: String) {
        label = LabelView(title, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        scalesWhenPressed = false
        label.lineHeight = 16
        label.underlineDecoration = (offset: 2, thickness: 1)
        addSubview(label)
        setAccessibilityRole(.link)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var preferredWidth: CGFloat { ceil(label.textWidth) + 1 }
    override var acceptsFirstResponder: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        label.color = Themed.color(state.hovered ? \.foreground : \.mutedForeground)
    }
    override func layout() { super.layout(); label.frame = bounds }
}

/// A task row's description and status: the prompt (two lines), then `schedule · Next run in 5m`, the last run
/// badge and its error (`flex flex-wrap items-center gap-2`).
final class ScheduledTaskDetailView: DSView {
    private let prompt = TextBlockView()
    private let status: LabelView
    private let badge: BadgeView?
    private let link: ScheduledTaskThreadLink?
    private let error: LabelView?

    init(task t: ScheduledTask, nowMs: Int64, link: ScheduledTaskThreadLink? = nil) {
        self.link = link
        let when = !t.enabled ? "Paused" : t.schedule.isWebhook ? "Listening"
            : t.nextRunAt != nil ? "Next run \(ScheduledTaskLogic.relativeLabel(t.nextRunAt, nowMs: nowMs))" : "Not scheduled"
        status = LabelView("\(ScheduledTaskLogic.scheduleLabel(t.schedule)) · \(when)", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        status.lineHeight = 16
        // 6316 reads `running` until the run's turn ends (#56811).
        let run = t.reportedRunStatus
        badge = run == "never" ? nil : BadgeView(run, variant: BadgeView.Variant(rawValue: ScheduledTaskLogic.statusTone(run)) ?? .outline)
        error = t.lastRunError.map { e in let l = LabelView(e, font: DSFont.ui(12), color: Themed.color(\.destructive)); l.lineHeight = 16; return l }
        super.init(frame: .zero)
        prompt.text = t.prompt
        prompt.font = DSFont.ui(12)
        prompt.lineHeight = 18
        prompt.color = Themed.color(\.mutedForeground, 0.8)
        prompt.maxLines = 2
        for v in [prompt, status] as [NSView] { addSubview(v) }
        badge.map(addSubview)
        link.map(addSubview)
        error.map(addSubview)
        frame.size = NSSize(width: 576, height: promptHeight(576) + 6 + 18)
    }

    private func promptHeight(_ w: CGFloat) -> CGFloat { min(36, prompt.height(forWidth: min(576, w))) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let h = promptHeight(newSize.width) + 6 + 18
        if abs(frame.height - h) > 0.5 { super.setFrameSize(NSSize(width: newSize.width, height: h)) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let ph = promptHeight(w)
        prompt.frame = NSRect(x: 0, y: 0, width: min(576, w), height: ph)
        var x: CGFloat = 0
        let y = ph + 6
        let sw = min(ceil(status.textWidth) + 1, w)
        status.frame = NSRect(x: 0, y: y + 1, width: sw, height: 16)
        x = sw + 8
        if let badge {
            let s = badge.intrinsicContentSize
            badge.frame = NSRect(x: x, y: y + (18 - s.height) / 2, width: s.width, height: s.height)
            x += s.width + 8
        }
        if let link {
            // `max-w-64 truncate`.
            let lw = min(link.preferredWidth, 256, max(0, w - x))
            link.frame = NSRect(x: x, y: y + 1, width: lw, height: 16)
            x += lw + 8
        }
        error?.frame = NSRect(x: x, y: y + 1, width: max(0, w - x), height: 16)
    }
}

// MARK: - Editor

/// A thread a scheduled task can run in: listed and not archived, from the environment's shell.
public struct ScheduledTaskThreadOption: Equatable, Sendable {
    public var id: String
    public var projectId: String
    public var title: String
    /// ISO, compared as text as T3 does (`localeCompare`).
    public var updatedAt: String
    /// The thread's current model, which a bound task's runs use (#36628).
    public var model: (instanceId: String, model: String)?
    public init(id: String, projectId: String, title: String, updatedAt: String, model: (instanceId: String, model: String)? = nil) {
        self.id = id; self.projectId = projectId; self.title = title; self.updatedAt = updatedAt; self.model = model
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.projectId == b.projectId && a.title == b.title && a.updatedAt == b.updatedAt
            && a.model?.instanceId == b.model?.instanceId && a.model?.model == b.model?.model
    }
}

/// `ScheduledTaskEditorDialog`: Runs on, Name, Project and Workspace, base branch or checkout path, Prompt,
/// Model, the schedule (At a time with weekdays, Every interval, On webhook with URL, age limit and signature),
/// Enabled; Cancel and Create or Save task.
@MainActor
final class ScheduledTaskEditor {
    let context: SettingsPageContext
    var environmentId: String
    let task: ScheduledTask?
    var draft: ScheduledTaskDraft
    private var host: ModalHost?
    private let dialog: DialogView
    private let form = ScheduledTaskFormView()
    private let submit: ButtonView
    private let cancel = ButtonView("Cancel", variant: .outline, size: .sm)
    private var saving = false

    init(context: SettingsPageContext, environmentId: String, task: ScheduledTask?, template: ((inout ScheduledTaskDraft) -> Void)? = nil) {
        self.context = context
        self.environmentId = environmentId
        self.task = task
        draft = task.map(ScheduledTaskLogic.draft) ?? ScheduledTaskDraft()
        template?(&draft)
        dialog = DialogView(title: task == nil ? "New task" : "Edit task",
                            message: "Run a prompt automatically on an interval, at a fixed time, once at a set date, or when a webhook is called.")
        dialog.maxWidth = 576
        submit = ButtonView(task == nil ? "Create task" : "Save task", size: .sm)
        if task == nil { draft.projectId = projects.first?.projectId ?? "" }
        dialog.panelContent = [form]
        dialog.footerButtons = [cancel, submit]
        form.editor = self
        cancel.action = { [weak self] in self?.host?.close() }
        submit.action = { [weak self] in self?.save() }
        form.rebuild()
        context.observe { [weak self] in self?.liveChanged() }
    }

    var environments: [SettingsScopeEnvironment] { context.scope.connected }
    var environment: SettingsScopeEnvironment? { context.scope.environments.first { $0.id == environmentId } }
    var connected: Bool { environment.map { $0.connected && $0.settings != nil } ?? false }
    var load: ScheduledTaskListLoad? { context.scheduledTasks[environmentId] }

    var projects: [SettingsScopeProject.Member] {
        context.scope.projects.flatMap(\.members).filter { $0.environmentId == environmentId
            && ScheduledTaskScope.matches(context.scope, environmentId: environmentId, projectId: $0.projectId) }
    }

    /// The bound thread's title, else what the first run does (ScheduledTasksSettings.tsx:1320-1325).
    var destinationLabel: String {
        if !draft.threadId.isEmpty {
            let title = ((context.schedulableThreads?(environmentId) ?? []) + olderThreads)
                .first { $0.id == draft.threadId }?.title.trimmingCharacters(in: .whitespaces) ?? ""
            return title.isEmpty ? "Thread \(draft.threadId)" : title
        }
        return draft.threadMode == "new_thread" ? "New thread each run" : "Started by the first run"
    }

    /// Older settled threads the title search found while this editor is open (ScheduledTasksSettings.tsx:1524).
    var olderThreads: [ScheduledTaskThreadOption] = []

    /// `scheduledTaskDestinationThreads` (logic.ts:402-423): the project's other listed, unarchived threads, newest first.
    var destinationThreads: [ScheduledTaskThreadOption] {
        let project = selectedProjectId
        let listed = context.schedulableThreads?(environmentId) ?? []
        let ids = Set(listed.map(\.id))
        return (listed + olderThreads.filter { !ids.contains($0.id) })
            .filter { $0.projectId == project && $0.id != draft.threadId }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The server saves and runs `threadMode` (environment.ts:200-201).
    var offersThreadModes: Bool { context.configs[environmentId]?.capabilities.contains("scheduledTaskThreadModes") == true }
    var offersGateScripts: Bool { context.configs[environmentId]?.capabilities.contains("scheduledTaskGateScripts") == true }

    var selectedProjectId: String { draft.projectId.isEmpty ? projects.first?.projectId ?? "" : draft.projectId }

    /// The live task, so a rotated URL shows without reopening; nil once the list says it is gone.
    var liveTask: ScheduledTask? {
        if case .loaded(let tasks) = load { return tasks.first { $0.id == draft.editingId } }
        return task
    }

    var editingTaskMissing: Bool {
        guard draft.editingId != nil, case .loaded(let tasks) = load else { return false }
        return !tasks.contains { $0.id == draft.editingId }
    }

    var providers: [ServerProvider] { context.configs[environmentId]?.providers ?? [] }
    /// The picked project's provider switches apply (ScheduledTasksSettings.tsx:828-832, 2994).
    var catalog: ProviderCatalog { ProviderCatalog(providers, settings: environment?.settings, projectId: selectedProjectId.isEmpty ? nil : selectedProjectId) }

    /// The picked model, else `scheduledTaskDefaultModel`: the project's or environment's default when available,
    /// else the catalog's default model.
    var activeSelection: (instanceId: String, model: String)? {
        if let s = ScheduledTaskLogic.splitModelKey(draft.modelKey) { return s }
        let catalog = self.catalog
        let available = catalog.entries.filter { $0.isSelectable }
        let settings = environment?.settings
        let member = projects.first { $0.projectId == selectedProjectId }
        let configured = settings.map { ProjectSettings.resolve($0, projectId: member?.projectId, legacy: member?.legacy).settings["defaultModelSelection"] }
        for sel in [configured, settings?["defaultModelSelection"]] {
            if let id = sel?["instanceId"]?.stringValue, let model = sel?["model"]?.stringValue,
               available.contains(where: { $0.id.rawValue == id && $0.models.first { $0.slug == model }?.isLegacy != true }) {
                return (id, model)
            }
        }
        for entry in available { if let m = entry.defaultModel ?? entry.models.first?.slug { return (entry.id.rawValue, m) } }
        return nil
    }

    /// Open dialogs keep their controller alive; the views hold it only weakly.
    static var live: [ObjectIdentifier: AnyObject] = [:]

    func present() {
        guard let h = context.presentDialog?(dialog) else { return }
        // A stray click outside would discard the unsaved draft (ScheduledTasksSettings.tsx, 5258 #40708).
        h.closesOnBackdropClick = false
        host = h
        let key = ObjectIdentifier(self)
        Self.live[key] = self
        let previous = h.onDismiss
        h.onDismiss = { previous?(); ScheduledTaskEditor.live[key] = nil }
        refreshFooter()
        DispatchQueue.main.async { [weak self] in self?.form.focusName() }
    }

    private func liveChanged() {
        guard host != nil else { return }
        form.refreshLive()
        refreshFooter()
    }

    func refreshFooter() {
        let loaded: Bool = { if case .loaded = load { return true }; return false }()
        submit.isEnabled = !saving && !editingTaskMissing && connected && loaded
        cancel.isEnabled = !saving
        submit.title = task == nil ? "Create task" : "Save task"
    }

    func changed() {
        form.rebuild()
        dialog.panelContent = [form]
        refreshFooter()
    }

    /// The project's refs, read at save while the base branch is automatic.
    private var automaticRefs: [VcsRef]?

    func selectEnvironment(_ id: String) {
        environmentId = id
        draft.projectId = ""
        draft.modelKey = ""
        draft.baseModelSelection = nil
        draft.baseRef = ""
        draft.startFromOrigin = true
        draft.existingWorktreePath = ""
        context.watchScheduledTasks?(true)
        changed()
    }

    private func report(_ e: ScheduledTaskLogic.ValidationError) {
        for one in e.all { context.toast?(one.copy.title, one.copy.description, .error) }
    }

    private func save() {
        guard !saving, !editingTaskMissing, connected, let request = context.request else { return }
        // An automatic base reads the project's refs first; a failed lookup falls back to `main` (ScheduledTasksSettings.tsx:1534-1546, 5258).
        if draft.workspaceMode == .worktree, draft.baseRef.trimmingCharacters(in: .whitespaces).isEmpty, automaticRefs == nil,
           let cwd = projects.first(where: { $0.projectId == selectedProjectId })?.workspaceRoot {
            saving = true
            refreshFooter()
            let env = environmentId
            Task { [weak self] in
                let page = try? await request(env, VcsRPC.listRefs, VcsRPC.listRefsInput(cwd: cwd, query: "", cursor: nil)).decode(as: VcsListRefsResult.self)
                guard let self else { return }
                self.automaticRefs = page?.refs ?? []
                self.saving = false
                self.save()
                self.automaticRefs = nil
            }
            return
        }
        let input = ScheduledTaskLogic.upsertInput(draft, projectId: selectedProjectId, projectExists: projects.contains { $0.projectId == selectedProjectId },
                                                   selection: activeSelection, storedSecret: liveTask?.webhook?.hasSecret == true,
                                                   threadModes: offersThreadModes, refs: automaticRefs ?? [], gateScripts: offersGateScripts)
        switch input {
        case .failure(let e): report(e)
        case .success(let payload):
            saving = true
            refreshFooter()
            let env = environmentId
            Task { [weak self] in
                do {
                    _ = try await request(env, "scheduledTasks.upsert", payload)
                    self?.host?.close()
                } catch {
                    self?.saving = false
                    self?.refreshFooter()
                    self?.context.toast?("Could not save scheduled task", ScheduledTaskErrorText.message(error), .error)
                }
            }
        }
    }

    func rotate() {
        guard let t = liveTask, let request = context.request, let window = dialog.window else { return }
        let confirm = DialogView(kind: .alertDialog, title: "Rotate this webhook URL?", message: "The current URL stops working.")
        let no = ButtonView("Cancel", variant: .outline)
        let yes = ButtonView("Confirm", variant: .destructive)
        confirm.footerButtons = [no, yes]
        let h = ModalHost.present(confirm, in: window)
        no.action = { [weak h] in h?.close() }
        yes.action = { [weak self, weak h] in
            h?.close()
            guard let self else { return }
            let env = self.environmentId
            Task { [weak self] in
                do { _ = try await request(env, "scheduledTasks.rotateWebhookToken", .object(["id": .string(t.id)])) } catch {
                    self?.context.toast?("Could not rotate webhook URL", ScheduledTaskErrorText.message(error), .error)
                }
            }
        }
    }
}

/// The editor's form: fields stacked `space-y-5`, each a label over its control (`Field`).
final class ScheduledTaskFormView: DSView {
    weak var editor: ScheduledTaskEditor?
    private var rows: [(view: NSView, height: CGFloat)] = []
    private var nameInput: InputView?
    private var webhookField: ScheduledTaskWebhookField?
    /// `DialogPanel` scrolls once the popup reaches the viewport (`max-h-[calc(100dvh-2rem)]` less header and footer).
    private let document = DSView()
    private lazy var scroll = ScrollAreaView(documentView: document, scrollFade: true)
    private var contentHeight: CGFloat { rows.reduce(0) { $0 + $1.height } + 20 * CGFloat(max(0, rows.count - 1)) }
    var maxHeight: CGFloat {
        let host: NSWindow? = window ?? NSApp.keyWindow ?? NSApp.mainWindow
        let available: CGFloat = host?.contentView?.bounds.height ?? 900
        // The popup keeps 16pt from the window edges; its header and footer take about 220pt.
        return max(200, available - 32 - 200)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Inside a dialog: no titlebar inset.
        scroll.scrollView.automaticallyAdjustsContentInsets = false
        scroll.scrollView.contentInsets = NSEdgeInsets()
        addSubview(scroll)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: min(contentHeight, maxHeight)) }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsLayout = true }


    func focusName() { nameInput.map { window?.makeFirstResponder($0) } }

    /// Only the parts that follow the live list.
    func refreshLive() { webhookField?.refresh() }

    private func field(_ label: String, hint: String? = nil, _ control: NSView, height: CGFloat) -> (NSView, CGFloat) {
        (ScheduledTaskFieldView(label, hint: hint, control: control, controlHeight: height), 22 + height)
    }

    private func text(_ s: String, color: NSColor, size: CGFloat = 14) -> (NSView, CGFloat) {
        let t = TextBlockView()
        t.text = s; t.font = DSFont.ui(size); t.lineHeight = size == 14 ? 20 : 16; t.color = color
        return (t, t.height(forWidth: 528))
    }

    private var baseBranchTask: Task<Void, Never>?
    /// Whether each ref the picker has read is remote, for the trigger's "(remote)" (BranchToolbar.logic.ts:205-227).
    private var refIsRemote: [String: Bool] = [:]
    /// The automatic base per project cwd: its default branch, read when the base is left empty (5258 #32841).
    private var automaticBase: [String: String] = [:]
    private var selectedCwd: String? { editor.flatMap { e in e.projects.first(where: { $0.projectId == e.selectedProjectId })?.workspaceRoot } }
    private func baseBranchLabel(_ d: ScheduledTaskDraft) -> String {
        // `value={automaticBaseRefLoading ? "" : worktreeBaseRef}` (ScheduledTasksSettings.tsx:1897).
        let ref = d.baseRef.isEmpty ? selectedCwd.flatMap { automaticBase[$0] } ?? "" : d.baseRef
        return ref.isEmpty ? "Select ref" : BranchToolbarLogic.triggerLabel(worktreePath: nil, mode: .worktree, branch: ref,
                                                                           branchIsRemote: refIsRemote[ref], startFromOrigin: d.startFromOrigin)
    }
    /// `WorktreeBaseBranchPicker` reads the refs when it mounts, so its label knows a local branch before the popup opens.
    /// An empty base reads the first page to find the project's default branch.
    private func lookUpBaseRef(_ button: ButtonView) {
        guard let e = editor, let request = e.context.request, let cwd = selectedCwd else { return }
        let ref = e.draft.baseRef, environmentId = e.environmentId
        if ref.isEmpty ? automaticBase[cwd] != nil : refIsRemote[ref] != nil { return }
        Task { [weak self, weak button] in
            let page = try? await request(environmentId, VcsRPC.listRefs, VcsRPC.listRefsInput(cwd: cwd, query: ref, cursor: nil)).decode(as: VcsListRefsResult.self)
            guard let self else { return }
            for r in page?.refs ?? [] { self.refIsRemote[r.name] = r.isRemote == true }
            if ref.isEmpty { self.automaticBase[cwd] = ScheduledTaskLogic.worktreeBaseRef("", refs: page?.refs ?? []) }
            if let d = self.editor?.draft, d.baseRef == ref { button?.title = self.baseBranchLabel(d) }
        }
    }
    private func showBaseBranch(from trigger: NSView) {
        guard let e = editor, let request = e.context.request,
              let project = e.projects.first(where: { $0.projectId == e.selectedProjectId }) else { return }
        let picker = BranchPickerView()
        picker.selectedValue = e.draft.baseRef.isEmpty ? automaticBase[project.workspaceRoot] ?? "" : e.draft.baseRef
        picker.startFromOrigin = e.draft.startFromOrigin
        picker.onStartFromOrigin = { [weak self, weak e, weak trigger] in
            e?.draft.startFromOrigin = $0
            if let self, let d = e?.draft { (trigger as? ButtonView)?.title = self.baseBranchLabel(d) }
        }
        let popup = picker.present(from: trigger, placement: .dropdown)
        picker.onPick = { [weak self, weak e, weak trigger, weak popup] value in
            e?.draft.baseRef = value
            if let self, let d = e?.draft { (trigger as? ButtonView)?.title = self.baseBranchLabel(d) }
            if let popup { trigger?.popupHost?.close(popup) }
        }
        var query = "", cursor: Int?, refs: [VcsRef] = []
        let environmentId = e.environmentId, cwd = project.workspaceRoot
        popup?.onClose = { [weak self] in self?.baseBranchTask?.cancel(); self?.baseBranchTask = nil }
        func load(_ next: Int?, picker: BranchPickerView) {
            self.baseBranchTask?.cancel()
            picker.statusText = next == nil ? "Loading refs..." : "Loading more refs..."
            picker.isLoadingRefs = next == nil
            let sanitized = BranchToolbarLogic.sanitizeNewRefName(query)
            self.baseBranchTask = Task { [weak picker] in
                do {
                    let json = try await request(environmentId, VcsRPC.listRefs, VcsRPC.listRefsInput(cwd: cwd, query: sanitized, cursor: next))
                    guard !Task.isCancelled, let picker, picker.window != nil else { return }
                    let page = try json.decode(as: VcsListRefsResult.self)
                    refs = VcsListRefsResult.mergedRefs([next == nil ? [] : refs, page.refs])
                    for r in refs { self.refIsRemote[r.name] = r.isRemote == true }
                    cursor = page.nextCursor
                    picker.isLoadingRefs = false
                    picker.rows = refs.map { BranchPickerView.Row(value: $0.name, title: $0.name, badge: $0.isRemote == true ? "Remote" : nil) }
                    picker.hasNextPage = cursor != nil
                    picker.statusText = cursor == nil ? nil : "Showing \(refs.count) of \(page.totalCount) refs"
                } catch { if !Task.isCancelled { picker?.isLoadingRefs = false; picker?.statusText = String(describing: error) } }
            }
        }
        picker.onQuery = { [weak picker] value in guard let picker else { return }; query = value; load(nil, picker: picker) }
        picker.onLoadMore = { [weak picker] in if let cursor, let picker { load(cursor, picker: picker) } }
        load(nil, picker: picker)
    }

    func rebuild() {
        guard let e = editor else { return }
        rows.forEach { $0.view.removeFromSuperview() }
        rows = []
        webhookField = nil
        var d = e.draft
        if !e.connected { rows.append(text("Reconnect this environment before saving.", color: Themed.color(\.destructive))) }
        // Runs on.
        let envs = e.environments
        let envSelect = SelectView(options: envs.map(\.label), selected: envs.firstIndex { $0.id == e.environmentId }, placeholder: e.environment?.label ?? "Unavailable environment", size: .sm)
        envSelect.isEnabled = e.task == nil
        envSelect.onChange = { [weak e] i in e?.selectEnvironment(envs[i].id) }
        rows.append(field("Runs on", envSelect, height: 28))
        if case .failed(let error) = e.load { rows.append(text(error, color: Themed.color(\.destructive))) }
        if e.editingTaskMissing { rows.append(text("This scheduled task no longer exists.", color: Themed.color(\.destructive), size: 12)) }
        // Name.
        let name = InputView(placeholder: "e.g. Check for Sentry issues", text: d.title)
        name.onChange = { [weak e] t in e?.draft.title = t }
        nameInput = name
        rows.append(field("Name", name, height: 32))
        // Destination (ScheduledTasksSettings.tsx:1296-1450): the thread mode where the server has them,
        // then the thread a bound task runs in, then what each run does.
        let destination = ScheduledTaskDestinationField(editor: e)
        rows.append((destination, destination.height))
        // Project and Workspace, side by side.
        let projects = e.projects
        let project = SelectView(options: projects.map(\.title), selected: projects.firstIndex { $0.projectId == e.selectedProjectId }, placeholder: "Select a project", size: .sm)
        project.onChange = { [weak e] i in
            guard let e else { return }
            e.draft = ScheduledTaskLogic.changeProject(e.draft, to: projects[i].projectId, saved: e.task)
            e.changed()
        }
        let modes: [ScheduledTaskDraft.WorkspaceMode] = [.worktree, .root, .existingWorktree]
        let workspace = SelectView(options: modes.map(ScheduledTaskLogic.workspaceLabel), selected: modes.firstIndex(of: d.workspaceMode), size: .sm)
        workspace.onChange = { [weak e] i in e?.draft.workspaceMode = modes[i]; e?.changed() }
        let pair = ScheduledTaskPairView(field("Project", project, height: 28), field("Workspace", workspace, height: 28))
        rows.append((pair, 50))
        if d.workspaceMode == .worktree {
            // `Button variant="outline" size="sm" className="w-full justify-between"` (WorktreeBaseBranchPicker.tsx:126-131).
            let base = ButtonView(baseBranchLabel(d), icon: .gitBranch, variant: .outline, size: .sm)
            base.trailingIcon = .chevronDown
            base.justifiesBetween = true
            base.iconColor = Themed.color(\.mutedForeground)
            base.action = { [weak self, weak base] in if let base { self?.showBaseBranch(from: base) } }
            lookUpBaseRef(base)
            rows.append(field("Base branch", base, height: 28))
        } else if d.workspaceMode == .existingWorktree {
            let path = InputView(placeholder: "/path/to/checkout", text: d.existingWorktreePath)
            path.onChange = { [weak e] t in e?.draft.existingWorktreePath = t }
            rows.append(field("Checkout path", path, height: 32))
        }
        // Prompt.
        let prompt = TextareaView(placeholder: "What should the agent do each time this runs?", text: d.prompt)
        prompt.onChange = { [weak e] t in e?.draft.prompt = t }
        rows.append(field("Prompt", prompt, height: max(66, min(256, prompt.intrinsicContentSize.height))))
        // Model.
        let model = ScheduledTaskModelPicker(editor: e)
        rows.append(field("Model", UsageLeadingView(model), height: 28))
        // Schedule.
        if case .interval(let ms) = e.task?.schedule, ms < ScheduledTaskLogic.minIntervalMs {
            rows.append(text("This task uses a legacy interval below one minute. Saving updates it to at least one minute.", color: Themed.color(\.mutedForeground)))
        }
        // Older servers reject one-time schedules, so Once shows only where it can save (ScheduledTasksSettings.tsx:1473-1476, 1997-2001).
        let offersOnce = e.context.configs[e.environmentId]?.capabilities.contains("oneTimeSchedules") == true || d.scheduleMode == .once
        let scheduleModes: [ScheduledTaskDraft.ScheduleMode] = offersOnce ? [.fixed, .once, .interval, .webhook] : [.fixed, .interval, .webhook]
        let names: [ScheduledTaskDraft.ScheduleMode: String] = [.fixed: "At a time", .once: "Once", .interval: "Every interval", .webhook: "On webhook"]
        let toggle = ToggleGroupView(variant: .segmented, items: scheduleModes.map { (names[$0]!, nil) },
                                     selected: scheduleModes.firstIndex(of: d.scheduleMode))
        toggle.setAccessibilityLabel("Schedule type")
        toggle.onChange = { [weak e, weak toggle] i in
            guard let e else { return }
            guard let i else { toggle?.selectedIndex = scheduleModes.firstIndex(of: e.draft.scheduleMode); return }
            e.draft.scheduleMode = scheduleModes[i]
            // Once starts at the next whole hour, kept as an instant too (ScheduledTasksSettings.tsx:1972-1985).
            if scheduleModes[i] == .once, e.draft.runAt.isEmpty {
                let suggested = ScheduledTaskLogic.suggestedRunAt()
                e.draft.runAt = ScheduledTaskLogic.dateTimeLocal(suggested)
                e.draft.savedRunAt = ScheduledTaskLogic.isoString(suggested)
            }
            if scheduleModes[i] == .webhook, e.draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                e.draft.prompt = ScheduledTaskLogic.defaultWebhookPrompt
            }
            e.changed()
        }
        let scheduleHeader = ScheduledTaskInlineRow([FormLabel.make("Schedule")], trailing: [toggle])
        rows.append((scheduleHeader, 32))
        switch d.scheduleMode {
        case .webhook:
            let w = ScheduledTaskWebhookField(editor: e)
            webhookField = w
            rows.append((w, w.height))
            rows.append(text("Each request runs the prompt. Use {{body.path}}, {{headers.name}}, {{query.name}}, {{body}} or {{request}} in the prompt; only what it names reaches the agent.",
                             color: Themed.color(\.mutedForeground), size: 12))
            let age = InputView(placeholder: "Run every request", text: d.maxDeliveryAgeMinutes)
            age.onChange = { [weak e] t in e?.draft.maxDeliveryAgeMinutes = t }
            rows.append(field("Skip requests older than", hint: "minutes, optional", age, height: 32))
            // Filters and dedupe (3473 ScheduledTasksSettings.tsx:1545-1603).
            let filters = ScheduledTaskWebhookFiltersField(editor: e)
            rows.append((filters, filters.height(forWidth: 528)))
            let replay = InputView(placeholder: "{{headers.delivery-id}}", text: d.replayKey)
            replay.onChange = { [weak e] t in e?.draft.replayKey = t }
            rows.append(field("Duplicate request key", hint: "template, optional", replay, height: 32))
            // ScheduledTasksSettings.tsx (#24149).
            rows.append(text("Requests with the same key run only once within 7 days.", color: Themed.color(\.mutedForeground), size: 12))
            let coalesce = InputView(placeholder: "{{body.id}}", text: d.coalesceKey)
            coalesce.onChange = { [weak e] t in e?.draft.coalesceKey = t }
            rows.append(field("Coalesce key", hint: "template, optional", coalesce, height: 32))
            let window = InputView(placeholder: "120", text: d.coalesceWindowSeconds)
            window.onChange = { [weak e] t in e?.draft.coalesceWindowSeconds = t }
            rows.append(field("Coalesce window", hint: "seconds, 10–3600", window, height: 32))
            rows.append(text("Coalescing runs the latest payload once when the window from the first delivery closes. Empty keys run normally.",
                             color: Themed.color(\.mutedForeground), size: 12))
            let sig = SwitchView(isOn: d.signatureEnabled)
            sig.onChange = { [weak e] on in e?.draft.signatureEnabled = on; e?.changed() }
            rows.append(switchRow("Require signature", "Reject requests without a valid HMAC-SHA256 signature of the body.", sig))
            if d.signatureEnabled {
                let header = InputView(text: d.signatureHeader)
                header.onChange = { [weak e] t in e?.draft.signatureHeader = t }
                let prefix = InputView(placeholder: "None", text: d.signaturePrefix)
                prefix.onChange = { [weak e] t in e?.draft.signaturePrefix = t }
                let encoding = SelectView(options: ["hex", "base64"], selected: d.signatureEncoding == "base64" ? 1 : 0, size: .sm)
                encoding.onChange = { [weak e] i in e?.draft.signatureEncoding = i == 1 ? "base64" : "hex" }
                let secret = SecureInputView()
                secret.placeholder = e.liveTask?.webhook?.hasSecret == true ? "Unchanged" : "Shared secret"
                secret.onChange = { [weak e] t in e?.draft.signatureSecret = t }
                rows.append((ScheduledTaskPairView(field("Header", header, height: 32), field("Prefix", prefix, height: 32)), 54))
                rows.append((ScheduledTaskPairView(field("Encoding", encoding, height: 28), field("Secret", secret, height: 32)), 54))
            }
        case .fixed:
            let time = InputView(placeholder: "09:00", text: d.timeOfDay)
            time.onChange = { [weak e] t in e?.draft.timeOfDay = t }
            let days = ScheduledTaskWeekdaysView(selected: d.weekdays) { [weak e] set in e?.draft.weekdays = set }
            let runAt = LabelView("Run at", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.contrastForeground))
            runAt.lineHeight = 16
            let on = LabelView("on", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            on.lineHeight = 16
            time.frame.size.width = 128
            let timeRow = ScheduledTaskInlineRow([runAt, ScheduledTaskSized(time, width: 128), on, days], trailing: [])
            timeRow.gapAfter = [2: 12]
            rows.append((timeRow, 32))
        case .once:
            // `Run on` and a `datetime-local` field, `w-56` (ScheduledTasksSettings.tsx:2210-2224).
            let runOn = LabelView("Run on", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.contrastForeground))
            runOn.lineHeight = 16
            let picker = ScheduledTaskRunOnField(value: d.runAt) { [weak e] v in e?.draft.runAt = v }
            rows.append((ScheduledTaskInlineRow([runOn, ScheduledTaskSized(picker, width: 224)], trailing: []), 32))
        case .kept:
            let label = e.task.map { ScheduledTaskLogic.scheduleLabel($0.schedule) } ?? "Custom schedule"
            rows.append(text("\(label). Pick a schedule type to replace it.", color: Themed.color(\.mutedForeground)))
        case .interval:
            let every = InputView(text: d.intervalMinutes)
            every.onChange = { [weak e] t in e?.draft.intervalMinutes = t }
            let runEvery = LabelView("Run every", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.contrastForeground))
            runEvery.lineHeight = 16
            let minutes = LabelView("minutes", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            minutes.lineHeight = 16
            rows.append((ScheduledTaskInlineRow([runEvery, ScheduledTaskSized(every, width: 96), minutes], trailing: []), 32))
        }
        // 6316 ScheduledTasksSettings.tsx:2557-2575 (#50365): the field, then its note `space-y-2` below, not for webhooks.
        if e.offersGateScripts, d.scheduleMode != .webhook {
            let gate = InputView(placeholder: "test -n \"$(git status --porcelain)\"", text: d.gateScript)
            gate.onChange = { [weak e] t in e?.draft.gateScript = t }
            let (gateField, gateHeight) = field("Gate script", hint: "optional", gate, height: 32)
            let (note, noteHeight) = text("Runs before each scheduled run. The agent starts only if it exits 0.",
                                          color: Themed.color(\.mutedForeground), size: 12)
            rows.append((ScheduledTaskColumn([(gateField, gateHeight), (note, noteHeight)], gap: 8), gateHeight + 8 + noteHeight))
        }
        let enabled = SwitchView(isOn: d.enabled)
        enabled.onChange = { [weak e] on in e?.draft.enabled = on }
        rows.append(switchRow("Enabled", "Disabled tasks stay saved but do not run.", enabled))
        d = e.draft
        rows.forEach { document.addSubview($0.view) }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func switchRow(_ title: String, _ detail: String, _ control: SwitchView) -> (NSView, CGFloat) {
        let v = ScheduledTaskSwitchRow(title, detail: detail, control: control)
        return (v, v.height(forWidth: 528))
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        document.frame = NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
        var y: CGFloat = 0
        for r in rows {
            r.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: r.height)
            y += r.height + 20
        }
    }
}

/// `WebhookFiltersField` (3473 ScheduledTasksSettings.tsx:162-250): "Filters" with its note and "Add filter"
/// (up to 16), then per filter the path with its trash button over the test (`w-44`) and its value,
/// which `exists` leaves out. Always stacked, as T3 keeps it in the narrow dialog.
final class ScheduledTaskWebhookFiltersField: DSView {
    private weak var editor: ScheduledTaskEditor?
    private let label = FormLabel.make("Filters")
    private let note = TextBlockView()
    private let add = ButtonView("Add filter", icon: .plus, variant: .outline, size: .sm)
    private var rows: [(path: InputView, remove: ButtonView, op: SelectView, value: InputView?)] = []

    init(editor: ScheduledTaskEditor) {
        self.editor = editor
        super.init(frame: .zero)
        note.text = "Run only when every filter matches. Other requests are logged as filtered. Separate “is one of” values with commas; a value can't contain a comma."
        note.font = DSFont.ui(14); note.lineHeight = 20; note.color = Themed.color(\.mutedForeground)
        let filters = editor.draft.filters
        add.isEnabled = filters.count < ScheduledTaskLogic.maxWebhookFilters
        add.action = { [weak editor] in
            guard let editor else { return }
            editor.draft.filters.append(ScheduledTaskLogic.emptyFilterDraft())
            editor.changed()
        }
        [label, note, add].forEach(addSubview)
        let ops = ScheduledTaskLogic.webhookFilterOps
        rows = filters.enumerated().map { index, f in
            let id = f.id
            let update: (@escaping (inout ScheduledTaskDraft.WebhookFilterDraft) -> Void) -> Void = { [weak editor] change in
                guard let editor, let i = editor.draft.filters.firstIndex(where: { $0.id == id }) else { return }
                change(&editor.draft.filters[i])
            }
            let path = InputView(placeholder: "body.action", text: f.path)
            path.setAccessibilityLabel("Filter \(index + 1) path")
            path.onChange = { t in update { $0.path = t } }
            let remove = ButtonView(nil, icon: .trash2, variant: .ghost, size: .iconSm)
            remove.setAccessibilityLabel("Remove filter \(index + 1)")
            // By id, so a removed row's identity never passes to the row after it (`removeWebhookFilterDraft`).
            remove.action = { [weak editor] in
                guard let editor else { return }
                editor.draft.filters.removeAll { $0.id == id }
                editor.changed()
            }
            let op = SelectView(options: ops.map(\.label), selected: ops.firstIndex { $0.op == f.op }, size: .sm)
            op.setAccessibilityLabel("Filter \(index + 1) test")
            op.onChange = { [weak editor] i in
                update { $0.op = ops[i].op }
                editor?.changed()
            }
            var value: InputView?
            if f.op != "exists" {
                let v = InputView(placeholder: f.op == "in" ? "opened, reopened" : "opened", text: f.value)
                v.setAccessibilityLabel("Filter \(index + 1) value")
                v.onChange = { t in update { $0.value = t } }
                value = v
            }
            [path, remove, op].forEach(addSubview)
            value.map(addSubview)
            return (path, remove, op, value)
        }
    }

    private var noteWidth: (CGFloat) -> CGFloat { { width in max(0, width - 8 - ceil(self.add.intrinsicContentSize.width)) } }
    private func headerHeight(_ width: CGFloat) -> CGFloat { max(28, 16 + 4 + note.height(forWidth: noteWidth(width))) }

    /// The header, then each filter `space-y-2 pt-1`: 4 + 32 + 8 + 32.
    func height(forWidth width: CGFloat) -> CGFloat { headerHeight(width) + CGFloat(rows.count) * (8 + 4 + 32 + 8 + 32) }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = headerHeight(w)
        let block = 16 + 4 + note.height(forWidth: noteWidth(w))
        let top = ((h - block) / 2).rounded()
        label.frame = NSRect(x: 0, y: top, width: ceil(label.textWidth) + 1, height: 16)
        note.frame = NSRect(x: 0, y: top + 20, width: noteWidth(w), height: note.height(forWidth: noteWidth(w)))
        let aw = ceil(add.intrinsicContentSize.width)
        add.frame = NSRect(x: w - aw, y: ((h - 28) / 2).rounded(), width: aw, height: 28)
        var y = h
        for r in rows {
            y += 8 + 4
            r.path.frame = NSRect(x: 0, y: y, width: w - 8 - 28, height: 32)
            r.remove.frame = NSRect(x: w - 28, y: y + 2, width: 28, height: 28)
            y += 32 + 8
            r.op.frame = NSRect(x: 0, y: y + 2, width: 176, height: 28)
            r.value?.frame = NSRect(x: 176 + 8, y: y, width: w - 176 - 8, height: 32)
            y += 32
        }
    }
}

/// Two fields side by side (`grid gap-3 sm:grid-cols-2`).
final class ScheduledTaskPairView: DSView {
    private let a: (NSView, CGFloat), b: (NSView, CGFloat)
    init(_ a: (NSView, CGFloat), _ b: (NSView, CGFloat)) {
        self.a = a; self.b = b
        super.init(frame: .zero)
        addSubview(a.0); addSubview(b.0)
    }
    override func layout() {
        super.layout()
        let w = (bounds.width - 12) / 2
        a.0.frame = NSRect(x: 0, y: 0, width: w, height: a.1)
        b.0.frame = NSRect(x: w + 12, y: 0, width: w, height: b.1)
    }
}

/// A fixed-width control in an inline row.
/// `ScheduledTaskDestination`: the mode select, a thread trigger that opens the project's threads (New
/// thread each run first, then the current one, then by update), and the notes.
final class ScheduledTaskDestinationField: DSView {
    private weak var editor: ScheduledTaskEditor?
    private let label = FormLabel.make("Destination")
    private var mode: SelectView?
    private var thread: ButtonView?
    private let notes = TextBlockView()

    init(editor: ScheduledTaskEditor) {
        self.editor = editor
        super.init(frame: .zero)
        addSubview(label)
        let d = editor.draft
        if editor.offersThreadModes {
            let modes = ScheduledTaskLogic.threadModes
            let select = SelectView(options: modes.map(\.label), selected: modes.firstIndex { $0.mode == d.threadMode }, size: .sm)
            select.setAccessibilityLabel("Destination")
            select.onChange = { [weak editor] i in
                guard let editor else { return }
                let m = modes[i].mode
                var next = m == "new_thread" ? ScheduledTaskLogic.unbind(editor.draft) : editor.draft
                next.threadMode = m
                editor.draft = next
                editor.changed()
            }
            mode = select
            addSubview(select)
        }
        if !editor.offersThreadModes || d.threadMode != "new_thread" {
            let current = editor.destinationLabel
            let b = ButtonView(current, icon: .messageSquare, variant: .outline, size: .sm)
            b.trailingIcon = .chevronDown
            b.justifiesBetween = true
            b.setAccessibilityLabel(editor.offersThreadModes ? "Destination thread" : "Destination")
            b.isEnabled = editor.connected
            b.action = { [weak self, weak b] in if let b { self?.showThreads(from: b) } }
            thread = b
            addSubview(b)
        }
        notes.text = ScheduledTaskLogic.destinationNotes(mode: d.threadMode, bound: !d.threadId.isEmpty).joined(separator: "\n")
        notes.font = DSFont.ui(14)
        notes.lineHeight = 20
        notes.color = Themed.color(\.mutedForeground)
        addSubview(notes)
    }

    var height: CGFloat {
        22 + (mode == nil ? 0 : 28 + 8) + (thread == nil ? 0 : 28 + 8) + notes.height(forWidth: 528)
    }

    private func showThreads(from trigger: NSView) {
        guard let e = editor else { return }
        let d = e.draft
        var items: [MenuItem] = [MenuItem.radio("New thread each run", checked: d.threadId.isEmpty && d.threadMode == "new_thread") { [weak e] _ in
            guard let e else { return }
            var next = ScheduledTaskLogic.unbind(e.draft)
            next.threadMode = "new_thread"
            e.draft = next
            e.changed()
        }]
        // `scheduledTaskDestinationRows`: the current thread first, then the rest newest first, all by title words.
        let rows: (String) -> [MenuItem] = { [weak e] query in
            guard let e else { return [] }
            var rows: [MenuItem] = []
            if !e.draft.threadId.isEmpty, PaletteScoring.threadTitleMatches(e.destinationLabel, query: query) {
                rows.append(.radio(e.destinationLabel, checked: true))
            }
            for t in e.destinationThreads where PaletteScoring.threadTitleMatches(t.title, query: query) {
                rows.append(.radio(t.title.isEmpty ? "Untitled thread" : t.title, checked: false) { [weak e] _ in
                    guard let e else { return }
                    e.draft = ScheduledTaskLogic.move(e.draft, toThread: t.id, projectId: t.projectId)
                    e.changed()
                })
            }
            return rows
        }
        items += rows("")
        let menu = MenuPopupView.show(items, from: trigger, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4))
        // Typing also asks the server for older settled threads by title, which the shell leaves out
        // (`useThreadSearch` with `titlesOnly`, ScheduledTasksSettings.tsx:1524-1530), after T3's 200 ms debounce.
        let reload = MenuSearchReload()
        menu?.search = MenuSearch(placeholder: "Search all threads...", reload: reload) { [weak self] query in
            self?.searchOlder(query, reload: reload)
            return query.trimmingCharacters(in: .whitespaces).isEmpty ? items : rows(query)
        }
    }

    private var olderSearch: Task<Void, Never>?
    private var olderQuery = ""

    private func searchOlder(_ query: String, reload: MenuSearchReload) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != olderQuery else { return }
        olderQuery = trimmed
        olderSearch?.cancel()
        guard let e = editor, let search = e.context.searchOlderThreadTitles,
              trimmed.utf16.count >= SidebarModel.threadSearchMinLength else { return }
        let env = e.environmentId, project = e.selectedProjectId
        olderSearch = Task { [weak self, weak e] in
            try? await Task.sleep(for: .milliseconds(SidebarModel.threadSearchDebounceMs))
            guard !Task.isCancelled, let found = await search(env, project, trimmed), !Task.isCancelled,
                  let e, e.environmentId == env else { return }
            let known = Set(e.olderThreads.map(\.id))
            e.olderThreads += found.filter { !known.contains($0.id) }.prefix(max(0, 1000 - e.olderThreads.count))
            if self?.olderQuery == trimmed { reload.run() }
        }
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 16)
        var y: CGFloat = 22
        if let mode { mode.frame = NSRect(x: 0, y: y, width: bounds.width, height: 28); y += 36 }
        if let thread { thread.frame = NSRect(x: 0, y: y, width: bounds.width, height: 28); y += 36 }
        notes.frame = NSRect(x: 0, y: y, width: bounds.width, height: notes.height(forWidth: bounds.width))
    }
}

/// The `datetime-local` field of `Once`: a date button that opens the calendar, then the `HH:MM` time.
/// `onChange` gets the local `YYYY-MM-DDTHH:MM`, or a partial value that fails `onceError` on save.
final class ScheduledTaskRunOnField: DSView {
    private let dateButton = ButtonView("Pick a date", icon: .calendar, variant: .outline, size: .sm)
    private let time = InputView(placeholder: "09:00")
    private var day: DateComponents?
    private let onChange: (String) -> Void
    private var calendarPopup: OpenPopup?

    init(value: String, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        if let date = ScheduledTaskLogic.parseDateTimeLocal(value) {
            day = Calendar.current.dateComponents([.year, .month, .day], from: date)
            time.text = String(value.suffix(5))
        }
        dateButton.setAccessibilityLabel("Run date")
        time.setAccessibilityLabel("Run time")
        dateButton.action = { [weak self] in self?.toggleCalendar() }
        time.onChange = { [weak self] _ in self?.emit() }
        updateTitle()
        [dateButton, time].forEach(addSubview)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 224, height: 32) }

    private func updateTitle() {
        guard let day, let date = Calendar.current.date(from: day) else { dateButton.title = "Pick a date"; return }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("yMMMd")
        dateButton.title = f.string(from: date)
    }

    private func emit() {
        let t = time.text.trimmingCharacters(in: .whitespaces)
        let hm = t.split(separator: ":").compactMap { Int($0) }
        let clock = hm.count == 2 ? String(format: "%02d:%02d", hm[0], hm[1]) : t
        guard let day else { return onChange("") }
        onChange(String(format: "%04d-%02d-%02dT", day.year ?? 0, day.month ?? 0, day.day ?? 0) + clock)
    }

    private func toggleCalendar() {
        if let calendarPopup, let host = dateButton.popupHost, host.popups.contains(where: { $0 === calendarPopup }) {
            host.close(calendarPopup)
            return
        }
        let today = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let shown = day ?? today
        let calendar = CalendarView(month: DateComponents(year: shown.year, month: shown.month), selected: day, today: today)
        let start = Calendar.current.startOfDay(for: Date())
        calendar.isDisabled = { parts in Calendar.current.date(from: parts).map { $0 < start } ?? true }
        calendar.onSelect = { [weak self] parts in
            guard let self else { return }
            self.day = parts
            self.updateTitle()
            self.emit()
            if let popup = self.calendarPopup { self.dateButton.popupHost?.close(popup) }
        }
        calendar.setAccessibilityLabel("Choose run date")
        calendarPopup = PopoverView(content: calendar).show(from: dateButton, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4))
    }

    override func layout() {
        super.layout()
        let tw: CGFloat = 80
        time.frame = NSRect(x: bounds.width - tw, y: 0, width: tw, height: bounds.height)
        dateButton.frame = NSRect(x: 0, y: 0, width: bounds.width - tw - 8, height: bounds.height)
    }
}

final class ScheduledTaskSized: DSView {
    let content: NSView
    let width: CGFloat
    init(_ content: NSView, width: CGFloat) { self.content = content; self.width = width; super.init(frame: .zero); addSubview(content) }
    override var intrinsicContentSize: NSSize { NSSize(width: width, height: content.intrinsicContentSize.height) }
    override func layout() { super.layout(); content.frame = bounds }
}

/// A view kept at its intrinsic width at the start of its frame.
final class UsageLeadingView: DSView {
    let content: NSView
    init(_ content: NSView) { self.content = content; super.init(frame: .zero); addSubview(content) }
    override func layout() {
        super.layout()
        let s = content.intrinsicContentSize
        content.frame = NSRect(x: 0, y: 0, width: min(bounds.width, s.width), height: bounds.height)
    }
}

/// Items in a row `gap-2` centered vertically; `trailing` items sit at the end.
/// Parts stacked top down with their own heights and a fixed gap, like `space-y-2`.
final class ScheduledTaskColumn: DSView {
    private let parts: [(view: NSView, height: CGFloat)]
    private let gap: CGFloat
    init(_ parts: [(NSView, CGFloat)], gap: CGFloat) {
        self.parts = parts.map { (view: $0.0, height: $0.1) }; self.gap = gap
        super.init(frame: .zero)
        self.parts.forEach { addSubview($0.view) }
    }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for p in parts {
            p.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: p.height)
            y += p.height + gap
        }
    }
}

final class ScheduledTaskInlineRow: DSView {
    private let leading: [NSView], trailing: [NSView]
    /// A wider gap after a leading item (`gap-3` between the time group and the weekdays).
    var gapAfter: [Int: CGFloat] = [:]
    init(_ leading: [NSView], trailing: [NSView]) {
        self.leading = leading; self.trailing = trailing
        super.init(frame: .zero)
        (leading + trailing).forEach(addSubview)
    }
    private func size(_ v: NSView) -> NSSize {
        if let l = v as? LabelView { return NSSize(width: ceil(l.textWidth) + 1, height: 16) }
        let s = v.intrinsicContentSize
        return NSSize(width: s.width > 0 ? s.width : 120, height: s.height > 0 ? s.height : 28)
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (i, v) in leading.enumerated() {
            let s = size(v)
            v.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
            x += s.width + (gapAfter[i] ?? 8)
        }
        var r = bounds.width
        for v in trailing.reversed() {
            let s = size(v)
            r -= s.width
            v.frame = NSRect(x: r, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
            r -= 8
        }
        // A lone leading field before trailing items takes the space left.
        if leading.count == 1, !trailing.isEmpty, !(leading[0] is LabelView) {
            leading[0].frame.size.width = max(0, r - 4)
        }
    }
}

/// Days to run: `ToggleGroup multiple variant="outline" size="sm"`, Monday first, joined; the last day stays on.
final class ScheduledTaskWeekdaysView: DSView {
    /// Redesign: the segmented control's quiet track with each chosen day as a selected segment, as the schedule
    /// mode switch above it draws, in place of T3's joined outline with grey pressed days.
    private func drawRedesign(_ ctx: CGContext, dark: Bool) {
        typealias T = RedesignTokens
        let track = CGPath(roundedRect: bounds, cornerWidth: T.Radius.card, cornerHeight: T.Radius.card, transform: nil)
        ctx.addPath(track)
        ctx.setFillColor((dark ? T.State.fill(T.Segment.track, dark: true) : T.Segment.trackFill).cgColor(in: self))
        ctx.fillPath()
        for (i, r) in frames().enumerated() {
            let day = ScheduledTaskLogic.weekdayOrder[i]
            let pressed = selected.contains(day)
            let cell = r.insetBy(dx: 1, dy: 2)
            let path = CGPath(roundedRect: cell, cornerWidth: T.Radius.control, cornerHeight: T.Radius.control, transform: nil)
            if pressed {
                ctx.addPath(path)
                ctx.setFillColor((dark ? T.State.fill(T.State.selected, dark: true) : T.Segment.selectedFill).cgColor(in: self))
                ctx.fillPath()
                if !dark {
                    ctx.addPath(CGPath(roundedRect: cell.insetBy(dx: 0.25, dy: 0.25), cornerWidth: T.Radius.control, cornerHeight: T.Radius.control, transform: nil))
                    ctx.setStrokeColor(T.Segment.selectedRim.cgColor(in: self)); ctx.setLineWidth(0.5); ctx.strokePath()
                }
            } else if hover == i {
                ctx.addPath(path)
                ctx.setFillColor((dark ? T.State.fill(T.State.hover, dark: true) : T.Segment.hoverFill).cgColor(in: self))
                ctx.fillPath()
            }
            UsageText.draw(ctx, ScheduledTaskLogic.weekdayShort[day], font: font,
                           color: Themed.color(pressed || hover == i ? \.foreground : \.mutedForeground),
                           in: CGRect(x: r.minX, y: 4, width: r.width, height: 20), lineHeight: 20, align: .center)
        }
    }

    private var selected: Set<Int>
    private let onChange: (Set<Int>) -> Void
    private var hover: Int? { didSet { if hover != oldValue { needsDisplay = true } } }
    private let font = DSFont.ui(14, weight: .medium)
    private var tracking: NSTrackingArea?

    init(selected: Set<Int>, onChange: @escaping (Set<Int>) -> Void) {
        self.selected = selected
        self.onChange = onChange
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Days to run")
    }

    override var wantsUpdateLayer: Bool { false }

    /// Each toggle: `h-7 min-w-7 px-[5px]` around its two letters; only the group's outer edges keep a border
    /// (`border-s-0` and `border-e-0` inside), so neighbours butt together.
    private func frames() -> [CGRect] {
        let n = ScheduledTaskLogic.weekdayOrder.count
        var x: CGFloat = 0
        return ScheduledTaskLogic.weekdayOrder.enumerated().map { i, day in
            let borders: CGFloat = (i == 0 ? 1 : 0) + (i == n - 1 ? 1 : 0)
            let w = max(28, ceil(UsageText.width(ScheduledTaskLogic.weekdayShort[day], font)) + 10 + borders)
            let r = CGRect(x: x, y: 0, width: w, height: 28)
            x += w
            return r
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: frames().last?.maxX ?? 0, height: 28) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private func index(_ event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return frames().firstIndex { p.x >= $0.minX && p.x < $0.maxX }
    }

    override func mouseMoved(with event: NSEvent) { hover = index(event) }
    override func mouseExited(with event: NSEvent) { hover = nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard let i = index(event) else { return }
        let day = ScheduledTaskLogic.weekdayOrder[i]
        var next = selected
        if next.contains(day) { next.remove(day) } else { next.insert(day) }
        // The last day stays on (`if (values.length === 0) return`).
        guard !next.isEmpty else { return }
        selected = next
        needsDisplay = true
        onChange(next)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.isDark
        if ThemeRuntime.isDither(dark: dark) { drawRedesign(ctx, dark: dark); return }
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = CGPath(roundedRect: outer, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
        // `border-input bg-background shadow-xs/5`, `dark:bg-input/32`.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: Themed.black(0.05).cgColor)
        ctx.addPath(shape)
        ctx.setFillColor((dark ? Themed.color(\.input, 0.32) : Themed.color(\.background)).cgColor(in: self))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        for (i, r) in frames().enumerated() {
            let day = ScheduledTaskLogic.weekdayOrder[i]
            let pressed = selected.contains(day)
            if pressed || hover == i {
                let fill: NSColor = pressed ? (dark ? Themed.color(\.input) : Themed.color(\.input, 0.64))
                    : dark ? Themed.color(\.input, 0.64) : Themed.color(\.accent)
                ctx.setFillColor(fill.cgColor(in: self))
                ctx.fill(r)
            }
            UsageText.draw(ctx, ScheduledTaskLogic.weekdayShort[day], font: font,
                           color: Themed.color(pressed ? \.accentForeground : \.foreground), in: CGRect(x: r.minX, y: 4, width: r.width, height: 20),
                           lineHeight: 20, align: .center)
        }
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setStrokeColor(Themed.color(\.input).cgColor(in: self))
        ctx.setLineWidth(1)
        ctx.strokePath()
    }
}

/// The model trigger: the composer's control opening the model picker over this environment's providers.
final class ScheduledTaskModelPicker: DSView {
    let button = ComposerControlView()
    /// `TraitsPicker` beside the model (5258 ScheduledTasksSettings.tsx:1938-1977, #30253): reasoning effort and the
    /// model's other options, without prompt-injected effort, for tasks that start new threads.
    let traits = ComposerControlView(icon: IconView(name: .brain, size: 16)).menuTrigger()
    private weak var editor: ScheduledTaskEditor?
    private weak var popup: OpenPopup?

    init(editor: ScheduledTaskEditor) {
        self.editor = editor
        super.init(frame: .zero)
        button.tintsIcon = false
        button.settingsTrigger = true
        button.action = { [weak self] in self?.open() }
        traits.settingsTrigger = true
        traits.action = { [weak self] in self?.openTraits() }
        addSubview(button)
        addSubview(traits)
        refresh()
    }

    /// The picked model's option descriptors with the draft's choices applied (`allowPromptInjectedEffort={false}`).
    private var descriptors: [ProviderOptionDescriptor] {
        guard let editor, let sel = editor.activeSelection, let entry = catalog.entry(ProviderInstanceId(rawValue: sel.instanceId)) else { return [] }
        let base = editor.draft.baseModelSelection
        let saved = base?["instanceId"]?.stringValue == sel.instanceId && base?["model"]?.stringValue == sel.model
            ? base?["options"].flatMap { try? $0.decode(as: [ProviderOptionSelection].self) } : nil
        return ModelTraits.descriptors(entry.model(sel.model), selections: saved).map { descriptor in
            var d = descriptor
            d.options.removeAll { d.promptInjectedValues?.contains($0.id) == true }
            return d
        }
    }

    private func openTraits() {
        guard let editor, let host = traits.popupHost, let sel = editor.activeSelection else { return }
        let ds = descriptors
        var rows: [PickerMenuEntry] = []
        for d in ds {
            if !rows.isEmpty { rows.append(.separator) }
            rows.append(.label(d.label))
            let choices: [(String, ProviderOptionValue)] = d.type == .boolean
                ? [("On", .bool(true)), ("Off", .bool(false))]
                : d.options.map { ($0.label, .string($0.id)) }
            for (label, value) in choices {
                rows.append(.option(label, checked: ModelTraits.currentValue(d) == value) { [weak self] in
                    guard let self, let editor = self.editor else { return }
                    var o: [String: JSONValue] = ["instanceId": .string(sel.instanceId), "model": .string(sel.model)]
                    if let options = ModelTraits.pick(ds, id: d.id, value: value).flatMap({ try? JSONValue(encoding: $0) }) { o["options"] = options }
                    // The save keeps `baseModelSelection` while the model stays the same (ScheduledTaskLogic.input).
                    editor.draft.modelKey = "\(sel.instanceId):\(sel.model)"
                    editor.draft.baseModelSelection = .object(o)
                    if let popup = self.popup { self.traits.popupHost?.close(popup) }
                    self.refresh()
                })
            }
        }
        let menu = PickerMenuView(entries: rows, style: .menu, minimumWidth: 158)
        popup = host.open(PickerPopupView(menu), trigger: traits, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4), motion: .popover)
    }

    private var catalog: ProviderCatalog { editor?.catalog ?? ProviderCatalog([]) }

    func refresh() {
        guard let editor else { return }
        // ScheduledTasksSettings.tsx (#36628): a bound task's runs use the thread's current model, so the locked picker shows it.
        let bound = !editor.draft.threadId.isEmpty
        let shown = bound ? editor.context.schedulableThreads?(editor.environmentId).first { $0.id == editor.draft.threadId }?.model
            : editor.activeSelection
        if let sel = shown, let entry = catalog.entry(ProviderInstanceId(rawValue: sel.instanceId)) {
            button.title = entry.models.first { $0.slug == sel.model }.map { ModelNames.trigger($0, driver: entry.driver) } ?? sel.model
            button.icon = ProviderIcon.make(driver: entry.driver, displayName: entry.displayName, size: 16, color: Themed.color(\.contrastMutedForeground))
        } else {
            button.title = "No providers available"
            button.icon = nil
        }
        button.isEnabled = editor.connected && !bound
        let ds = bound ? [] : descriptors
        traits.isHidden = ds.isEmpty
        traits.isEnabled = editor.connected
        traits.title = ModelTraits.triggerLabel(ds, ultrathink: false, provider: editor.activeSelection.flatMap { catalog.entry(ProviderInstanceId(rawValue: $0.instanceId))?.driver })
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }

    // `flex flex-wrap items-center gap-1.5`.
    override var intrinsicContentSize: NSSize {
        NSSize(width: button.intrinsicContentSize.width + (traits.isHidden ? 0 : traits.intrinsicContentSize.width + 6), height: 28)
    }
    override func layout() {
        super.layout()
        button.frame = NSRect(x: 0, y: 0, width: button.intrinsicContentSize.width, height: 28)
        traits.frame = NSRect(x: button.frame.maxX + 6, y: 0, width: traits.intrinsicContentSize.width, height: 28)
    }

    private func open() {
        guard let editor, let host = button.popupHost, let sel = editor.activeSelection else { return }
        let view = ModelPickerView(catalog: catalog, favorites: [], active: ProviderInstanceId(rawValue: sel.instanceId), activeModel: sel.model)
        view.onSelect = { [weak self] id, model in
            guard let self else { return }
            if let popup = self.popup { self.button.popupHost?.close(popup) }
            self.editor?.draft.modelKey = "\(id.rawValue):\(model)"
            self.refresh()
            self.superview?.needsLayout = true
        }
        popup = host.open(PickerPopupView(view), trigger: button, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4, fallbackAxisSide: .end),
                          motion: .popover)
        button.window?.makeFirstResponder(view.search)
    }
}

/// `WebhookEndpointField`: the URL with Copy and Rotate and the note on who can reach it; before the first
/// save, "The URL appears after you save."
final class ScheduledTaskWebhookField: DSView {
    private weak var editor: ScheduledTaskEditor?
    private let input = InputView()
    private let copy = ButtonView("Copy", icon: .copy, variant: .outline, size: .sm)
    private let rotate = ButtonView("Rotate", variant: .outline, size: .sm)
    private let note = TextBlockView()
    private let placeholder = TextBlockView()
    private var address = ""

    init(editor: ScheduledTaskEditor) {
        self.editor = editor
        super.init(frame: .zero)
        input.setAccessibilityLabel("Webhook URL")
        // ponytail: the URL field takes edits that go nowhere; T3's is readOnly. Add a readOnly flag to FieldView if it confuses
        note.font = DSFont.ui(12); note.lineHeight = 16; note.color = Themed.color(\.mutedForeground)
        placeholder.font = DSFont.ui(14); placeholder.lineHeight = 20; placeholder.color = Themed.color(\.mutedForeground)
        placeholder.text = "The URL appears after you save."
        for v in [input, copy, rotate, note, placeholder] as [NSView] { addSubview(v) }
        copy.action = { [weak self] in
            guard let self, let e = self.editor else { return }
            e.context.copy?(self.address, "Webhook URL copied")
            self.copy.title = "Copied"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.copy.title = "Copy" }
        }
        rotate.action = { [weak self] in self?.editor?.rotate() }
        refresh()
    }

    private var endpoint: ScheduledTaskWebhookEndpoint? { editor?.liveTask?.webhook }

    var height: CGFloat { endpoint == nil ? 20 : 32 + (note.text.isEmpty ? 0 : 6 + 16) }

    func refresh() {
        guard let e = editor, let ep = endpoint else {
            for v in [input, copy, rotate, note] as [NSView] { v.isHidden = true }
            placeholder.isHidden = false
            return
        }
        placeholder.isHidden = true
        let a = ScheduledTaskLogic.webhookAddress(ep, httpBaseURL: e.context.httpBaseURL?(e.environmentId))
        address = a.address
        input.text = a.address
        copy.isEnabled = a.copyable
        note.text = a.note ?? ""
        for v in [input, copy, rotate] as [NSView] { v.isHidden = false }
        note.isHidden = a.note == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        placeholder.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 20)
        let rw = rotate.intrinsicContentSize.width, cw = copy.intrinsicContentSize.width
        rotate.frame = NSRect(x: bounds.width - rw, y: 2, width: rw, height: 28)
        copy.frame = NSRect(x: rotate.frame.minX - 8 - cw, y: 2, width: cw, height: 28)
        input.frame = NSRect(x: 0, y: 0, width: max(0, copy.frame.minX - 8), height: 32)
        note.frame = NSRect(x: 0, y: 38, width: bounds.width, height: 16)
    }
}

// MARK: - Deliveries

/// `WebhookDeliveriesDialog`: recent requests (outcome badge, method, when, empty placeholders), and one
/// request's detail: outcome, the prompt it produced, headers, query and body. Refresh, Back and Done.
@MainActor
final class ScheduledTaskDeliveriesDialog {
    let context: SettingsPageContext
    let environmentId: String
    let task: ScheduledTask
    private let dialog: DialogView
    private let body = ScheduledTaskDeliveriesBody()
    private let refresh = ButtonView("Refresh", variant: .outline, size: .sm)
    private let back = ButtonView("Back", variant: .outline, size: .sm)
    private let done = ButtonView("Done", size: .sm)
    private var host: ModalHost?
    private var deliveries: [ScheduledTaskWebhookDelivery]?
    private var selected: ScheduledTaskWebhookDelivery?
    private var selectedId: String?
    private var error: String?

    init(context: SettingsPageContext, environmentId: String, task: ScheduledTask) {
        self.context = context
        self.environmentId = environmentId
        self.task = task
        dialog = DialogView(title: "Deliveries · \(task.title)", message: "Recent requests to this task's webhook URL.")
        dialog.maxWidth = 672
        dialog.panelContent = [body]
        refresh.action = { [weak self] in self?.load() }
        back.action = { [weak self] in self?.selectedId = nil; self?.selected = nil; self?.render() }
        done.action = { [weak self] in self?.host?.close() }
        body.onSelect = { [weak self] id in self?.open(id) }
    }

    func present() {
        host = context.presentDialog?(dialog)
        if let h = host {
            let key = ObjectIdentifier(self)
            ScheduledTaskEditor.live[key] = self
            let previous = h.onDismiss
            h.onDismiss = { previous?(); ScheduledTaskEditor.live[key] = nil }
        }
        render()
        load()
    }

    private func load() {
        guard let request = context.request else { return }
        refresh.isEnabled = false
        let env = environmentId, id = task.id
        Task { [weak self] in
            do {
                let r = try await request(env, "scheduledTasks.listWebhookDeliveries", .object(["id": .string(id), "acceptAnyOutcome": .bool(true)]))
                self?.deliveries = (r["deliveries"]?.arrayValue ?? []).compactMap(ScheduledTaskWebhookDelivery.init(json:))
                self?.error = nil
            } catch { self?.error = ScheduledTaskErrorText.message(error) }
            self?.refresh.isEnabled = true
            self?.render()
        }
    }

    private func open(_ deliveryId: String) {
        guard let request = context.request else { return }
        selectedId = deliveryId
        selected = nil
        render()
        let env = environmentId, id = task.id
        Task { [weak self] in
            do {
                let r = try await request(env, "scheduledTasks.getWebhookDelivery", .object(["id": .string(id), "deliveryId": .string(deliveryId), "acceptAnyOutcome": .bool(true)]))
                self?.selected = r["delivery"].flatMap(ScheduledTaskWebhookDelivery.init(json:))
            } catch { self?.error = ScheduledTaskErrorText.message(error) }
            self?.render()
        }
    }

    private func render() {
        let nowMs = TimestampFormat.nowMs()
        if let d = selected { body.showDetail(d, nowMs: nowMs) }
        else if selectedId != nil { body.showMessage(error ?? "Loading delivery…", error: error != nil) }
        else if let error { body.showMessage(error, error: true) }
        else if let list = deliveries { list.isEmpty ? body.showMessage("No requests yet.", error: false) : body.showList(list, nowMs: nowMs) }
        else { body.showMessage("Loading deliveries…", error: false) }
        dialog.footerButtons = [selectedId != nil ? back : refresh, done]
        dialog.panelContent = [body]
        host?.needsLayout = true
    }
}

final class ScheduledTaskDeliveriesBody: DSView {
    var onSelect: ((String) -> Void)?
    private var parts: [(NSView, CGFloat)] = []

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: parts.reduce(0) { $0 + $1.1 } + 16 * CGFloat(max(0, parts.count - 1))) }

    private func reset() { parts.forEach { $0.0.removeFromSuperview() }; parts = [] }
    private func add(_ v: NSView, _ h: CGFloat) { addSubview(v); parts.append((v, h)); invalidateIntrinsicContentSize(); needsLayout = true }

    private func paragraph(_ s: String, color: NSColor) -> (NSView, CGFloat) {
        let t = TextBlockView()
        t.text = s; t.font = DSFont.ui(14); t.lineHeight = 20; t.color = color
        return (t, t.height(forWidth: 624))
    }

    func showMessage(_ s: String, error: Bool) {
        reset()
        let p = paragraph(s, color: Themed.color(error ? \.destructive : \.mutedForeground))
        add(p.0, p.1)
    }

    func showList(_ list: [ScheduledTaskWebhookDelivery], nowMs: Int64) {
        reset()
        let v = ScheduledTaskDeliveryListView(list, nowMs: nowMs) { [weak self] id in self?.onSelect?(id) }
        add(v, CGFloat(list.count) * 37)
    }

    func showDetail(_ d: ScheduledTaskWebhookDelivery, nowMs: Int64) {
        reset()
        let head = ScheduledTaskInlineRow([BadgeView(ScheduledTaskLogic.outcomeLabel(d.outcome, pendingWindow: d.pendingWindow), variant: BadgeView.Variant(rawValue: ScheduledTaskLogic.outcomeTone(d.pendingWindow ? "coalesced" : d.outcome)) ?? .outline),
                                           plain("\(d.method) · \(ScheduledTaskLogic.relativeLabel(d.receivedAt, nowMs: nowMs))", Themed.color(\.foreground))]
                                          + (d.signatureVerified ? [plain("Signature verified", Themed.color(\.mutedForeground))] : []), trailing: [])
        add(head, 20)
        // A filter's explanation is muted, not an error; a coalescing window's run is still to come (ScheduledTasksSettings.tsx:859-880).
        if let e = d.error { let p = paragraph(e, color: Themed.color(d.outcome == "filtered" ? \.mutedForeground : \.destructive)); add(p.0, p.1) }
        block(d.pendingWindow ? "Scheduled run" : "Prompt sent to the agent",
              d.renderedPrompt ?? (d.pendingWindow ? "Run scheduled when the window closes; no run started yet." : "No run was started for this request."))
        if !d.missingFields.isEmpty { let p = paragraph("Empty placeholders: \(d.missingFields.joined(separator: ", "))", color: Themed.color(\.mutedForeground)); add(p.0, p.1) }
        block("Headers", d.headers.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
        if !d.query.isEmpty { block("Query", d.query) }
        block(d.bodyTruncated ? "Body (truncated)" : "Body", d.body.isEmpty ? "(empty)" : d.body)
    }

    private func plain(_ s: String, _ c: NSColor) -> LabelView { let l = LabelView(s, font: DSFont.ui(14), color: c); l.lineHeight = 20; return l }

    /// `DeliveryBlock`: a label over a `bg-muted rounded-md p-2 text-xs` pre, at most 256pt.
    private func block(_ title: String, _ text: String) {
        let v = DSView()
        let l = FormLabel.make(title)
        let box = BoxView()
        var s = BoxStyle(); s.radius = 6; s.fill = Themed.color(\.muted); box.boxStyle = s
        let t = TextBlockView()
        t.text = text; t.font = DSFont.mono(12); t.lineHeight = 16; t.color = Themed.color(\.foreground)
        let th = min(256 - 16, t.height(forWidth: 624 - 16))
        v.addSubview(l); v.addSubview(box); box.addSubview(t)
        l.frame = NSRect(x: 0, y: 0, width: 400, height: 16)
        box.frame = NSRect(x: 0, y: 20, width: 624, height: th + 16)
        box.autoresizingMask = [.width]
        box.clipsToBounds = true
        t.frame = NSRect(x: 8, y: 8, width: 624 - 16, height: th)
        t.autoresizingMask = [.width]
        add(v, 20 + th + 16)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for p in parts {
            p.0.frame = NSRect(x: 0, y: y, width: bounds.width, height: p.1)
            y += p.1 + 16
        }
    }
}

/// The delivery rows (`divide-y`, `py-2`, hover `bg-accent/40`).
final class ScheduledTaskDeliveryListView: DSView {
    private var rows: [ScheduledTaskInlineRow] = []
    private let ids: [String]
    private let onSelect: (String) -> Void
    private var hover: Int? { didSet { needsDisplay = true } }

    init(_ list: [ScheduledTaskWebhookDelivery], nowMs: Int64, onSelect: @escaping (String) -> Void) {
        ids = list.map(\.id)
        self.onSelect = onSelect
        super.init(frame: .zero)
        rows = list.map { d in
            func l(_ s: String, _ c: NSColor) -> LabelView { let x = LabelView(s, font: DSFont.ui(14), color: c); x.lineHeight = 20; return x }
            var items: [NSView] = [BadgeView(ScheduledTaskLogic.outcomeLabel(d.outcome, pendingWindow: d.pendingWindow), variant: BadgeView.Variant(rawValue: ScheduledTaskLogic.outcomeTone(d.pendingWindow ? "coalesced" : d.outcome)) ?? .outline),
                                   l(d.method, Themed.color(\.foreground)), l(ScheduledTaskLogic.relativeLabel(d.receivedAt, nowMs: nowMs), Themed.color(\.mutedForeground))]
            if d.outcome == "filtered", let e = d.error { items.append(l(e, Themed.color(\.mutedForeground))) }
            if !d.missingFields.isEmpty {
                items.append(l("\(d.missingFields.count) empty placeholder\(d.missingFields.count == 1 ? "" : "s")", Themed.color(\.mutedForeground)))
            }
            let r = ScheduledTaskInlineRow(items, trailing: [])
            addSubview(r)
            return r
        }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
    }

    override var wantsUpdateLayer: Bool { false }
    override func layout() { super.layout(); for (i, r) in rows.enumerated() { r.frame = NSRect(x: 0, y: CGFloat(i) * 37 + 8, width: bounds.width, height: 20) } }
    override func mouseMoved(with event: NSEvent) { hover = Int(convert(event.locationInWindow, from: nil).y / 37) }
    override func mouseExited(with event: NSEvent) { hover = nil }
    override func mouseUp(with event: NSEvent) {
        let i = Int(convert(event.locationInWindow, from: nil).y / 37)
        if i >= 0, i < ids.count { onSelect(ids[i]) }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let h = hover, h < rows.count {
            ctx.setFillColor(Themed.color(\.accent, 0.4).cgColor(in: self))
            ctx.fill(CGRect(x: 0, y: CGFloat(h) * 37, width: bounds.width, height: 36))
        }
        ctx.setFillColor(Themed.color(\.border).cgColor(in: self))
        for i in 1..<max(1, rows.count) { ctx.fill(CGRect(x: 0, y: CGFloat(i) * 37 - 1, width: bounds.width, height: 1)) }
    }
}

/// `Field`: a label (and a hint at its end) 6pt over its control, all at the field's width.
final class ScheduledTaskFieldView: DSView {
    private let label: LabelView
    private let hint: LabelView?
    let control: NSView
    private let controlHeight: CGFloat
    init(_ text: String, hint: String?, control: NSView, controlHeight: CGFloat) {
        label = FormLabel.make(text)
        self.hint = hint.map { h in
            let l = LabelView(h, font: DSFont.ui(11), color: Themed.color(\.mutedForeground, 0.8))
            l.lineHeight = 16
            l.alignment = .right
            return l
        }
        self.control = control
        self.controlHeight = controlHeight
        super.init(frame: .zero)
        addSubview(label)
        self.hint.map(addSubview)
        addSubview(control)
    }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: ceil(label.textWidth) + 1, height: 16)
        hint?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 16)
        control.frame = NSRect(x: 0, y: 22, width: bounds.width, height: controlHeight)
    }
}

/// A label and its description beside a switch (`flex items-center justify-between gap-4`).
final class ScheduledTaskSwitchRow: DSView {
    private let title: LabelView
    private let detail = TextBlockView()
    private let control: SwitchView
    init(_ text: String, detail d: String, control: SwitchView) {
        title = FormLabel.make(text)
        self.control = control
        super.init(frame: .zero)
        detail.text = d; detail.font = DSFont.ui(14); detail.lineHeight = 20; detail.color = Themed.color(\.mutedForeground)
        for v in [title, detail, control] as [NSView] { addSubview(v) }
    }
    func height(forWidth width: CGFloat) -> CGFloat { 20 + detail.height(forWidth: max(0, width - 16 - control.intrinsicContentSize.width)) }
    override func layout() {
        super.layout()
        let s = control.intrinsicContentSize
        let tw = max(0, bounds.width - 16 - s.width)
        title.frame = NSRect(x: 0, y: 0, width: tw, height: 16)
        detail.frame = NSRect(x: 0, y: 20, width: tw, height: detail.height(forWidth: tw))
        control.frame = NSRect(x: bounds.width - s.width, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }
}
