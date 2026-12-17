import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The archived shell of one environment (`orchestration.getArchivedShellSnapshot` → `{projects, threads}`),
/// reduced to what the Archive page lists.
public struct ArchivedSnapshot: Equatable, Sendable {
    public struct Project: Equatable, Sendable {
        public var id: String
        public var title: String
        public var workspaceRoot: String
        public var faviconPath: String?
        public var projectIcon: JSONValue?
    }
    public struct Thread: Equatable, Sendable {
        public var id: String
        public var projectId: String
        public var title: String
        public var archivedAt: String?
        public var createdAt: String
    }
    public var environmentId: String
    public var projects: [Project]
    public var threads: [Thread]

    public init(environmentId: String, _ json: JSONValue) {
        self.environmentId = environmentId
        let json = ShellWireFlags.expandedArchive(json)
        projects = (json["projects"]?.arrayValue ?? []).compactMap { p in
            guard let id = p["id"]?.stringValue else { return nil }
            return Project(id: id, title: p["title"]?.stringValue ?? "", workspaceRoot: p["workspaceRoot"]?.stringValue ?? "",
                           faviconPath: p["faviconPath"]?.stringValue, projectIcon: p["projectIcon"])
        }
        threads = (json["threads"]?.arrayValue ?? []).compactMap { t in
            guard let id = t["id"]?.stringValue, let projectId = t["projectId"]?.stringValue else { return nil }
            return Thread(id: id, projectId: projectId, title: t["title"]?.stringValue ?? "", archivedAt: t["archivedAt"]?.stringValue,
                          createdAt: t["createdAt"]?.stringValue ?? "")
        }
    }
}

/// `ArchivedThreadsPanel`'s grouping: projects in snapshot order (only the selected project's checkouts at a
/// project scope), each with its threads newest archive first, empty projects dropped.
public enum ArchiveLogic {
    public struct Group: Equatable, Sendable {
        public var environmentId: String
        public var project: ArchivedSnapshot.Project
        public var threads: [ArchivedSnapshot.Thread]
    }

    /// `selected` is the set of `<environmentId>:<projectId>` at a project scope, nil otherwise.
    /// `live` gives an environment's unarchived thread ids: unarchiving elsewhere doesn't refetch the page, so a thread
    /// live again leaves it (archivedThreads.ts at 6347, #52275).
    public static func groups(_ snapshots: [ArchivedSnapshot], selected: Set<String>?, live: (String) -> Set<String> = { _ in [] }) -> [Group] {
        var out: [Group] = []
        for s in snapshots {
            let liveIds = live(s.environmentId)
            for p in s.projects where selected?.contains("\(s.environmentId):\(p.id)") ?? true {
                let threads = s.threads.filter { $0.projectId == p.id && !liveIds.contains($0.id) }.sorted { l, r in
                    let lk = l.archivedAt ?? l.createdAt, rk = r.archivedAt ?? r.createdAt
                    return lk != rk ? lk > rk : l.id > r.id
                }
                if !threads.isEmpty { out.append(Group(environmentId: s.environmentId, project: p, threads: threads)) }
            }
        }
        return out
    }

    /// `filteredGroups` (6316 ArchivedThreadsPanel.tsx:216-260, #55246): a group whose title holds the query keeps every
    /// thread; else a thread stays when its project's title or folder, or with several environments its environment's
    /// name, holds it, or its title scores (`scoreThreadSearch`, typos only without a strong match). Archive order holds.
    @MainActor public static func filter(_ groups: [Group], query raw: String, environmentLabels: [String: String]) -> [Group] {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return groups }
        let folded = PaletteScoring.foldSearchQuery(raw)
        let multiple = Set(groups.map(\.environmentId)).count > 1
        func matches(_ text: String) -> Bool { text.lowercased().contains(query) }
        return groups.compactMap { group in
            if matches(group.project.title) { return group }
            let label = multiple ? environmentLabels[group.environmentId] : nil
            let contextHit = matches(group.project.workspaceRoot) || label.map(matches) == true
            var kept: [ArchivedSnapshot.Thread] = []
            for typos in [false, true] {
                var strong = false
                kept = []
                for thread in group.threads {
                    if contextHit { strong = true; kept.append(thread); continue }
                    guard !folded.isEmpty else { continue }
                    let subject = PaletteScoring.ThreadSearchSubject(title: thread.title, projectTitle: group.project.title, environmentLabel: label, activityAt: nil)
                    guard let match = PaletteScoring.scoreThreadSearch(folded, subject, now: 0, typos: typos, picks: false) else { continue }
                    if match.strong { strong = true }
                    kept.append(thread)
                }
                if strong || folded.isEmpty { break }
            }
            guard !kept.isEmpty else { return nil }
            var out = group
            out.threads = kept
            return out
        }
    }
}

/// Settings > Archive (SettingsPanels.tsx `ArchivedThreadsPanel`): archived threads by project with Unarchive,
/// and a context menu with Unarchive and Delete.
public final class ArchiveSettingsView: ScopedSettingsPage {
    private var snapshots: [String: ArchivedSnapshot] = [:]
    private var loading = false
    private var error: String?
    private var loadedFor: [String] = []

    public init(context: SettingsPageContext) {
        super.init(context: context)
        binder.add { [weak self] in self?.update() }
    }

    /// Showing the page reloads, unless the first `refresh` already asked these environments.
    public override func didShow() {
        if !(loading && loadedFor == context.scope.connected.map(\.id)) { reload() }
    }

    public override func refresh() {
        let ids = context.scope.connected.map(\.id)
        if ids != loadedFor { reload() } else if !loading { update() }
        super.refresh()
    }

    /// `useArchivedThreadSnapshots` for the scope's environments.
    func reload() {
        guard let request = context.request else { return }
        let ids = context.scope.connected.map(\.id)
        loadedFor = ids
        loading = true
        update()
        Task { [weak self] in
            var next: [String: ArchivedSnapshot] = [:]
            var failure: String?
            for id in ids {
                do { next[id] = ArchivedSnapshot(environmentId: id, try await request(id, "orchestration.getArchivedShellSnapshot", .object(ShellWireFlags.payload))) }
                catch { failure = failure ?? "\(error)" }
            }
            guard let self else { return }
            self.snapshots = next
            self.error = failure
            self.loading = false
            self.refresh()
        }
    }

    private func update() {
        let scope = context.scope
        let selected: Set<String>? = scope.isProjectScope ? Set(scope.members.map { "\($0.environmentId):\($0.projectId)" }) : nil
        let live = context.liveThreadIds
        let all = ArchiveLogic.groups(loadedFor.compactMap { snapshots[$0] }, selected: selected, live: { live?($0) ?? [] })
        let nowMs = TimestampFormat.nowMs()
        // 6316 ArchivedThreadsPanel.tsx:387-416 (#55246): nothing archived is a page empty state with two hint tiles.
        if all.isEmpty, !loading, error == nil {
            let empty = PageEmptyStateView(icon: .archive, title: "No archived threads",
                                           detail: "Threads you archive stay here and can be restored at any time.",
                                           tiles: [.init(icon: .archive, title: "Archive a thread", detail: "From its menu in the sidebar."),
                                                   // ponytail: lucide check-check is not in the icon set, so a single check; add the glyph with the next icon import.
                                                   .init(icon: .check, title: "Settled threads", detail: "Cleared from Settled.")])
            empty.topPadding = 80
            empty.viewportWidth = window?.frame.width ?? 1024
            anchors["archive"] = empty
            body = [empty]
            return
        }
        if all.isEmpty {
            let title = loading ? "Loading archived threads" : "Could not load archived threads"
            let r = SettingsRowView(title: title, detail: loading ? "Checking connected environments." : error ?? "")
            let icon: NSView = loading ? SpinnerView(size: .sm, tone: .muted) : IconView(name: .archive, size: 14, strokeColor: Themed.color(\.mutedForeground))
            icon.frame.size = NSSize(width: 14, height: 14)
            r.titleIcon = icon
            let s = SettingsSectionView(title: "Archived threads", rows: [r])
            if !loading { anchors["archive"] = s }
            body = [s]
            return
        }
        // The search field above the groups (:440-485); a query that leaves nothing says so (:486-494).
        let labels = Dictionary(scope.connected.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let groups = ArchiveLogic.filter(all, query: search.query, environmentLabels: labels)
        anchors["archive"] = search
        guard !groups.isEmpty else {
            let none = PageEmptyStateView(icon: .search, title: "No matching archived threads", detail: "Try another title, project, or environment.")
            none.topPadding = 48
            none.bottomPadding = 48
            body = [search, none]
            return
        }
        body = [search] + groups.enumerated().map { index, g -> NSView & SettingsGroupRow in
            // ArchivedThreadsPanel.tsx:50-80 (5258 #41539): rows come in chunks of 50 that build only near the view.
            let rows: [any SettingsGroupRow] = stride(from: 0, to: g.threads.count, by: ArchivedThreadChunk.size).map { start in
                let threads = Array(g.threads[start..<min(start + ArchivedThreadChunk.size, g.threads.count)])
                return ArchivedThreadChunk(threads: threads) { [weak self] t in self?.makeRow(g.environmentId, t, nowMs: nowMs) ?? ArchivedThreadRow.blank() }
            }
            let s = SettingsSectionView(title: g.project.title, rows: rows)
            let icon = ProjectMonogramView()
            var source = ProjectIconSource(title: g.project.title, workspaceRoot: g.project.workspaceRoot, faviconPath: g.project.faviconPath,
                                           override: ProjectIconSource.override(g.project.projectIcon))
            source.environmentId = g.environmentId
            icon.source = source
            s.icon = icon
            return s
        }
    }

    /// `Search archived threads`, kept across updates so typing keeps focus.
    private lazy var search: ArchiveSearchRow = {
        let row = ArchiveSearchRow()
        row.onChange = { [weak self] in self?.update(); self?.needsLayout = true; self?.onHeightChange?() }
        return row
    }()

    private func makeRow(_ env: String, _ t: ArchivedSnapshot.Thread, nowMs: Int64) -> ArchivedThreadRow {
        let unarchive = ButtonView("Unarchive", icon: .archiveX, variant: .outline, size: .xs)
        unarchive.iconSize = 14
        unarchive.action = { [weak self] in self?.unarchive(env, t) }
        let r = ArchivedThreadRow(title: t.title,
                                  detail: "Archived \(TimestampFormat.formatRelativeTimeLabel(t.archivedAt ?? t.createdAt, nowMs: nowMs)) · Created \(TimestampFormat.formatRelativeTimeLabel(t.createdAt, nowMs: nowMs))",
                                  control: unarchive)
        r.onContextMenu = { [weak self, weak r] event in
            guard let self, let r else { return }
            let items = [MenuItem("Unarchive") { [weak self] in self?.unarchive(env, t) },
                         MenuItem("Delete", destructive: true) { [weak self] in self?.delete(env, t) }]
            MenuPopupView.showContextMenu(items, in: r, at: r.convert(event.locationInWindow, from: nil))
        }
        return r
    }

    private func unarchive(_ env: String, _ t: ArchivedSnapshot.Thread) {
        guard let request = context.request else { return }
        Task { [weak self] in
            do {
                _ = try await request(env, "orchestration.dispatchCommand", ThreadCommands.unarchive(ThreadId(t.id)))
                self?.reload()
            } catch {
                self?.context.toast?("Failed to unarchive thread", "\(error)", .error)
            }
        }
    }

    /// `confirmAndDeleteThread`: asks first when "Confirm thread deletion" is on.
    private func delete(_ env: String, _ t: ArchivedSnapshot.Thread) {
        let run: @MainActor () -> Void = { [weak self] in
            guard let self, let request = self.context.request else { return }
            Task { [weak self] in
                do {
                    _ = try await request(env, "orchestration.dispatchCommand",
                                          .object(["type": .string("thread.delete"), "commandId": .string(ThreadCommands.newCommandId()),
                                                   "threadId": .string(t.id)]))
                    self?.reload()
                } catch {
                    self?.context.toast?("Failed to delete thread", "\(error)", .error)
                }
            }
        }
        if context.client.bool("confirmThreadDelete") {
            context.confirm?("Delete thread \"\(t.title.isEmpty ? "this thread" : t.title)\"?\nThis permanently clears conversation history for this thread.", true, run)
        } else {
            run()
        }
    }
}

/// An archived thread's row: a settings row that opens its menu on right click.
final class ArchivedThreadRow: DSView, SettingsGroupRow {
    let row: SettingsRowView
    var onContextMenu: ((NSEvent) -> Void)?
    init(title: String, detail: String, control: NSView) {
        row = SettingsRowView(title: title, detail: detail, control: control)
        super.init(frame: .zero)
        addSubview(row)
    }
    func height(forWidth width: CGFloat) -> CGFloat { row.height(forWidth: width) }
    override func layout() { super.layout(); row.frame = bounds }
    override func rightMouseDown(with event: NSEvent) { onContextMenu?(event) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

extension ArchivedThreadRow {
    static func blank() -> ArchivedThreadRow { ArchivedThreadRow(title: "", detail: "", control: NSView()) }
}

/// Up to 50 archived thread rows that exist only while within 1200pt of the scroller's visible part
/// (`ArchivedRowChunk`, ArchivedThreadsPanel.tsx:50-80, 5258 #41539). Off screen it keeps the height its rows had,
/// so the page does not jump. Rows inside are divided like the card's own (`*:not-first:border-t border-border/50`).
final class ArchivedThreadChunk: DSView, SettingsGroupRow {
    static let size = 50
    static let margin: CGFloat = 1200
    private let threads: [ArchivedSnapshot.Thread]
    private let make: (ArchivedSnapshot.Thread) -> ArchivedThreadRow
    private(set) var rows: [ArchivedThreadRow] = []
    private var dividers: [CALayer] = []
    private var measured: (width: CGFloat, height: CGFloat)?
    private var observer: NSObjectProtocol?

    init(threads: [ArchivedSnapshot.Thread], make: @escaping (ArchivedSnapshot.Thread) -> ArchivedThreadRow) {
        self.threads = threads
        self.make = make
        super.init(frame: .zero)
    }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    var isMounted: Bool { !rows.isEmpty }

    func height(forWidth width: CGFloat) -> CGFloat {
        if isMounted {
            let h = rows.reduce(0) { $0 + $1.height(forWidth: width) } + CGFloat(rows.count - 1)
            measured = (width, h)
            return h
        }
        if let measured, measured.width == width { return measured.height }
        // Before its first mount: every row is one title and one detail line, like the first one.
        let probe = make(threads[0])
        let h = probe.height(forWidth: width) * CGFloat(threads.count) + CGFloat(threads.count - 1)
        measured = (width, h)
        return h
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        guard window != nil, let clip = enclosingScrollView?.contentView else { setMounted(false); return }
        clip.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMount() }
        }
        updateMount()
    }

    override func layout() {
        super.layout()
        updateMount()
        var y: CGFloat = 0
        let dither = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        for (i, row) in rows.enumerated() {
            if i > 0 {
                dividers[i - 1].frame = CGRect(x: 0, y: y, width: bounds.width, height: 1)
                dividers[i - 1].backgroundColor = SettingsGroupView.dividerColor(dither: dither).cgColor(in: self)
                y += 1
            }
            let h = row.height(forWidth: bounds.width)
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h
        }
    }

    /// Builds the rows when the chunk nears the visible part, drops them when it leaves.
    func updateMount() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let near = clip.convert(clip.bounds, to: self).insetBy(dx: 0, dy: -Self.margin).intersects(bounds)
        if near != isMounted { setMounted(near) }
    }

    private func setMounted(_ on: Bool) {
        if !on, bounds.width > 0, isMounted { measured = (bounds.width, bounds.height) }
        rows.forEach { $0.removeFromSuperview() }
        dividers.forEach { $0.removeFromSuperlayer() }
        rows = on ? threads.map(make) : []
        dividers = on ? (1..<max(1, rows.count)).map { _ in
            let l = CALayer()
            l.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
            return l
        } : []
        rows.forEach(addSubview)
        dividers.forEach { layer?.addSublayer($0) }
        needsLayout = true
    }
}

/// `Search archived threads` (6316 ArchivedThreadsPanel.tsx:440-485): an input group with the search icon. Escape
/// clears a query first (`escapeClears`).
// ponytail: T3's clear (x) button inside the field is left out; Escape clears. Add it with an InputGroup trailing button.
final class ArchiveSearchRow: DSView, SettingsGroupRow {
    let field = InputGroupView(placeholder: "Search archived threads", leading: .icon(.search))
    private(set) var query = ""
    var onChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        field.input.setAccessibilityLabel("Search archived threads")
        field.input.escapeClears = true
        field.input.onChange = { [weak self] text in
            guard let self, text != self.query else { return }
            self.query = text
            self.onChange?()
        }
        addSubview(field)
    }

    func height(forWidth width: CGFloat) -> CGFloat { field.intrinsicContentSize.height }
    override func layout() { super.layout(); field.frame = bounds }
}
