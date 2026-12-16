import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// Thread pop-out windows (6316 ThreadPopoutHost.tsx, #49694, #51939), behind Labs' `threadPopoutWindowsEnabled`. A
/// thread in its own window shows only there: the main window draws `PoppedOutThreadState` for it. The window holds its
/// own thread subscription and a second `ComposerController` on the shared drafts, as a side chat's pane does, and
/// closing it releases all of that and hands the thread back.
// ponytail: the window shows the chat and composer only; port the header actions, right panel, terminal drawers, notification raise and MAIN_WINDOW_COMMANDS key forwarding when pop-outs leave Labs
@MainActor
final class ThreadPopoutController: NSObject, NSWindowDelegate {
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private weak var composer: ComposerController?
    /// A window closed: the main window takes its thread back if it shows the placeholder for it.
    var onReturn: (ThreadId) -> Void = { _ in }
    /// The main window's keybinding context, which the window's own values extend.
    var shortcutContext: () -> KeybindingContext = { KeybindingContext() }

    @MainActor private final class Popout {
        let id: ThreadId
        let window: NSWindow
        let chat = ThreadPanelView()
        var composer: ComposerController?
        var session: ThreadSession?
        var shortcuts: Shortcuts?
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true // the title sits on the chat's own background
        window.contentMinSize = NSSize(width: 480, height: 420)
        window.backgroundColor = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 10 / 255, green: 10 / 255, blue: 10 / 255, alpha: 1) : .white }
        window.title = shell(id)?.title ?? "Thread"
        window.delegate = self
        let p = Popout(id: id, window: window)
        popouts[id] = p

        p.chat.isEmbedded = true
        p.chat.model.environmentId = env
        p.chat.autoresizingMask = [.width, .height]
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 880, height: 760))
        p.chat.frame = content.bounds
        content.addSubview(p.chat)
        window.contentView = content

        let chatComposer = ComposerController(panel: p.chat, sidebar: sidebar, environments: environments, embeddedIn: composer)
        p.composer = chatComposer
        chatComposer.showThread(id)
        let shortcuts = Shortcuts(window: window)
        shortcuts.context = { [weak self, weak window, weak chatComposer] in
            var values = self?.shortcutContext().values ?? [:]
            for (key, value) in chatComposer?.shortcutContext ?? [:] { values[key] = value }
            values["editableFocus"] = Shortcuts.editableFocused(in: window)
            values["rightPanelOpen"] = false
            values["terminalOpen"] = false
            values["terminalFocus"] = false
            return KeybindingContext(values)
        }
        chatComposer.registerShortcuts(shortcuts)
        shortcuts.on("thread.popout") { [weak self] call in
            if !call.isRepeat { self?.close(id) }
            return true
        }
        p.shortcuts = shortcuts

        let session = ThreadSession(threadId: id, panel: p.chat, sidebar: nil, cache: environments.threadCache)
        session.onProjection = { [weak window, weak chatComposer] projection, onlyStreamingText in
            if onlyStreamingText {
                chatComposer?.projectionTextChanged(projection, threadId: id)
                return
            }
            chatComposer?.projectionChanged(projection, threadId: id)
            if let title = projection?.thread.title, window?.title != title { window?.title = title }
        }
        session.onStatus = { [weak self, weak chatComposer] status in
            chatComposer?.threadStatusChanged(status, threadId: id)
            if status == .deleted { self?.close(id) }
        }
        if let shellSession = environments.session(env) { session.attach(shellSession) }
        p.session = session
        session.paintRetained()

        // Over the main window, a step down and right of its centre, like a new browser window.
        if let f = parent?.frame {
            window.setFrameOrigin(NSPoint(x: f.midX - window.frame.width / 2 + 40, y: f.midY - window.frame.height / 2 - 40))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak chatComposer] in chatComposer?.focusComposer() }
    }

    /// The window closes when its thread is deleted or archived (ThreadPopoutHost.tsx `gone`), and keeps its title.
    func shellChanged(_ snapshot: ShellSnapshot) {
        for (id, p) in popouts {
            guard let env = id.environmentId, environments.hasShell(env) else { continue }
            if let thread = snapshot.threads.first(where: { $0.id == id }) {
                if p.window.title != thread.title { p.window.title = thread.title }
            } else if !environments.hasPartialShell(env) {
                close(id)
            }
        }
    }

    /// Before the app quits: nothing is restored after a relaunch, so drafts are saved now.
    func closeAll() { for id in Array(popouts.keys) { close(id) } }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let p = popouts.first(where: { $0.value.window === window })?.value else { return }
        popouts[p.id] = nil
        p.session?.end()
        p.session = nil
        p.composer?.tearDown()
        p.composer = nil
        p.shortcuts?.invalidate()
        p.shortcuts = nil
        p.chat.removeFromSuperview()
        window.delegate = nil
        // The content view goes with the window's last reference; dropping it here keeps nothing alive until then.
        window.contentView = nil
        onReturn(p.id)
    }

    private func shell(_ id: ThreadId) -> ThreadShell? { sidebar?.snapshot?.threads.first { $0.id == id } }
}
