import Foundation
import T3Protocol

/// One surface in a thread's right panel (`RightPanelSurface`, apps/web/src/rightPanelStore.ts:43-87).
/// Only the kinds this app draws: the diff and files singletons, one tab per workspace file, one
/// per pull request, the thread's linked pull requests, browser tabs, terminal tabs and device tabs.
public enum RightPanelSurface: Codable, Sendable, Equatable {
    case diff
    case device
    case deviceTarget(DevicePanelSurface)
    case files
    /// `file:<path>`: workspace relative, or absolute for a host file. `revealRequestId` counts the
    /// opens of this path so the same line can be revealed again.
    case file(path: String, revealLine: Int?, revealRequestId: Int)
    /// `pull-request:<scope>`: a change request beside a thread or on the Pull Requests page.
    case pullRequest(PullRequestSurfaceTarget)
    /// The thread's linked pull requests, one singleton tab.
    case pullRequests
    /// `issue:<scope>`: an issue beside a thread or on the Issues page (4928 rightPanelStore.ts:84-96).
    case issue(IssueSurfaceTarget)
    /// `browser:<tabId>`: a server browser tab; nil is the `browser:new` placeholder that shows the
    /// empty state until a tab exists.
    case browser(tabId: String?)
    /// `terminal:<first terminal id>`: one split group of terminals in a tab.
    case terminal(TerminalPanelSurface)
    /// `attachment:<id>`: a sent file shown with `AttachmentFilePreview` (rightPanelStore.ts:237-244, a `file`
    /// surface carrying the attachment).
    case attachment(SentAttachmentSurface)
    /// `side-chat:<threadId>`: a side chat of this thread (4928 rightPanelStore.ts:99), the local thread id.
    case sideChat(ThreadId)
    /// `linked-thread:<via>:<environment>:<thread>`: a linked environment's thread, read only through the
    /// environment that links to it (5258 linkedThreadSurface.ts:5-23).
    case linkedThread(LinkedThreadSurfaceTarget)
    /// `subagents`: the thread's Subagents panel, a singleton beside Diff and Files (6316 rightPanelStore.ts, #49751).
    /// Older builds never wrote it, so their saved panels still decode.
    case subagents

    public var id: String {
        switch self {
        case .subagents: "subagents"
        case .device: "device"
        case .deviceTarget(let d): d.id
        case .diff: "diff"
        case .files: "files"
        case .file(let path, _, _): "file:" + path
        case .pullRequest(let target): target.surfaceId
        case .pullRequests: "pull-requests"
        case .issue(let target): target.surfaceId
        case .browser(let tabId): "browser:" + (tabId ?? "new")
        case .terminal(let t): "terminal:" + t.resourceId
        case .attachment(let a): "attachment:" + a.id
        case .sideChat(let t): "side-chat:" + t.rawValue
        case .linkedThread(let t): t.surfaceId
        }
    }

    public enum Kind: String, Sendable { case diff, files, file, pullRequest, pullRequests, issue, browser, terminal, device, sideChat, linkedThread, subagents }
    public var kind: Kind {
        switch self {
        case .device, .deviceTarget: .device
        case .diff: .diff
        case .files: .files
        case .file, .attachment: .file
        case .pullRequest: .pullRequest
        case .pullRequests: .pullRequests
        case .issue: .issue
        case .browser: .browser
        case .terminal: .terminal
        case .sideChat: .sideChat
        case .linkedThread: .linkedThread
        case .subagents: .subagents
        }
    }

    /// `surfaceTitle` (RightPanelTabs.tsx:582-617).
    public var title: String {
        switch self {
        case .subagents: return "Subagents"
        case .device: return "Device"
        case .deviceTarget(let d): return d.title ?? d.name
        case .diff: return "Diff"
        case .files: return "Files"
        case .file(let path, _, _):
            let cut = max(path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex,
                          path.lastIndex(of: "\\").map { path.index(after: $0) } ?? path.startIndex)
            return String(path[cut...])
        case .pullRequest(let target): return "#\(target.number)"
        case .pullRequests: return "Pull requests"
        // A git host numbers its issues; a tracker with keys of its own names them (RightPanelTabs.tsx:610-612).
        case .issue(let target): return target.key.allSatisfy(\.isNumber) && !target.key.isEmpty ? "#\(target.key)" : target.key
        case .browser: return "Browser"
        // The app shows the server's label for the active terminal when it knows one.
        case .terminal(let t): return TerminalLabels.label(t.activeTerminalId)
        case .attachment(let a): return a.name
        // The tab shows the side chat's own title once its shell is known (RightPanelTabs.tsx:615-616, :968).
        case .sideChat: return "Side chat"
        // RightPanelTabs.tsx:629-633: the thread's own title once known, else where it is.
        case .linkedThread(let t): return t.tabTitle
        }
    }

    public var deviceTarget: DevicePanelSurface? { if case .deviceTarget(let d) = self { return d }; return nil }

    /// A browser surface's server tab id.
    public var browserTabId: String? {
        if case .browser(let id) = self { return id }
        return nil
    }

    public var filePath: String? {
        if case .file(let path, _, _) = self { return path }
        return nil
    }

    public var attachment: SentAttachmentSurface? {
        if case .attachment(let a) = self { return a }
        return nil
    }

    public var pullRequest: PullRequestSurfaceTarget? {
        if case .pullRequest(let target) = self { return target }
        return nil
    }

    public var issue: IssueSurfaceTarget? {
        if case .issue(let target) = self { return target }
        return nil
    }
    public var sideChatThreadId: ThreadId? {
        if case .sideChat(let t) = self { return t }
        return nil
    }
    public var linkedThread: LinkedThreadSurfaceTarget? {
        if case .linkedThread(let t) = self { return t }
        return nil
    }
    public var terminal: TerminalPanelSurface? {
        if case .terminal(let t) = self { return t }
        return nil
    }
}

/// A linked environment's thread (`LinkedThreadTarget`, 5258 client-runtime linkedThread.ts:30-40): read through
/// `viaEnvironmentId`, the environment this app is connected to, from `environmentId`, where the thread lives.
public struct LinkedThreadSurfaceTarget: Codable, Sendable, Hashable {
    public var viaEnvironmentId: String
    public var environmentId: String
    /// The thread's id on `environmentId`.
    public var threadId: String
    /// The linked environment's name, until the first page names the thread.
    public var label: String
    public var title: String?

    public init(viaEnvironmentId: String, environmentId: String, threadId: String, label: String, title: String? = nil) {
        self.viaEnvironmentId = viaEnvironmentId; self.environmentId = environmentId; self.threadId = threadId
        self.label = label; self.title = title?.isEmpty == true ? nil : title
    }

    /// linkedThreadSurface.ts:10-12: one tab per thread and the environment it is read through.
    public var surfaceId: String {
        func enc(_ s: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-_.!~*'()")
            return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
        }
        return "linked-thread:\(enc(viaEnvironmentId)):\(enc(environmentId)):\(enc(threadId))"
    }

    /// `linkedThreadTitle` (linkedThreadSurface.ts:50-55).
    public var tabTitle: String {
        let own = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return own.isEmpty ? "Thread on \(label)" : own
    }
}

/// A sent `ChatFileAttachment` (`{id, name, mimeType, sizeBytes, htmlRender}`) in a panel tab.
public struct SentAttachmentSurface: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var mimeType: String
    public var sizeBytes: Int
    public var htmlRender: Bool
    public init(id: String, name: String, mimeType: String, sizeBytes: Int, htmlRender: Bool = false) {
        self.id = id; self.name = name; self.mimeType = mimeType; self.sizeBytes = sizeBytes; self.htmlRender = htmlRender
    }
}

/// rightPanelStore.ts:629-666. Rename stays local to this tab.
public struct DevicePanelSurface: Codable, Sendable, Equatable {
    public var hostId: String
    public var deviceId: String
    public var platform: String
    public var name: String
    public var title: String?
    public init(hostId: String, deviceId: String, platform: String, name: String) {
        self.hostId = hostId; self.deviceId = deviceId; self.platform = platform; self.name = name
    }
    public var id: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
        return "device:" + (hostId.addingPercentEncoding(withAllowedCharacters: allowed) ?? hostId) + ":" + (deviceId.addingPercentEncoding(withAllowedCharacters: allowed) ?? deviceId)
    }
}

/// A terminal tab (rightPanelStore.ts:47-54): the terminals it shows side by side or stacked, at
/// most `TerminalDrawerState.maxPerGroup`, and the one with the keyboard.
public struct TerminalPanelSurface: Codable, Sendable, Equatable {
    /// The first terminal's id; the tab keeps it as its id after that terminal closes.
    public var resourceId: String
    public var terminalIds: [String]
    public var activeTerminalId: String
    public var splitDirection: TerminalGroup.Direction

    public init(resourceId: String, terminalIds: [String], activeTerminalId: String, splitDirection: TerminalGroup.Direction = .horizontal) {
        self.resourceId = resourceId; self.terminalIds = terminalIds; self.activeTerminalId = activeTerminalId; self.splitDirection = splitDirection
    }

    /// `terminalSurface`.
    public init(terminalId: String) { self.init(resourceId: terminalId, terminalIds: [terminalId], activeTerminalId: terminalId) }
}

/// The pull request a `pull-request` surface shows (rightPanelStore.ts:68-86). The environment is
/// set on the Pull Requests page, whose panel spans servers; beside a thread it is the thread's.
public struct PullRequestSurfaceTarget: Codable, Sendable, Hashable {
    public var environmentId: String?
    /// The server's own project id.
    public var projectId: String
    public var host: String?
    public var repository: String
    public var number: Int
    public var url: String?

    public init(environmentId: String? = nil, projectId: String, host: String? = nil, repository: String, number: Int, url: String? = nil) {
        self.environmentId = environmentId; self.projectId = projectId; self.host = host?.lowercased()
        self.repository = repository; self.number = number; self.url = url
    }

    /// `pullRequestSurfaceId`: environment, project, host, repository and number, URI encoded.
    public var surfaceId: String {
        func enc(_ s: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-_.!~*'()")
            return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
        }
        let scope = environmentId.map { enc($0) + ":" } ?? ""
        let h = host.map { enc($0.lowercased()) + ":" } ?? ""
        return "pull-request:\(scope)\(enc(projectId)):\(h)\(enc(repository)):\(number)"
    }
}

/// The issue an `issue` surface shows (4928 rightPanelStore.ts:84-96, `issueSurfaceId` :325-330).
public struct IssueSurfaceTarget: Codable, Sendable, Hashable {
    public var environmentId: String?
    /// The server's own project id, whose credentials read the issue.
    public var projectId: String
    public var tracker: String
    public var host: String?
    public var scope: String
    public var key: String
    public var url: String?
    public init(environmentId: String? = nil, projectId: String, tracker: String, host: String?, scope: String, key: String, url: String? = nil) {
        self.environmentId = environmentId; self.projectId = projectId; self.tracker = tracker; self.host = host?.lowercased()
        self.scope = scope; self.key = key; self.url = url
    }

    public var surfaceId: String {
        func enc(_ s: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-_.!~*'()")
            return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
        }
        let env = environmentId.map { enc($0) + ":" } ?? ""
        let h = host.map { enc($0.lowercased()) + ":" } ?? ""
        return "issue:\(env)\(enc(projectId)):\(tracker):\(h)\(enc(scope.lowercased())):\(enc(key))"
    }

    public var ref: IssueRef { IssueRef(projectId: projectId, tracker: tracker, host: host, scope: scope, key: key) }
}

/// A thread's panel (`ThreadRightPanelState`, rightPanelStore.ts:107-112): its tabs in order, the
/// active one and whether the panel shows. Every mutation is a port of the store action it names.
public struct RightPanelState: Codable, Sendable, Equatable {
    public var isOpen = false
    public var activeSurfaceId: String?
    public var surfaces: [RightPanelSurface] = []
    /// `maximized?: true` (rightPanelStore.ts:115-116 in 2994, 71f6f1db8): kept with the thread, so the panel
    /// opens maximized again after a close, a thread switch or a relaunch. Nil is not maximized.
    public var maximized: Bool?
    /// The subagents the Subagents panel has been offered for, comma joined (`proactiveSubagentsKey`, 6316
    /// rightPanelStore.ts:175, 1070-1097). Once the user closes the panel it stays closed for them. Nil in older saves.
    public var proactiveSubagentsKey: String?
    /// The file tab opened as a preview (`tabMode: "preview"`, 6347 rightPanelStore.ts, #49834): browsing the Files
    /// tree reuses it until the user keeps it. Nil in older saves and while every file tab is kept.
    public var previewFileId: String?

    /// `isPreviewFileSurface`.
    public func isPreviewFile(_ id: String) -> Bool { id == previewFileId && surfaces.contains { $0.id == id } }

    /// `keepFile`: the preview tab becomes an ordinary one.
    public mutating func keepFile(_ id: String) { if previewFileId == id { previewFileId = nil } }

    /// `openProactive` for subagents (rightPanelStore.ts:1070-1097 at 6316) with Redesign's rules: subagents the panel
    /// was offered for never reopen it, a panel already showing the tab keeps what the user has, and the tab comes to
    /// the front only while the panel was closed, so no tab the user has open is taken away. `keys` are the running
    /// subagents' keys (`ThreadSubagentsOverview.activeKeys`). With `opening` false they only count as offered, for
    /// subagents already running when the thread opens. True when it opened the panel or added the tab.
    @discardableResult
    public mutating func offerSubagents(_ keys: Set<String>, opening: Bool = true) -> Bool {
        let seen = Set((proactiveSubagentsKey ?? "").split(separator: ",").map(String.init))
        guard !keys.isEmpty, !keys.isSubset(of: seen) else { return false }
        proactiveSubagentsKey = seen.union(keys).sorted().joined(separator: ",")
        if !opening || (isOpen && surfaces.contains(.subagents)) { return false }
        upsert(.subagents, activate: !isOpen)
        return true
    }

    public init(isOpen: Bool = false, activeSurfaceId: String? = nil, surfaces: [RightPanelSurface] = []) {
        self.isOpen = isOpen; self.activeSurfaceId = activeSurfaceId; self.surfaces = surfaces
    }

    public var active: RightPanelSurface? { surfaces.first { $0.id == activeSurfaceId } }

    /// The tabs that hold another conversation: a side chat or a linked thread (`isConversationSurface`, 6316
    /// rightPanelStore.ts:1815-1817). The Subagents list counts too here, since a pop-out has no lineage controller.
    // ponytail: Subagents hides in a pop-out though T3 shows it; give the pop-out a ThreadLineageController if it's missed
    public static func isConversation(_ surface: RightPanelSurface) -> Bool {
        switch surface {
        case .sideChat, .linkedThread, .subagents: true
        default: false
        }
    }

    /// The panel as a thread pop-out shows it, without the conversation tabs, which wait in the store for the thread
    /// to return (`withoutConversationSurfaces`, 6316 rightPanelStore.ts:1819-1834). A hidden active tab hands over to
    /// the first tab left, and with none left the panel is the empty, closed one.
    public func withoutConversations() -> RightPanelState {
        let kept = surfaces.filter { !Self.isConversation($0) }
        guard kept.count != surfaces.count else { return self }
        var next = self
        next.surfaces = kept
        if let id = activeSurfaceId, kept.contains(where: { $0.id == id }) { return next }
        guard let first = kept.first else { return RightPanelState() }
        next.activeSurfaceId = first.id
        return next
    }

    /// A pop-out's panel written back to the store: its own tabs and state, and after them the conversation tabs
    /// the stored panel had, which the pop-out never showed.
    public func keepingConversations(of stored: RightPanelState) -> RightPanelState {
        let hidden = stored.surfaces.filter(Self.isConversation)
        guard !hidden.isEmpty else { return self }
        var next = self
        next.surfaces += hidden.filter { tab in !surfaces.contains { $0.id == tab.id } }
        return next
    }
    public var isEmpty: Bool { !isOpen && activeSurfaceId == nil && surfaces.isEmpty && proactiveSubagentsKey == nil }

    /// `upsertSurface`: opens the panel on the surface, adding it at the end when new.
    public mutating func upsert(_ surface: RightPanelSurface, activate: Bool = true) {
        isOpen = true
        if !surfaces.contains(where: { $0.id == surface.id }) { surfaces.append(surface) }
        if activate { activeSurfaceId = surface.id }
    }

    /// `openSideChat` (rightPanelStore.ts:819-823): the side chat's tab, added at the end and shown.
    public mutating func openSideChat(_ threadId: ThreadId) {
        upsert(.sideChat(threadId))
    }

    /// `openLinkedThread` (5258 rightPanelStore.ts:883-898): the tab added at the end and shown. A later click
    /// may know the title or label an earlier one did not.
    public mutating func openLinkedThread(_ target: LinkedThreadSurfaceTarget) {
        upsert(.linkedThread(target))
        if let index = surfaces.firstIndex(where: { $0.id == target.surfaceId }), let kept = surfaces[index].linkedThread {
            var merged = target
            merged.title = target.title ?? kept.title
            surfaces[index] = .linkedThread(merged)
        }
    }

    /// `setLinkedThreadTitle` (rightPanelStore.ts:899-913). True when the title changed.
    @discardableResult
    public mutating func setLinkedThreadTitle(_ surfaceId: String, title: String) -> Bool {
        guard let index = surfaces.firstIndex(where: { $0.id == surfaceId }), var target = surfaces[index].linkedThread,
              target.title != title else { return false }
        target.title = title
        surfaces[index] = .linkedThread(target)
        return true
    }

    public mutating func openDevice(_ target: DevicePanelSurface) {
        let surface = RightPanelSurface.deviceTarget(target)
        let existing = surfaces.first { $0.id == surface.id }
        if let index = surfaces.firstIndex(of: .device) {
            if existing == nil { surfaces[index] = surface } else { surfaces.remove(at: index) }
        }
        upsert(existing ?? surface)
    }
    public mutating func renameDevice(_ id: String, title: String) {
        guard let index = surfaces.firstIndex(where: { $0.id == id }), var target = surfaces[index].deviceTarget else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        target.title = clean.isEmpty ? target.name : clean
        surfaces[index] = .deviceTarget(target)
    }

    /// `open(ref, kind)` for the singletons.
    public mutating func open(_ kind: RightPanelSurface.Kind) {
        switch kind {
        case .device: upsert(.device)
        case .diff: upsert(.diff)
        case .files: upsert(.files)
        case .pullRequests: upsert(.pullRequests)
        case .subagents: upsert(.subagents)
        case .browser: upsert(surfaces.first { $0.kind == .browser } ?? .browser(tabId: nil))
        case .file, .pullRequest, .issue, .terminal, .sideChat, .linkedThread: break
        }
    }

    /// `openBrowser` (rightPanelStore.ts:665-673): a real tab replaces the placeholder.
    public mutating func openBrowser(_ tabId: String?) {
        if tabId != nil { surfaces.removeAll { $0.id == "browser:new" } }
        upsert(.browser(tabId: tabId))
    }

    /// `reconcileBrowserSurfaces` (rightPanelStore.ts:882-908): the server's tabs minus the ones an
    /// agent opened hidden. Tabs gone from the server drop out, as does the placeholder. It does not
    /// open the panel. A closed active popup falls back to the tab that opened it (`openers`, 6347 #50431).
    public mutating func reconcileBrowser(tabIds: [String], hidden: Set<String>, openers: [String: String] = [:]) {
        let opener = surfaces.first { $0.id == activeSurfaceId }?.browserTabId.flatMap { openers[$0] }
        let valid = Set(tabIds.map { "browser:" + $0 })
        // Filtered in place, so browser tabs keep the order the user dragged them into (rightPanelStore.ts:917 in 2994).
        let kept = surfaces.filter { $0.kind != .browser || ($0.id != "browser:new" && valid.contains($0.id)) }
        let known = Set(kept.map(\.id))
        let added = tabIds.filter { !known.contains("browser:" + $0) && !hidden.contains($0) }.map { RightPanelSurface.browser(tabId: $0) }
        let next = kept + added
        guard next != surfaces else { return }
        surfaces = next
        if !surfaces.contains(where: { $0.id == activeSurfaceId }) {
            activeSurfaceId = (opener.map { "browser:" + $0 }).flatMap { id in surfaces.first { $0.id == id }?.id }
                ?? surfaces.first { $0.kind == .browser }?.id ?? surfaces.first?.id
        }
    }

    /// `openPullRequest` (rightPanelStore.ts:675-689): a known tab takes the newer URL.
    public mutating func openPullRequest(_ target: PullRequestSurfaceTarget) {
        let surface = RightPanelSurface.pullRequest(target)
        upsert(surface)
        if target.url != nil { surfaces = surfaces.map { $0.id == surface.id ? surface : $0 } }
    }

    /// `openIssue` (4928 rightPanelStore.ts:870): a known tab takes the newer URL.
    public mutating func openIssue(_ target: IssueSurfaceTarget) {
        let surface = RightPanelSurface.issue(target)
        upsert(surface)
        if target.url != nil { surfaces = surfaces.map { $0.id == surface.id ? surface : $0 } }
    }

    /// `openFile` (rightPanelStore.ts:690-723): "." is the explorer; a file tab replaces the
    /// standalone explorer, keeps its place when already open and counts one more reveal. With `preview` (6347
    /// `tabMode: "preview"`, #49834) a new file takes the preview tab's place, and a kept tab stays kept.
    public mutating func openFile(_ requestedPath: String, line: Int? = nil, preview: Bool = false) {
        if requestedPath == "." { upsert(.files); return }
        var path = requestedPath
        let isDriveRoot = path.range(of: #"^[A-Za-z]:/+$"#, options: .regularExpression) != nil
        if !isDriveRoot {
            while path.hasSuffix("/") { path.removeLast() }
            if path.isEmpty { path = requestedPath }
        }
        let kept = surfaces.filter { $0.kind != .files }
        let id = "file:" + path
        var previous = 0
        if let existing = kept.first(where: { $0.id == id }), case .file(_, _, let count) = existing { previous = count }
        let surface = RightPanelSurface.file(path: path, revealLine: line.map { max(1, $0) }, revealRequestId: previous + 1)
        let existing = kept.contains(where: { $0.id == id })
        let asPreview = preview && (!existing || isPreviewFile(id))
        if existing {
            surfaces = kept.map { $0.id == id ? surface : $0 }
        } else if asPreview, let slot = kept.firstIndex(where: { isPreviewFile($0.id) }) {
            surfaces = kept
            surfaces[slot] = surface
        } else {
            surfaces = kept + [surface]
        }
        if asPreview { previewFileId = id } else if previewFileId == id { previewFileId = nil }
        isOpen = true
        activeSurfaceId = id
    }

    /// `openAttachment` (rightPanelStore.ts:725-736): the standalone explorer goes, the attachment's tab opens.
    public mutating func openAttachment(_ attachment: SentAttachmentSurface) {
        surfaces.removeAll { $0.kind == .files }
        upsert(.attachment(attachment))
    }

    /// `openTerminal` (rightPanelStore.ts:737-742): a new tab with one terminal.
    public mutating func openTerminal(_ terminalId: String) {
        upsert(.terminal(TerminalPanelSurface(terminalId: terminalId)))
    }

    /// `splitTerminal` (rightPanelStore.ts:743-762): the terminal joins the tab at the end and
    /// becomes active; the tab takes `direction`.
    public mutating func splitTerminal(_ surfaceId: String, terminalId: String, direction: TerminalGroup.Direction) {
        isOpen = true
        activeSurfaceId = surfaceId
        surfaces = surfaces.map { surface in
            guard surface.id == surfaceId, var t = surface.terminal else { return surface }
            if !t.terminalIds.contains(terminalId) { t.terminalIds.append(terminalId) }
            t.activeTerminalId = terminalId
            t.splitDirection = direction
            return .terminal(t)
        }
    }

    /// `activateTerminal` (rightPanelStore.ts:763-776).
    public mutating func activateTerminal(_ surfaceId: String, terminalId: String) {
        activeSurfaceId = surfaceId
        surfaces = surfaces.map { surface in
            guard surface.id == surfaceId, var t = surface.terminal, t.terminalIds.contains(terminalId) else { return surface }
            t.activeTerminalId = terminalId
            return .terminal(t)
        }
    }

    /// `closeTerminal` (rightPanelStore.ts:777-815): the tab's last terminal closes the tab; else
    /// the last remaining terminal takes over when the active one closed.
    public mutating func closeTerminal(_ surfaceId: String, terminalId: String) {
        guard let index = surfaces.firstIndex(where: { $0.id == surfaceId }), var t = surfaces[index].terminal else { return }
        let closedAt = t.terminalIds.firstIndex(of: terminalId) ?? t.terminalIds.count
        t.terminalIds.removeAll { $0 == terminalId }
        if t.terminalIds.isEmpty {
            surfaces.remove(at: index)
            isOpen = !surfaces.isEmpty && isOpen
            if activeSurfaceId == surfaceId { activeSurfaceId = surfaces.isEmpty ? nil : surfaces[min(index, surfaces.count - 1)].id }
            return
        }
        // The split beside the closed one takes focus, not the last (50464c16e0).
        if t.activeTerminalId == terminalId { t.activeTerminalId = t.terminalIds[min(closedAt, t.terminalIds.count - 1)] }
        surfaces[index] = .terminal(t)
    }

    /// `reconcileTerminalSurfaces` (rightPanelStore.ts:1620-1660 at 6347, #48802): a terminal the server listed last
    /// time (`previous`, from the same terminal manager) and no longer lists closed elsewhere, so its tab goes even
    /// behind another tab, which has no viewport to see the session end. Returns what to remember for next time: the
    /// panel's terminals the server lists, sorted.
    public mutating func reconcileTerminals(listed: Set<String>, previous: [String]) -> [String] {
        for id in previous where !listed.contains(id) {
            for surface in surfaces where surface.terminal?.terminalIds.contains(id) == true {
                closeTerminal(surface.id, terminalId: id)
            }
        }
        return surfaces.flatMap { $0.terminal?.terminalIds ?? [] }.filter(listed.contains).sorted()
    }

    /// Every terminal id the panel's tabs show (the drawer leaves them out, ChatView.tsx:1013-1022).
    public var panelTerminalIds: Set<String> { Set(surfaces.flatMap { $0.terminal?.terminalIds ?? [] }) }

    /// `moveSurface` (rightPanelStore.ts:901-912 in 2994, 410793042): a tab dragged to `index`.
    public mutating func move(_ id: String, to index: Int) {
        guard let from = surfaces.firstIndex(where: { $0.id == id }), from != index, surfaces.indices.contains(index) else { return }
        surfaces.insert(surfaces.remove(at: from), at: index)
        keepFile(id) // A moved preview tab is kept (6347 moveSurfaces).
    }

    /// `activateSurface`.
    public mutating func activate(_ id: String) {
        guard surfaces.contains(where: { $0.id == id }) else { return }
        isOpen = true
        activeSurfaceId = id
    }

    /// `closeSurface` (rightPanelStore.ts:824-844): the right neighbor takes over, else the left; the
    /// panel closes with its last tab. Returns the removed surfaces in T3's remember order.
    @discardableResult
    public mutating func close(_ id: String) -> [RightPanelSurface] {
        guard let index = surfaces.firstIndex(where: { $0.id == id }) else { return [] }
        let removed = surfaces[index]
        surfaces.remove(at: index)
        isOpen = !surfaces.isEmpty && isOpen
        if activeSurfaceId == id {
            activeSurfaceId = surfaces.isEmpty ? nil : surfaces[min(index, surfaces.count - 1)].id
        }
        return [removed]
    }

    /// `closeSurfaces` (rightPanelStore.ts at 6316, #43946): the first tab left after the active one's place takes
    /// over, else the last; the panel closes with its last tab.
    @discardableResult
    public mutating func close(_ ids: Set<String>) -> [RightPanelSurface] {
        let before = self
        let kept = surfaces.filter { !ids.contains($0.id) }
        guard kept.count != surfaces.count else { return [] }
        if let active = activeSurfaceId, ids.contains(active), let index = surfaces.firstIndex(where: { $0.id == active }) {
            let fallback = surfaces[..<index].filter { !ids.contains($0.id) }.count
            activeSurfaceId = kept.isEmpty ? nil : kept[min(fallback, kept.count - 1)].id
        }
        surfaces = kept
        isOpen = !surfaces.isEmpty && isOpen
        return Self.closedInOrder(before: before, after: self)
    }

    /// `moveSurfaces` (#43946): the tabs keep their order and land before `targetId` when they came from its
    /// right, after it when they came from its left.
    public mutating func move(_ ids: [String], to targetId: String) {
        let moving = Set(ids)
        guard !moving.contains(targetId), let first = surfaces.firstIndex(where: { moving.contains($0.id) }),
              let target = surfaces.firstIndex(where: { $0.id == targetId }) else { return }
        let block = surfaces.filter { moving.contains($0.id) }
        var rest = surfaces.filter { !moving.contains($0.id) }
        let insert = rest.firstIndex(where: { $0.id == targetId })! + (first < target ? 1 : 0)
        rest.insert(contentsOf: block, at: insert)
        surfaces = rest
        if let preview = previewFileId, moving.contains(preview) { previewFileId = nil }
    }

    /// `closeOtherSurfaces`.
    @discardableResult
    public mutating func closeOthers(_ id: String) -> [RightPanelSurface] {
        guard let surface = surfaces.first(where: { $0.id == id }), surfaces.count > 1 else { return [] }
        let before = self
        surfaces = [surface]
        isOpen = true
        activeSurfaceId = id
        return Self.closedInOrder(before: before, after: self)
    }

    /// `closeSurfacesToRight`.
    @discardableResult
    public mutating func closeToRight(_ id: String) -> [RightPanelSurface] {
        guard let index = surfaces.firstIndex(where: { $0.id == id }), index < surfaces.count - 1 else { return [] }
        let before = self
        surfaces = Array(surfaces[...index])
        if !surfaces.contains(where: { $0.id == activeSurfaceId }) { activeSurfaceId = id }
        return Self.closedInOrder(before: before, after: self)
    }

    /// `closeAllSurfaces`.
    @discardableResult
    public mutating func closeAll() -> [RightPanelSurface] {
        guard !surfaces.isEmpty else { return [] }
        let before = self
        isOpen = false
        surfaces = []
        activeSurfaceId = nil
        return Self.closedInOrder(before: before, after: self)
    }

    /// `toggle(ref, kind)`: closes the panel when it already shows that kind, else opens it there.
    public mutating func toggle(_ kind: RightPanelSurface.Kind) {
        if isOpen, active?.kind == kind { isOpen = false; return }
        open(kind)
    }

    /// `toggleVisibility`.
    public mutating func toggleVisibility() { isOpen.toggle() }

    /// `reconcileFileSurfaces(ref, false)`: without a workspace the file tabs go.
    public mutating func dropFileSurfaces() {
        let kept = surfaces.filter { $0.kind != .file && $0.kind != .files }
        guard kept.count != surfaces.count else { return }
        surfaces = kept
        if surfaces.isEmpty { isOpen = false }
        if !surfaces.contains(where: { $0.id == activeSurfaceId }) { activeSurfaceId = surfaces.last?.id }
    }

    /// The store's close subscriber (rightPanelStore.ts:1045-1066): removed tabs, the active one last.
    static func closedInOrder(before: RightPanelState, after: RightPanelState) -> [RightPanelSurface] {
        let removed = before.surfaces.filter { s in !after.surfaces.contains { $0.id == s.id } }
        return removed.filter { $0.id != before.activeSurfaceId } + removed.filter { $0.id == before.activeSurfaceId }
    }
}

/// `useClosedViewStore` (apps/web/src/closedViewStore.ts) for panel tabs: newest first, one entry
/// per thread and surface, 20 at most. Mod+Shift+T restores the newest one that is not open.
public struct ClosedPanelTabs: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var threadKey: String
        public var surface: RightPanelSurface
        /// A closed server tab's page (`{kind: "browser", snapshot}`), opened again with `preview.open`.
        public var browserURL: String?
        public init(threadKey: String, surface: RightPanelSurface, browserURL: String? = nil) {
            self.threadKey = threadKey; self.surface = surface; self.browserURL = browserURL
        }
    }

    public static let limit = 20
    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) { self.entries = entries }

    /// `remember`.
    public mutating func remember(_ surface: RightPanelSurface, threadKey: String, browserURL: String? = nil) {
        if surface.kind == .terminal { return }
        let entry = Entry(threadKey: threadKey, surface: surface, browserURL: browserURL)
        entries.removeAll { $0.threadKey == threadKey && $0.surface.id == surface.id }
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    /// `planNextReopen` (reopenClosedView.ts:28-56), simplified to known threads: entries whose
    /// thread is gone are dropped, entries already open are dropped, the first other one restores.
    /// Returns it after removing it and everything dropped on the way.
    /// `gone` drops an entry whose own view no longer exists, like a side chat that closing deleted (7d13649477).
    public mutating func popNext(threadExists: (String) -> Bool, gone: (Entry) -> Bool = { _ in false },
                                 panel: (String) -> RightPanelState) -> Entry? {
        while let entry = entries.first {
            entries.removeFirst()
            guard threadExists(entry.threadKey), !gone(entry) else { continue }
            let state = panel(entry.threadKey)
            if state.isOpen, state.surfaces.contains(where: { $0.id == entry.surface.id }) { continue }
            return entry
        }
        return nil
    }

    /// Restores the entry into `state` like `reopenClosedView`: a file reopens at its line.
    public static func restore(_ surface: RightPanelSurface, into state: inout RightPanelState) {
        switch surface {
        case .diff, .files, .pullRequests, .device, .subagents: state.open(surface.kind)
        // A closed server tab reopens through `preview.open` in the app (`reopenClosedView`).
        case .browser(let tabId): if tabId == nil { state.openBrowser(nil) }
        case .file(let path, let line, _): state.openFile(path, line: line)
        case .pullRequest(let target): state.openPullRequest(target)
        case .issue(let target): state.openIssue(target)
        case .deviceTarget: state.upsert(surface)
        case .attachment(let a): state.openAttachment(a)
        case .terminal: break
        case .sideChat: state.upsert(surface)
        case .linkedThread(let t): state.openLinkedThread(t)
        }
    }

    public mutating func removeThreads(where drop: (String) -> Bool) { entries.removeAll { drop($0.threadKey) } }
}
