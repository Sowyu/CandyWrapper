import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// Thread pop-out windows (6316 ThreadPopoutHost.tsx, #49694, #51939), behind Labs' `threadPopoutWindowsEnabled`. A
/// thread in its own window shows only there: the main window draws `PoppedOutThreadState` for it. The window draws
/// T3's whole ChatView (ThreadPopoutHost.tsx:166-172): the header, the chat and composer, the terminal drawer and the
/// right panel without its conversation tabs (ChatView.tsx:1335-1340). It holds its own thread subscription, a second
/// `ComposerController` on the shared drafts, as a side chat's pane does, and its own terminal, files, browser, pull
/// request, device, script and git controllers on the stores every window shares. Closing it releases all of that and
/// hands the thread back.
/// A notification for its thread raises it, and the app-wide keys run in the main window.
@MainActor
final class ThreadPopoutController: NSObject, NSWindowDelegate {
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private weak var composer: ComposerController?
    /// The main window's thread controller, for the handlers a pop-out's controllers borrow from the main window's.
    weak var threads: ThreadController?
    /// A window closed: the main window takes its thread back if it shows the placeholder for it.
    var onReturn: (ThreadId) -> Void = { _ in }
    /// The main window's keybinding context, which the window's own values extend.
    var shortcutContext: () -> KeybindingContext = { KeybindingContext() }
    /// The header's ⋯ menu for the window's thread (`showThreadMenu`).
    var threadMenu: (ThreadId, NSEvent, NSView, NSPoint?, @escaping () -> Void) -> Void = { _, _, _, _, _ in }
    /// Runs one of `mainWindowCommands` in the main window and brings it forward; false when nothing ran.
    var runMainCommand: (Shortcuts.Invocation) -> Bool = { _ in false }
    static let mainWindowCommands = ["commandPalette.toggle", "filePicker.toggle", "projectSearch.toggle", "chat.new",
                                     "chat.newLocal", "chat.newWithoutProject", "usage.open"]

    /// The controllers behind a pop-out's panels. They end their streams when they go (each one's `deinit`).
    @MainActor private final class Surfaces {
        let terminal: TerminalController
        let files: FilesController
        let browser: BrowserController
        let pullRequests: ThreadPullRequestsController
        let devices: DevicePanelController
        let scripts: ProjectScriptsController
        let git: GitController

        init(id: ThreadId, panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments,
             composer: ComposerController, main: ThreadController?) {
            terminal = TerminalController(panel: panel, sidebar: sidebar, environments: environments)
            files = FilesController(panel: panel, sidebar: sidebar, environments: environments)
            files.inPopout = true
            let capabilities = main?.pullRequests.capabilities ?? PullRequestCapabilities(environments: environments)
            pullRequests = ThreadPullRequestsController(panel: panel, sidebar: sidebar, environments: environments, capabilities: capabilities)
            // The controller makes itself the app's one weak link handler; the main window's keeps the job, so its
            // previews still work after this window closes.
            if let main { MarkdownView.linkHandler = main.pullRequests }
            browser = BrowserController(panel: panel, sidebar: sidebar, environments: environments, files: files)
            devices = DevicePanelController(panel: panel, environments: environments, files: files)
            scripts = ProjectScriptsController(panel: panel, sidebar: sidebar, composer: composer, terminal: terminal)
            git = GitController(panel: panel, sidebar: sidebar, environments: environments, composer: composer)
            // The same wiring as the main window's (ThreadController.init), on this window's views and composer.
            files.serverConfig = main?.files.serverConfig
            files.openThread = { [weak main] other in main?.open(other) }
            pullRequests.openThreadId = { id }
            pullRequests.addToChat = { [weak composer] records in records.forEach { composer?.addReviewComment($0) } }
            pullRequests.handoff = { [weak composer] task in composer?.appendHandoff(task) ?? false }
            pullRequests.openIntegratedBrowser = { [weak browser] url in browser?.openURL(url.absoluteString) }
            pullRequests.openBrowserLink = { [weak browser] url in browser?.openLink(url) ?? false }
            terminal.openBrowserLink = { [weak browser] url in browser?.openLink(url) ?? false }
            terminal.availableEditors = { [weak main] env in main?.composer.config(env)?.availableEditors }
            terminal.homeDirectory = { [weak main] env in main?.composer.config(env)?.homeDirectory }
            terminal.onAddToChat = { [weak composer] selection in composer?.addTerminalContext(selection) }
            terminal.onScriptStarted = { [weak panel, weak browser] script in
                guard let panel, script.autoOpenPreview == true, let raw = script.previewUrl, panel.browserAvailable else { return }
                guard let url = PreviewURL.normalize(raw) else {
                    panel.toasts.show(ToastView(title: "Could not open preview", message: "An unexpected error occurred.", kind: .error))
                    return
                }
                browser?.openURL(url)
            }
            scripts.saveActions = main?.scripts.saveActions
            scripts.readFile = main?.scripts.readFile
            scripts.openProjectSettings = main?.scripts.openProjectSettings
            git.openSourceControlSettings = main?.git.openSourceControlSettings
            let (terminal, browser, devices, pullRequests) = (terminal, browser, devices, pullRequests)
            files.onSync = { [weak terminal, weak browser, weak devices, weak pullRequests] in
                pullRequests?.sync(); browser?.sync(); terminal?.panelChanged(); devices?.sync()
            }
            files.onTerminalTabsClosed = { [weak terminal] tabs in terminal?.panelTerminalsClosed(tabs) }
            panel.onRightPanelHide = { [weak browser, weak devices] in browser?.floatOnPanelHide($0); devices?.floatOnPanelHide($0) }
            panel.confirmCloseTerminalTab = { [weak terminal] surface, close in terminal?.confirmCloseSurface(surface, then: close) }
            panel.timeline.worktreeSetup.onOpenTerminal = { [weak panel, weak terminal] in
                guard let id = panel?.timeline.worktreeSetup.snapshot?.terminalId else { return }
                terminal?.openExistingSetupTerminal(id)
            }
            panel.model.runShellCommand = { [weak terminal] command in
                terminal?.runScript(ProjectScript(id: "chat-code-block", name: "Chat code block", command: command), preserveHistory: true)
            }
            panel.lazyDiffPanel.set(\.canReadFiles, { [weak environments] in
                guard let env = id.environmentId else { return false }
                return environments?.authSession(env)?.grants(AuthScopes.filesystemRead) == true
            })
            panel.lazyDiffPanel.configure { [weak composer] diff in
                diff.onDeleteReviewComment = { [weak composer] id in composer?.deleteReviewComment(id) }
                diff.onReviewComment = { [weak composer] record in composer?.addReviewComment(record) }
            }
            panel.lazyFileSurface.configure { [weak composer] file in
                file.onReviewComment = { [weak composer] record in composer?.addReviewComment(record) }
                file.onDeleteReviewComment = { [weak composer] id in composer?.deleteReviewComment(id) }
                file.onUpdateReviewComment = { [weak composer] record in composer?.updateReviewComment(record) }
            }
        }

        func show(_ id: ThreadId) {
            files.show(id)
            terminal.show(id)
            scripts.show(id)
            git.refresh()
            if let env = id.environmentId { sessionChanged(env) }
        }

        func registerShortcuts(_ shortcuts: Shortcuts, panel: ThreadPanelView) {
            terminal.registerShortcuts(shortcuts)
            scripts.registerShortcuts(shortcuts)
            git.registerShortcuts(shortcuts)
            files.registerShortcuts(shortcuts)
            pullRequests.registerShortcuts(shortcuts)
            browser.registerShortcuts(shortcuts)
            // The main window's `diff.toggle`, `rightPanel.toggle` and `rightPanel.toggleMaximized` (ThreadController).
            shortcuts.on(["diff.toggle", "rightPanel.toggle"]) { [weak panel] call in
                guard let panel, panel.window != nil else { return false }
                if call.command == "diff.toggle" { return panel.toggleDiff() }
                panel.toggleRightPanel()
                return true
            }
            shortcuts.on("rightPanel.toggleMaximized") { [weak panel] call in
                guard let panel, panel.window != nil else { return false }
                if !call.isRepeat { panel.toggleMaximized() }
                return true
            }
        }

        func sessionChanged(_ env: String) {
            terminal.sessionChanged(env)
            git.sessionChanged(env)
            browser.sessionChanged(env)
            devices.sync()
        }

        func shellChanged() {
            git.refresh()
            files.shellChanged()
            scripts.refresh()
            pullRequests.sync()
        }

        /// Saves open edits and lets go of the thread's terminals before the controllers go.
        func end() {
            files.show(nil)
            terminal.show(nil)
            scripts.show(nil)
        }
    }

    @MainActor private final class Popout {
        let id: ThreadId
        let window: NSWindow
        let chat = ThreadPanelView()
        /// Redesign's header band: the thread's title pill and its controls, as the main window's tab band holds them.
        var band: DitherTabStripView?
        var composer: ComposerController?
        var session: ThreadSession?
        var surfaces: Surfaces?
        var shortcuts: Shortcuts?
        var appearanceObserver: NSKeyValueObservation?
        init(id: ThreadId, window: NSWindow) { self.id = id; self.window = window }
    }
    private var popouts: [ThreadId: Popout] = [:]

    init(sidebar: SidebarContentView, environments: Environments, composer: ComposerController) {
        self.sidebar = sidebar
        self.environments = environments
        self.composer = composer
    }

    /// `canPopout` (6316 threadActionMenu.logic.ts:110 with Sidebar.tsx): the setting is on, or the thread is already out,
    /// so the way back stays after the setting goes off.
    func canPopout(_ id: ThreadId) -> Bool {
        isPoppedOut(id) || ClientSettingsStore.shared.current.bool("threadPopoutWindowsEnabled")
    }

    func isPoppedOut(_ id: ThreadId) -> Bool { popouts[id] != nil }

    /// The thread's window holds the keyboard (`isThreadPopoutFocused`).
    func isKey(_ id: ThreadId) -> Bool { popouts[id]?.window.isKeyWindow == true }

    func raise(_ id: ThreadId) {
        guard let p = popouts[id] else { return }
        if p.window.isMiniaturized { p.window.deminiaturize(nil) }
        p.window.makeKeyAndOrderFront(nil)
    }

    /// Closing the window returns the thread (`closeThreadPopout`).
    func close(_ id: ThreadId) { popouts[id]?.window.close() }

    /// Opens `id` in its own window, or brings that window forward.
    func popOut(_ id: ThreadId, near parent: NSWindow?) {
        if popouts[id] != nil { raise(id); return }
        guard let env = id.environmentId, let composer, let sidebar else { return }
        // The main window's kind: "the chat draws its own header, like the main window", hiddenInset with the buttons
        // in the 52pt top bar, 1080 by 800 within the screen, the main window's minimum (DesktopWindow.ts:108,
        // 832-846 at 6316), and the main window's zoom (:908).
        let window = MainWindow()
        let screen = (parent?.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1080, height: 800)
        window.setContentSize(NSSize(width: min(1080, screen.width), height: min(800, screen.height)))
        if let main = parent as? MainWindow { window.setWorkspaceZoom(main.workspaceZoomLevel) }
        window.title = shell(id)?.title ?? "Thread"
        window.delegate = self
        let p = Popout(id: id, window: window)
        popouts[id] = p

        p.chat.popoutHeader = true
        p.chat.header.onThreadMenu = { [weak self, weak chat = p.chat] event, view in
            let anchor = event.type == .rightMouseDown ? nil : NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4)
            self?.threadMenu(id, event, view, anchor, { chat?.header.beginTitleRename() })
        }
        p.chat.model.environmentId = env
        let content = PopoutContentView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        content.chat = p.chat
        content.addSubview(p.chat)
        window.contentView = content
        syncBand(p)
        // Redesign keeps its header in a band of its own; the other themes keep it in the chat.
        p.appearanceObserver = window.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { if let self, let p = self.popouts[id] { self.syncBand(p) } }
        }

        let chatComposer = ComposerController(panel: p.chat, sidebar: sidebar, environments: environments, embeddedIn: composer)
        p.composer = chatComposer
        chatComposer.showThread(id)
        let surfaces = Surfaces(id: id, panel: p.chat, sidebar: sidebar, environments: environments, composer: chatComposer, main: threads)
        p.surfaces = surfaces
        let shortcuts = Shortcuts(window: window)
        shortcuts.context = { [weak self, weak window, weak chatComposer, weak chat = p.chat, weak surfaces] in
            var values = self?.shortcutContext().values ?? [:]
            for (key, value) in chatComposer?.shortcutContext ?? [:] { values[key] = value }
            values["editableFocus"] = Shortcuts.editableFocused(in: window)
            values["draftThreadRoute"] = false
            values["rightPanelOpen"] = chat?.rightPanelOpen ?? false
            values["terminalOpen"] = chat?.terminalOpen ?? false
            values["terminalFocus"] = surfaces?.terminal.isFocused ?? false
            values["previewFocus"] = surfaces?.browser.isFocused ?? false
            return KeybindingContext(values)
        }
        chatComposer.registerShortcuts(shortcuts)
        surfaces.registerShortcuts(shortcuts, panel: p.chat)
        window.onStrayKey = { [weak chatComposer] event in chatComposer?.takeStrayKey(event, excluding: []) ?? false }
        window.onStrayPaste = { [weak window, weak chatComposer] asText, perform in
            chatComposer?.takeStrayPaste(in: window, asText: asText, perform: perform, excluding: []) ?? false
        }
        // A pop-out cycles its own areas; it has no sidebar (`startWorkspaceFocusIn`, workspaceFocus.ts at 6316).
        let focus = WorkspaceFocus(window: { [weak chat = p.chat] in chat?.window }) { [weak chat = p.chat, weak chatComposer, weak surfaces] in
            guard let chat, let surfaces else { return [] }
            return WorkspaceFocus.threadAreas(panel: chat, sidebar: nil, sidebarFocus: nil,
                                              focusComposer: { chatComposer?.focusComposer() }, terminal: surfaces.terminal)
        }
        shortcuts.on(["workspace.focusNext", "workspace.focusPrevious"]) { call in
            focus.move(call.command == "workspace.focusNext" ? 1 : -1)
        }
        // The app-wide commands a pop-out has no place for run in the main window, which comes forward
        // (`MAIN_WINDOW_COMMANDS`, ThreadPopoutHost.tsx:65-86 at 6316).
        for command in Self.mainWindowCommands {
            shortcuts.on(command) { [weak self] call in self?.runMainCommand(call) ?? false }
        }
        shortcuts.on("thread.popout") { [weak self] call in
            if !call.isRepeat { self?.close(id) }
            return true
        }
        p.shortcuts = shortcuts

        // The header's project crumb and icon, as the main window paints them before the first projection.
        p.chat.projectIconForTitle = { [weak sidebar] title in
            sidebar?.snapshot?.projects.first { $0.title == title }.map(ProjectIconSource.init)
        }
        if let shell = shell(id) {
            let project = sidebar.snapshot?.projects.first { $0.id == shell.projectId }
            p.chat.beginThreadSwitch(projectTitle: project.map { ThreadSession.crumbTitle($0, sidebar: sidebar) } ?? "",
                                     threadTitle: shell.title, keepRows: false)
            p.chat.header.projectIcon = project.map(ProjectIconSource.init)
        }
        // The session reads the sidebar's snapshot for the project and workspace root, and changes nothing there.
        let session = ThreadSession(threadId: id, panel: p.chat, sidebar: sidebar, cache: environments.threadCache)
        session.onProjection = { [weak window, weak chatComposer, weak surfaces] projection, onlyStreamingText in
            if onlyStreamingText {
                chatComposer?.projectionTextChanged(projection, threadId: id)
                return
            }
            chatComposer?.projectionChanged(projection, threadId: id)
            if let projection { surfaces?.files.workspaceMutated(TurnDiffs.workspaceMutationId(projection), threadId: id) }
            if let title = projection?.thread.title, window?.title != title { window?.title = title }
        }
        session.onStatus = { [weak self, weak chatComposer] status in
            chatComposer?.threadStatusChanged(status, threadId: id)
            if status == .deleted { self?.close(id) }
        }
        if let shellSession = environments.session(env) { session.attach(shellSession) }
        p.session = session
        session.paintRetained()
        // The drawer's height is clamped to the panel's, so the panel takes its size before the terminal shows.
        content.layoutSubtreeIfNeeded()
        surfaces.show(id)

        // Over the main window, a step down and right of its centre, like a new browser window.
        if let f = parent?.frame {
            window.setFrameOrigin(NSPoint(x: f.midX - window.frame.width / 2 + 40, y: f.midY - window.frame.height / 2 - 40))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak chatComposer] in chatComposer?.focusComposer() }
    }

    /// Redesign's band holds the window's title pill at the left and the header pill at the right, as the main
    /// window's tab band does (AppDelegate), and drags the window. Other themes draw the chat's own header.
    private func syncBand(_ p: Popout) {
        guard let content = p.window.contentView as? PopoutContentView else { return }
        let dither = ThemeRuntime.isDither(dark: p.window.effectiveAppearance.isDark)
        if dither, p.band == nil {
            let band = DitherTabStripView(frame: .zero)
            band.showsTabs = false
            band.leadingAccessory = p.chat.titlePill
            band.trailingAccessory = p.chat.header.pill
            content.addSubview(band)
            p.band = band
        } else if !dither, let band = p.band {
            band.leadingAccessory = nil
            band.trailingAccessory = nil
            band.removeFromSuperview()
            p.band = nil
        }
        content.band = p.band
        p.chat.needsLayout = true
    }

    /// The window closes when its thread is deleted or archived (ThreadPopoutHost.tsx `gone`), and keeps its title.
    func shellChanged(_ snapshot: ShellSnapshot) {
        for (id, p) in popouts {
            guard let env = id.environmentId, environments.hasShell(env) else { continue }
            if let thread = snapshot.threads.first(where: { $0.id == id }) {
                if p.window.title != thread.title { p.window.title = thread.title }
                p.surfaces?.shellChanged()
            } else if !environments.hasPartialShell(env) {
                close(id)
            }
        }
    }

    /// An environment's session started, was replaced or ended: each window on it follows the new one.
    func sessionChanged(_ environmentId: String) {
        for (id, p) in popouts where id.environmentId == environmentId {
            p.surfaces?.sessionChanged(environmentId)
            if let shell = environments.session(environmentId) { p.session?.attach(shell) } else { p.session?.detach() }
        }
    }

    /// Before the app quits: nothing is restored after a relaunch, so drafts are saved now.
    func closeAll() { for id in Array(popouts.keys) { close(id) } }

    /// `--popout-check`: opens the window's right panel on the diff and its terminal drawer, closes the window after
    /// `hold` seconds, and a moment later prints to stderr what of it is still alive: `popout-check ok` when nothing
    /// is. A closed pop-out must hold no subscription, stream, terminal or view (the zero idle cost rule).
    func checkRelease(_ id: ThreadId, hold: Double = 5) {
        guard popouts[id] != nil else { return Self.report("popout-check failed: no window") }
        // The panel opens once the thread's first projection is in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let p = self?.popouts[id] else { return }
                if !p.chat.rightPanelOpen { p.chat.toggleDiff() }
                if !p.chat.terminalOpen { p.chat.onTerminalToggle?() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let p = self.popouts[id] else { return Self.report("popout-check failed: the window closed early") }
                let opened = p.chat.rightPanelOpen && p.chat.terminalOpen
                var held: [(String, () -> AnyObject?)] = []
                func watch(_ name: String, _ object: AnyObject?) { weak var w = object; held.append((name, { w })) }
                watch("window", p.window); watch("chat", p.chat); watch("composer", p.composer); watch("session", p.session)
                watch("band", p.band); watch("terminal", p.surfaces?.terminal); watch("files", p.surfaces?.files)
                watch("browser", p.surfaces?.browser); watch("pullRequests", p.surfaces?.pullRequests)
                watch("devices", p.surfaces?.devices); watch("scripts", p.surfaces?.scripts); watch("git", p.surfaces?.git)
                watch("terminalDrawer", p.chat.lazyTerminalDrawer.loaded); watch("diffPanel", p.chat.lazyDiffPanel.loaded)
                self.close(id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let alive = held.filter { $0.1() != nil }.map(\.0)
                    if !opened { Self.report("popout-check failed: the right panel or terminal did not open") }
                    else if alive.isEmpty { Self.report("popout-check ok") }
                    else { Self.report("popout-check leak: " + alive.joined(separator: ", ")) }
                }
            }
        }
    }

    private static func report(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let p = popouts.first(where: { $0.value.window === window })?.value else { return }
        popouts[p.id] = nil
        p.appearanceObserver = nil
        p.session?.end()
        p.session = nil
        p.surfaces?.end()
        p.surfaces = nil
        p.composer?.tearDown()
        p.composer = nil
        p.shortcuts?.invalidate()
        p.shortcuts = nil
        p.band?.leadingAccessory = nil
        p.band?.trailingAccessory = nil
        p.band = nil
        p.chat.removeFromSuperview()
        window.delegate = nil
        // The content view goes with the window's last reference; dropping it here keeps nothing alive until then.
        window.contentView = nil
        onReturn(p.id)
    }

    private func shell(_ id: ThreadId) -> ThreadShell? { sidebar?.snapshot?.threads.first { $0.id == id } }
}

/// A pop-out's content. The chat fills the window and its header shares the top bar with the window's buttons, which
/// its `contentStart` clears. Under Redesign the band takes the top bar and the chat starts under it, its rows running
/// on up under the band as they do in the main window.
private final class PopoutContentView: NSView {
    weak var chat: ThreadPanelView?
    weak var band: DitherTabStripView? { didSet { needsLayout = true } }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let top = band == nil ? 0 : DitherChrome.band
        band?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: DitherChrome.band)
        chat?.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }
}
