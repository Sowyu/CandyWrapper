import AppKit
import DesignSystem
import Features
import T3Protocol
import T3Store

/// Ctrl+Tab's recent threads (6316 web/components/recentThreads/RecentThreadSwitcher.tsx:56-230, #36480): this window's
/// visits in memory, a tap flips back, holding Ctrl past 200 ms shows the list, Tab and Shift+Tab move, releasing
/// Ctrl opens and Escape cancels. The key capture and the timer exist only while Ctrl is held.
@MainActor
final class RecentThreadsController {
    private weak var window: NSWindow?
    private weak var shortcuts: Shortcuts?
    private weak var threads: ThreadController?
    private weak var sidebar: SidebarContentView?
    /// Whether the palette or a dialog is up, which keeps the switcher shut.
    var blocked: () -> Bool = { false }
    private var visits: [String] = []
    private var state: RecentThreadSwitcher.Open?
    private var overlay: RecentThreadOverlay?
    private var showTimer: DispatchWorkItem?
    private var resignObserver: NSObjectProtocol?

    init(window: NSWindow, shortcuts: Shortcuts, threads: ThreadController, sidebar: SidebarContentView) {
        self.window = window
        self.shortcuts = shortcuts
        self.threads = threads
        self.sidebar = sidebar
        shortcuts.on([RecentThreadSwitcher.nextCommand, RecentThreadSwitcher.previousCommand]) { [weak self] call in
            self?.open(backwards: call.command == RecentThreadSwitcher.previousCommand) ?? false
        }
        recordVisit()
    }

    /// The window's open thread changed (`router.subscribe("onBeforeLoad")`).
    func recordVisit() {
        guard let id = threads?.openThreadId else { return }
        visits = RecentThreadSwitcher.record(id.rawValue, in: visits)
    }

    /// Persisted, not archived, not moved away (`openableThreadKeys`).
    private func openable() -> [ThreadShell] {
        (sidebar?.snapshot?.threads ?? []).filter { $0.archivedAt == nil && $0.handoff?.state != .departed }
    }

    private func readList(backwards: Bool) -> (keys: [String], options: RecentThreadSwitcher.Options) {
        let shells = openable()
        let list = RecentThreadSwitcher.list(visits: visits, visible: Set(shells.map(\.id.rawValue))) {
            shells.map { ($0.id.rawValue, Double(SidebarModel.resolveThreadActivityTimestamp(SidebarThread($0))?.epochMs ?? 0)) }
        }
        // The first row is covered unless the window is on its thread.
        let covered = list.keys.first.map { $0 != threads?.openThreadId?.rawValue } ?? true
        return (list.keys, .init(backwards: backwards, covered: covered, ownCount: list.ownCount))
    }

    private func open(backwards: Bool) -> Bool {
        guard state == nil, !blocked() else { return false }
        let list = readList(backwards: backwards)
        // Only Ctrl held shows the list; any other binding switches at once.
        let ctrl = NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if !ctrl {
            if let target = RecentThreadSwitcher.tapTarget(list.keys, list.options) { navigate(target) }
            return true
        }
        apply(RecentThreadSwitcher.open(list.keys, list.options))
        guard state != nil else { return true }
        shortcuts?.capture = { [weak self] event in self?.capture(event) ?? false }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dispatch(.cancel) }
        }
        let show = DispatchWorkItem { [weak self] in self?.dispatch(.show) }
        showTimer = show
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(RecentThreadSwitcher.showDelayMs), execute: show)
        return true
    }

    private func capture(_ event: NSEvent) -> Bool {
        switch event.type {
        case .flagsChanged:
            if !event.modifierFlags.contains(.control) { dispatch(.commit) }
            return false
        case .keyDown:
            let key = switch event.keyCode { case 53: "Escape"; case 48: "Tab"; case 36, 76: "Enter"; default: "" }
            let command = shortcuts.flatMap { ActiveKeymap.resolve(event, context: $0.context()) }
            if let e = RecentThreadSwitcher.keyEvent(key: key, ctrl: event.modifierFlags.contains(.control),
                                                     shift: event.modifierFlags.contains(.shift), command: command) {
                dispatch(e)
            }
            return true
        case .keyUp:
            return true
        default:
            return false
        }
    }

    private func dispatch(_ event: RecentThreadSwitcher.Event) {
        guard let state else { return }
        apply(RecentThreadSwitcher.update(state, event))
    }

    private func apply(_ result: RecentThreadSwitcher.Result) {
        state = result.state
        if let state, state.shown { show(state) } else { overlay?.removeFromSuperview(); overlay = nil }
        if state == nil {
            showTimer?.cancel()
            showTimer = nil
            shortcuts?.capture = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
        }
        // A thread archived or deleted while the list was open is not opened.
        if let target = result.switchTo, openable().contains(where: { $0.id.rawValue == target }) { navigate(target) }
    }

    private func show(_ state: RecentThreadSwitcher.Open) {
        guard let window else { return }
        let overlay = self.overlay ?? {
            let o = RecentThreadOverlay()
            o.onCancel = { [weak self] in self?.dispatch(.cancel) }
            o.list.onChoose = { [weak self] i in self?.dispatch(.choose(i)) }
            o.list.rows = rows(state)
            o.present(in: window)
            self.overlay = o
            return o
        }()
        overlay.list.highlight = state.highlight
        overlay.needsLayout = true
    }

    private func rows(_ state: RecentThreadSwitcher.Open) -> [RecentThreadListView.Row] {
        let snapshot = sidebar?.snapshot
        let shown = Dictionary((sidebar?.shownItems ?? []).compactMap { if case .row(let r) = $0 { (r.id.rawValue, r) } else { nil } }) { a, _ in a }
        return state.order.enumerated().compactMap { index, key in
            guard let shell = snapshot?.threads.first(where: { $0.id.rawValue == key }) else { return nil }
            let project = snapshot?.projects.first { $0.id == shell.projectId }
            let row = shown[key]
            return RecentThreadListView.Row(
                title: shell.title, projectTitle: project?.title, projectIcon: project.map(ProjectIconSource.init),
                environmentLabel: row?.environmentLabel, status: row?.topStatus, statusLabel: row?.statusLabel,
                current: index == 0 && !state.covered, timeLabel: row?.timeLabel ?? "",
                providers: row?.providers ?? SidebarListBuilder.providerStack(history: (shell.providerInstanceHistory ?? []).map(\.rawValue),
                                                                              current: shell.runtimeInstanceId))
        }
    }

    private func navigate(_ key: String) {
        let id = ThreadId(key)
        sidebar?.navigated(to: id)
        threads?.open(id)
    }
}
