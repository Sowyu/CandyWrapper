import AppKit
import DesignSystem

/// Redesign's settings sections (docs/research/redesign-settings-ia.md). T3's pages stay as they are; each section
/// shows slices of them: whole pages, or some of a page's groups with some of their rows, retitled. Search ids,
/// stored settings and the wire stay T3's. Other themes keep T3's pages and nav.
public enum DitherSettingsSection: String, CaseIterable, Sendable {
    case project, general, appearance, notifications, keyboard
    case models, threads, scheduledTasks
    case projects, git, tools
    case machines, advanced, redesign, labs, about

    public var label: String {
        switch self {
        case .project: "This project"
        case .general: "General"
        case .appearance: "Appearance"
        case .notifications: "Notifications"
        case .keyboard: "Keyboard"
        case .models: "Models and providers"
        case .threads: "Threads"
        case .scheduledTasks: "Scheduled tasks"
        case .projects: "Projects and worktrees"
        case .git: "Git and pull requests"
        case .tools: "Browser and devices"
        case .machines: "Machines and connections"
        case .advanced: "Advanced"
        case .redesign: "Redesign"
        case .labs: "Labs"
        case .about: "About"
        }
    }

    /// The line under the page title, after Capy's page descriptions.
    public var subtitle: String {
        switch self {
        case .project: "Name, icon, checkouts and overrides for the project picked in the scope."
        case .general: "How the composer, chat and diffs behave on this Mac."
        case .appearance: "Theme, colors, fonts and motion."
        case .notifications: "How you hear about threads that finish, fail or need you."
        case .keyboard: "Shortcuts for every command."
        case .models: "The model new threads start with, and the agents that run them."
        case .threads: "How the sidebar sorts and settles threads, usage limits, and archived threads."
        case .scheduledTasks: "Prompts that run on a schedule."
        case .projects: "Where new threads start, and how worktrees are made and cleaned up."
        case .git: "Git, source control accounts, repository defaults and generated commit text."
        case .tools: "The built-in browser, simulators and window capture."
        case .machines: "This machine, your other machines, and the clients paired with them."
        case .advanced: "Background work, storage cleanup, diagnostics and legacy features."
        case .redesign: "The switch for this look, its picture and accent, and its model picker."
        case .labs: "Features still being built. They may change or go away."
        case .about: "Version, updates and licenses."
        }
    }

    var icon: IconName {
        switch self {
        case .project: .panelsTopLeft
        case .general: .settings2
        case .appearance: .palette
        case .notifications: .inbox
        case .keyboard: .keyboard
        case .models: .bot
        case .threads: .messagesSquare
        case .scheduledTasks: .calendarClock
        case .projects: .folder
        case .git: .gitBranch
        case .tools: .globe
        case .machines: .server
        case .advanced: .slidersHorizontal
        case .redesign: .paintbrush
        case .labs: .flaskConical
        case .about: .info
        }
    }

    /// The nav, in labelled groups; the first has no label. "This project" shows only for a project scope.
    static let groups: [(label: String?, sections: [DitherSettingsSection])] = [
        (nil, [.general, .appearance, .notifications, .keyboard]),
        ("Agents", [.models, .threads, .scheduledTasks]),
        ("Workspace", [.project, .projects, .git, .tools]),
        ("System", [.machines, .advanced, .redesign, .labs, .about]),
    ]

    /// The content column: the two-pane pages keep T3's wide container.
    public var width: CGFloat { self == .models || self == .machines ? 1024 : 896 }

    /// What the section shows, top to bottom. A T3 group is one view, so it can show once per page instance: a
    /// slice that names the same group twice (two cards cut from General's Behavior) splits into one slice per use.
    public var slices: [DitherSettingsSlice] { layout.flatMap { $0.splitByRepeatedGroups() } }

    private var layout: [DitherSettingsSlice] {
        typealias G = DitherSettingsSlice.Group
        switch self {
        case .project: return [.init(.projects)]
        case .general: return [
            .init(.general, scope: true, [G("behavior", "Composer and chat", rows: ["language", "time-format", "response-streaming", "skills-in-slash-menu",
                                                                               "composer-rich-text", "send-shortcut", "resize-image-attachments",
                                                                               "follow-up-behavior", "side-thread-open-target",
                                                                               "open-threads-at-last-user-message", "usage-limits-show-used"])]),
            .init(.general, [G("behavior", "Diffs and panels", rows: ["hide-whitespace-changes", "default-diff-file-state", "diff-layout",
                                                                      "proactive-panels"]),
                             G("confirmations", nil, rows: ["unpin-confirmation", "archive-confirmation", "delete-confirmation",
                                                            "terminal-close-confirmation", "quit-confirmation"]),
                             G("behavior", "Input", rows: ["trackpad-haptics", "message-rail-haptic", "tooltips"])]),
        ]
        case .appearance: return [.init(.appearance)]
        case .notifications: return [.init(.general, [G("behavior", "Alerts", rows: ["thread-notifications", "in-app-notifications", "menu-bar"])])]
        case .keyboard: return [.init(.keybindings)]
        case .models: return [
            .init(.general, scope: true, [G("project-defaults", "New threads", rows: ["default-model", "fallback-model", "default-permissions"]),
                                          G("text-generation", nil, rows: ["text-generation-model", "prompt-suggestions", "thread-title-instructions", "title-rewrite-model"])]),
            .init(.providers),
            // 6316's Tools page: the environment's MCP servers, beside the agents that use them.
            .init(.tools, scope: true),
        ]
        case .threads: return [
            .init(.general, scope: true, [G("organization", "Sidebar", rows: ["navigation-entries", "project-grouping", "project-order", "working-shelf",
                                                                              "auto-settle-merged-threads", "auto-settle-inactive-threads",
                                                                              "days-before-auto-settle", "auto-settle-keep-pull-requests"])]),
            .init(.general, [G("organization", "Usage limits", rows: ["auto-resume-limited-threads", "snooze-limited-threads",
                                                                      "compact-idle-threads"])]),
            .init(.archive),
        ]
        case .scheduledTasks: return [.init(.scheduledTasks, scope: true)]
        case .redesign: return [.init(.redesign)]
        // T3's Labs page, which holds CandyWrapper's own experiments too.
        case .labs: return [.init(.beta)]
        case .projects: return [
            .init(.general, scope: true, [G("project-defaults", "New threads", rows: ["new-threads", "worktree-submodules"]),
                                          G("projects-and-threads", "Projects", rows: ["start-from-origin", "add-project-starts-in"])]),
            .init(.storage, [G("storage-notice", nil), G("storage-worktrees", nil, rows: ["storage-worktrees-location", "storage-worktree-keep-when"])]),
        ]
        case .git: return [.init(.sourceControl, scope: true)]
        case .tools: return [.init(.integrations, scope: true), .init(.snapShots)]
        case .machines: return [.init(.connections)]
        case .advanced: return [
            .init(.general, scope: true, [G("behavior", "Background work", rows: ["provider-update-checks", "continue-threads-after-server-update",
                                                                                  "background-activity"]),
                                          G("Diagnostics", nil, rows: ["diagnostics", "image-cache"], also: ["telemetry-export"])]),
            .init(.storage, [G("storage-notice", nil), G("storage-database", nil),
                             G("storage-cleanup", nil, also: ["storage-delete-now", "storage-cleanup-last-run"]), G("storage-artifacts", nil)]),
        ]
        case .about: return [
            .init(.general, [G("about", "Version and updates", also: ["app-version", "update-track", "privacy-policy", "open-source-licenses",
                                                                      "mobile-app", "welcome-page", "cli-command"])]),
        ]
        }
    }

    /// The section a T3 page opens in (deep links such as "Open provider setup"). Diagnostics and Open source
    /// licenses stay pages of their own, reached from Advanced and About.
    public static func home(of page: SettingsSection) -> DitherSettingsSection? {
        switch page {
        case .projects: .project
        case .chat, .diffs: .general
        case .threads: .threads
        case .browser, .devices: .tools
        case .worktrees: .projects
        case .access, .secrets: .machines
        case .maintenance: .advanced
        case .about: .about
        case .general: .general
        case .appearance: .appearance
        case .keybindings, .voice: .keyboard
        case .snapShots, .integrations: .tools
        case .providers, .tools: .models
        case .scheduledTasks: .scheduledTasks
        case .sourceControl: .git
        case .storage: .advanced
        case .connections: .machines
        case .archive: .threads
        case .redesign: .redesign
        case .beta: .labs
        case .diagnostics, .licenses: nil
        }
    }

    /// The section that shows a search result: the slice that names its anchor, else the one with the whole page.
    public static func home(of page: SettingsSection, anchor: String) -> DitherSettingsSection? {
        for section in allCases {
            for slice in section.slices where slice.page == page {
                guard let groups = slice.groups else { return section }
                if groups.contains(where: { $0.key == anchor || $0.rows?.contains(anchor) == true || $0.also.contains(anchor) }) { return section }
            }
        }
        return home(of: page)
    }
}

/// Part of a T3 page shown in a Redesign section.
public struct DitherSettingsSlice: Sendable {
    /// A group of the page, by search anchor or title, with the rows to keep and an optional new title.
    public struct Group: Sendable {
        public let key: String
        public let title: String?
        /// The rows kept, by search anchor; a row without one goes with the row above it. Nil keeps them all.
        public let rows: [String]?
        /// Search anchors inside a group kept whole, so search knows where they land.
        public let also: [String]
        init(_ key: String, _ title: String?, rows: [String]? = nil, also: [String] = []) {
            self.key = key; self.title = title; self.rows = rows; self.also = also
        }
    }

    public let page: SettingsSection
    /// Nil shows the whole page.
    public let groups: [Group]?
    /// Shows the page's scope picker; a section shows it once, above its server settings.
    public let showsScope: Bool

    init(_ page: SettingsSection, scope: Bool = false, _ groups: [Group]? = nil) {
        self.page = page; self.groups = groups; self.showsScope = scope
    }

    /// This slice as slices whose groups each name a different T3 group, in order; only the first keeps the scope picker.
    func splitByRepeatedGroups() -> [DitherSettingsSlice] {
        guard let groups else { return [self] }
        var parts: [[Group]] = []
        for g in groups {
            if let i = parts.firstIndex(where: { !$0.contains { $0.key == g.key } }) { parts[i].append(g) } else { parts.append([g]) }
        }
        return parts.enumerated().map { DitherSettingsSlice(page, scope: $0.offset == 0 && showsScope, $0.element) }
    }

    /// The pages a slice of a part of the page needs: its own instance, since a view has one parent.
    public var needsOwnPage: Bool { groups != nil }
}

/// A Redesign settings section: its slices' pages stacked like T3's sections, each filtered to its slice.
public final class DitherSettingsSectionView: DSView, SettingsGroupRow {
    public let section: DitherSettingsSection
    public let pages: [NSView & SettingsGroupRow]
    private let gap: CGFloat = 32

    /// `pages[i]` shows `section.slices[i]`; a partial slice's page must be its own instance.
    public init(section: DitherSettingsSection, pages: [NSView & SettingsGroupRow]) {
        precondition(pages.count == section.slices.count)
        self.section = section
        self.pages = pages
        super.init(frame: .zero)
        for (slice, page) in zip(section.slices, pages) {
            addSubview(page)
            if let stack = page as? SettingsStackView { Self.apply(slice, to: stack) }
        }
    }

    /// Filters a page to a slice: the scope picker only where the slice asks, the slice's groups, retitled, with their rows.
    static func apply(_ slice: DitherSettingsSlice, to page: SettingsStackView) {
        let scopeItems = (page as? SettingsPageBase)?.scopeItems ?? []
        let showsScope = slice.showsScope
        guard let groups = slice.groups else {
            page.itemFilter = { item in !scopeItems.contains { $0 === item } || showsScope }
            return
        }
        // Each item is keyed the first time the filter sees it, before any retitle, so a page that adds a
        // group later (Storage's database) still lands in its slice.
        var verdicts: [ObjectIdentifier: Bool] = [:]
        page.itemFilter = { [weak page] item in
            if scopeItems.contains(where: { $0 === item }) { return showsScope }
            if let known = verdicts[ObjectIdentifier(item)] { return known }
            guard let page else { return false }
            let ids = Dictionary(page.anchors.map { (ObjectIdentifier($0.value), $0.key) }, uniquingKeysWith: { a, _ in a })
            let key = ids[ObjectIdentifier(item)] ?? (item as? SettingsSectionView)?.title ?? (item as? SettingsFoldedSectionView)?.title
            let group = key.flatMap { k in groups.first { $0.key == k } }
            verdicts[ObjectIdentifier(item)] = group != nil
            if let group, let s = item as? SettingsSectionView {
                if let title = group.title { s.title = title }
                if let rows = group.rows {
                    let keep = Set(rows)
                    s.group.rowFilter = { [weak g = s.group] row in
                        // A row without an anchor goes with the anchored row above it.
                        guard let all = g?.rows, let i = all.firstIndex(where: { $0 === row }) else { return false }
                        for r in all[...i].reversed() { if let id = ids[ObjectIdentifier(r)] { return keep.contains(id) } }
                        return false
                    }
                }
            }
            return group != nil
        }
        // Key the page's groups now, so titles and rows are set before the first layout.
        for item in page.items { _ = page.itemFilter?(item) }
    }

    public func refresh() { for p in pages { (p as? SettingsPageBase)?.refresh() } }
    public func didShow() { for p in pages { (p as? SettingsPageBase)?.didShow() } }

    /// The view a search result lands on: the anchor in the slice of `page` that shows it.
    public func anchor(_ id: String, page: SettingsSection) -> NSView? {
        for (slice, p) in zip(section.slices, pages) where slice.page == page {
            guard let stack = p as? SettingsStackView, let target = stack.anchor(id) else { continue }
            if Self.isShown(target, in: stack) { return target }
        }
        return nil
    }

    /// The view passes every filter between it and its page.
    static func isShown(_ view: NSView, in page: SettingsStackView) -> Bool {
        var v: NSView? = view
        while let child = v, child !== page {
            let parent = child.superview
            if let stack = parent as? SettingsStackView, let filter = stack.itemFilter, !filter(child) { return false }
            if let group = parent as? SettingsGroupView, let filter = group.rowFilter, !filter(child) { return false }
            v = parent
        }
        return v === page
    }

    public func height(forWidth width: CGFloat) -> CGFloat {
        let heights = pages.map { $0.height(forWidth: width) }.filter { $0 > 0 }
        return heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1))
    }

    public override func layout() {
        super.layout()
        var y: CGFloat = 0
        for p in pages {
            let h = p.height(forWidth: bounds.width)
            p.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            p.needsLayout = true
            if h > 0 { y += h + gap }
        }
    }
}
