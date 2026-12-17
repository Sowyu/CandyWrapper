import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// Settings > General (SettingsPanels.tsx `GeneralSettingsPanel`, ProjectDefaultsSettings.tsx with
/// `category="general"`, NotificationSettings.tsx). Rows, copy and order are T3's; values come from the
/// context and changes go through it (client keys to this device, server keys to the scope's environments).
public final class GeneralSettingsView: SettingsPageBase {
    private let sentence: SettingsScopeSentenceView
    private let boundary = SettingsNoticeView("")
    private var autoSettleRows: [SettingsRowView] = []
    private var daysRow: SettingsRowView?
    var usesBoundary = true

    public init(context: SettingsPageContext, groups: Set<String>? = nil) {
        sentence = SettingsScopeSentenceView(context: context)
        super.init(context: context)
        var items: [NSView & SettingsGroupRow] = [sentence, boundary]
        if groups?.contains("project-defaults") != false { items.append(newThreadsSection()) }
        if groups?.contains("organization") != false { items.append(organizationSection()) }
        if groups?.contains("behavior") != false { items.append(behaviorSection()) }
        if groups?.contains("projects-and-threads") != false { items.append(projectsSection()) }
        if groups?.contains("confirmations") != false { items.append(confirmationsSection()) }
        if groups?.contains("text-generation") != false { items.append(textGenerationSection()) }
        if groups?.contains("about") != false { items.append(aboutSection()) }
        if groups?.contains("Diagnostics") != false { items.append(diagnosticsSection()) }
        self.items = items
        binder.add { [weak self] in
            guard let self else { return }
            self.sentence.refresh()
            let message = self.usesBoundary ? self.context.scope.boundaryMessage : nil
            self.boundary.isHidden = message == nil
            self.boundary.message = message ?? ""
            // The scope boundary replaces the page body with its notice.
            for item in self.items.dropFirst(2) { item.isHidden = message != nil }
        }
    }

    override var scopeItems: [NSView] { [sentence, boundary] }

    // MARK: New threads (ProjectDefaultsSettings.tsx:252-385)

    private func newThreadsSection() -> SettingsSectionView {
        let model = SettingsModelPickerControl(context: context, key: "defaultModelSelection")
        let modelRow = row("default-model", title: "Model", detail: "Default model for new threads. Projects can override it.", control: model)
        _ = bindServerRow(modelRow, keys: ["defaultModelSelection"], reset: "default model", resetPatch: { ["defaultModelSelection": .null] })
        binder.add { [weak self, weak modelRow, weak model] in
            guard let self else { return }
            // `defaultModelSelectionsAreMixed` (modelSelection.ts:315-345, #28005): targets differ when what new threads
            // would start on differs, so automatic defaults on two machines can be mixed too.
            let scope = self.context.scope
            // A missing key decodes to T3's default, null (ProjectDefaultsSettings.tsx:96-98).
            let automatic = !scope.connected.isEmpty && scope.connected.allSatisfy { ($0.settings?["defaultModelSelection"] ?? .null) == .null }
            let mixed = scope.isMixed(["defaultModelSelection"]) || self.effectiveDefaultsDiffer()
            model?.mixedLabel = mixed ? (automatic ? "Automatic (mixed)" : "Mixed") : nil
            model?.refresh()
            let overridden = scope.isProjectScope && scope.source(["defaultModelSelection"]) == .project
            // ProjectDefaultsSettings.tsx:146-152; the project scope's own line lives here too, so no later binder
            // overwrites the automatic one.
            modelRow?.detail = scope.isProjectScope ? "Model for new threads in this project."
                : !overridden && automatic ? "Default model for new threads, selected automatically. Projects can override it."
                : "Default model for new threads. Projects can override it."
            modelRow?.status = !mixed ? nil : automatic
                ? "Automatic defaults differ. Select one environment or choose a shared model to edit effort."
                : "Defaults differ. Select one environment or choose a shared model to edit effort."
        }

        // Fallback model (ProjectDefaultsSettings.tsx:271-351, #26164, #27593): what new threads start on while the default
        // model's provider is out of usage. Not at a project scope, and only on servers that send the key (4928 on).
        let fallback = SettingsModelPickerControl(context: context, key: "fallbackModelSelection", unsetFrom: "defaultModelSelection")
        let fallbackRow = row("fallback-model", title: "Fallback model",
                              detail: "Used for new threads when the default model's provider is out of usage.", control: fallback)
        _ = bindServerRow(fallbackRow, keys: ["fallbackModelSelection"], reset: "fallback model",
                          isDefault: { [weak self] in self.map { !$0.context.scope.isMixed(["fallbackModelSelection"]) && $0.server["fallbackModelSelection"] == .null } ?? true },
                          resetPatch: { ["fallbackModelSelection": .null] })
        binder.add { [weak self, weak fallbackRow, weak fallback] in
            guard let self else { return }
            fallback?.refresh()
            let scope = self.context.scope
            fallbackRow?.isHidden = scope.isProjectScope || !scope.allStore("fallbackModelSelection")
        }

        let modes = RuntimeMode.all.map { (value: $0.rawValue, label: ComposerPickers.modes[$0]!.label) }
        let (permissions, permissionSelect) = serverSelect("default-permissions", "Default permissions for new threads. Projects can override them.",
                                                           key: "defaultRuntimeMode", options: modes, width: nil, reset: "default permissions",
                                                           label: "Default permissions")
        permissionSelect.optionDetails = RuntimeMode.all.map { ComposerPickers.modes[$0]!.description }
        binder.add { [weak self, weak permissionSelect] in
            guard let self, let select = permissionSelect else { return }
            let mode = RuntimeMode(rawValue: self.server.string("defaultRuntimeMode"))
            let mixed = self.context.scope.isMixed(["defaultRuntimeMode"])
            // `runtimeModeConfig[...].icon` (ProjectDefaultsSettings.tsx:109,397): Full access is lucide's ShieldOff.
            let current: RuntimeMode = ComposerPickers.modes[mode] == nil ? .fullAccess : mode
            select.leading = mixed ? nil : IconView(definition: current == .fullAccess ? ComposerPickers.fullAccessIcon(dark: self.effectiveAppearance.isDark)
                                                     : ComposerPickers.modes[current]!.icon.definition, size: 14, color: Themed.color(\.mutedForeground))
        }

        let (workspace, _) = serverSelect("new-threads", "Where new threads start. Projects and their t3.json can override it.",
                                          key: "defaultThreadEnvMode", options: [("local", "Current checkout"), ("worktree", "New worktree")],
                                          width: nil, reset: nil, label: "Default workspace",
                                          current: { $0["defaultThreadEnvMode"].stringValue ?? "local" })
        workspace.title = "Workspace"
        resetToNull(workspace, key: "defaultThreadEnvMode", label: "default workspace")

        let (submodules, _) = serverSelect("worktree-submodules", "How new worktrees populate git submodules. Projects and their t3.json can override it.",
                                           key: "worktreeSubmodules", options: [("recursive", "Recursive"), ("top-level", "Top level only"), ("none", "Skip")],
                                           width: nil, reset: nil, label: "Worktree submodules",
                                           current: { $0["worktreeSubmodules"].stringValue ?? "recursive" })
        resetToNull(submodules, key: "worktreeSubmodules", label: "worktree submodules")
        // ProjectDefaultsSettings.tsx: the same rows describe the project's own value at a project scope.
        projectScopeDetails([(permissions, "Permissions for new threads in this project.", "Default permissions for new threads. Projects can override them."),
                             (workspace, "Where new threads in this project start.", "Where new threads start. Projects and their t3.json can override it."),
                             (submodules, "How new worktrees in this project populate git submodules.",
                              "How new worktrees populate git submodules. Projects and their t3.json can override it.")])
        return section("project-defaults", "New threads", [modelRow, fallbackRow, permissions, workspace, submodules])
    }

    /// Each connected target's default, or for an automatic one the first ready provider's default model.
    private func effectiveDefaultsDiffer() -> Bool {
        let picks = context.scope.connected.map { env -> String? in
            let stored = env.settings?["defaultModelSelection"] ?? .null
            if let id = stored["instanceId"]?.stringValue, let model = stored["model"]?.stringValue { return id + "/" + model }
            let catalog = ProviderCatalog(context.configs[env.id]?.providers ?? [], settings: env.settings, projectId: nil)
            return catalog.entries.first(where: \.isSelectable).flatMap { e in (e.defaultModel ?? e.models.first?.slug).map { e.id.rawValue + "/" + $0 } }
        }
        return Set(picks.map { $0 ?? "" }).count > 1
    }

    /// `SidebarNavigationSettings` (6316 settings/SidebarNavigationSettings.tsx:25-100, #45136): "N of 3 on" opens
    /// a checkbox per sidebar link, the reset shows them all. Per device; at a project scope it is read only like other
    /// device rows.
    func navigationEntriesRow() -> SettingsRowView {
        let trigger = ButtonView("", variant: .outline, size: .sm).menuTrigger()
        trigger.trailingIcon = .chevronDown
        trigger.justifiesBetween = true
        trigger.fixedWidth = 176  // `sm:w-44`
        let r = row("navigation-entries",
                    detail: "Choose which links appear in the sidebar. Settings always stays visible. Saved on this device.", control: trigger)
        let slot = ResetSlot(label: "")
        slot.button.setAccessibilityLabel("Show all navigation entries")
        slot.tooltip = "Show all navigation entries"
        r.accessories = [slot]
        slot.action = { [weak self] in self?.context.writeClient?(["hiddenNavigationEntries": .array([])]) }
        trigger.action = { [weak self, weak trigger] in
            guard let self, let trigger else { return }
            let items = NavigationEntries.all.map { entry in
                var item = MenuItem.checkbox(entry.label, checked: NavigationEntries.isShown(entry.id, self.client)) { [weak self] on in
                    guard let self else { return }
                    self.context.writeClient?(NavigationEntries.toggle(entry.id, shown: on, self.client))
                }
                item.icon = entry.icon
                item.keepsOpen = true
                return item
            }
            MenuPopupView.show(items, from: trigger, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
        }
        binder.add(read: { [weak self] () -> [String] in self.map { NavigationEntries.hidden($0.client) } ?? [] },
                   update: { [weak self, weak trigger, weak slot, weak r] hidden in
            guard let self else { return }
            let summary = NavigationEntries.summary(self.client)
            trigger?.title = summary
            trigger?.setAccessibilityLabel("Navigation entries: \(summary)")
            slot?.isShown = !hidden.isEmpty
            r?.needsLayout = true
        })
        return r
    }

    /// File-backed keys reset to null (inherit), not to a value. At a project scope the row's own reset clears the override.
    func resetToNull(_ r: SettingsRowView, key: String, label: String) {
        guard let slot = r.accessories.last as? ResetSlot else { return }
        slot.button.setAccessibilityLabel("Reset \(label) to default")
        slot.action = { [weak self] in
            guard let self else { return }
            if self.context.scope.isProjectScope { self.context.clearServer?([key], nil) } else { self.context.patchServer([key: .null]) }
        }
        binder.add { [weak self] in
            guard let self, !self.context.scope.isProjectScope else { return }
            slot.isShown = self.server[key] != .null && self.context.scope.inertReason == nil
        }
    }

    // MARK: Organization (SettingsPanels.tsx:2265-2482)

    private func organizationSection() -> SettingsSectionView {
        let grouping = clientSwitch("project-grouping", "Combine matching repositories across environments.", key: "sidebarProjectGroupingMode",
                                    reset: "project grouping", read: { $0.string("sidebarProjectGroupingMode") != "separate" },
                                    write: { on in
                                        // `projectGroupingModeFromToggle` with the remembered mode.
                                        let last = UserDefaults.standard.string(forKey: "settings.lastEnabledProjectGroupingMode") == "repository_path"
                                            ? "repository_path" : "repository"
                                        if !on {
                                            let current = ClientSettingsStore.shared.current.string("sidebarProjectGroupingMode")
                                            if current != "separate" { UserDefaults.standard.set(current, forKey: "settings.lastEnabledProjectGroupingMode") }
                                        }
                                        return ["sidebarProjectGroupingMode": .string(on ? last : "separate")]
                                    })
        let order = clientSelect("project-order", "Order of projects in the sidebar project picker and command palette.", key: "sidebarProjectSortOrder",
                                 options: [("updated_at", "Last user message"), ("created_at", "Created at"), ("manual", "Manual")], width: 176,
                                 reset: "project order")
        let options = snoozeOptionsRow()
        let resume = serverSwitch("auto-resume-limited-threads",
                                  "Automatically resume threads when their usage limits reset. You can cancel auto-resume in each thread.",
                                  key: "autoResumeLimitedThreads", reset: nil)
        let snooze = serverSwitch("snooze-limited-threads",
                                  "Snooze threads until their usage limits reset. Enable auto-resume to continue the agent after the reset.",
                                  key: "snoozeLimitedThreads", reset: nil)
        // SettingsPanels.tsx:973-1020, before the auto-settle rows.
        let compact = idleCompactionRow()
        let merged = serverSwitch("auto-settle-merged-threads",
                                  "Settle a thread when its pull request merges. Closed pull requests still settle automatically.",
                                  key: "sidebarAutoSettleOnMerge", reset: "auto-settle on merge")
        let inactive = serverSwitch("auto-settle-inactive-threads", "Sidebar threads with no activity for this long settle automatically.",
                                    key: "sidebarAutoSettleAfterDays", reset: "auto-settle",
                                    read: { $0["sidebarAutoSettleAfterDays"] != .null },
                                    write: { on in ["sidebarAutoSettleAfterDays": on ? .number(7) : .null] })
        let keep = serverSwitch("auto-settle-keep-pull-requests", "Inactivity does not settle threads with a pull request. Merge and close still do.",
                                key: "sidebarAutoSettleKeepPullRequests", reset: "keep threads with pull requests", label: "Keep threads with a PR")
        // 3669 keeps this row out of settings search (SettingsPanels.tsx:1104-1105), so the title is set here.
        keep.title = "Keep threads with a PR"
        binder.add { [weak self, weak keep] in
            keep?.isHidden = self?.context.scope.allSupport("threadAutoSettlementScope") != true || self?.server["sidebarAutoSettleAfterDays"] == .null
        }
        let days = InputView(placeholder: "", text: "", size: .sm)
        days.frame.size = NSSize(width: 96, height: 28)
        days.setAccessibilityLabel("Days of inactivity before auto-settle")
        let daysRow = row(nil, title: SettingsSearch.title("days-before-auto-settle"), detail: "Any new activity un-settles a thread automatically.", control: days)
        _ = bindServerRow(daysRow, keys: ["sidebarAutoSettleAfterDays"], reset: nil)
        // `AutoSettleDaysInput`: commits whole numbers 1 to 90 as typed, snaps back on blur.
        days.onChange = { [weak self, weak days] text in
            guard let self, days?.state.focused == true, let n = Int(text.trimmingCharacters(in: .whitespaces)), (1...90).contains(n),
                  self.server["sidebarAutoSettleAfterDays"].intValue != n else { return }
            self.context.patchServer(["sidebarAutoSettleAfterDays": .number(Double(n))])
        }
        days.onCommit = { [weak self, weak days] _ in
            guard let self else { return }
            days?.text = self.server["sidebarAutoSettleAfterDays"].intValue.map(String.init) ?? ""
        }
        autoSettleRows = [merged, inactive]
        self.daysRow = daysRow
        binder.add { [weak self, weak days, weak daysRow, weak merged, weak inactive] in
            guard let self else { return }
            let supported = self.context.scope.allSupport("threadAutoSettlement")
            merged?.isHidden = !supported
            inactive?.isHidden = !supported
            daysRow?.isHidden = !supported || self.server["sidebarAutoSettleAfterDays"] == .null
            if let days, !days.state.focused { days.text = self.server["sidebarAutoSettleAfterDays"].intValue.map(String.init) ?? "" }
        }
        let s = section("organization", "Organization", [navigationEntriesRow(), grouping, order, options, resume, snooze, compact, merged, inactive, daysRow, keep])
        binder.add { [weak s] in
            guard let s else { return }
            // Hidden rows leave the card, like T3's conditional rendering.
            s.group.rows = s.group.rows
        }
        return s
    }

    func addWorkingShelfRow() {
        guard let organization = anchors["organization"] as? SettingsSectionView else { return }
        let detail = "Fold working and monitoring threads into a Working section. They return to the top of the inbox when they need you."
        let working = clientSwitch("working-shelf", ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? detail
            : detail + " The boring sidebar in Labs has no Working section.", key: "sidebarWorkingShelfEnabled", title: "Working section")
        organization.group.rows.insert(working, at: min(2, organization.group.rows.count))
    }

    private func snoozeOptionsRow() -> SettingsRowView {
        let editor = SnoozePresetsEditor()
        let r = row("snooze-options", title: "Snooze options",
            detail: "Choices in every snooze menu, listed soonest first. Weekdays mean the next one after today.")
        r.footer = editor
        // Reset shows only when the options differ, not their order, and writes them soonest first (T3 3824 #26427).
        _ = bindServerRow(r, keys: ["snoozePresets"], reset: "snooze options", isDefault: { [weak self] in
            SnoozePresets.same(SnoozePresetSetting.decode(self?.server["snoozePresets"]), SnoozePresetSetting.defaults)
        }, resetPatch: {
            let defaults = SnoozePresetSetting.defaults
            return ["snoozePresets": .array(SnoozePresets.soonestFirst(defaults, now: Date()).map { defaults[$0].json })]
        })
        editor.onChange = { [weak self] values in
            guard let self, self.context.scope.allStore("snoozePresets"), self.context.scope.canWrite else { return }
            self.context.patchServer(["snoozePresets": .array(values.map(\.json))])
        }
        editor.onHeightChange = { [weak self] in self?.onHeightChange?() }
        binder.add { [weak self, weak editor, weak r] in
            guard let self else { return }
            r?.isHidden = !self.context.scope.allStore("snoozePresets")
            editor?.refresh(SnoozePresetSetting.decode(self.server["snoozePresets"]),
                sourceKey: self.context.scope.targets.map { $0.environmentId + ":" + ($0.projectId ?? "") }.joined(separator: "\n"),
                failureRevision: self.context.serverWriteFailureRevision)
        }
        return r
    }

    // MARK: Behavior (SettingsPanels.tsx:2484-3043)

    private func behaviorSection() -> SettingsSectionView {
        let notificationsDetail = "System alerts when a thread finishes, fails, or needs input or approval. Applies to this device while CandyWrapper is open."
        let modes = ThreadNotificationMode.allCases
        let notifications = clientSelect("thread-notifications", notificationsDetail, key: "notificationMode",
                                         options: modes.map { ($0.rawValue, $0.label) }, width: 224)
        // NotificationSettings.tsx:31-66: a mode with system alerts asks for permission before it is saved, and a
        // refusal keeps the old mode with T3's message in place of the description.
        if let select = notifications.control as? SelectView {
            select.onChange = { [weak self, weak select, weak notifications] i in
                guard let self else { return }
                guard let choose = self.context.chooseNotificationMode else {
                    self.context.writeClient?(["notificationMode": .string(modes[i].rawValue)])
                    return
                }
                notifications?.detail = notificationsDetail
                select?.isEnabled = false
                Task { @MainActor in
                    let message = await choose(modes[i])
                    select?.isEnabled = true
                    notifications?.detail = message ?? notificationsDetail
                    // A refused mode leaves the select on the stored one.
                    select?.selectedIndex = modes.firstIndex { $0.rawValue == self.client.string("notificationMode") }
                    notifications?.needsLayout = true
                }
            }
        }
        let inApp = clientSwitch("in-app-notifications",
                                 "Show a toast when another thread finishes, fails, or needs input or approval while this app has focus.",
                                 key: "inAppNotificationsEnabled")
        let time = clientSelect("time-format", "System default follows your browser or OS clock preference.", key: "timestampFormat",
                                options: [("locale", "System default"), ("12-hour", "12-hour"), ("24-hour", "24-hour")], width: 160,
                                reset: "time format", label: "Timestamp format")
        // 4928's Language row (SettingsPanels.tsx:1118-1157) offers ten locales. Translation is not ported, so the row
        // says so instead of a one-item choice.
        let language = row("language", detail: "Other languages are not available yet in CandyWrapper.")
        let (streaming, _) = serverSelect("response-streaming", nil, key: "responseStreamingMode",
                                          options: [("turn", "Wait for the full response"), ("paragraph", "Show finished paragraphs")], width: 224,
                                          reset: "response streaming")
        binder.add { [weak self, weak streaming] in
            guard let self else { return }
            streaming?.detail = self.context.scope.isMixed(["responseStreamingMode"]) ? "The selected targets use different streaming modes."
                : self.server.string("responseStreamingMode") == "turn" ? "Text appears once the agent finishes its turn."
                : "Each paragraph or code block appears as soon as it is complete."
        }
        let whitespace = clientSwitch("hide-whitespace-changes", "Set whether the diff panel ignores whitespace-only edits by default.",
                                      key: "diffIgnoreWhitespace", reset: "diff whitespace changes", label: "Hide whitespace changes by default")
        let fileState = clientSelect("default-diff-file-state", "Start with files expanded or collapsed when opening diffs or a pull request's Code tab.",
                                     key: "diffFilesCollapsed", options: [("expanded", "Expanded"), ("collapsed", "Collapsed")], width: 160,
                                     reset: "default diff file state")
        rebindBoolSelect(fileState, key: "diffFilesCollapsed", trueValue: "collapsed", options: ["expanded", "collapsed"])
        let layout = clientSelect("diff-layout", "Show diffs stacked or side by side. The toggle in the diff toolbar changes this too.", key: "diffLayout",
                                  options: [("stacked", "Stacked"), ("split", "Split")], width: 160, reset: "diff layout")
        // 6316 SettingsPanels.tsx:1886-1906: the row also names active subagents.
        let proactive = clientSwitch("proactive-panels", "Open active subagents and linked pull requests first. Otherwise, open Changes for edits to at least 3 files or 50 lines.",
                                     key: "proactivePanelsEnabled", reset: "proactive panels",
                                     label: "Open subagents, pull requests, and changes panels proactively")
        let skills = clientSwitch("skills-in-slash-menu", "Also include skills in the / command menu. Skills always appear when you type $.",
                                  key: "showSkillsInSlashMenu", reset: "skills in slash menu")
        let rich = clientSwitch("composer-rich-text", "Show formatted Markdown as you type.", key: "composerRichTextEnabled", reset: "rich text composer")
        let send = clientSelect("send-shortcut", "Choose when Enter sends a prompt or inserts a new line", key: "sendShortcut",
                                options: [("enter", "Enter"), ("mod-enter-multiline", "⌘ + Enter for multiline prompts"), ("mod-enter", "⌘ + Enter always")],
                                width: nil, reset: "send shortcut", hideIndicator: false)
        let followUp = clientSelect("follow-up-behavior", nil, key: "followUpBehavior", options: [("queue", "Queue"), ("steer", "Steer")], width: nil,
                                    reset: "follow-up behavior", hideIndicator: false)
        binder.add { [weak self, weak followUp] in
            guard let self else { return }
            let shortcut = self.client.string("sendShortcut")
            followUp?.detail = "Queue follow-ups while the agent runs or steer the current run. " + (shortcut == "mod-enter-multiline"
                ? "Press ⌘ + Enter for single-line prompts or ⌘ + Shift + Enter for multiline prompts to do the opposite for one message."
                : "Press ⌘\(shortcut == "mod-enter" ? " + Shift" : "") + Enter to do the opposite for one message.")
        }
        // 5258 SettingsPanels.tsx:1416-1470 (#39515): the Chat page's "Subagents and side chats" section.
        let sideThread = clientSelect("side-thread-open-target", nil, key: "sideThreadOpenTarget",
                                      options: [("panel", "Side panel"), ("main", "Main view")], width: nil,
                                      reset: "where subagents and side chats open", hideIndicator: false)
        binder.add { [weak self, weak sideThread] in
            guard let self else { return }
            sideThread?.detail = "Where a click opens a subagent, a side chat, or a thread on a linked environment. ⌘-click or middle-click opens it in the "
                + (self.client.string("sideThreadOpenTarget") == "main" ? "side panel" : "main view") + " instead."
        }
        let updates = serverSwitch("provider-update-checks", DesignGeometry.usesClassic(self)
            ? "Check installed provider CLIs for newer available versions."
            : "Check installed provider CLIs for newer available versions and fetch model catalog updates. When off, new models may not appear.",
                                   key: "enableProviderUpdateChecks", reset: "provider update checks", label: "Check provider versions")
        let continueRow = serverSwitch("continue-threads-after-server-update",
                                       "Automatically resume interrupted threads after an update, crash, or machine restart on the selected environments.",
                                       key: "continueThreadsAfterServerUpdate", reset: "continue threads after restarts")
        binder.add { [weak self, weak continueRow] in
            guard let self, let continueRow else { return }
            let supported = self.context.scope.allSupport("threadRestartContinuation")
            continueRow.status = supported ? nil : "All selected connected environments must support restart continuation."
            (continueRow.control as? SwitchView)?.isEnabled = supported
            if !supported { (continueRow.accessories.last as? ResetSlot)?.isShown = false }
        }
        // CandyWrapper's own: the menu bar item (Capy's "Show in menu bar", general-D4mfTeHV.js in its renderer).
        let menuBar = clientSwitch("menu-bar", "Keep the CandyWrapper icon and recent threads in the menu bar.", key: "menuBarItemEnabled",
                                   reset: "menu bar icon", title: "Show in menu bar")
        let haptics = clientSwitch("trackpad-haptics", "Needs a Force Touch trackpad and follows Force Click and haptic feedback in System Settings.",
                                   key: "trackpadHaptics", reset: "trackpad haptics", title: "Trackpad haptics")
        let railTicks = clientSelect("message-rail-haptic", "A tap on every message rail line you pass. Light is faintest, Standard firmer, Strong firmest.",
                                     key: "messageRailHaptic", options: [("off", "Off"), ("light", "Light"), ("medium", "Standard"), ("strong", "Strong")],
                                     width: 160, reset: "message rail ticks", hideIndicator: false, label: "Message rail ticks")
        let tooltips = clientSelect("tooltips", "Delayed waits about a second before a tooltip opens. Off keeps them closed; VoiceOver still reads them.",
                                    key: "tooltips", options: [("on", "On"), ("delayed", "Delayed"), ("off", "Off")],
                                    width: 160, reset: "tooltips", hideIndicator: false, label: "Tooltips")
        // `ToolCallVisibilityRow` (SettingsPanels.tsx:1417-1462 at 4928, #30000, #33131): the Chat page's Activity group.
        let toolCalls = clientSelect("tool-call-visibility",
                                     "Hide the commands, edits, and searches agents run. Hide successful keeps failures. Zen shows only final answers. Approvals, questions, and errors always show.",
                                     key: "toolCallVisibility",
                                     options: [("showAll", "Show all"), ("hideSuccessful", "Hide successful"), ("hideAll", "Hide all"), ("zen", "Zen")],
                                     width: 160, reset: "tool calls in chat", hideIndicator: false, label: "Tool calls in chat")
        // `ScreenReaderWindowTitleRow` (SettingsPanels.tsx:1527-1561 at 4928, #34697).
        let windowTitle = clientSwitch("screen-reader-window-title",
                                       "Start the window title with the thread's status, like Needs approval, and its name, so screen readers read them first when you switch apps. Taskbars, shared screens, and time trackers see it too.",
                                       key: "screenReaderWindowTitle", reset: "screen reader window title", label: "Screen reader window title",
                                       title: "Screen reader window title")
        // 6316 SettingsPanels.tsx:1355-1392 (#52130): after the send shortcut in Chat > Composer.
        let resizeImages = clientSwitch("resize-image-attachments",
                                        "Scale attached images to at most 2000px on the longest edge. Turn off to keep original dimensions up to 10 MB; some providers reject oversized images in long threads. Saved on this device.",
                                        key: "resizeImageAttachments", reset: "image attachment resizing", label: "Resize image attachments")
        // 6316 SettingsPanels.tsx:1154-1185 (#49835): first in General > Display.
        let showUsed = clientSwitch("usage-limits-show-used", "Fill usage limit bars from 0% to 100% used instead of draining the remaining allowance.",
                                    key: "usageLimitsShowUsed", reset: "usage limit bar direction", label: "Show usage consumed")
        // 6316 SettingsPanels.tsx:1516-1545 (#54974): Chat > Opening threads.
        let openAtLast = clientSwitch("open-threads-at-last-user-message",
                                      "Show your last message at the top with the reply below it, instead of jumping to the end.",
                                      key: "openThreadsAtLastUserMessage", reset: "open threads at your last message",
                                      label: "Open threads at your last message")
        // 6316 SettingsPanels.tsx:2550-2577; the server holds the sleep assertion (apps/server/src/background/KeepAwake.ts).
        let keepAwake = serverSwitch("keep-awake-while-agents-work",
                                     "Stop the computer from going to sleep while agents are working, and let it sleep once they finish. Closing a laptop lid still puts it to sleep.",
                                     key: "keepAwakeWhileAgentsWork", reset: "keep awake while agents work", label: "Keep awake while agents work")
        return section("behavior", "Behavior", [notifications, inApp, showUsed, language, time, streaming, whitespace, fileState, layout, proactive, skills, rich, resizeImages]
                       + [send, followUp, sideThread, openAtLast, toolCalls, windowTitle, updates, continueRow, backgroundActivityRow(), keepAwake, menuBar, haptics, railTicks, tooltips])
    }

    /// A select over a boolean client key.
    private func rebindBoolSelect(_ r: SettingsRowView, key: String, trueValue: String, options: [String]) {
        guard let select = r.control as? SelectView else { return }
        select.onChange = { [weak self] i in self?.context.writeClient?([key: .bool(options[i] == trueValue)]) }
        binder.add { [weak self, weak select] in
            guard let self else { return }
            select?.selectedIndex = options.firstIndex(of: self.client.bool(key) ? trueValue : options.first { $0 != trueValue }!)
        }
    }

    /// Background activity (SettingsPanels.tsx:2950-3041): the profile select, a gear for Advanced, and the dialog.
    private func backgroundActivityRow() -> SettingsRowView {
        let labels = ["balanced": "Balanced", "performance": "Performance", "battery-saver": "Battery saver", "advanced": "Advanced"]
        let descriptions = ["balanced": "Pauses probes for idle clients, locked hosts, or low power mode.",
                            "performance": "Allows scoped background probes while any subscribed client remains connected.",
                            "battery-saver": "Also pauses background probes when the host or client is on battery."]
        let values = ["balanced", "performance", "battery-saver", "advanced"]
        let select = settingsSelect(values.map { labels[$0]! }, width: 160)
        select.setAccessibilityLabel("Background activity profile")
        let gear = ButtonView(nil, icon: .settings, variant: .outline, size: .iconSm)
        gear.setAccessibilityLabel("Configure advanced background activity")
        _ = TooltipController.attach(to: gear, text: "Configure background activity")
        let group = SettingsControlGroup([select, gear])
        let r = row("background-activity", detail: "", control: group)
        let info = ButtonView(nil, icon: .info, variant: .ghostMuted, size: .iconMicro)
        info.iconSize = 14
        let policy = "This shared policy gates background work such as Git refreshes and provider health probes after their individual intervals elapse."
        info.setAccessibilityLabel("Background policy details")
        _ = TooltipController.attach(to: info, text: policy, delay: 0.2)
        _ = bindServerRow(r, keys: ["backgroundActivity"], reset: "background activity",
                          isDefault: { [weak self] in !(self.map { BackgroundActivity.isChanged($0.server) } ?? false) },
                          resetPatch: { ["backgroundActivity": BackgroundActivity.defaultSettings] }, extra: [info])
        select.onChange = { [weak self] i in
            guard let self else { return }
            let value = values[i]
            if value == "advanced" {
                if self.context.scope.isEnvironmentScope { self.openBackgroundActivityDialog() }
                self.binder.refresh()
                return
            }
            self.context.patchServer(["backgroundActivity": BackgroundActivity.profileSettings(value)])
        }
        gear.action = { [weak self] in self?.openBackgroundActivityDialog() }
        binder.add { [weak self, weak select, weak gear, weak r, weak group] in
            guard let self, let select else { return }
            let option = BackgroundActivity.profileOption(self.server)
            let mixed = self.context.scope.isMixed(["backgroundActivity"])
            select.placeholder = "Mixed"
            select.selectedIndex = mixed ? nil : values.firstIndex(of: option)
            select.options = values.map { $0 == "advanced" && !self.context.scope.isEnvironmentScope ? "Advanced (one environment)" : labels[$0]! }
            select.disabledOptions = self.context.scope.isEnvironmentScope ? [] : [3]
            if !mixed, let i = select.selectedIndex { select.options[i] = labels[values[i]]! }
            gear?.isHidden = !(option == "advanced" && self.context.scope.isEnvironmentScope)
            group?.invalidateIntrinsicContentSize()
            let resolved = BackgroundActivity.resolveServer(self.server)
            r?.detail = option == "advanced" ? "Uses custom intervals. Shared policy: \(labels[resolved.profile]!)." : descriptions[resolved.profile]
        }
        return r
    }

    private func openBackgroundActivityDialog() {
        let dialog = BackgroundActivityDialog.make(context: context)
        _ = context.presentDialog?(dialog)
    }

    // MARK: Projects & threads, Confirmations

    private func projectsSection() -> SettingsSectionView {
        let origin = serverSwitch("start-from-origin", "Uses the latest commit of the base branch’s tracked remote branch, even if its name differs. Otherwise uses the same-named branch on origin. Uses your local branch if that remote branch is missing.",
                                  key: "newWorktreesStartFromOrigin", reset: "new worktrees start from remote",
                                  label: "Start new worktrees from remote by default")
        let input = InputView(placeholder: "~/", text: "", size: .sm)
        input.frame.size = NSSize(width: 288, height: 28)
        input.setAccessibilityLabel("Add project base directory")
        let base = row("add-project-starts-in", detail: "Leave empty to use \"~/\" when the Add Project browser opens.", control: input)
        _ = bindServerRow(base, keys: ["addProjectBaseDirectory"], reset: "add project base directory")
        // `DraftInput`: commits on Return or blur.
        input.onCommit = { [weak self] text in
            guard let self, !self.context.scope.isMixed(["addProjectBaseDirectory"]) || !text.isEmpty else { return }
            let next = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if next != self.server.string("addProjectBaseDirectory") { self.context.patchServer(["addProjectBaseDirectory": .string(next)]) }
        }
        binder.add { [weak self, weak input] in
            guard let self, let input, !input.state.focused else { return }
            let mixed = self.context.scope.isMixed(["addProjectBaseDirectory"])
            input.text = mixed ? "" : self.server.string("addProjectBaseDirectory")
            input.placeholder = mixed ? "Mixed" : "~/"
        }
        // 6316 SettingsPanels.tsx:2119-2140, under Add project starts in.
        let ghq = serverSwitch("ghq-clone-layout", "Clones go to github.com/owner/repo under the folder above, like ghq.",
                               key: "ghqCloneLayout", reset: "clone into host folders", label: "Clone into host folders")
        return section("projects-and-threads", "Projects & threads", [origin, base, ghq])
    }

    private func confirmationsSection() -> SettingsSectionView {
        let unpin = clientSwitch("unpin-confirmation", "Ask before unpinning a thread from the pinned section.", key: "confirmThreadUnpin",
                                 reset: "unpin confirmation", label: "Confirm thread unpinning")
        let archive = clientSwitch("archive-confirmation", "Require a second click on the inline archive action before a thread is archived.",
                                   key: "confirmThreadArchive", reset: "archive confirmation", label: "Confirm thread archiving")
        let delete = clientSwitch("delete-confirmation", "Ask before deleting a thread and its chat history.", key: "confirmThreadDelete",
                                  reset: "delete confirmation", label: "Confirm thread deletion")
        let terminal = clientSwitch("terminal-close-confirmation", "Ask before closing terminals and stopping their running processes.",
                                    key: "confirmTerminalClose", reset: "terminal close confirmation", label: "Confirm terminal closing")
        // ponytail: the quit shortcut stores its mode; Cmd+Q's hold and double press come with WP7.8 (desktop parts)
        let quit = clientSelect("quit-confirmation", "Hold mode also quits on two quick presses.", key: "confirmQuit",
                                options: [("direct", "Direct"), ("hold", "Hold"), ("double-click", "Double press")], width: 160,
                                reset: "quit shortcut behavior", label: "Quit shortcut behavior")
        return section("confirmations", "Confirmations", [unpin, archive, delete, terminal] + (context.desktopAvailable ? [quit] : []))
    }

    // MARK: Text generation, About, Diagnostics, Legacy

    private func textGenerationSection() -> SettingsSectionView {
        let picker = SettingsModelPickerControl(context: context, key: "textGenerationModelSelection")
        let r = row("text-generation-model",
                    detail: "Used for thread titles and other generated text on connected devices with this provider. Source control can override it.",
                    control: picker)
        _ = bindServerRow(r, keys: ["textGenerationModelSelection"], reset: "text generation model")
        binder.add { [weak picker] in picker?.refresh() }
        return section("text-generation", "Text generation", [r, promptSuggestionsRow(), threadTitleInstructionsRow(), titleRewriteModelRow()])
    }

    static let promptSuggestionsDetail = "Show a predicted next message in the empty composer after a turn, for providers that support it. Tab uses it on web and desktop, Space on mobile. Each is an extra cached request on your plan. Open threads may need a restart to pick up a change."

    /// `PromptSuggestionsRow` (6316 SettingsPanels.tsx:1916-1955, placed after the text generation model at :2405;
    /// #53066 moved it from Labs, #55495 made it default on). The default is on (`DEFAULT_SERVER_SETTINGS`), so reset
    /// writes true and shows while the value is off or mixed. A server that omits the key reads as off
    /// (`ServerSettingsFullWire`, contracts/settings.ts:1770-1777) and has no such RPC, so the row waits for the key.
    private func promptSuggestionsRow() -> SettingsRowView {
        let key = "promptSuggestionsEnabled"
        let sw = SwitchView(isOn: false)
        sw.setAccessibilityLabel("Suggest next prompt")
        let r = row("prompt-suggestions", detail: Self.promptSuggestionsDetail, control: sw)
        _ = bindServerRow(r, keys: [key], reset: "suggest next prompt",
                          isDefault: { [weak self] in self.map { !$0.context.scope.isMixed([key]) && $0.server.bool(key) } ?? true },
                          resetPatch: { [key: .bool(true)] })
        sw.onChange = { [weak self, weak sw] on in
            self?.context.patchServer([key: .bool(sw?.isMixed == true ? true : on)])
        }
        binder.add { [weak self, weak sw, weak r] in
            guard let self, let sw else { return }
            r?.isHidden = !self.context.scope.allStore(key)
            let mixed = self.context.scope.isMixed([key])
            sw.isMixed = mixed
            sw.isOn = mixed ? false : self.server.bool(key)
        }
        return r
    }

    /// CandyWrapper's Rewrite title model, kept on this device (client setting `titleRewriteModel`). Unset, it shows the
    /// default by name; a choice the server no longer offers says it fell back.
    private func titleRewriteModelRow() -> SettingsRowView {
        let key = DeeperRename.settingKey
        let picker = SettingsModelPickerControl(context: context, key: key, clientDefault: true)
        let r = row("title-rewrite-model", detail: "The model that reads the thread and writes its title.", control: picker)
        let slot = ResetSlot(label: "title rewrite model")
        r.accessories = [slot]
        let keys = [key, DeeperRename.optionsKey]
        slot.action = { [weak self] in self?.context.writeClient?(Dictionary(uniqueKeysWithValues: keys.map { ($0, ClientSettings.fields[$0]!.defaultValue) })) }
        binder.add { [weak self, weak picker, weak r] in
            guard let self, let picker else { return }
            picker.refresh()
            slot.isShown = !keys.allSatisfy(self.client.isDefault)
            r?.status = picker.fallbackNote
        }
        return r
    }

    /// ThreadTitleInstructionsSettings.tsx (51273020db): a 4-row textarea that saves on blur when edited.
    private func threadTitleInstructionsRow() -> SettingsRowView {
        let key = "threadTitleInstructions"
        let placeholder = "Keep titles to a few words. Lead with the main subject."
        let field = TextareaView(placeholder: placeholder, size: .default)
        field.setAccessibilityLabel("Thread title instructions")
        let r = row(nil, title: "Thread title instructions", detail: "Appended to the prompt for new and regenerated thread titles.")
        anchors["thread-title-instructions"] = r
        r.footer = TextareaFooter(field)
        _ = bindServerRow(r, keys: [key], reset: "thread title instructions",
                          isDefault: { [weak self] in self.map { !$0.context.scope.isMixed([key]) && $0.server.string(key).isEmpty } ?? true },
                          resetPatch: { [key: .string("")] })
        var edited = false
        field.onChange = { [weak self] _ in edited = true; self?.onHeightChange?() }
        onBlur(field) { [weak self] text in
            guard let self else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if edited, self.context.scope.isMixed([key]) || value != self.server.string(key) {
                self.context.patchServer([key: .string(value)])
            }
            edited = false
        }
        binder.add { [weak self, weak r] in
            // Servers before Nightly 3553 can't store title instructions (51273020db).
            r?.isHidden = self?.context.scope.allStore(key) != true
        }
        binder.add { [weak self, weak field] in
            guard let self, let field, !field.state.focused else { return }
            let mixed = self.context.scope.isMixed([key])
            field.text = mixed ? "" : self.server.string(key)
            field.placeholder = mixed ? "Mixed. Enter instructions to apply to all selected targets." : placeholder
        }
        return r
    }

    private func aboutSection() -> SettingsSectionView {
        // AboutVersionSection (SettingsPanels.tsx:280-496).
        let check = ButtonView("Check for Updates", variant: .outline, size: .sm)
        let checkTip = TooltipController.attach(to: check, text: "")
        check.action = { [weak self] in self?.context.updateButton?() }
        let version = VersionTitleView()
        version.copies = true
        let versionRow = row("app-version", title: "Version", detail: "Current version of the application.", control: check)
        versionRow.accessories = [version]
        binder.add { [weak self, weak check, weak versionRow] in
            guard let self, let check, let versionRow else { return }
            version.version = self.context.appVersion
            let update = self.context.update
            let look = DesktopUpdateLogic.settingsButton(update, sentenceCase: ThemeRuntime.isDither(dark: check.effectiveAppearance.isDark))
            if check.title != look.label { check.title = look.label; versionRow.needsLayout = true }
            check.isEnabled = !look.disabled && !self.context.updateActionPending
            checkTip.text = update.map(DesktopUpdateLogic.buttonTooltip) ?? ""
            if versionRow.detail != look.description { versionRow.detail = look.description }
        }
        let runtimeButton = ButtonView("Check for Updates", variant: .outline, size: .sm)
        let runtimeTip = TooltipController.attach(to: runtimeButton, text: "")
        let runtimeVersion = VersionTitleView()
        let runtimeRow = row(nil, title: "Server runtime", detail: "", control: runtimeButton)
        runtimeRow.accessories = [runtimeVersion]
        runtimeButton.action = { [weak self] in self?.context.runtimeUpdateButton?() }
        binder.add { [weak self, weak runtimeRow, weak runtimeButton] in
            guard let self, let runtimeRow, let runtimeButton else { return }
            let state = context.runtimeUpdate
            runtimeRow.isHidden = state == nil
            runtimeVersion.version = state?.currentVersion ?? ""
            let look = DesktopUpdateLogic.settingsButton(state, sentenceCase: ThemeRuntime.isDither(dark: runtimeButton.effectiveAppearance.isDark))
            runtimeButton.title = look.label
            runtimeButton.isEnabled = !look.disabled
            let tooltip = state.map(DesktopUpdateLogic.buttonTooltip) ?? ""
            if runtimeTip.text != tooltip { runtimeTip.hide(); runtimeTip.text = tooltip }
            runtimeRow.detail = state.map(DesktopUpdateLogic.buttonTooltip) ?? ""
            runtimeRow.needsLayout = true
        }
        let track = settingsSelect(["Stable", "Nightly"], width: 160)
        track.setAccessibilityLabel("Update track")
        track.onChange = { [weak self] index in
            let channel: DesktopUpdateState.Channel = index == 0 ? .latest : .nightly
            guard let self, channel != self.context.update?.channel else { return }
            self.context.setUpdateTrack?(channel)
        }
        binder.add { [weak self, weak track] in
            guard let self, let track else { return }
            // `updateState?.channel ?? "latest"` (:286).
            let index = (self.context.update?.channel ?? .latest) == .nightly ? 1 : 0
            if track.selectedIndex != index { track.selectedIndex = index }
            track.isEnabled = !self.context.changingUpdateTrack
        }
        let trackRow = row("update-track", title: "Update track", detail: "Use stable releases or nightly builds. Switch back anytime.", control: track)
        binder.add { [weak self, weak trackRow] in
            guard let self, let trackRow else { return }
            let selected = (self.context.update?.channel ?? .latest).rawValue
            if ThemeRuntime.isDither(dark: trackRow.effectiveAppearance.isDark) {
                let n = self.context.trackSwitchAvailable ? self.context.unswitchedMachines : nil
                let line = UpdateTrackSwitchLogic.redesignTrackLine(unswitched: n, selected: selected)
                if trackRow.detail != line { trackRow.detail = line }
                if let n, n > 0 {
                    let review: @MainActor () -> Void = { [weak self] in self?.context.reviewTrackSwitch?() }
                    trackRow.detailLink = (title: "Review", action: review)
                } else { trackRow.detailLink = nil }
                return
            }
            guard self.context.trackSwitchAvailable else {
                trackRow.detailLink = nil
                trackRow.detail = "Use stable releases or nightly builds. Switch back anytime."
                return
            }
            let n = self.context.unswitchedMachines
            let line = UpdateTrackSwitchLogic.trackLine(unswitched: n, selected: selected)
            if trackRow.detail != line { trackRow.detail = line }
            if n > 0 {
                let review: @MainActor () -> Void = { [weak self] in self?.context.reviewTrackSwitch?() }
                trackRow.detailLink = (title: "Review", action: review)
            } else {
                trackRow.detailLink = nil
            }
        }
        let policy = ButtonView("View policy", variant: .outline, size: .sm)
        policy.action = { [weak self] in self?.context.openURL?(URL(string: "https://t3.codes/privacy")!) }
        let privacy = row("privacy-policy", detail: "How T3 handles your data. CandyWrapper sends none and starts its servers with telemetry off.", control: policy)
        let mobile = row("mobile-app", detail: "Connect to your server from your phone or tablet.", control: MobileAppSettingsView())
        // T3's Legal card holds the privacy policy and the licenses (SettingsPanels.tsx:2507-2537 at 4928).
        let lic = ButtonView("View licenses", variant: .outline, size: .sm)
        lic.action = { [weak self] in self?.context.openSection?(.licenses) }
        let licenses = row("open-source-licenses", detail: "Notices for dependencies, assets, and optional tools used by CandyWrapper and the T3 Code server.", control: lic)
        // 6316 adds Welcome page after Mobile app, only with a primary environment (SettingsPanels.tsx:2650-2666).
        var rows = [versionRow, runtimeRow, trackRow, mobile]
        if let openWelcome = context.openWelcome {
            let open = ButtonView("Open", variant: .outline, size: .sm)
            open.action = { openWelcome(nil) }
            rows.append(row("welcome-page", detail: "See your agents, import projects, and set up your phone.", control: open))
        }
        return section("about", "About", rows + [privacy, licenses])
    }

    private func diagnosticsSection() -> SettingsSectionView {
        let diag = ButtonView("View diagnostics", variant: .outline, size: .sm)
        diag.action = { [weak self] in self?.context.openSection?(.diagnostics) }
        let diagnostics = row("diagnostics", detail: "", control: diag)
        binder.add { [weak self, weak diagnostics] in
            guard let self else { return }
            diagnostics?.detail = self.context.scope.isEnvironmentScope ? "Inspect processes, resource use, and logs on this environment."
                : "Inspect processes, resource use, and logs on one environment at a time."
        }
        // CandyWrapper's own: reply images kept on this Mac (`MediaDiskCache`); T3 leaves them to the browser cache.
        let clear = ButtonView("Clear image cache", variant: .outline, size: .sm)
        let images = row("image-cache", title: "Image cache", detail: "Pictures from replies, kept so they show without downloading again.", control: clear)
        let describe: @MainActor (Int64?) -> Void = { [weak images] bytes in
            // ByteCountFormatter spells zero out as "Zero KB".
            let size = bytes.map { $0 == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            images?.detail = "Pictures from replies, kept so they show without downloading again." + (size.map { " Using \($0)." } ?? "")
        }
        clear.action = { [weak clear] in
            clear?.isEnabled = false
            Task { @MainActor in
                await MarkdownImages.clearDiskCache()
                describe(0)
                clear?.isEnabled = true
            }
        }
        if let cache = MediaDiskCache.shared { Task { @MainActor in describe(await cache.totalBytes) } }
        return section(nil, "Diagnostics", [diagnostics, images])
    }

}

/// `AboutVersionTitle`'s version code after the title (`text-2xs font-medium text-muted-foreground`), baseline aligned.
final class VersionTitleView: DSView {
    private let label = LabelView("", font: DSFont.mono(11, weight: .medium), color: Themed.color(\.mutedForeground))
    private var tip: TooltipController?
    /// AboutVersionTitle.tsx (#24788): the version is a muted inline button that copies it.
    var copies = false { didSet { tip = copies ? TooltipController.attach(to: self, text: "Copy version") : nil; window?.invalidateCursorRects(for: self) } }
    var version = "" { didSet { label.text = version; setAccessibilityLabel(copies ? "Copy version \(version)" : nil); needsLayout = true } }
    override init(frame frameRect: NSRect) { super.init(frame: frameRect); label.lineHeight = 16; addSubview(label) }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 2, y: 3, width: max(0, superview.map { $0.bounds.width - frame.minX } ?? 200), height: 16)
    }
    private var textRect: NSRect { NSRect(x: 2, y: 3, width: ceil(label.textWidth) + 1, height: 16) }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard copies, !isHidden, textRect.contains(convert(point, from: superview)) else { return nil }
        return self
    }
    override func resetCursorRects() { if copies { addCursorRect(textRect, cursor: .pointingHand) } }
    override func mouseUp(with event: NSEvent) {
        guard copies, textRect.contains(convert(event.locationInWindow, from: nil)), !version.isEmpty else { return }
        NSPasteboard.general.clearContents()
        AnchoredCopyToast.show(from: self, success: NSPasteboard.general.setString(version, forType: .string))
    }
}

/// `LegacyFeaturesSection`: a "Legacy features" trigger with a chevron that unfolds a settings card.
final class SettingsFoldedSectionView: DSView, SettingsGroupRow {
    private let header = FoldHeaderButton()
    let group: SettingsGroupView
    var title: String { header.title }
    var onToggle: (() -> Void)?
    var isOpen = false { didSet { header.isOpen = isOpen; group.isHidden = !isOpen; needsLayout = true } }

    init(title: String, rows: [any SettingsGroupRow]) {
        group = SettingsGroupView(rows: rows)
        super.init(frame: .zero)
        header.title = title
        // `CollapsiblePanel` (SettingsPanels.tsx:2127): the card slides open over 200 ms.
        header.action = { [weak self] in
            guard let self else { return }
            CollapseMotion.run(in: self) { self.isOpen.toggle(); self.onToggle?() }
        }
        addSubview(header)
        group.isHidden = true
        addSubview(group)
    }

    func height(forWidth width: CGFloat) -> CGFloat { 32 + (isOpen ? 10 + group.height(forWidth: width) : 0) }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 32)
        if isOpen { group.frame = NSRect(x: 0, y: 42, width: bounds.width, height: group.height(forWidth: bounds.width)) }
    }

    /// `CollapsibleTrigger` (`min-h-8 px-4 gap-2`): the title turns `foreground` on hover; the chevron rotates open.
    final class FoldHeaderButton: ControlView {
        private let label = LabelView("", font: DSFont.ui(14), color: Themed.color(\.foreground, 0.7))
        private let chevron = IconView(name: .chevronRight, size: 16)
        var title = "" { didSet { label.text = title; needsLayout = true } }
        /// `transition-transform duration-200`, `rotate-90` when open (SettingsPanels.tsx:2125).
        var isOpen = false { didSet { chevron.setRotation(isOpen ? 90 : 0, motion: .ease(0.2)); setAccessibilityExpanded(isOpen) } }
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            scalesWhenPressed = false
            transitions = [.color] // the title's `transition-colors` (SettingsPanels.tsx:2122)
            label.lineHeight = 20
            addSubview(label)
            addSubview(chevron)
            chevron.strokeColor = Themed.color(\.mutedForeground)
            setAccessibilityRole(.button)
        }
        override func stateDidChange(from old: State) {
            super.stateDidChange(from: old)
            label.color = Themed.color(\.foreground, state.hoverOrPressed ? 1 : 0.7)
        }
        override func layout() {
            super.layout()
            let w = ceil(label.textWidth) + 1
            label.frame = NSRect(x: 16, y: 6, width: w, height: 20)
            chevron.frame = NSRect(x: 16 + w + 8, y: 8, width: 16, height: 16)
        }
    }
}

/// The model picker trigger of the Model and Text generation rows (`ProviderModelPicker` with
/// `SETTINGS_PICKER_TRIGGER_CLASSNAME`): the composer's trigger look, opening the composer's model picker.
final class SettingsModelPickerControl: DSView {
    let button = ComposerControlView()
    /// `TraitsPicker` leads with `GaugeIcon` in 6316 (TraitsPicker.tsx:571-578).
    private let traits = ComposerControlView(icon: IconView(name: .gauge, size: 16)).menuTrigger()
    private let context: SettingsPageContext
    private let key: String
    /// A key whose value shows while this one is unset, under the title "None" (the fallback model shows the default's).
    private let unsetFrom: String?
    private weak var popup: OpenPopup?
    private var isUnset: Bool { unsetFrom != nil && context.scope.values[key] == .null }
    /// The trigger's title while the targets differ (`triggerLabel`), when the row knows better than the stored values.
    var mixedLabel: String?

    /// A client setting (Rewrite title's model): read from and written to this device, unset meaning the default the
    /// feature runs on, with no inheritance. Its options live in `DeeperRename.optionsKey`.
    private let clientDefault: Bool

    init(context: SettingsPageContext, key: String, unsetFrom: String? = nil, clientDefault: Bool = false) {
        self.context = context
        self.key = key
        self.unsetFrom = unsetFrom
        self.clientDefault = clientDefault
        super.init(frame: .zero)
        button.tintsIcon = false
        // `SETTINGS_PICKER_TRIGGER_CLASSNAME` on both triggers (ProjectDefaultsSettings.tsx:178,206).
        button.settingsTrigger = true
        traits.settingsTrigger = true
        button.action = { [weak self] in self?.open() }
        addSubview(button)
        addSubview(traits)
        traits.action = { [weak self] in self?.openTraits() }
    }

    /// At a project scope the project's provider switches apply (ProjectDefaultsSettings.tsx:66-72, 2994).
    private var catalog: ProviderCatalog {
        let target = context.scope.target
        let settings = target.flatMap { t in context.scope.environments.first { $0.id == t.environmentId }?.settings }
        // Review guides read the checkout, so their picker offers only agents that can (#55470).
        if key == "reviewGuideModelSelection" {
            return ProviderCatalog(context.providers.filter { $0.investigatesCheckout != false }, settings: settings, projectId: target?.projectId)
        }
        guard Self.textKeys.contains(key) else { return ProviderCatalog(context.providers, settings: settings, projectId: target?.projectId) }
        // The text pickers also offer the environment's text generators (useTextGenerationTargets, textGenerators.ts:294-349).
        let env = target?.environmentId ?? context.scope.primaryId
        let envSettings = context.scope.environments.first { $0.id == env }?.settings
        let selected = [key, "textGenerationModelSelection"].compactMap { try? context.scope.values[$0].decode(as: ModelSelection.self) }
        let providers = context.textGenerationProviders(environment: env, settings: envSettings, selected: selected)
        return ProviderCatalog(providers, settings: settings, projectId: target?.projectId)
    }
    static let textKeys: Set<String> = ["textGenerationModelSelection", "sourceControlWriterModelSelection"]

    /// The client mode's stored choice, and whether the server still offers it.
    private var clientChoice: (selection: ModelSelection, offered: Bool)? {
        guard clientDefault, let chosen = DeeperRename.chosen(context.client[key]) else { return nil }
        return (chosen, DeeperRename.isOffered(chosen, context.providers))
    }
    /// The client mode's default: Claude Haiku 5.5 on the first Claude instance offering it, as DeeperRename picks for a
    /// Claude thread.
    private var clientDefaultSelection: (ProviderInstanceEntry, String)? {
        for entry in catalog.entries where entry.isSelectable && entry.driver == "claudeAgent" {
            if entry.models.contains(where: { $0.slug == DeeperRename.claudeModel }) { return (entry, DeeperRename.claudeModel) }
        }
        return nil
    }
    /// Says the stored choice is gone and what runs instead, for the row's status line.
    var fallbackNote: String? {
        guard let choice = clientChoice, !choice.offered else { return nil }
        let now = clientDefaultSelection.map { e, s in e.models.first { $0.slug == s }.map(ModelNames.trigger) ?? s } ?? "the thread's own model"
        return "\(DeeperRename.modelLabel(choice.selection.model)) is no longer offered, so titles use \(now)."
    }

    /// The selection shown: the setting, else the first ready provider's default (`resolveDefaultProviderModelSelection`).
    private var selection: (ProviderInstanceEntry, String)? {
        if clientDefault {
            if let choice = clientChoice, choice.offered, let entry = catalog.entry(choice.selection.instanceId) { return (entry, choice.selection.model) }
            return clientDefaultSelection
        }
        let raw = isUnset ? context.scope.values[unsetFrom!] : context.scope.values[key]
        if let id = raw["instanceId"]?.stringValue, let model = raw["model"]?.stringValue, let entry = catalog.entry(ProviderInstanceId(rawValue: id)) {
            return (entry, model)
        }
        for entry in catalog.entries where entry.isSelectable {
            if let model = entry.defaultModel ?? entry.models.first?.slug { return (entry, model) }
        }
        return nil
    }

    /// Whether the picker offers this agent as a choice now.
    func offers(_ instanceId: String?) -> Bool {
        catalog.entries.contains { $0.isSelectable && $0.id.rawValue == instanceId }
    }
    /// The selection the trigger shows, as the setting stores it.
    var shownSelection: JSONValue? {
        selection.map { entry, model in .object(["instanceId": .string(entry.id.rawValue), "model": .string(model)]) }
    }

    func refresh() {
        if context.scope.connected.isEmpty {
            button.title = "Connect an environment"
            button.icon = nil
        } else if clientDefault, selection == nil {
            button.title = "Same as the thread"
            button.icon = nil
        } else if let mixedLabel {
            button.title = mixedLabel
            button.icon = nil
        } else if !clientDefault, context.scope.isMixed([key]) {
            button.title = "Mixed"
            button.icon = nil
        } else if let (entry, slug) = selection {
            // `getTriggerDisplayModelName` (providerIconUtils.ts:38-44): the short name. A `triggerLabel` such as "None"
            // drops the provider's logo (6316 ProviderModelPicker.tsx:441).
            button.title = isUnset ? "None" : entry.models.first { $0.slug == slug }.map { ModelNames.trigger($0, driver: entry.driver) } ?? slug
            button.icon = isUnset ? nil : ProviderIcon.make(driver: entry.driver, displayName: entry.displayName, size: 16, color: Themed.color(\.contrastMutedForeground))
        } else {
            button.title = "No providers available"
            button.icon = nil
        }
        traits.isHidden = descriptors.isEmpty || context.scope.isMixed([key]) || mixedLabel != nil || context.scope.connected.isEmpty || isUnset
        traits.title = ModelTraits.triggerLabel(descriptors, ultrathink: false, provider: selection?.0.driver)
        // A server save lands after the pick: the open menu moves its checks then.
        traitsMenu?.reload()
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }

    private var descriptors: [ProviderOptionDescriptor] {
        guard let (entry, slug) = selection else { return [] }
        let selections: [ProviderOptionSelection]?
        if clientDefault {
            // The rewrite's own options: what the user saved where this model accepts it, else the lowest effort and fastest speed.
            selections = DeeperRename.options(saved: context.client[DeeperRename.optionsKey], model: entry.model(slug))
        } else {
            let selected = try? context.scope.values[key].decode(as: ModelSelection.self)
            selections = selected?.options.flatMap { try? $0.decode(as: [ProviderOptionSelection].self) }
        }
        return ModelTraits.descriptors(entry.model(slug), selections: selections).map { descriptor in
            var d = descriptor
            d.options.removeAll { d.promptInjectedValues?.contains($0.id) == true }
            return d
        }
    }

    private func openTraits() {
        guard let host = traits.popupHost, selection != nil else { return }
        let menu = PickerMenuView(entries: traitsEntries(), style: .menu, minimumWidth: 158)
        menu.refreshEntries = { [weak self] in self?.traitsEntries() ?? [] }
        traitsMenu = menu
        popup = host.open(PickerPopupView(menu), trigger: traits, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4), motion: .popover)
    }

    /// The menu stays open while reasoning and fast mode change (`closeOnClick={false}`, ProjectDefaultsSettings.tsx
    /// at 6347, #57315); each pick rebuilds the rows from the saved selection.
    private weak var traitsMenu: PickerMenuView?

    private func traitsEntries() -> [PickerMenuEntry] {
        guard let (entry, slug) = selection else { return [] }
        let ds = descriptors
        var rows: [PickerMenuEntry] = []
        for d in ds {
            if !rows.isEmpty { rows.append(.separator) }
            rows.append(.label(d.label))
            let choices: [(String, ProviderOptionValue)] = d.type == .boolean
                ? [("On", .bool(true)), ("Off", .bool(false))]
                : d.options.map { ($0.label, .string($0.id)) }
            for (label, value) in choices {
                var row = PickerMenuEntry.option(label, checked: ModelTraits.currentValue(d) == value) { [weak self] in
                    guard let self else { return }
                    if self.clientDefault {
                        self.context.writeClient?([DeeperRename.optionsKey: (try? JSONValue(encoding: ModelTraits.pick(ds, id: d.id, value: value) ?? [])) ?? .array([])])
                        return
                    }
                    let selection = ModelSelection(instanceId: entry.id, model: slug, options: ModelTraits.pick(ds, id: d.id, value: value).flatMap { try? JSONValue(encoding: $0) })
                    guard let json = try? JSONValue(encoding: selection) else { return }
                    self.context.patchServer([self.key: json])
                }
                row.keepsOpen = true
                rows.append(row)
            }
        }
        return rows
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: button.intrinsicContentSize.width + (traits.isHidden ? 0 : traits.intrinsicContentSize.width + 6), height: 28)
    }
    override func layout() {
        super.layout()
        button.frame = NSRect(x: 0, y: 0, width: button.intrinsicContentSize.width, height: 28)
        traits.frame = NSRect(x: button.frame.maxX + 6, y: 0, width: traits.intrinsicContentSize.width, height: 28)
    }

    private func open() {
        guard let host = button.popupHost, let (entry, slug) = selection else { return }
        let view = ModelPickerView(catalog: catalog, favorites: [], active: entry.id, activeModel: slug)
        view.onSelect = { [weak self] id, model in
            guard let self else { return }
            if let popup = self.popup { self.button.popupHost?.close(popup) }
            if self.clientDefault {
                let value = (try? JSONValue(encoding: ModelSelection(instanceId: id, model: model))) ?? .null
                self.context.writeClient?([self.key: value])
                return
            }
            // `pickModelSelection` (shared/model.ts:542-550): the same pick keeps its options.
            let current = self.context.scope.values[self.key]
            if !self.context.scope.isMixed([self.key]), current["instanceId"]?.stringValue == id.rawValue, current["model"]?.stringValue == model { return }
            let value = (try? JSONValue(encoding: ModelSelection(instanceId: id, model: model))) ?? .null
            self.context.patchServer([self.key: value])
        }
        popup = host.open(PickerPopupView(view), trigger: button, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .end),
                          motion: .popover)
        button.window?.makeFirstResponder(view.search)
    }
}
