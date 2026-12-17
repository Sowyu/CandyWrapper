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
            source.onHeightChange = { [weak self] in self?.onHeightChange?() }
        }
        // The first Storage slice gave Worktree location to Creation; it stays in `sources` for the row's binding.
        items = section == .worktrees ? Array(sources.dropFirst()) : sources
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

    public override func refresh() {
        sources.forEach { $0.refresh() }
        super.refresh()
    }
    public override func didShow() { sources.forEach { $0.didShow() } }
    public override func anchor(_ id: String) -> NSView? {
        // A search jump opens the fold first (AdvancedSettings.tsx `targetIds`).
        if id == "worktree-submodules" { worktreeAdvanced?.setOpen(true) }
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
            .init(.general, scope: true, [G("projects-and-threads", "New projects", rows: ["add-project-starts-in"])]),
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
            .init(.general, [G("behavior", "Background activity", rows: ["background-activity"])]),
            .init(.storage, [G("storage-notice", nil), G("storage-artifacts", nil), G("storage-cleanup", nil), G("storage-database", nil)]),
            .init(.general, [G("Diagnostics", nil, rows: ["diagnostics", "image-cache"])])
        ]
        case .about: return [
            .init(.general, [G("about", "App", rows: ["app-version", "update-track"])]),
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
