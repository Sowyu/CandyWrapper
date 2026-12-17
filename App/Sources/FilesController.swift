import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// The right panel's tabs per thread and its file surfaces (rightPanelStore.ts, closedViewStore.ts,
/// FileBrowserPanel.tsx, FilePreviewPanel.tsx, ProjectFilePicker.tsx). Talks to the thread's
/// environment through `projects.listEntries`, `projects.searchEntries`, `projects.readFile`,
/// `projects.writeFile` and `assets.createUrl` (packages/contracts/src/project.ts:250-520).
@MainActor
final class FilesController {
    private let panel: ThreadPanelView
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    /// Opens another thread (Mod+Shift+T restoring a tab that closed elsewhere).
    var openThread: ((ThreadId) -> Void)?
    /// The panel's state or thread changed: the pull request surfaces follow.
    var onSync: (() -> Void)?
    var serverConfig: ((String) -> ServerProviderConfig?)?
    /// Browser tabs: the page a closing server tab shows (remembered for Mod+Shift+T), the tabs
    /// the user closed (`preview.close`), and a closed tab to open again (`reopenClosedView`).
    var browserURL: ((String) -> String?)?
    var onBrowserTabsClosed: (([String]) -> Void)?
    var onReopenBrowser: ((ThreadId, String?) -> Void)?
    /// The Pull Requests and Issues pages share the closed-tab stack under `page:` keys, as T3
    /// keeps their tabs under PULL_REQUESTS_PANEL_REF and the issues ref (reopenClosedView.ts).
    /// Reopening opens the page, then restores the tab into its panel.
    static let pullRequestsPageKey = "page:pull-requests", issuesPageKey = "page:issues"
    var pagePanelState: ((String) -> RightPanelState?)?
    var onReopenPageTab: ((String, RightPanelSurface) -> Void)?
    /// Whether closing the side chat deleted it, so reopen skips its tab.
    var sideChatDeleted: ((ThreadId) -> Bool)?
    func rememberPageTabs(_ removed: [RightPanelSurface], page: String) {
        for surface in removed { closed.remember(surface, threadKey: page) }
        save()
    }
    /// Terminal tabs closed: their terminals stop on the server.
    var onTerminalTabsClosed: (([TerminalPanelSurface]) -> Void)?
    /// An attachment tab's Save file: the thread's attachment download.
    var onSaveAttachment: ((SentAttachmentSurface) -> Void)?

    /// The thread the panel follows (nil on a draft).
    var currentThreadId: ThreadId? { threadId }
    /// The open thread's workspace for project-wide searches.
    var workspaceTarget: (environmentId: String, cwd: String, projectName: String)? {
        workspace.map { ($0.environmentId, $0.cwd, $0.projectName) }
    }

    private var threadId: ThreadId?
    /// Every window's panels share one store keyed by thread, as T3's `useRightPanelStore` is one store for the main
    /// window and its pop-outs (rightPanelStore.ts:1836-1840 at 6316). Each controller writes the whole map, so a
    /// copy per controller let a pop-out's save undo the main window's changes to other threads.
    @MainActor private final class Store {
        var states: [String: RightPanelState] = [:]
        var order: [String] = []
        var closed = ClosedPanelTabs()
        var loaded = false
    }
    private static let store = Store()
    private var states: [String: RightPanelState] { get { Self.store.states } set { Self.store.states = newValue } }
    private var order: [String] { get { Self.store.order } set { Self.store.order = newValue } }
    private var closed: ClosedPanelTabs { get { Self.store.closed } set { Self.store.closed = newValue } }

    /// The open thread's workspace: environment, cwd and project title.
    private struct Workspace: Equatable {
        var environmentId: String
        var threadId: ThreadId
        var cwd: String
        var projectName: String
    }
    private var workspace: Workspace?
    private var searchTask: Task<Void, Never>?
    private var fileTask: Task<Void, Never>?
    /// A file's identity: environment, cwd and path (projectFilesQueryState.ts:27-32 keys by all three).
    private struct FileKey: Hashable {
        var environmentId: String
        var cwd: String
        var path: String
    }
    /// Unsaved and saving edits per file (`optimisticFileAtom`). A buffer keeps its one writer until the
    /// newest edit is confirmed, across closing and reopening the editor, so an older writer can never land
    /// after a newer one.
    private var buffers: [FileKey: Buffer] = [:]
    private final class Buffer {
        var edited: String?
        var coordinator: FileSaveCoordinator?
    }
    /// Read results per file, dropped on refresh.
    private var reads: [FileKey: FileSurfaceView.Content] = [:]
    /// The file whose contents the editor shows now; edits are written to this file and no other.
    private var shownFile: FileKey?

    static let statesKey = "rightPanel.states.v1"
    static let closedKey = "rightPanel.closed.v1"
    static let legacyOpenKey = "thread.rightPanelOpen"

    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments) {
        self.panel = panel
        self.sidebar = sidebar
        self.environments = environments
        load()
        panel.onPanelChange = { [weak self] state, closed in self?.panelChanged(state, closed: closed) }
        // The panel builds these the first time they show.
        panel.lazyFilesPanel.configure { [weak self] files in
            files.onLoad = { [weak self] dirs in self?.loadDirectories(dirs) }
            files.onSearch = { [weak self] query in self?.searchTree(query) }
            files.onOpenFile = { [weak self] path in self?.openFile(path, line: nil, preview: true) }
            files.onKeepFile = { [weak self] path in
                guard let self else { return }
                let id = "file:" + workspaceRelative(path)
                panel.mutatePanel { $0.keepFile(id); return [] }
            }
            files.onRefresh = { [weak self] in self?.refreshTree() }
            files.treeView.onContextMenu = { [weak self] path, view, event in self?.showFileMenu(path, from: view, event: event) }
            files.treeView.onDragPayload = { path in FileMentions.serialize(path) }
        }
        panel.lazyFileSurface.configure { [weak self] surface in
            surface.onEdit = { [weak self] text in self?.edited(text) }
            surface.onCopyFailed = { [weak self] title, message in _ = self?.panel.toasts.show(ToastView(title: title, message: message, kind: .error)) }
            surface.onOpenFile = { [weak self] path in self?.openFile(path, line: nil) }
            surface.browseDirectory = { [weak self] dir in await self?.listDirectory(dir) }
            surface.fetchData = { url in
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      ((response as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 else { return nil }
                return data
            }
            surface.onExplorerChange = { [weak self] _ in self?.panel.filesPanel.treeView.selectedPath = self?.activeFilePath }
            surface.onContentChange = { [weak self] in self?.renderOpenIn() }
            surface.revealLabel = { [weak self] _ in
                guard let self, let workspace = self.workspace, let config = self.serverConfig?(workspace.environmentId),
                      config.availableEditors.contains("file-manager") else { return nil }
                return OpenInEditors.revealLabel(config)
            }
            surface.onReveal = { [weak self] path in self?.openOnHost(path, editor: "file-manager", reveal: true) }
            surface.openIn.primary.action = { [weak self] in
                guard let self, let target = self.openInTarget else { return }
                self.openIn?.openFileHeader(target, editor: nil)
            }
            surface.openIn.chevron.action = { [weak self, weak surface] in
                guard let self, let surface, let target = self.openInTarget else { return }
                self.openIn?.showFileHeaderMenu(target, from: surface.openIn)
            }
            surface.onNeedsReload = { [weak self] in
                if self?.panel.panelState.active?.attachment != nil { self?.showActiveAttachment(force: true) } else { self?.showActiveFile(force: true) }
            }
        }
    }

    /// fileContextMenu.ts:85-170 for the host's items, then FileBrowserPanel.tsx:264-273 at 6316: `Open preview`
    /// for Markdown (#30027), `Download` (#43833), `Copy path` (#43360), `Copy mention` and `Add to chat`.
    /// `hostOnly` keeps just the host items, as the Diff panel's file names do (DiffPanel.tsx:2012-2035 at 6347).
    func showFileMenu(_ path: String, from view: NSView, event: NSEvent, hostOnly: Bool = false) {
        guard let workspace else { return }
        let config = serverConfig?(workspace.environmentId)
        let absolute = path.hasPrefix("/") ? path : (workspace.cwd as NSString).appendingPathComponent(path)
        let isFile = !hostOnly && panel.filesPanel.model.rows.first { $0.path == path }.map { !$0.isDirectory } ?? false
        var items: [ThreadMenuItem] = []
        if isFile { items.append(ThreadMenuItem("open-in-new-tab", "Open in new tab")) } // #57771
        if isFile, FilePreviewKind.of(path) == .markdown { items.append(ThreadMenuItem("open-preview", "Open preview")) }
        if let config, config.availableEditors.contains("file-manager") {
            items.append(ThreadMenuItem("open", "Open"))
            if let reveal = OpenInEditors.revealLabel(config) { items.append(ThreadMenuItem("reveal", reveal)) }
        }
        let editors = OpenInEditors.options(available: config?.availableEditors ?? []).filter { $0.id != "file-manager" }
        if !editors.isEmpty { items.append(ThreadMenuItem("editors", "Open with", children: editors.map { ThreadMenuItem($0.id, $0.label) })) }
        if isFile { items.append(ThreadMenuItem("download", "Download")) }
        if !hostOnly { items += [ThreadMenuItem("copy-path", "Copy path"), ThreadMenuItem("copy-mention", "Copy mention"), ThreadMenuItem("add-to-chat", "Add to chat")] }
        let menu = SidebarCommands.nativeMenu(items) { [weak self] action in
            guard let self else { return }
            let mention = FileMentions.serialize(path) ?? path
            switch action {
            case "open-in-new-tab":
                openFile(path, line: nil)
                return
            case "open-preview":
                FileSurfaceView.preferRenderedMarkdown()
                openFile(path, line: nil)
                return
            case "download":
                guard let shell = environments.session(workspace.environmentId) else {
                    panel.toasts.show(ToastView(title: "Could not download file", message: "Reconnect to the environment and try again.", kind: .error))
                    return
                }
                let resource: JSONValue = .object(["_tag": .string("draft-workspace-file"), "cwd": .string(workspace.cwd),
                                                   "path": .string(path), "disposition": .string("attachment")])
                saveHostFile(resource, shell: shell, name: (path as NSString).lastPathComponent, failure: "Could not download file")
                return
            case "copy-path", "copy-mention":
                NSPasteboard.general.clearContents()
                if !NSPasteboard.general.setString(action == "copy-path" ? absolute : mention, forType: .string) {
                    panel.toasts.show(ToastView(title: action == "copy-path" ? "Failed to copy path" : "Failed to copy mention", message: "An error occurred.", kind: .error))
                }
                return
            case "add-to-chat":
                if !panel.composer.insertMentionAtEnd(mention) {
                    panel.toasts.show(ToastView(title: "Unable to add to chat", message: "The chat isn't ready to accept input right now.", kind: .error))
                }
                return
            default: break
            }
            openOnHost(path, editor: action == "open" || action == "reveal" ? "file-manager" : action, reveal: action == "reveal")
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func openOnHost(_ path: String, editor: String, reveal: Bool) {
        guard let workspace else { return }
        let absolute = path.hasPrefix("/") ? path : (workspace.cwd as NSString).appendingPathComponent(path)
        Task {
            do { _ = try await environments.request(workspace.environmentId, "shell.openInEditor", OpenInEditors.launchInput(cwd: absolute, editor: editor, reveal: reveal)) }
            catch { panel.toasts.show(ToastView(title: reveal ? "Unable to reveal file" : "Could not open file", message: absolute, kind: .error)) }
        }
    }

    // MARK: Persistence

    private func load() {
        guard !Self.store.loaded else { return }
        Self.store.loaded = true
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.statesKey),
           let saved = try? JSONDecoder().decode([String: RightPanelState].self, from: data) {
            states = saved
            order = Array(saved.keys)
        } else if let open = d.stringArray(forKey: Self.legacyOpenKey) {
            // Before tabs the panel was the diff alone, open or closed per thread.
            for id in open { states[id] = RightPanelState(isOpen: true, activeSurfaceId: "diff", surfaces: [.diff]); order.append(id) }
        }
        if let data = d.data(forKey: Self.closedKey), let c = try? JSONDecoder().decode(ClosedPanelTabs.self, from: data) { closed = c }
    }

    private func save() {
        // ponytail: newest 200 threads; T3 keeps every thread's entry
        if order.count > 200 { for key in order.prefix(order.count - 200) { states[key] = nil }; order.removeFirst(order.count - 200) }
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(states), forKey: Self.statesKey)
        d.set(try? JSONEncoder().encode(closed), forKey: Self.closedKey)
    }

    private func store(_ state: RightPanelState, for key: String) {
        order.removeAll { $0 == key }
        if state.isEmpty { states[key] = nil } else { states[key] = state; order.append(key) }
        save()
    }

    // MARK: Thread

    /// The panel follows the open thread (nil on a draft, where it stays closed).
    func show(_ id: ThreadId?) {
        flushEdits()
        threadId = id
        mutation = nil
        followTask?.cancel()
        updateWorkspace()
        let stored = id.flatMap { states[$0.rawValue] } ?? RightPanelState()
        panel.setPanelState(inPopout ? stored.withoutConversations() : stored)
        syncSurfaces()
    }

    /// A thread pop-out's panel: it shows no conversation tabs and leaves the stored ones alone (6316
    /// ChatView.tsx:1335-1340, 1378-1382).
    var inPopout = false

    /// The shell changed: the thread's worktree or project may have moved.
    func shellChanged() {
        let before = workspace
        updateWorkspace()
        if before != workspace { syncSurfaces() }
    }

    private func updateWorkspace() {
        let old = workspace
        guard let id = threadId, let env = id.environmentId,
              let thread = sidebar?.snapshot?.threads.first(where: { $0.id == id }),
              let project = sidebar?.snapshot?.projects.first(where: { $0.id == thread.projectId }) else {
            workspace = nil
            panel.filesAvailable = false
            return
        }
        workspace = Workspace(environmentId: env, threadId: id, cwd: thread.worktreePath ?? project.workspaceRoot, projectName: project.title)
        panel.filesAvailable = true
        if old?.cwd != workspace?.cwd || old?.environmentId != workspace?.environmentId {
            if let files = panel.lazyFilesPanel.loaded {
                files.model = FileTreeModel()
                files.searchField.input.text = ""
            }
            reads = [:]
        }
    }

    private func panelChanged(_ state: RightPanelState, closed removed: [RightPanelSurface]) {
        guard let key = threadId?.rawValue else { return }
        var browserTabs: [String] = []
        let terminalTabs = removed.compactMap(\.terminal)
        for surface in removed {
            if let tabId = surface.browserTabId {
                // A server tab is remembered with its page (`{kind: "browser", snapshot}`).
                closed.remember(surface, threadKey: key, browserURL: browserURL?(tabId) ?? "")
                browserTabs.append(tabId)
                continue
            }
            closed.remember(surface, threadKey: key)
            if let path = surface.filePath { flushEdits(path: path) }
        }
        store(inPopout ? state.keepingConversations(of: states[key] ?? RightPanelState()) : state, for: key)
        if !browserTabs.isEmpty { onBrowserTabsClosed?(browserTabs) }
        if !terminalTabs.isEmpty { onTerminalTabsClosed?(terminalTabs) }
        syncSurfaces()
    }

    /// Loads what the active surface needs.
    private func syncSurfaces() {
        onSync?()
        guard let active = panel.panelState.active, panel.panelState.isOpen else { return }
        switch active.kind {
        case .files:
            panel.filesPanel.treeView.selectedPath = nil
            ensureTree()
        case .file where active.attachment != nil:
            showActiveAttachment(force: false)
        case .file:
            showActiveFile(force: false)
            ensureTree()
        // The side chat pane builds itself through `onSideChatShown` (SideChatController).
        case .diff, .pullRequest, .pullRequests, .issue, .browser, .terminal, .device, .sideChat, .linkedThread, .subagents:
            break
        }
    }

    private var activeFilePath: String? { panel.panelState.active?.filePath }

    // MARK: Opening

    /// Counts the files opened in this panel. A chat link's slow lookup opens nothing once it moved, so a file the
    /// user opened from the picker meanwhile stays (`markUserAction`, 5258 ChatMarkdown.tsx, #39130).
    private(set) var openRevision = 0

    /// `openFile` from the tree, breadcrumbs, the picker and chat links (`path:line`).
    /// `preview` opens it in the reusable preview tab, as a click in the Files tree does (#49834).
    func openFile(_ path: String, line: Int?, preview: Bool = false) {
        guard threadId != nil, workspace != nil else { return }
        openRevision += 1
        let relative = workspaceRelative(path)
        panel.mutatePanel { $0.openFile(relative, line: line, preview: preview); return [] }
    }

    /// A chat file chip (ChatMarkdown.tsx `fileLinkChip`): the panel path at its line.
    func openLink(_ meta: FileLinkMeta) {
        guard let path = meta.panelPath else { return }
        openFile(path, line: meta.line)
    }

    /// A link from Markdown that resolved its paths against `cwd`: when that is another checkout than
    /// the panel's, a relative path opens under that checkout (5258 ChatMarkdown.tsx `panelRoot`, #41073).
    func openLink(_ meta: FileLinkMeta, renderedIn cwd: String?) {
        if let cwd, let relative = meta.workspaceRelativePath, let ws = workspace, ws.cwd != cwd {
            openFile(FileLinks.resolveAgainst(relative, cwd: cwd), line: meta.line)
            return
        }
        openLink(meta)
    }

    /// The file a chat link cites when the agent named it by basename, relative to a package or from another project
    /// (ChatMarkdown.tsx's lookup with client-runtime workspaceBasenameLookup.ts at 4928, #33943, #35036). Nil keeps
    /// the link as written. A path with a folder opens as written whenever it exists; a failed or unserved
    /// `filesystem.getMetadata` (servers before 4928) keeps it as written too.
    func citedFile(_ meta: FileLinkMeta, otherRoots: [String]) async -> FileLinkMeta? {
        guard let ws = workspace, let relative = meta.workspaceRelativePath, let shell = environments.session(ws.environmentId),
              let query = WorkspaceLinkLookup.query(relative, cwd: ws.cwd) else { return nil }
        let supervisor = shell.supervisor
        func missing(_ path: String) async -> Bool {
            guard let reply = try? await supervisor.request("filesystem.getMetadata", payload: .object(["paths": .array([.string(path)])])),
                  case .array(let entries)? = reply["entries"], let first = entries.first else { return false }
            return first == .null
        }
        func search(_ root: String, _ query: String) async -> [WorkspaceLinkLookup.Entry] {
            let reply = try? await supervisor.request("projects.searchEntries", payload: .object(
                ["cwd": .string(root), "query": .string(query), "limit": .number(Double(WorkspaceLinkLookup.searchLimit)), "kind": .string("file")]))
            return reply.map { Self.entries($0).map { WorkspaceLinkLookup.Entry(path: $0.path, isFile: !$0.isDirectory) } } ?? []
        }
        let literal = WorkspaceLinkLookup.join(ws.cwd, relative)
        let bare = WorkspaceLinkLookup.needsBasenameLookup(relative)
        if !bare, !(await missing(literal)) { return nil }
        func link(_ path: String, relative: String?) -> FileLinkMeta {
            let suffix = meta.line.map { ":\($0)" + (meta.column.map { ":\($0)" } ?? "") } ?? ""
            return FileLinkMeta(filePath: path, targetPath: path + suffix, workspaceRelativePath: relative,
                                basename: (path as NSString).lastPathComponent, line: meta.line, column: meta.column)
        }
        let ownEntries = await search(ws.cwd, query)
        if let own = WorkspaceLinkLookup.match(relative, cwd: ws.cwd, entries: ownEntries) {
            return own == relative ? nil : link(WorkspaceLinkLookup.join(ws.cwd, own), relative: own)
        }
        let roots = otherRoots.filter { $0 != ws.cwd }
        guard !roots.isEmpty else { return nil }
        // Another project's file never replaces a thread-local file the search missed.
        if bare, !(await missing(literal)) { return nil }
        // The thread's own search counts too, so its ambiguous match keeps another project's file out (5258
        // ChatMarkdown.tsx:928-929, #40986).
        var searches: [(root: String, entries: [WorkspaceLinkLookup.Entry])] = [(ws.cwd, ownEntries)]
        for root in roots {
            guard let q = WorkspaceLinkLookup.query(relative, cwd: root) else { searches.append((root, [])); continue }
            searches.append((root, await search(root, q)))
        }
        return WorkspaceLinkLookup.projectMatch(relative, searches: searches).map { link($0, relative: nil) }
    }

    var workspaceEnvironmentId: String? { workspace?.environmentId }

    private func workspaceRelative(_ path: String) -> String {
        guard let cwd = workspace?.cwd, path.hasPrefix("/") else { return path }
        if path == cwd { return "." }
        return path.hasPrefix(cwd + "/") ? String(path.dropFirst(cwd.count + 1)) : path
    }

    // MARK: Tree

    private func ensureTree() {
        let files = panel.filesPanel
        if !files.model.ready, !files.model.loading.contains("") { loadDirectories([""]) }
        if let path = activeFilePath, !path.hasPrefix("/") {
            var model = files.model
            let need = model.reveal(path)
            files.model = model
            files.treeView.selectedPath = path
            if need.isEmpty { files.treeView.scrollToRow(path) } else { loadDirectories(need, reveal: path) }
        }
    }

    private func loadDirectories(_ dirs: [String], reveal: String? = nil) {
        guard let ws = workspace, let shell = environments.session(ws.environmentId) else { return }
        var model = panel.filesPanel.model
        model.loading.formUnion(dirs)
        panel.filesPanel.model = model
        let supervisor = shell.supervisor, cwd = ws.cwd
        Task { [weak self] in
            // `loadFileAncestors` (apps/web/src/components/files/loadFileAncestors.ts, 1ea378c6f4): four
            // listings at a time, each applied as it returns.
            await withTaskGroup(of: (String, [ProjectEntry]?).self) { group in
                var next = 0
                func start() {
                    guard next < dirs.count else { return }
                    let dir = dirs[next]
                    next += 1
                    group.addTask { (dir, await Self.list(supervisor, cwd: cwd, directory: dir)) }
                }
                for _ in 0..<min(4, dirs.count) { start() }
                for await (dir, entries) in group {
                    guard let self, self.workspace?.environmentId == ws.environmentId, self.workspace?.cwd == ws.cwd else { group.cancelAll(); return }
                    var model = self.panel.filesPanel.model
                    model.loading.remove(dir)
                    let onlyChild = entries.flatMap { model.setChildren($0, of: dir) }
                    if dir.isEmpty { self.panel.filesPanel.errorText = entries == nil ? "Unable to load folder." : nil }
                    self.panel.filesPanel.model = model
                    if let onlyChild { self.loadDirectories([onlyChild]) }
                    start()
                }
            }
            if let reveal, let self { self.panel.filesPanel.treeView.scrollToRow(reveal) }
        }
    }

    private func listDirectory(_ dir: String) async -> [ProjectEntry]? {
        guard let ws = workspace, let shell = environments.session(ws.environmentId) else { return nil }
        return await Self.list(shell.supervisor, cwd: ws.cwd, directory: dir)
    }

    nonisolated static func list(_ supervisor: ConnectionSupervisor, cwd: String, directory: String) async -> [ProjectEntry]? {
        let reply = try? await supervisor.request("projects.listEntries", payload: .object(["cwd": .string(cwd), "directoryPath": .string(directory)]))
        return reply.map(entries)
    }

    nonisolated static func entries(_ reply: JSONValue) -> [ProjectEntry] {
        guard case .array(let list)? = reply["entries"] else { return [] }
        return list.compactMap { e in
            e["path"]?.stringValue.map { ProjectEntry(path: $0, isDirectory: e["kind"]?.stringValue == "directory", ignored: e["ignored"] == .bool(true)) }
        }
    }

    private func refreshTree() {
        reads = [:]
        refreshDirectories(load: true)
        if panel.panelState.active?.kind == .file { showActiveFile(force: true) }
    }

    /// The root reads now. Every other listed folder waits until a row of it is on screen, so a
    /// refresh costs what shows, not every folder listed (useDirectoryEntries.ts:198-204 at 5258, #42870).
    /// A hidden tree only marks its folders stale and reads nothing until it shows.
    private func refreshDirectories(load: Bool) {
        guard let files = panel.lazyFilesPanel.loaded else { return }
        var model = files.model
        guard model.ready else { return }
        model.stale = Set(model.directoryPaths.filter { model.directories[$0] != nil })
        if !load { model.stale.insert("") }
        files.model = model
        guard load else { return }
        loadDirectories([""])
        let query = files.searchField.input.text
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { searchTree(query) }
    }

    // MARK: Open in

    /// Fills the file header's picker; set once at launch.
    weak var openIn: OpenInController? {
        didSet {
            openIn?.onRender = { [weak self] in self?.renderOpenIn() }
            renderOpenIn()
        }
    }

    /// What the file header's picker opens: the file or folder's absolute path (FilePreviewPanel.tsx:1494-1499) and
    /// what the file manager does with it (`fileManagerActionForPath`, :1316-1320). Attachments have no path.
    private var openInTarget: OpenInController.FileTarget? {
        guard case .file(let path, _, _)? = panel.panelState.active, panel.panelState.active?.attachment == nil,
              let ws = workspace, let surface = panel.lazyFileSurface.loaded else { return nil }
        let absolute = path.isEmpty ? ws.cwd : FileLinks.isAbsolutePath(path) ? path : ws.cwd + "/" + path
        let isFolder: Bool
        let settled: Bool
        switch surface.content {
        case .directory: (isFolder, settled) = (true, true)
        case .loading: (isFolder, settled) = (false, false)
        default: (isFolder, settled) = (false, true)
        }
        let canReveal = serverConfig?(ws.environmentId)?.revealsInFileManager == true
        return .init(environmentId: ws.environmentId, path: absolute, isFile: !isFolder,
                     fileManager: OpenInEditors.fileManagerAction(isFolder: isFolder, isSettled: settled, canReveal: canReveal))
    }

    private func renderOpenIn() {
        guard let surface = panel.lazyFileSurface.loaded else { return }
        let target = openInTarget
        surface.showsOpenIn = target.map { openIn?.showsFileHeader($0) ?? false } ?? false
        if let target, surface.showsOpenIn { openIn?.renderFileHeader(surface.openIn, target) }
    }

    // MARK: Workspace mutations

    /// The thread's last workspace mutation id, the first one seen on a visit being its baseline: the reads that
    /// visit started already cover it (useWorkspaceRevision.ts at 5258).
    private var mutation: (thread: ThreadId, id: String?)?

    /// A settled command, file change, tool or subagent may have changed the workspace
    /// (`deriveWorkspaceMutationId`). The tree refreshes (FileBrowserPanel.tsx:470-477) and the open file reads
    /// again (FilePreviewPanel.tsx:1501-1513), replacing the view only when the file changed (#39736).
    func workspaceMutated(_ id: String?, threadId: ThreadId) {
        guard threadId == self.threadId else { return }
        guard let last = mutation, last.thread == threadId else { mutation = (threadId, id); return }
        guard last.id != id else { return }
        mutation = (threadId, id)
        workspaceChanged()
    }

    private var head: (thread: ThreadId, head: String)?

    /// A checkout, reset or pull changes files without a workspace mutation, so Files also follows Git's HEAD
    /// commit, or its branch from a server that sends no commit (ChatView.tsx at 6347, #56024, #56167).
    func gitHeadChanged(_ next: String?) {
        guard let threadId, let next else { return }
        defer { head = (threadId, next) }
        guard let last = head, last.thread == threadId, last.head != next else { return }
        workspaceChanged()
    }

    private func workspaceChanged() {
        reads = [:]
        let state = panel.panelState
        let showing = state.isOpen && (state.active?.kind == .files || state.active?.kind == .file)
        refreshDirectories(load: showing && panel.lazyFilesPanel.loaded?.isHiddenOrHasHiddenAncestor == false)
        if state.isOpen, state.active?.kind == .file, state.active?.attachment == nil { followActiveFile() }
    }

    private func followActiveFile() {
        guard case .file(let path, _, _)? = panel.panelState.active, let ws = workspace,
              let shell = environments.session(ws.environmentId) else { return }
        let k = key(path, in: ws)
        // A file still loading reads on its own; unsaved edits stay until they are written.
        guard shownFile == k, buffers[k]?.edited == nil else { return }
        let surface = panel.fileSurface
        let wantsAsset = surface.wantsAsset
        let before = surface.content
        followTask?.cancel()
        followTask = Task { [weak self] in
            defer { if let self, !Task.isCancelled { self.followTask = nil } }
            if wantsAsset {
                // Media and documents skip the text read (FilePreviewPanel.tsx:1506); their URL is minted again and
                // the view reloads only when the server's `fileRevision` moved. Older servers report none, so they
                // reload after every mutation, as T3 does with `workspace-revision`.
                let (content, expiresAt, revision) = await Self.assetRevision(shell, threadId: ws.threadId, cwd: ws.cwd, path: path)
                guard !Task.isCancelled, let self, self.shownFile == k, self.activeFilePath == path, case .asset = content else { return }
                if let revision, revision == self.assetRevisions[k] { return }
                self.assetRevisions[k] = revision
                self.panel.fileSurface.assetExpiresAt = expiresAt
                self.panel.fileSurface.followChange(content)
                return
            }
            var content = await Self.read(shell.supervisor, cwd: ws.cwd, path: path)
            guard !Task.isCancelled, let self, self.shownFile == k, self.activeFilePath == path, self.buffers[k]?.edited == nil else { return }
            if Self.isDirectoryFailure(content) { self.panel.fileSurface.setContent(.directory); return }
            // A file shown whole past the 1 MB read downloads whole again.
            if case .text(_, true, let bytes, _) = content, case .text(_, false, _, _) = before, bytes <= FullFileText.maxBytes,
               let full = await Self.fullText(shell, threadId: ws.threadId, path: FileLinks.isAbsolutePath(path) ? path : ws.cwd + "/" + path) {
                guard !Task.isCancelled, self.shownFile == k, self.activeFilePath == path else { return }
                content = .text(full, truncated: false, byteLength: bytes, editable: false)
            }
            if case .text = content { self.reads[k] = content }
            self.panel.fileSurface.followChange(content)
        }
    }
    private var followTask: Task<Void, Never>?
    /// The `fileRevision` each asset preview was minted at (contracts assets.ts:103, #39736).
    private var assetRevisions: [FileKey: String] = [:]

    /// The tree's path search (`useProjectPathSearch`, 120 ms debounce, 200 results).
    private func searchTree(_ query: String) {
        searchTask?.cancel()
        let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
        guard !trimmed.isEmpty, let ws = workspace, let shell = environments.session(ws.environmentId) else {
            panel.filesPanel.searchPending = false
            return
        }
        panel.filesPanel.searchPending = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let reply = try? await shell.supervisor.request("projects.searchEntries", payload: .object(
                ["cwd": .string(ws.cwd), "query": .string(trimmed), "limit": .number(200)]))
            guard !Task.isCancelled, let self else { return }
            self.panel.filesPanel.setSearchResults(reply.map(Self.entries) ?? [], query: query, truncated: reply?["truncated"] == .bool(true))
        }
    }

    /// The picker's server search: an empty query returns recent files (`useProjectFilePickerQuery`).
    func searchFiles(_ query: String) async -> [ProjectEntry]? {
        guard let ws = workspace, let shell = environments.session(ws.environmentId) else { return nil }
        let reply = try? await shell.supervisor.request("projects.searchEntries", payload: .object(
            ["cwd": .string(ws.cwd), "query": .string(String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))),
             "limit": .number(Double(FilePicker.resultLimit)), "kind": .string("file")]))
        return reply.map(Self.entries)
    }

    var pickerProjectName: String? { workspace?.projectName }

    /// `projects.searchContents` in the open thread's workspace (Search project contents).
    func searchContents(_ query: String, options: ContentSearchView.Options) async throws -> ProjectContentSearchResult? {
        guard let ws = workspace, let shell = environments.session(ws.environmentId) else { return nil }
        let reply = try await shell.supervisor.request("projects.searchContents", payload: ProjectContentSearchResult.payload(
            cwd: ws.cwd, query: query, caseSensitive: options.caseSensitive, wholeWord: options.wholeWord, useRegex: options.useRegex))
        return try JSONValueDecoder().decode(ProjectContentSearchResult.self, from: reply)
    }

    // MARK: File tab

    private func key(_ path: String, in ws: Workspace) -> FileKey { FileKey(environmentId: ws.environmentId, cwd: ws.cwd, path: path) }

    /// An attachment tab (AttachmentFilePreview.tsx:58-158 inside FilePreviewPanel.tsx:1347-1355): a signed
    /// inline URL for the attachment (`assets.createUrl`), rendered media from the URL, text from its first 1 MB.
    private func showActiveAttachment(force: Bool) {
        guard let attachment = panel.panelState.active?.attachment, let ws = workspace else { return }
        let surface = panel.fileSurface
        let path = attachment.name
        let fresh = surface.attachment?.name != attachment.name || surface.path != path || attachmentShown != attachment.id
        surface.attachment = .init(name: attachment.name, sizeBytes: attachment.sizeBytes, inline: true,
                                   onSave: { [weak self] in self?.onSaveAttachment?(attachment) },
                                   onAttach: { [weak self] in await self?.addAttachmentToDraft(attachment, environmentId: ws.environmentId) })
        surface.positionKey = "attachment\u{0}" + attachment.id
        surface.show(path: path, revealLine: nil)
        shownFile = nil
        guard fresh || force else { return }
        attachmentShown = attachment.id
        surface.setContent(.loading)
        fileTask?.cancel()
        guard let shell = environments.session(ws.environmentId) else {
            surface.setContent(.failure("Reconnect to the environment and try again.", attemptedPath: nil, cwd: nil)); return
        }
        let wantsAsset = surface.wantsAsset
        let resource: JSONValue = .object(["_tag": .string("attachment"), "attachmentId": .string(attachment.id), "fileName": .string(attachment.name),
                                           "mimeType": .string(attachment.mimeType), "disposition": .string("inline")])
        fileTask = Task { [weak self] in
            var content = FileSurfaceView.Content.failure("Reconnect to the environment and try again.", attemptedPath: nil, cwd: nil)
            var expiresAt: Date?
            if let reply = try? await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource])),
               let relative = reply["relativeUrl"]?.stringValue,
               let url = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL {
                if wantsAsset {
                    content = .asset(url)
                    expiresAt = Self.expiry(reply)
                } else {
                    var request = URLRequest(url: url)
                    if attachment.sizeBytes > 0 { request.setValue("bytes=0-\(AttachmentPreviewText.maxBytes)", forHTTPHeaderField: "Range") }
                    let data = try? await URLSession.shared.data(for: request)
                    let ok = data.map { (($0.1 as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 } ?? false
                    content = ok ? AttachmentPreviewText.content(data?.0, sizeBytes: attachment.sizeBytes)
                        : .failure("The file could not be loaded. Try again.", attemptedPath: nil, cwd: nil)
                }
            }
            guard !Task.isCancelled, let self, self.panel.panelState.active?.attachment == attachment else { return }
            self.panel.fileSurface.assetExpiresAt = expiresAt
            self.panel.fileSurface.setContent(content)
        }
    }
    private var attachmentShown: String?

    /// Force Reload: file contents and the tree load again from the server.
    func forceReload() {
        reads = [:]
        guard workspace != nil else { return }
        if panel.lazyFilesPanel.loaded != nil { refreshTree() } else { showActiveFile(force: true) }
    }

    private func showActiveFile(force: Bool) {
        guard case .file(let path, let line, _)? = panel.panelState.active, let ws = workspace else { return }
        let surface = panel.fileSurface
        surface.projectName = ws.projectName
        surface.cwd = ws.cwd
        let config = serverConfig?(ws.environmentId)
        surface.homeDirectory = config?.homeDirectory
        surface.windowsDrivePaths = config?.windowsDrivePaths
        let k = key(path, in: ws)
        // The same relative path in another workspace or environment is another file.
        let sameFile = surface.path == path && shownFile == k
        // Each file keeps its place per environment and thread (`previewPositionKey`, previewPosition.ts at 6347).
        surface.positionKey = [ws.environmentId, ws.threadId.localId.rawValue, ws.cwd, path].joined(separator: "\u{0}")
        surface.show(path: path, revealLine: line)
        panel.filesPanel.treeView.selectedPath = path.hasPrefix("/") ? nil : path
        if sameFile, !force { return }
        surface.attachment = nil
        surface.fullTextLoading = false
        attachmentShown = nil
        if surface.path == path, !sameFile { surface.setContent(.loading) }
        shownFile = nil
        fileTask?.cancel()
        followTask?.cancel()
        if let edited = buffers[k]?.edited, !surface.wantsAsset {
            surface.setContent(.text(edited, truncated: false, byteLength: edited.utf8.count, editable: true))
            shownFile = k
            return
        }
        // A truncated read reads again, so its full text or the paged viewer follows it.
        if !force, let cached = reads[k] {
            if case .text(_, true, _, _) = cached {} else { surface.setContent(cached); shownFile = k; return }
        }
        guard let shell = environments.session(ws.environmentId) else { return }
        let wantsAsset = surface.wantsAsset
        fileTask = Task { [weak self] in
            var content: FileSurfaceView.Content
            var expiresAt: Date?
            var revision: String?
            if wantsAsset {
                (content, expiresAt, revision) = await Self.assetRevision(shell, threadId: ws.threadId, cwd: ws.cwd, path: path)
            } else {
                content = await Self.read(shell.supervisor, cwd: ws.cwd, path: path)
            }
            var binaryURL: URL?
            var binaryResource: JSONValue?
            if case .failure(let message, _, _) = content, message == filePreviewReadErrorMessage(failure: "binary_file", operation: nil, message: ""),
               let resource = FileAssetRules.binaryResource(version: await shell.supervisor.serverVersion, threadId: ws.threadId.localId.rawValue,
                                                           path: FileLinks.isAbsolutePath(path) ? path : ws.cwd + "/" + path),
               let reply = try? await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource])),
               let relative = reply["relativeUrl"]?.stringValue, let url = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL {
                binaryURL = url
                binaryResource = resource
                content = .asset(url)
            }
            guard !Task.isCancelled, let self, self.activeFilePath == path, let now = self.workspace, self.key(path, in: now) == k else { return }
            if binaryURL != nil, let binaryResource {
                surface.attachment = .init(origin: "File", name: (path as NSString).lastPathComponent, sizeBytes: 0, inline: false,
                                           onSave: { [weak self] in self?.saveHostFile(binaryResource, shell: shell, name: (path as NSString).lastPathComponent) })
            }
            if case .text = content { self.reads[k] = content }
            if case .failure(_, _, _) = content, Self.isDirectoryFailure(content) {
                self.panel.fileSurface.setContent(.directory)
                return
            }
            self.panel.fileSurface.assetExpiresAt = expiresAt
            self.assetRevisions[k] = revision
            self.panel.fileSurface.setContent(content)
            self.shownFile = k
            // A file past the 1 MB read shows its preview at once, then the whole text once it downloads
            // (5258 LargeFilePreview.tsx and fullFileText.ts, fb4558d77d #40631).
            if case .text(_, true, let bytes, _) = content, bytes <= FullFileText.maxBytes {
                surface.fullTextLoading = true
                let full = await Self.fullText(shell, threadId: ws.threadId, path: FileLinks.isAbsolutePath(path) ? path : ws.cwd + "/" + path)
                guard !Task.isCancelled, self.activeFilePath == path, let now = self.workspace, self.key(path, in: now) == k else { return }
                surface.fullTextLoading = false
                guard let full else {
                    // Too many lines to lay out, or the download failed: the plain viewer (LargeFilePreview.tsx:60).
                    await self.showLargeText(shell, ws: ws, path: path, key: k, bytes: bytes)
                    return
                }
                let whole = FileSurfaceView.Content.text(full, truncated: false, byteLength: bytes, editable: false)
                self.reads[k] = whole
                self.panel.fileSurface.setContent(whole)
            } else if case .text(_, true, let bytes, _) = content {
                await self.showLargeText(shell, ws: ws, path: path, key: k, bytes: bytes)
            }
        }
    }

    /// The paged plain viewer for a file past the 1 MB read that the full preview cannot hold (5258
    /// LargeFilePreview.tsx:38-41): Markdown and source past 64 MB, or past `RENDERED_MAX_LINES`. The file downloads
    /// to a temporary file the viewer owns. Tables keep the 1 MB preview until CW has T3's virtual table.
    /// `allowLarge` is Load anyway past 256 MB (6360 LargeTextViewer.tsx, #49470).
    private func showLargeText(_ shell: ShellSession, ws: Workspace, path: String, key k: FileKey, bytes: Int, allowLarge: Bool = false) async {
        if case .table = FilePreviewKind.of(path) { return }
        var file: URL?
        if bytes <= (allowLarge ? LargeTextIndex.loadAnywayBytes : LargeTextIndex.maxBytes) {
            // ponytail: the too-large message stays up while Load anyway downloads; show the spinner if that feels stuck
            file = await Self.download(shell, threadId: ws.threadId, path: FileLinks.isAbsolutePath(path) ? path : ws.cwd + "/" + path)
            guard file != nil else { return }
        }
        guard !Task.isCancelled, activeFilePath == path, let now = workspace, key(path, in: now) == k else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        panel.fileSurface.showLargeText(file: file, sizeBytes: bytes, allowLarge: allowLarge) { [weak self] in
            Task { await self?.showLargeText(shell, ws: ws, path: path, key: k, bytes: bytes, allowLarge: true) }
        }
    }

    /// The whole file into a temporary file, never into memory.
    nonisolated static func download(_ shell: ShellSession, threadId: ThreadId, path: String) async -> URL? {
        let resource: JSONValue = .object(["_tag": .string("media-file"), "threadId": .string(threadId.localId.rawValue),
                                           "path": .string(path), "disposition": .string("attachment")])
        guard let reply = try? await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource])),
              let relative = reply["relativeUrl"]?.stringValue,
              let url = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL else { return nil }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (temporary, response) = try? await URLSession.shared.download(for: request) else { return nil }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: temporary); return nil
        }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("cw-large-text-\(UUID().uuidString)")
        do { try FileManager.default.moveItem(at: temporary, to: kept) } catch { try? FileManager.default.removeItem(at: temporary); return nil }
        return kept
    }

    /// `largeFileResource` (5258 FilePreviewPanel.tsx:1942-1961) read through `downloadText`: nil when the
    /// download fails or passes `FULL_TEXT_MAX_BYTES` or `RENDERED_MAX_LINES`, which keeps the 1 MB preview.
    nonisolated static func fullText(_ shell: ShellSession, threadId: ThreadId, path: String) async -> String? {
        let resource: JSONValue = .object(["_tag": .string("media-file"), "threadId": .string(threadId.localId.rawValue),
                                           "path": .string(path), "disposition": .string("attachment")])
        guard let reply = try? await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource])),
              let relative = reply["relativeUrl"]?.stringValue,
              let url = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL else { return nil }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // `readFile` already said the file is under the byte cap, so one read holds it.
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= FullFileText.maxBytes, FullFileText.lineCount(data) <= FullFileText.maxLines else { return nil }
        // UTF-8 without a leading BOM, as the 1 MB preview read does, else GBK or CP949 (`decodeText`, fullFileText.ts
        // at 6347, #52236, #47298).
        return FilePreviewText.decodeText(data)
    }

    /// `Add to chat` on a sent attachment (ChatView.tsx and AttachmentFilePreview.tsx at 6316, #47797): the file
    /// downloads next to pasted files and joins the draft as a dropped file would.
    private func addAttachmentToDraft(_ attachment: SentAttachmentSurface, environmentId: String) async {
        let fail = { [weak self] (message: String) in
            _ = self?.panel.toasts.show(ToastView(title: "Unable to add to chat", message: message, kind: .error))
        }
        guard let onFiles = panel.composer.onFiles else { fail("The chat isn't ready to accept input right now."); return }
        guard let shell = environments.session(environmentId) else { fail("Reconnect to the environment and try again."); return }
        let resource: JSONValue = .object(["_tag": .string("attachment"), "attachmentId": .string(attachment.id), "fileName": .string(attachment.name),
                                           "mimeType": .string(attachment.mimeType), "disposition": .string("attachment")])
        let folder = panel.composer.pasteDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let reply = try await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource]))
            guard let relative = reply["relativeUrl"]?.stringValue,
                  let source = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL else { fail("The file could not be loaded. Try again."); return }
            let (temporary, response) = try await URLSession.shared.download(from: source)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: temporary)
                fail("The file could not be loaded. Try again.")
                return
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent((attachment.name as NSString).lastPathComponent.isEmpty ? "file" : (attachment.name as NSString).lastPathComponent)
            try FileManager.default.moveItem(at: temporary, to: file)
            onFiles([ComposerIncomingFile(url: file, name: attachment.name, mimeType: attachment.mimeType)])
        } catch {
            fail("The attachment is unavailable.")
        }
    }

    private func saveHostFile(_ resource: JSONValue, shell: ShellSession, name: String, failure: String = "Could not save file") {
        guard let window = panel.window else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = name
        save.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = save.url else { return }
            Task {
                do {
                    let reply = try await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource]))
                    guard let relative = reply["relativeUrl"]?.stringValue,
                          let source = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL else { throw CocoaError(.fileReadUnknown) }
                    let (temporary, response) = try await URLSession.shared.download(from: source)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw CocoaError(.fileReadUnknown) }
                    if FileManager.default.fileExists(atPath: destination.path) { _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary) }
                    else { try FileManager.default.moveItem(at: temporary, to: destination) }
                } catch { _ = self?.panel.toasts.show(ToastView(title: failure, message: error.localizedDescription, kind: .error)) }
            }
        }
    }

    nonisolated static func isDirectoryFailure(_ content: FileSurfaceView.Content) -> Bool {
        if case .failure(let message, _, _) = content { return message == filePreviewReadErrorMessage(failure: "path_not_file", operation: nil, message: "") }
        return false
    }

    nonisolated static func read(_ supervisor: ConnectionSupervisor, cwd: String, path: String) async -> FileSurfaceView.Content {
        do {
            let reply = try await supervisor.request("projects.readFile", payload: .object(["cwd": .string(cwd), "relativePath": .string(path)]))
            let text = reply["contents"]?.stringValue ?? ""
            let truncated = reply["truncated"] == .bool(true)
            var bytes = text.utf8.count
            if let n = reply["byteLength"]?.intValue { bytes = n }
            return .text(text, truncated: truncated, byteLength: bytes, editable: !truncated && !path.hasPrefix("/"))
        } catch let error as RPCClientError {
            let typed = error.typedError
            let message = filePreviewReadErrorMessage(failure: typed?.fields["failure"]?.stringValue,
                                                      operation: typed?.fields["operation"]?.stringValue, message: error.description)
            let attempted = typed?.fields["resolvedPath"]?.stringValue ?? typed?.fields["operationPath"]?.stringValue
            return .failure(message, attemptedPath: attempted, cwd: path.hasPrefix("/") ? nil : (typed?.fields["cwd"]?.stringValue ?? cwd))
        } catch {
            return .failure("\(error)", attemptedPath: nil, cwd: nil)
        }
    }

    /// `expiresAt`, epoch milliseconds (packages/contracts/src/assets.ts:98).
    nonisolated static func expiry(_ reply: JSONValue) -> Date? {
        reply["expiresAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    /// `assets.createUrl` with a `workspace-file` resource (filePreviewMode.ts `workspaceAssetResource`).
    nonisolated static func asset(_ shell: ShellSession, threadId: ThreadId, cwd: String, path: String) async -> (FileSurfaceView.Content, expiresAt: Date?) {
        let (content, expiresAt, _) = await assetRevision(shell, threadId: threadId, cwd: cwd, path: path)
        return (content, expiresAt)
    }

    /// `asset` with the server's `fileRevision` (dev:ino:size:mtime:ctime), nil on servers before #39736.
    nonisolated static func assetRevision(_ shell: ShellSession, threadId: ThreadId, cwd: String, path: String) async -> (FileSurfaceView.Content, expiresAt: Date?, revision: String?) {
        let absolute = FileLinks.isAbsolutePath(path) ? path : cwd + "/" + path
        let inside = absolute.hasPrefix(cwd + "/")
        let kind = FilePreviewKind.of(path)
        let tag = inside && kind != .audio && kind != .video ? "workspace-file" : "media-file"
        let resource: JSONValue = .object(["_tag": .string(tag), "threadId": .string(threadId.localId.rawValue), "path": .string(absolute)])
        guard let reply = try? await shell.supervisor.request("assets.createUrl", payload: .object(["resource": resource])),
              let relative = reply["relativeUrl"]?.stringValue,
              let url = URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL else {
            return (.failure(kind == .image ? "Unable to load workspace image." : kind == .audio ? "Unable to load audio." : "Unable to load file preview.", attemptedPath: nil, cwd: nil), nil, nil)
        }
        return (.asset(url), expiry(reply), reply["fileRevision"]?.stringValue)
    }

    // MARK: Saving

    /// An edit in the file tab: kept as the file's unsaved contents and autosaved after 500 ms
    /// (`useFileSaveCoordinator`). Writes need `filesystem:write`; the server refuses otherwise.
    private func edited(_ text: String) {
        guard let k = shownFile, activeFilePath == k.path else { return }
        // An edited preview tab is kept (FilePreviewPanel.tsx at 6347 handlePendingChange).
        if let id = panel.panelState.activeSurfaceId, panel.panelState.isPreviewFile(id) { panel.mutatePanel { $0.keepFile(id); return [] } }
        let path = k.path, environmentId = k.environmentId, cwd = k.cwd
        let buffer = buffers[k] ?? Buffer()
        buffers[k] = buffer
        buffer.edited = text
        reads[k] = nil
        if buffer.coordinator == nil {
            buffer.coordinator = FileSaveCoordinator(
                persist: { [weak self] contents in
                    guard let shell = self?.environments.session(environmentId) else { return false }
                    do {
                        _ = try await shell.supervisor.request("projects.writeFile", payload: .object(
                            ["cwd": .string(cwd), "relativePath": .string(path), "contents": .string(contents)]))
                        return true
                    } catch {
                        self?.panel.toasts.show(ToastView(title: "Could not save \(path)", message: "\(error)", kind: .error))
                        return false
                    }
                },
                onPendingChange: { _ in },
                // `confirmProjectFileQueryData`: a newer unsaved edit keeps the file pending.
                onConfirmed: { [weak self, weak buffer] contents in
                    guard let buffer, buffer.edited == contents else { return false }
                    // Text typed and undone during the write matches `contents` but is a newer revision.
                    // The buffer and its writer stay until that one lands, or the next edit would start a
                    // second writer racing it.
                    if buffer.coordinator?.hasUnsaved == true { return true }
                    buffer.edited = nil
                    guard let self else { return true }
                    self.reads[k] = .text(contents, truncated: false, byteLength: contents.utf8.count, editable: true)
                    // Settled: nothing is unsaved, so the buffer and its writer go.
                    if self.buffers[k] === buffer { self.buffers[k] = nil }
                    return true
                })
        }
        buffer.coordinator?.change(text)
    }

    /// Writes pending edits now (a tab closes, the thread changes). The buffer keeps its writer, so
    /// reopening the file queues behind the write in flight instead of racing it.
    private func flushEdits(path: String? = nil) {
        let target = path.flatMap { p in workspace.map { key(p, in: $0) } }
        if path != nil, target == nil { return }
        for (k, buffer) in buffers where target == nil || k == target {
            guard let coordinator = buffer.coordinator, coordinator.hasUnsaved else { continue }
            coordinator.flush()
        }
    }

    // MARK: Shortcuts

    func registerShortcuts(_ shortcuts: Shortcuts) {
        // `rightPanel.close`: the active tab; with nothing open the key keeps its native meaning.
        shortcuts.on("rightPanel.close") { [weak self] call in
            guard let self, self.panel.window != nil, !self.panel.isDraft, self.panel.rightPanelOpen else { return false }
            if !call.isRepeat { self.panel.closeRightPanel() }
            return true
        }
        // `rightPanel.new`: the + menu.
        shortcuts.on("rightPanel.new") { [weak self] call in
            guard let self, self.panel.rightPanelOpen, !self.panel.isDraft else { return false }
            if !call.isRepeat { self.panel.showAddSurfaceMenu(fromShortcut: true) }
            return true
        }
        // `view.reopenClosed` (ReopenClosedViewShortcut.tsx).
        shortcuts.on("view.reopenClosed") { [weak self] call in
            // Not while a confirmation dialog is open (`blockConfirmationShortcut`, ReopenClosedViewShortcut.tsx at 6347, #48514).
            guard let self, !ModalHost.isPresented(in: self.panel.window) else { return false }
            if !call.isRepeat { self.reopenClosed() }
            return true
        }
        shortcuts.onKey { [weak self] event in self?.panel.handleRightPanelSheetKey(event) ?? false }
        // The launcher's letters, outside typing contexts (`surfaceShortcutActionForKey`).
        shortcuts.onKey { [weak self] event in
            guard let self, self.panel.rightPanelOpen, self.panel.panelState.activeSurfaceId == nil,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  !Shortcuts.editableFocused(in: event.window), let chars = event.charactersIgnoringModifiers,
                  // Not behind an open menu or dialog (RightPanelTabs.tsx at 6347, #46481).
                  !PopupHost.hasOpenLayer(in: event.window), !ModalHost.isPresented(in: event.window) else { return false }
            return self.panel.launcherKey(chars)
        }
    }

    /// `found`: owners the shell doesn't list, by key, and whether their family read found them. The shell leaves older
    /// settled threads out, so the next owner to restore that it doesn't list is read first (6360
    /// ReopenClosedViewShortcut.tsx, #49321).
    private func reopenClosed(found: [String: Bool] = [:]) {
        let snapshot = sidebar?.snapshot
        let current = threadId?.rawValue
        let pages = pagePanelState
        let listed = { (key: String) in key.hasPrefix("page:") || snapshot?.threads.contains { $0.id.rawValue == key } ?? false }
        let gone = { [sideChatDeleted] (e: ClosedPanelTabs.Entry) in e.surface.sideChatThreadId.map { sideChatDeleted?($0) ?? false } ?? false }
        let panelOf = { [states, panel] (key: String) in
            key.hasPrefix("page:") ? pages?(key) ?? RightPanelState() : key == current ? panel.panelState : states[key] ?? RightPanelState()
        }
        var peek = closed
        if let next = peek.popNext(threadExists: { listed($0) || found[$0] ?? true }, gone: gone, panel: panelOf),
           !listed(next.threadKey), found[next.threadKey] == nil {
            let id = ThreadId(next.threadKey)
            Task { @MainActor [weak self, environments] in
                let family = await environments.threadFamily(id.environmentId ?? "", threadId: id)
                var found = found
                found[next.threadKey] = family?.contains { $0.id == id.localId } ?? false
                self?.reopenClosed(found: found)
            }
            return
        }
        let entry = closed.popNext(threadExists: { listed($0) || found[$0] == true }, gone: gone, panel: panelOf)
        save()
        guard let entry else { return }
        if entry.threadKey.hasPrefix("page:") { onReopenPageTab?(entry.threadKey, entry.surface); return }
        if entry.surface.browserTabId != nil {
            if entry.threadKey != current { openThread?(ThreadId(entry.threadKey)) }
            let url = entry.browserURL.flatMap { $0.isEmpty ? nil : $0 }
            onReopenBrowser?(ThreadId(entry.threadKey), url)
            return
        }
        if entry.threadKey == current {
            panel.mutatePanel { ClosedPanelTabs.restore(entry.surface, into: &$0); return [] }
        } else {
            var state = states[entry.threadKey] ?? RightPanelState()
            ClosedPanelTabs.restore(entry.surface, into: &state)
            store(state, for: entry.threadKey)
            openThread?(ThreadId(entry.threadKey))
        }
    }

    /// A removed environment's threads lose their panel state and closed tabs.
    func environmentRemoved(_ environmentId: String) {
        let prefix = environmentId + ":"
        for key in states.keys where key.hasPrefix(prefix) { states[key] = nil }
        order.removeAll { $0.hasPrefix(prefix) }
        closed.removeThreads { $0.hasPrefix(prefix) }
        save()
        for k in buffers.keys where k.environmentId == environmentId { buffers[k] = nil }
        for k in reads.keys where k.environmentId == environmentId { reads[k] = nil }
        if shownFile?.environmentId == environmentId { shownFile = nil }
    }
}

/// `serializeComposerFileLink` for a tree row: `[name](path)` (composerMentionFromTreePath).
enum FileMentions {
    static func serialize(_ treePath: String) -> String? {
        var path = treePath
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty else { return nil }
        return ComposerInlineTokens.fileLink(path)
    }
}
