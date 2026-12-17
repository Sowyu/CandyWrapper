import AppKit
import DesignSystem
import Features
import T3Protocol

/// The thread details card's "Open in" split row and `editor.openFavorite` (Cmd+O): T3's `OpenInPicker`
/// with `displayMode="panel"` (apps/web/src/components/chat/OpenInPicker.tsx:205-463) and
/// `useOpenFavoriteEditorShortcut`. The workspace opens through `shell.openInEditor` on the thread's
/// environment, so the server launches the editor; the choice is remembered as T3's `t3code:last-editor`.
@MainActor
final class OpenInController {
    /// The details card, built the first time it opens; `render` fills it then.
    private let lazyCard: LazyView<ThreadDetailsCardView>
    private let git: GitController
    private let environments: Environments
    private let composer: ComposerController

    init(card: LazyView<ThreadDetailsCardView>, pill: DitherHeaderPillView, git: GitController, environments: Environments, composer: ComposerController, shortcuts: Shortcuts?) {
        lazyCard = card
        self.git = git
        self.environments = environments
        self.composer = composer
        card.configure { [weak self] card in
            card.openIn.primary.action = { [weak self] in self?.open(nil) }
            card.openIn.secondary.action = { [weak self, weak card] in if let card { self?.showMenu(card.openIn) } }
            self?.render()
        }
        // Redesign's actions menu: "Open in <editor>", then "Open in..." with every editor.
        pill.menuSections[.editor] = { [weak self] in self?.actionsMenuItems() ?? [] }
        git.onRender = { [weak self] in self?.render() }
        // `useOpenFavoriteEditorShortcut`: only while the picker shows, an editor is known and there is a workspace.
        shortcuts?.on("editor.openFavorite") { [weak self] _ in
            guard let self, self.isShown, self.remote != .unavailable, let editor = self.preferred, self.cwd != nil else { return false }
            self.open(editor)
            return true
        }
        render()
    }

    private var environmentId: String? { git.target?.environmentId }
    private var cwd: String? { git.target?.cwd }
    /// `resolveRemoteOpenState` (remoteOpen.ts:58-97) for this client, which runs beside its primary environment:
    /// the primary execs locally; any other environment opens through deep links to its desktop SSH alias, else
    /// the first host the server advertises, else it has no SSH route.
    /// The SSH user rides along: the saved target's, else the alias's `user@` part, else the advertised one.
    private enum RemoteOpen: Equatable { case localExec, links(host: String, username: String?), unavailable }
    private var remote: RemoteOpen { remote(environmentId) }
    private func remote(_ environmentId: String?) -> RemoteOpen {
        guard let environmentId, environmentId != environments.primaryId else { return .localExec }
        if let saved = environments.saved.first(where: { $0.environmentId == environmentId }), let alias = saved.sshAlias, !alias.isEmpty {
            let destination = OpenInEditors.sshDestination(alias: alias, username: saved.sshTarget?.username)
            return .links(host: destination.host, username: destination.username)
        }
        if let target = composer.config(environmentId)?.remoteOpenTargets.first, let host = target["host"]?.stringValue {
            return .links(host: host, username: target["username"]?.stringValue)
        }
        return .unavailable
    }
    private var remoteHost: (host: String, username: String?)? { if case .links(let host, let username) = remote { (host, username) } else { nil } }
    /// `primaryServerAvailableEditorsAtom` locally; in remote mode the remote-capable ones (`useRemoteCapableEditors`,
    /// the primary's probe standing in for the desktop's), VS Code when none.
    private var available: [String] { available(remote) }
    private func available(_ remote: RemoteOpen) -> [String] {
        let local = environments.primaryId.flatMap { composer.config($0)?.availableEditors } ?? []
        guard remote != .localExec else { return local }
        let capable = local.filter { OpenInEditors.remoteURL(editor: $0, host: "host", path: "/") != nil }
        return capable.isEmpty ? ["vscode"] : capable
    }
    private var preferred: String? { preferred(available) }
    private func preferred(_ available: [String]) -> String? {
        OpenInEditors.preferred(available: available, last: UserDefaults.standard.string(forKey: OpenInEditors.lastEditorKey))
    }
    /// `shouldShowOpenInPicker` (OpenInPicker.logic.ts:5-22): the primary environment, or a remote one in link or
    /// "no SSH route" mode.
    private var isShown: Bool { git.target != nil }
    /// `environmentLabel` in the menu's remote rows.
    private var environmentLabel: String { environmentId.flatMap { environments.label($0) } ?? "this machine" }

    private static func icon(_ editor: String) -> IconName {
        switch editor {
        case "file-manager": .brandFinder
        case "cursor": .brandCursor
        case "kiro": .brandKiro
        case "trae": .brandTrae
        case "zed": .brandZed
        case "devin": .brandDevin
        default: .squareArrowOutUpRight
        }
    }

    /// Every render: the file header's picker follows the preferred editor too.
    var onRender: (() -> Void)?

    func render() {
        onRender?()
        guard let card = lazyCard.loaded else { return }
        card.showsOpenIn = isShown
        guard isShown else { return }
        let editor = preferred
        let part = card.openIn.primary
        // `primaryLabel` in panel mode, with the primary option's icon (`text-foreground`, every editor is a
        // brand on macOS) or the generic one in `muted-foreground`.
        part.text = "Open in \(editor.map(OpenInEditors.label) ?? "editor")"
        part.image = editor.flatMap(OpenInEditors.image)
        part.icon = (editor.map(Self.icon) ?? .squareArrowOutUpRight).definition
        part.iconColor = editor == nil ? nil : Themed.color(\.contrastForeground)
        part.isEnabled = editor != nil && cwd != nil && remote != .unavailable
        part.setAccessibilityLabel(part.text)
    }

    /// Redesign's section: the preferred editor, then a submenu of every editor (picking one opens it and makes it the
    /// preferred one), with the same SSH notes as the chevron's menu.
    private func actionsMenuItems() -> [MenuItem] {
        guard isShown else { return [] }
        let editor = preferred
        var main = MenuItem("Open in \(editor.map(OpenInEditors.label) ?? "editor")", icon: editor.map(Self.icon) ?? .squareArrowOutUpRight,
                            shortcut: ActiveKeymap.label(for: "editor.openFavorite"),
                            disabled: editor == nil || cwd == nil || remote == .unavailable)
        main.image = editor.flatMap(OpenInEditors.image)
        main.iconColor = Themed.color(\.foreground)
        main.action = { [weak self] in self?.open(nil) }
        var choices = OpenInEditors.options(available: available).map { option in
            var item = MenuItem(option.label, icon: Self.icon(option.id), disabled: cwd == nil || remote == .unavailable) { [weak self] in self?.open(option.id) }
            item.image = OpenInEditors.image(option.id)
            item.iconColor = Themed.color(\.foreground)
            return item
        }
        if choices.isEmpty { choices = [MenuItem("No installed editors found", disabled: true)] }
        if remote != .localExec, !UserDefaults.standard.bool(forKey: OpenInEditors.remoteHintSeenKey) {
            choices.append(MenuItem("Opens over SSH. Needs your key on \(environmentLabel)", disabled: true))
        }
        if remote == .unavailable { choices = [MenuItem("No SSH route to \(environmentLabel)", disabled: true)] }
        return [main, .submenu("Open in...", icon: .squareArrowOutUpRight, choices)]
    }

    /// The chevron's menu (`editorItems`, OpenInPicker.tsx:322-358): every available editor, the preferred one with
    /// the shortcut, then the one-time SSH hint; or the "no SSH route" row.
    private func showMenu(_ split: DetailsSplitControl) {
        let options = OpenInEditors.options(available: available)
        let shortcut = ActiveKeymap.label(for: "editor.openFavorite")
        var items = options.map { option in
            var item = MenuItem(option.label, icon: Self.icon(option.id), shortcut: option.id == preferred ? shortcut : nil,
                                disabled: cwd == nil) { [weak self] in
                // Picking from the chevron's menu only makes the editor the preferred one; the main button opens it
                // (OpenInPicker.tsx:340-352, T3 3105 a47decf23).
                UserDefaults.standard.set(option.id, forKey: OpenInEditors.lastEditorKey)
                self?.render()
            }
            item.image = OpenInEditors.image(option.id)
            // `getOpenInIconClass("brand")`: `text-foreground opacity-100`.
            item.iconColor = Themed.color(\.foreground)
            return item
        }
        if items.isEmpty { items = [MenuItem("No installed editors found", disabled: true)] }
        if remote != .localExec, !UserDefaults.standard.bool(forKey: OpenInEditors.remoteHintSeenKey) {
            items.append(MenuItem("Opens over SSH. Needs your key on \(environmentLabel)", disabled: true))
        }
        if remote == .unavailable { items = [MenuItem("No SSH route to \(environmentLabel)", disabled: true)] }
        MenuPopupView.show(items, from: split.secondary, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none),
                           minimumWidth: split.bounds.width, anchorRect: split.convert(split.bounds, to: split.secondary))
    }

    // MARK: File header

    /// The file header's picker target, from `FilesController`.
    struct FileTarget: Equatable {
        var environmentId: String
        var path: String
        var isFile: Bool
        var fileManager: OpenInEditors.FileManagerAction
    }

    /// FilePreviewPanel.tsx:1605-1608: the primary environment, or one that opens through SSH links or has no route.
    /// CW's only local environment is the primary, so every file with a path shows it.
    func showsFileHeader(_ target: FileTarget) -> Bool { true }

    /// The compact toolbar picker (OpenInPicker.tsx:254-300): the preferred editor's icon at 14pt (`size-3.5`), no
    /// icon when there is none; disabled without an editor, without an SSH route, or on the file manager while it
    /// cannot act on the path yet.
    func renderFileHeader(_ picker: FileOpenInPicker, _ target: FileTarget) {
        let route = remote(target.environmentId)
        let editor = preferred(available(route))
        let part = picker.primary
        part.icon = editor.map(Self.icon)
        picker.iconColor = editor == nil ? nil : Themed.color(\.contrastForeground)
        picker.image = editor.flatMap(OpenInEditors.image)
        part.isEnabled = editor != nil && route != .unavailable && !(editor == "file-manager" && target.fileManager == .unavailable)
    }

    /// `openInEditor` with the file's path (OpenInPicker.tsx:116-148): a file manager reveal for a settled file, a
    /// remote link with `isFile`, and "Opened in X" for VoiceOver once it opened.
    func openFileHeader(_ target: FileTarget, editor editorId: String?) {
        let route = remote(target.environmentId)
        guard let editor = editorId ?? preferred(available(route)), route != .unavailable else { return }
        if editor == "file-manager", target.fileManager == .unavailable { return }
        let label = OpenInEditors.label(editor)
        if case .links(let host, let username) = route {
            guard let url = OpenInEditors.remoteURL(editor: editor, host: host, username: username, path: target.path, isFile: target.isFile),
                  NSWorkspace.shared.open(url) else { return }
            UserDefaults.standard.set(true, forKey: OpenInEditors.remoteHintSeenKey)
            UserDefaults.standard.set(editor, forKey: OpenInEditors.lastEditorKey)
            render()
            Self.announce("Opened in \(label)")
            return
        }
        UserDefaults.standard.set(editor, forKey: OpenInEditors.lastEditorKey)
        render()
        let input = OpenInEditors.launchInput(cwd: target.path, editor: editor, reveal: editor == "file-manager" && target.fileManager == .reveal)
        Task { [environments] in
            if (try? await environments.request(target.environmentId, "shell.openInEditor", input)) != nil { Self.announce("Opened in \(label)") }
        }
    }

    /// The chevron's menu in the toolbar presentation (OpenInPicker.tsx:180-224): picking an editor makes it the
    /// preferred one, the preferred one carries the shortcut, then the one-time SSH hint or the route notes.
    func showFileHeaderMenu(_ target: FileTarget, from picker: FileOpenInPicker) {
        let route = remote(target.environmentId)
        let editors = available(route)
        let current = preferred(editors)
        let shortcut = ActiveKeymap.label(for: "editor.openFavorite")
        let label = environments.label(target.environmentId) ?? "this machine"
        let options = OpenInEditors.options(available: editors)
        var items = options.map { option in
            var item = MenuItem(option.label, icon: Self.icon(option.id), shortcut: option.id == current ? shortcut : nil,
                                disabled: route == .unavailable) { [weak self] in
                UserDefaults.standard.set(option.id, forKey: OpenInEditors.lastEditorKey)
                self?.render()
            }
            item.image = OpenInEditors.image(option.id)
            item.iconColor = Themed.color(\.foreground)
            return item
        }
        if items.isEmpty { items = [MenuItem("No installed editors found", disabled: true)] }
        if case .links = route, !UserDefaults.standard.bool(forKey: OpenInEditors.remoteHintSeenKey) {
            items.append(MenuItem("Opens over SSH. Needs your key on \(label)", disabled: true))
        }
        if route == .unavailable { items = [MenuItem("No SSH route to \(label)", disabled: true)] }
        else if case .links = route, options.isEmpty { items = [MenuItem("Open from a computer to edit on \(label)", disabled: true)] }
        MenuPopupView.show(items, from: picker.chevron, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none))
    }

    private static func announce(_ text: String) {
        guard let window = NSApp.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func openFile(_ meta: FileLinkMeta) {
        guard let environmentId, let editor = preferred else { return }
        if let remoteHost {
            if let url = OpenInEditors.remoteURL(editor: editor, host: remoteHost.host, username: remoteHost.username, path: meta.targetPath, isFile: meta.line == nil) {
                NSWorkspace.shared.open(url)
            }
            return
        }
        Task { _ = try? await environments.request(environmentId, "shell.openInEditor", OpenInEditors.launchInput(cwd: meta.targetPath, editor: editor)) }
    }

    private func open(_ editorId: String?) {
        guard let environmentId, let cwd, let editor = editorId ?? preferred, remote != .unavailable else { return }
        if let remoteHost {
            guard let url = OpenInEditors.remoteURL(editor: editor, host: remoteHost.host, username: remoteHost.username, path: cwd),
                  NSWorkspace.shared.open(url) else { return }
            UserDefaults.standard.set(true, forKey: OpenInEditors.remoteHintSeenKey)
            UserDefaults.standard.set(editor, forKey: OpenInEditors.lastEditorKey)
            render()
            return
        }
        UserDefaults.standard.set(editor, forKey: OpenInEditors.lastEditorKey)
        render()
        // T3 reports a failure only to the console (`useAtomCommand(…, "open in editor")`).
        Task { _ = try? await environments.request(environmentId, "shell.openInEditor", OpenInEditors.launchInput(cwd: cwd, editor: editor)) }
    }
}
