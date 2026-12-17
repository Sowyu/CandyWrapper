import AppKit
import DesignSystem

/// The 3814 page split, without its floating panel. SettingsPanels.tsx:735-2028,
/// WorktreesSettings.tsx:54-71 and IntegrationsSettings.tsx:1602-1648.
/// Slices retain the existing pages and their bindings, subscriptions and search anchors.
public final class ConcernSettingsView: SettingsPageBase {
    public let section: SettingsSection
    private let sources: [SettingsPageBase]
    public static let sections: Set<SettingsSection> = [.general, .chat, .diffs, .threads, .browser, .devices,
                                                       .worktrees, .maintenance, .about, .providers, .sourceControl]

    /// `dither` is Redesign in the window's appearance: it moves CandyWrapper's own rows from About to General.
    public init(context: SettingsPageContext, section: SettingsSection, dither: Bool = false) {
        self.section = section
        if section == .browser, !ThemeRuntime.isDither(dark: false), !ThemeRuntime.isDither(dark: true) {
            let browser = BrowserSettingsPage(context: context)
            sources = [browser]
            super.init(context: context)
            browser.onHeightChange = { [weak self] in self?.onHeightChange?() }
            items = sources
            return
        }
        let slices = Self.slices(section, dither: dither)
        sources = slices.map { slice in
            let groups = slice.groups.map { Set($0.map(\.key)) }
            return switch slice.page {
            case .appearance: AppearanceSettingsView(context: context, groups: groups)
            case .integrations: IntegrationsSettingsView(context: context, groups: groups)
            case .storage: StorageSettingsView(context: context)
            case .sourceControl: SourceControlSettingsView(context: context, discoveryEnabled: section == .sourceControl)
            case .providers: ProvidersSettingsView(context: context)
            default: GeneralSettingsView(context: context, groups: groups)
            }
        }
        worktreeAdvanced = section == .worktrees ? Self.mergeWorktreeCreation(sources) : nil
        super.init(context: context)
        worktreeAdvanced?.onHeightChange = { [weak self] in self?.onHeightChange?() }
        let clientOnly = [.general, .chat, .diffs, .about].contains(section)
        for (slice, source) in zip(slices, sources) {
            (source as? GeneralSettingsView)?.usesBoundary = !clientOnly
            (source as? ScopedSettingsPage)?.usesBoundary = !clientOnly
            if section == .general { (source as? GeneralSettingsView)?.addWorkingShelfRow() }
            // T3's line names the browser; a Mac app follows the clock format in System Settings.
            if dither, let time = source.anchors["time-format"] as? SettingsRowView {
                time.detail = "System default follows the clock format in System Settings."
            }
            if let storage = source as? StorageSettingsView { storage.reportsEnabled = section == .maintenance }
            DitherSettingsSectionView.apply(slice, to: source)
            Self.orderRows(slice, source: source)
            if !dither, let ids = Self.folded[section] { foldRows(ids, in: source) }
            source.onHeightChange = { [weak self] in self?.onHeightChange?() }
        }
        var emptied: [SettingsPageBase] = []
        // Redesign keeps its own cards.
        for (id, after) in dither ? [] : Self.moved[section] ?? [] { emptied += moveRow(id, after: after) }
        // The first Storage slice gave Worktree location to Creation; it stays in `sources` for the row's binding.
        if section == .worktrees, let storage = sources.first { emptied.append(storage) }
        items = sources.filter { s in !emptied.contains { $0 === s } }
    }

    private var worktreeAdvanced: SettingsAdvancedRows?

    /// Builds 6316's Creation card in the General slice (`sources[1]`): Worktree location from the Storage slice
    /// (`sources[0]`), Start from remote, then Submodules inside an Advanced fold (WorktreesSettings.tsx:58-72). It
    /// lives outside Storage so a server without storage cleanup still shows it, as T3 does.
    static func mergeWorktreeCreation(_ sources: [SettingsPageBase]) -> SettingsAdvancedRows? {
        guard sources.count > 1, let storage = sources.first, let general = sources.dropFirst().first,
              let location = storage.anchors["storage-worktrees-location"] as? NSView & SettingsGroupRow,
              let origin = general.anchors["start-from-origin"] as? NSView & SettingsGroupRow,
              let submodules = general.anchors["worktree-submodules"] as? NSView & SettingsGroupRow,
              let creation = general.anchors["projects-and-threads"] as? SettingsSectionView else { return nil }
        for item in storage.items + general.items {
            guard let s = item as? SettingsSectionView else { continue }
            s.group.rows = s.group.rows.filter { $0 !== location && $0 !== submodules }
        }
        if let defaults = general.anchors["project-defaults"] { general.items.removeAll { $0 === defaults } }
        storage.anchors["storage-worktrees-location"] = nil
        let advanced = SettingsAdvancedRows(rows: [submodules])
        var rows = creation.group.rows
        let at = rows.firstIndex { $0 === origin } ?? 0
        rows.insert(location, at: at)
        rows.insert(advanced, at: at + 2)
        creation.group.rows = rows
        general.anchors["storage-worktrees-location"] = location
        return advanced
    }

    /// Rows another page draws that T3 puts in this page's cards, each after the row named second.
    static let moved: [SettingsSection: [(String, String)]] = [
        // 6316 SettingsPanels.tsx:1850 and 1910: Diff colors closes the Diffs card, the link row the Pull requests one.
        .diffs: [("diff-color-scheme", "default-diff-file-state"), ("pull-request-links-open-in-app", "proactive-panels")],
    ]

    /// Moves a row into the card of another, and returns its old page when nothing visible is left there.
    private func moveRow(_ id: String, after: String) -> [SettingsPageBase] {
        func locate(_ id: String) -> (SettingsPageBase, SettingsSectionView, Int)? {
            // Two slices of one page hold the same rows, so take the slice that shows this one.
            for source in sources {
                guard let view = source.anchors[id], DitherSettingsSectionView.isShown(view, in: source) else { continue }
                for case let section as SettingsSectionView in source.items {
                    if let i = section.group.rows.firstIndex(where: { $0 === view }) { return (source, section, i) }
                }
            }
            return nil
        }
        guard let (from, fromSection, i) = locate(id), let (to, toSection, j) = locate(after) else { return [] }
        // Search lands on the row in its new card, which comes first among the sources.
        to.anchors[id] = from.anchors[id]
        let row = fromSection.group.rows[i], anchorRow = toSection.group.rows[j]
        fromSection.group.rows.remove(at: i)
        let k = toSection.group.rows.firstIndex { $0 === anchorRow }.map { $0 + 1 } ?? toSection.group.rows.count
        toSection.group.rows.insert(row, at: k)
        // A slice's group holds the page's other rows too, hidden by its row filter, so count only the shown ones.
        func showsRows(_ s: SettingsSectionView) -> Bool { s.group.rows.contains { s.group.rowFilter?($0) ?? true } }
        if !showsRows(fromSection) { fromSection.isHidden = true }
        let left = from.items.contains { item in
            guard from.itemFilter?(item) ?? true, let s = item as? SettingsSectionView else { return false }
            return !s.isHidden && showsRows(s)
        }
        return left ? [] : [from]
    }

    public override func refresh() {
        sources.forEach { $0.refresh() }
        super.refresh()
    }
    public override func didShow() { sources.forEach { $0.didShow() } }
    /// Rows T3 puts in an `AdvancedSettings` fold at the end of their card. Redesign keeps them in the open.
    static let folded: [SettingsSection: [String]] = [
        .chat: ["skills-in-slash-menu"],  // 6316 SettingsPanels.tsx:1386-1412
    ]
    private var folds: [String: SettingsAdvancedRows] = [:]

    /// Moves the rows with these anchors out of their card into one fold at its end.
    private func foldRows(_ ids: [String], in source: SettingsPageBase) {
        let targets = ids.compactMap { source.anchors[$0] }.filter { DitherSettingsSectionView.isShown($0, in: source) }
        for case let section as SettingsSectionView in source.items {
            let inside = section.group.rows.filter { row in targets.contains { $0 === row } }
            guard let at = section.group.rows.firstIndex(where: { row in inside.contains { $0 === row } }) else { continue }
            // The fold takes the first folded row's place: it has no anchor, so the slice's row filter keeps it with the
            // row above, which the slice shows. The folded rows end their card (SettingsPanels.tsx:1386-1412).
            // Setting `rows` detaches every old row, so the fold adopts its rows only after.
            var rows = section.group.rows.filter { row in !inside.contains { $0 === row } }
            section.group.rows = rows
            let fold = SettingsAdvancedRows(rows: inside)
            fold.onHeightChange = { [weak self] in self?.onHeightChange?() }
            rows.insert(fold, at: min(at, rows.count))
            section.group.rows = rows
            for id in ids where targets.contains(where: { $0 === source.anchors[id] }) { folds[id] = fold }
        }
    }

    public override func anchor(_ id: String) -> NSView? {
        // `AdvancedSettings targetIds`: a search jump opens the fold first.
        if id == "worktree-submodules" { worktreeAdvanced?.setOpen(true) }
        folds[id]?.setOpen(true)
        for source in sources {
            if let target = source.anchor(id), DitherSettingsSectionView.isShown(target, in: source) { return target }
        }
        return super.anchor(id)
    }

    private static func orderRows(_ slice: DitherSettingsSlice, source: SettingsPageBase) {
        let ids = Dictionary(source.anchors.map { (ObjectIdentifier($0.value), $0.key) }, uniquingKeysWith: { a, _ in a })
        for item in source.items {
            guard let group = item as? SettingsSectionView,
                  let rows = slice.groups?.first(where: { $0.title == group.title || source.anchors[$0.key] === group })?.rows else { continue }
            var preceding: String?
            let indexed = group.group.rows.enumerated().map { index, row -> (Int, Int, any SettingsGroupRow) in
                if let id = ids[ObjectIdentifier(row)] { preceding = id }
                return (preceding.flatMap { rows.firstIndex(of: $0) } ?? rows.count, index, row)
            }
            group.group.rows = indexed.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.map { $0.2 }
        }
    }

    /// Rows only CandyWrapper has: About's CandyWrapper group in the default themes, General's Input group in Redesign.
    public static let candyWrapperRows = ["tooltips", "trackpad-haptics", "message-rail-haptic"]

    /// Rows Redesign leaves out, so search doesn't offer them.
    public static let hiddenInRedesign: Set<String> = ["language"]

    /// A search result pointed at the section that shows its row in this layout.
    public static func located(_ item: SettingsSearchItem, dither: Bool) -> SettingsSearchItem {
        guard candyWrapperRows.contains(item.id) else { return item }
        return SettingsSearchItem(id: item.id, title: item.title, to: dither ? .general : .about, targetId: item.targetId,
                                  scope: item.scope, searchTerms: item.searchTerms, flags: item.flags)
    }

    private static func slices(_ page: SettingsSection, dither: Bool) -> [DitherSettingsSlice] {
        typealias G = DitherSettingsSlice.Group
        switch page {
        // Redesign drops the Language row: CandyWrapper has one language, so the row only said so.
        case .general where dither: return slices(.general, dither: false).dropLast()
            + [.init(.general, [G("behavior", "Display", rows: ["usage-limits-show-used", "time-format"])]),
               .init(.general, [G("behavior", "Input", rows: ["trackpad-haptics", "message-rail-haptic", "tooltips"])])]
        case .about where dither: return Array(slices(.about, dither: false).dropLast())
        case .general: return [
            .init(.general, [G("behavior", "Notifications", rows: ["thread-notifications", "in-app-notifications"])]),
            .init(.general, [G("organization", "Sidebar", rows: ["navigation-entries", "project-grouping", "project-order", "working-shelf"])]),
            .init(.general, [G("confirmations", nil)]),
            // 6316 SettingsPanels.tsx:1154: Show usage consumed leads Display.
            .init(.general, [G("behavior", "Display", rows: ["usage-limits-show-used", "language", "time-format"])])
        ]
        case .chat: return [
            .init(.general, [G("behavior", "Composer", rows: ["composer-rich-text", "send-shortcut", "resize-image-attachments", "skills-in-slash-menu"])]),
            .init(.general, [G("behavior", "Follow-ups", rows: ["follow-up-behavior"])]),
            // 5258 SettingsPanels.tsx:1416 (#39515).
            .init(.general, [G("behavior", "Subagents and side chats", rows: ["side-thread-open-target"])]),
            // 6316 SettingsPanels.tsx:1516 (#54974).
            .init(.general, [G("behavior", "Opening threads", rows: ["open-threads-at-last-user-message"])]),
            // 4928 ChatSettingsPanel's Activity section (SettingsPanels.tsx:1396-1398).
            .init(.general, [G("behavior", "Activity", rows: ["tool-call-visibility"])]),
            // Its Screen reader section (SettingsPanels.tsx:1400-1403); CandyWrapper has the window title row only.
            .init(.general, [G("behavior", "Screen reader", rows: ["screen-reader-window-title"])])
        ]
        case .diffs: return [
            .init(.general, [G("behavior", "Diffs", rows: ["diff-layout", "hide-whitespace-changes", "default-diff-file-state"])]),
            .init(.appearance, [G("appearance-interface", "Colors", rows: ["diff-color-scheme"])]),
            .init(.general, [G("behavior", "Pull requests", rows: ["proactive-panels"])]),
            .init(.integrations, [G("browser", "Links", rows: ["pull-request-links-open-in-app"])])
        ]
        case .threads: return [
            .init(.general, scope: true, [G("projects-and-threads", "New projects", rows: ["add-project-starts-in", "ghq-clone-layout"])]),
            .init(.general, [G("project-defaults", "New threads", rows: ["default-model", "fallback-model", "default-permissions", "new-threads"])]),
            .init(.general, [G("organization", "Snooze", rows: ["snooze-options"])]),
            .init(.general, [G("organization", "Usage limits", rows: ["auto-resume-limited-threads", "snooze-limited-threads"])]),
            .init(.general, [G("organization", "Auto-settle", rows: ["auto-settle-merged-threads", "auto-settle-inactive-threads", "days-before-auto-settle", "auto-settle-keep-pull-requests"])]),
            .init(.general, [G("text-generation", nil)]),
            .init(.general, [G("behavior", "Advanced", rows: ["response-streaming"])])
        ]
        case .browser: return [
            .init(.integrations, scope: true, [G("browser", "Agent access", rows: ["agent-browser-access"])]),
            .init(.integrations, [G("browser", "Browsing", rows: ["browser-profiles", "browser-default-profile", "browser-manage-profiles", "browser-link-target", "browser-auto-show-floating-preview", "browser-search-engine", "browser-default-viewport", "browser-default-zoom", "browser-default-appearance"])]),
            .init(.integrations, [G("browser", "Recordings", rows: ["browser-recording-frame-rate", "browser-recording-key-presses", "browser-recording-mouse-presses"])])
        ]
        case .devices: return [.init(.integrations, scope: true, [G("devices", nil), G("device-sources", nil), G("device-hosts", nil)])]
        case .worktrees: return [
            // 6316 WorktreesSettings.tsx:58-72: one Creation card. `mergeWorktreeCreation` moves Worktree location
            // into the General slice's card, so the first Storage slice only keeps its binding alive.
            .init(.storage, [G("storage-worktrees", nil, rows: ["storage-worktrees-location"])]),
            .init(.general, scope: true, [G("projects-and-threads", "Creation", rows: ["storage-worktrees-location", "start-from-origin", "worktree-submodules"]),
                                              // Builds the Submodules row for Creation; `mergeWorktreeCreation` then drops the emptied section.
                                              G("project-defaults", nil, rows: [])]),
            .init(.sourceControl, [G("source-control-text-generation", "Branches", rows: ["worktree-branch-naming"])]),
            .init(.storage, [G("storage-notice", nil), G("storage-worktrees", "Cleanup", rows: ["storage-worktree-mode", "storage-worktree-after-days", "storage-worktree-settled-after-days", "storage-worktree-on-merge", "storage-worktree-on-delete", "storage-worktree-unchanged", "storage-worktree-keep-when"])])
        ]
        case .maintenance: return [
            .init(.general, scope: true, [G("behavior", "Updates", rows: ["provider-update-checks", "continue-threads-after-server-update"])]),
            .init(.general, [G("behavior", "Background activity", rows: ["background-activity", "keep-awake-while-agents-work"])]),
            .init(.storage, [G("storage-notice", nil), G("storage-artifacts", nil), G("storage-cleanup", nil), G("storage-database", nil)]),
            .init(.general, [G("Diagnostics", nil, rows: ["diagnostics", "image-cache"])])
        ]
        case .about: return [
            // 6316 About card: version, track, Mobile app, Welcome page (SettingsPanels.tsx:2650-2666).
            .init(.general, [G("about", "App", rows: ["app-version", "update-track", "mobile-app", "welcome-page"])]),
            .init(.general, [G("about", "Legal", rows: ["privacy-policy", "open-source-licenses"])]),
            // CandyWrapper's own rows stay off the pages T3 defines (General is pinned to T3's references), in one
            // group at the end of About. Redesign shows them under General > Input instead, so this stays last.
            .init(.general, [G("behavior", "CandyWrapper", rows: ConcernSettingsView.candyWrapperRows)])
        ]
        case .providers:
            if ThemeRuntime.isDither(dark: false) || ThemeRuntime.isDither(dark: true) {
                return [.init(.providers, scope: true), .init(.general, [G("organization", "Advanced", rows: ["compact-idle-threads"])])]
            }
            return [.init(.providers, scope: true)]
        case .sourceControl: return [.init(.sourceControl, scope: true, [G("source-control-defaults", nil), G("source-control", nil),
            G("Version Control", nil), G("Source control providers", nil), G("Server environment", nil),
            // `IssueTrackerSettings` after discovery (SourceControlSettings.tsx:658-660).
            G("issue-trackers", nil),
            G("source-control-text-generation", "Writing", rows: ["source-control-writer-model", "source-control-writing-style"])])]
        default: return []
        }
    }
}
