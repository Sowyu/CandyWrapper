import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store
import T3Transport

/// Settings views read the server's typed error from a failed request, such as the thread an ACP import left behind.
extension RPCClientError: @retroactive TypedErrorCarrying {}

/// Settings pages: routing, settings search jumps, the scope, and the writes. Client settings go to
/// `ClientSettingsStore`; server settings go to every connected environment in the scope through
/// `server.updateSettings {patch}`, or into each selected project's override entry at a project scope;
/// keybindings through `server.upsertKeybinding` and `server.removeKeybinding` (useScopedSettings.ts,
/// scopedSettings.ts, KeybindingsSettings.tsx:1390-1460); projects through `projects.mutate`.
extension SettingsController {
    func setUpPageContext() {
        guard !pageContextReady else { return }
        pageContextReady = true
        let c = pageContext
        c.writeClient = { patch in ClientSettingsStore.shared.update(patch) }
        c.writeServer = { [weak self] patch in self?.writeServer(patch) }
        c.setAppearanceMode = { mode in AppearanceMode(rawValue: mode)?.apply() }
        c.selectScope = { [weak self] selection in
            guard let self else { return }
            self.scopeSelection = selection
            self.refreshPages()
        }
        c.setEnvironmentPinned = { [weak self] id, pinned in self?.setPinned(id, pinned) }
        c.saveKeybinding = { [weak self] target, replace in self?.saveKeybinding(target, replace: replace) }
        c.removeKeybinding = { [weak self] row in self?.removeKeybinding(row) }
        c.openKeybindingsFile = { [weak self] in self?.openKeybindingsFile() }
        c.openURL = { url in NSWorkspace.shared.open(url) }
        c.toast = { [weak self] title, message, kind in self?.toast(title, message, kind) }
        c.presentDialog = { [weak self] dialog in
            guard let self, let window = self.window, self.modal == nil else { return nil }
            let host = ModalHost.present(dialog, in: window)
            host.onDismiss = { [weak self] in self?.modal = nil }
            dialog.onClose = { [weak host] in host?.close() }
            self.modal = host
            return host
        }
        c.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        c.clearServer = { [weak self] keys, fields in
            guard let self else { return }
            self.run { $0.planClear(keys, fields: fields) }
        }
        c.request = { [weak self] env, method, payload in
            guard let self else { throw CancellationError() }
            return try await self.environments.request(env, method, payload)
        }
        c.subscribe = { [weak self] env, method, payload, receive in
            self?.environments.session(env)?.supervisor.subscribe(method, payload: { payload }, handler: { event in
                guard case .value(let value) = event else { return }
                await receive(value)
            })
        }
        c.applySettings = { [weak self] env, raw in self?.composer?.applySettings(env, raw) }
        c.confirm = { [weak self] message, _, action in
            let copy = ConfirmCopy.resolve(message)
            self?.confirm(copy.title, copy.description ?? "", then: action)
        }
        c.confirmDelete = { [weak self] message, title, action in
            let copy = ConfirmCopy.resolve(message)
            self?.confirm(copy.title, copy.description ?? "", confirmTitle: title, cancelFocused: true, then: action)
        }
        c.modelPreferences = { [weak self] env in self?.composer?.modelPreferences(env) ?? ([], .object([:])) }
        c.toggleFavorite = { [weak self] env, id, model in self?.composer?.toggleModelFavorite(env, id, model) }
        c.writeModelPreferences = { [weak self] env, instanceId, hidden, order in
            self?.composer?.writeModelPreferences(env, instanceId: instanceId, hidden: hidden, order: order)
        }
        c.openSection = { [weak self] section in self?.show(section) }
        c.chooseNotificationMode = { [weak self] mode in await self?.chooseNotificationMode?(mode) }
        c.closeSettings = { [weak self] in self?.close() }
        c.copy = { [weak self] text, title in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self?.toast(title, nil, .success)
        }
        c.updateProject = { [weak self] members, fields, title in self?.updateProject(members, fields, failureTitle: title) }
        c.chooseIconFile = { [weak self] env, cwd, name, external, onSelect in
            self?.chooseIconFile?(env, cwd, name, external, onSelect)
        }
        c.deleteProjects = { [weak self] members, leave, done in self?.deleteProjects(members, leave: leave, done: done) }
        c.threadCount = { [weak self] env, projectId in
            self?.environments.snapshot(env)?.threads.filter { $0.projectId.rawValue == projectId && $0.archivedAt == nil }.count ?? 0
        }
        c.liveThreadIds = { [weak self] env in
            Set((self?.environments.snapshot(env)?.threads ?? []).lazy.filter { $0.archivedAt == nil }.map(\.id.rawValue))
        }
        c.openThread = { [weak self] env, id in self?.onOpenThread?(ThreadId(EnvironmentScope.key(env, id))) }
        c.schedulableThreads = { [weak self] env in
            (self?.environments.snapshot(env)?.threads ?? []).filter { $0.archivedAt == nil && $0.lineage.isListed }.map {
                ScheduledTaskThreadOption(id: $0.id.rawValue, projectId: $0.projectId.rawValue, title: $0.title, updatedAt: $0.updatedAt.raw,
                                          model: ($0.modelSelection.instanceId.rawValue, $0.modelSelection.model))
            }
        }
        c.searchOlderThreadTitles = { [weak self] env, projectId, query in
            await self?.environments.searchOlderTitles(query, environmentId: env, projectId: projectId)?
                .filter { $0.archivedAt == nil && $0.lineage.isListed }.map {
                    ScheduledTaskThreadOption(id: $0.id.rawValue, projectId: $0.projectId.rawValue, title: $0.title, updatedAt: $0.updatedAt.raw,
                                              model: ($0.modelSelection.instanceId.rawValue, $0.modelSelection.model))
                }
        }
        c.subscribeProviderAuth = { [weak self] env, instance, receive in
            guard let supervisor = self?.environments.session(env)?.supervisor else { return nil }
            return supervisor.subscribe("provider.auth.subscribe", payload: { .object(["instanceId": .string(instance)]) }) { event in
                if case .value(let state) = event { await receive(state) }
            }
        }
        c.subscribeResourceTelemetry = { [weak self] env, receive in
            guard let supervisor = self?.environments.session(env)?.supervisor else { return nil }
            return supervisor.subscribe("subscribeResourceTelemetry", payload: { .object([:]) }) { event in
                if case .value(let state) = event { await receive(state) }
            }
        }
        c.saveActions = { [weak self] writes in await self?.saveActions(writes) }
        c.watchScheduledTasks = { [weak self] _ in self?.updateScheduledTaskWatch() }
        c.httpBaseURL = { [weak self] env in self?.environments.routeInUse(env) }
        c.voiceRequest = { [weak self] env, method, path, body in
            guard let session = self?.environments.session(env) else { throw EnvironmentHTTPError.network("offline") }
            return try await session.http.send(method, path, body: body?.utf8, contentType: body == nil ? nil : "application/json", token: session.token)
        }
        c.voiceUpload = { [weak self] env, path, body in
            guard let session = self?.environments.session(env) else { throw EnvironmentHTTPError.network("offline") }
            var http = session.http
            http.timeout = 130
            return try await http.send("POST", path, body: body, contentType: "application/octet-stream", token: session.token)
        }
        c.dictationSource = { DictationSession.shared.makeSource() }
        c.appleSpeechAvailable = { AppleSpeech.isAvailable }
        c.appleSpeechLocales = { await AppleSpeech.supportedLocales() }
        c.isClientHost = { [weak self] env in
            ["127.0.0.1", "localhost", "::1"].contains(self?.environments.routeInUse(env)?.host ?? "")
        }
        _ = ScheduledTasksStore.shared.observe { [weak self] in
            guard let self, self.isOpen, self.section == .scheduledTasks else { return }
            self.refreshPages()
        }
        clientObserver = ClientSettingsStore.shared.observe { [weak self] _ in self?.refreshPages() }
        // Chained: the Workflows page also follows config changes.
        let configChange = composer?.onConfigChange
        composer?.onConfigChange = { [weak self] env in configChange?(env); self?.refreshPages() }
        themeObserver = NotificationCenter.default.addObserver(forName: ThemeLibrary.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.themeChanged() }
        }
    }

    // MARK: Pages

    /// Redesign is on in the window's current appearance.
    var isDither: Bool { ThemeRuntime.isDither(dark: (window?.effectiveAppearance ?? NSApp.effectiveAppearance).isDark) }

    /// Redesign came on or went off: the pages carry its filters, so they are built again for the new layout.
    func themeChanged() {
        guard isOpen else { return }
        updatePresentationForTheme()
        refreshPages()
        nav.needsLayout = true
    }

    /// Opens a page (`handleSectionClick`). Under Redesign a page opens in the section that holds it.
    func show(_ section: SettingsSection) {
        guard section.isAvailable else { return }
        // A deep link while Settings is closed (the sidebar's Automations) opens it on that page.
        guard isOpen else { self.section = section; open(); return }
        // AppRouteModal.tsx:39-54 (#42085): a page change, such as Navigation: Back, ends editing in a text field
        // first, so a row that commits on blur keeps what was typed. Other controls keep their focus.
        if section != self.section, let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: page) {
            window?.makeFirstResponder(nil)
        }

        ditherSection = nil
        page.ditherHeading = nil
        self.section = section
        nav.selected = section
        page.header.section = section
        page.header.restore.isHidden = section != .general
        // `WorkspacePageContainer` widths: Diagnostics is "expanded", the rest "readable". 6316 dropped `width="wide"`
        // from Connections (ConnectionsSettings.tsx:1851-1853) and Providers (ProviderSettingsPanel.tsx:334).
        page.containerWidth = section == .diagnostics ? 1152 : 896
        let view: (NSView & SettingsGroupRow)
        switch section {
        case .general: view = generalPage()
        case .appearance: view = appearancePage()
        case .keybindings: view = keybindingsView()
        case .connections, .access:
            connectionsPage.showsAccess = section == .access
            view = connectionsPage
        default: view = extraPage(section)
        }
        if page.page !== view { page.page = view; page.scrollToTop() }
        if section == .access, !accessShown { accessDidShow() }
        accessShown = section == .access
        // The link lists load only while Environments shows; a refresh before the click skipped them, and
        // nothing refreshes again on a quiet server, so the page sat on "Loading linked environments…".
        if section == .connections { loadPeerLinks() }
        refreshPages()
        extraPages[section]?.didShow()
        updateLinkPoll()
        updateAccessTicker()
        onRouteChange?()
    }

    /// Opens a Redesign section: its slices of T3's pages in one column under its title and description.
    func show(dither target: DitherSettingsSection) {
        let destination: SettingsSection = switch target {
        case .project, .projects: .projects
        case .notifications, .general: .general
        case .appearance: .appearance
        case .keyboard: .keybindings
        case .models: .providers
        case .threads: .threads
        case .scheduledTasks: .scheduledTasks
        case .git: .sourceControl
        case .tools: .browser
        case .machines: .connections
        case .advanced: .maintenance
        case .redesign: .redesign
        case .labs: .beta
        case .about: .about
        }
        show(destination)
    }

    /// A section's view, built on first open. Whole pages are the shared ones; a part of a page gets its own copy.
    private func ditherPage(_ target: DitherSettingsSection) -> DitherSettingsSectionView {
        if let existing = ditherPages[target] { return existing }
        let pages: [NSView & SettingsGroupRow] = target.slices.map { slice in
            slice.needsOwnPage ? ownPage(slice.page) : pageView(slice.page)
        }
        let v = DitherSettingsSectionView(section: target, pages: pages)
        ditherPages[target] = v
        return v
    }

    /// The shared page of a section, as `show(_:)` builds it.
    private func pageView(_ section: SettingsSection) -> NSView & SettingsGroupRow {
        switch section {
        case .general: generalPage()
        case .appearance: appearancePage()
        case .keybindings: keybindingsView()
        case .connections: connectionsPage
        default: extraPage(section)
        }
    }

    /// A copy of a page for a section that shows part of it.
    // ponytail: each slice builds a whole page and shows a few groups; build only the groups if General's copies cost too much
    private func ownPage(_ section: SettingsSection) -> SettingsPageBase {
        let v: SettingsPageBase = section == .storage ? StorageSettingsView(context: pageContext) : GeneralSettingsView(context: pageContext)
        v.onHeightChange = { [weak self] in self?.page.pageChanged() }
        return v
    }

    /// Opens a page scrolled to one of its anchors, like the voice setup's "Other models" (`/settings/voice#speech-models`).
    func open(_ section: SettingsSection, anchor: String) {
        open(section)
        page.pageChanged()
        if let target = extraPages[section]?.anchor(anchor) { page.reveal(target) }
    }

    /// A search result: open its page, then scroll its anchor into view and pulse it.
    func jump(to item: SettingsSearchItem) {
        let to = ConcernSettingsView.located(item, dither: isDither).to
        show(to.isAvailable ? to : section)
        nav.revealSelected()
        guard to.isAvailable else { return }
        let target: NSView? = switch to {
        case .general: general?.anchor(item.anchor)
        case .appearance: appearance?.anchor(item.anchor)
        case .keybindings: keybindingsPage?.anchor(item.anchor)
        case .connections, .access: connectionsPage.searchAnchor(item.anchor)
        default: extraPages[to]?.anchor(item.anchor)
        }
        page.pageChanged()
        if let target { page.reveal(target) }
        window?.makeFirstResponder(page)
    }

    private func generalPage() -> ConcernSettingsView {
        if let general { return general }
        let v = ConcernSettingsView(context: pageContext, section: .general, dither: isDither)
        v.onHeightChange = { [weak self] in self?.page.pageChanged() }
        general = v
        return v
    }

    private func appearancePage() -> AppearanceSettingsView {
        if let appearance { return appearance }
        let v = AppearanceSettingsView(context: pageContext)
        v.splitDiffsPage()
        v.onHeightChange = { [weak self] in self?.page.pageChanged() }
        appearance = v
        return v
    }

    /// The WP7.7b pages, built on first open.
    private func extraPage(_ section: SettingsSection) -> SettingsPageBase {
        if let existing = extraPages[section] { return existing }
        let c = pageContext
        let v: SettingsPageBase = switch section {
        case .projects: ProjectSettingsView(context: c)
        case .chat, .diffs, .threads, .browser, .devices, .worktrees, .maintenance, .about, .providers, .sourceControl:
            ConcernSettingsView(context: c, section: section, dither: isDither)
        case .integrations: IntegrationsSettingsView(context: c)
        case .storage: StorageSettingsView(context: c)
        case .archive: ArchiveSettingsView(context: c)
        case .diagnostics: DiagnosticsSettingsView(context: c)
        case .licenses: SettingsOpenSourceLicensesView(context: c)
        case .voice: VoiceSettingsView(context: c)
        case .scheduledTasks: ScheduledTasksSettingsView(context: c)
        case .tools: ToolsSettingsView(context: c)
        case .secrets: SecretsSettingsView(context: c)
        case .redesign: RedesignSettingsView(context: c)
        case .beta: BetaSettingsView(context: c)
        default: SnapShotSettingsView(context: c)
        }
        v.onHeightChange = { [weak self] in self?.page.pageChanged() }
        extraPages[section] = v
        return v
    }

    private func keybindingsView() -> KeybindingsSettingsView {
        if let keybindingsPage { return keybindingsPage }
        let v = KeybindingsSettingsView(context: pageContext)
        v.onHeightChange = { [weak self] in self?.page.pageChanged() }
        keybindingsPage = v
        return v
    }

    /// Rebuilds the context from the stores and refreshes the open page.
    func refreshPages() {
        guard isOpen else { return }
        updateContext()
        nav.searchItems = SettingsSearch.available(searchAvailability()).map { ConcernSettingsView.located($0, dither: isDither) }
            .filter { !isDither || !ConcernSettingsView.hiddenInRedesign.contains($0.id) }
        if let d = ditherSection {
            ditherPages[d]?.refresh()
        } else {
            switch section {
            case .general: general?.refresh()
            case .appearance: appearance?.refresh()
            case .keybindings: keybindingsPage?.refresh()
            default: extraPages[section]?.refresh()
            }
        }
        nav.showsProject = pageContext.scope.selection.project != nil
        // 6316 useAvailableSettingsSearchItems.ts:30-45 and SettingsSidebarNav.tsx:455-505: Tools also shows while a provider
        // reports a server that failed to start, and each such environment gets a warning row.
        let issues = mcpIssues()
        nav.mcpIssues = issues
        nav.showsTools = !issues.isEmpty || pageContext.scope.connected.contains { McpServerList.showsTools($0.settings?.raw ?? [:]) }
        nav.showsSecrets = hasSecretProvidersEnvironment()
        updateScheduledTaskWatch()
        pageContext.didChange()
        page.header.restore.isEnabled = !changedSettingLabels().isEmpty
        page.pageChanged()
    }

    private func updateContext() {
        let c = pageContext
        c.client = ClientSettingsStore.shared.current
        c.appearanceMode = AppearanceMode.current.rawValue
        c.connectSignedOut = t3.loaded && t3.signedIn == nil
        let ids = environments.environmentIds
        let scoped = ids.map { id -> SettingsScopeEnvironment in
            let config = composer?.config(id)
            let state = environments.state(id)
            return SettingsScopeEnvironment(
                id: id, label: environments.label(id) ?? id,
                displayURL: environments.routeInUse(id).map(EnvironmentRowStatus.displayURL),
                machine: environments.machine(id) ?? "server", connected: state?.status == .connected,
                settings: config.map { ServerSettingsValues($0.settings.raw) }, capabilities: scopeCapabilities(id),
                // `settings:write`; unknown until the session loads, and the server refuses a write it doesn't allow.
                canWrite: hosts[id]?.session.map { $0.grants(AuthScopes.settingsWrite) } ?? true,
                pinned: environments.saved.first { $0.environmentId == id }?.pinned ?? false,
                pinnable: environments.saved.contains { $0.environmentId == id })
        }
        c.scope = SettingsScopeState(selection: scopeSelection, environments: scoped, primaryId: environments.primaryId,
                                     projects: projectGroups(), projectFiles: projectFiles)
        loadProjectFiles(c.scope.members)
        c.providers = c.scope.representative.flatMap { composer?.config($0.id)?.providers } ?? []
        c.configs = Dictionary(uniqueKeysWithValues: ids.compactMap { id in composer?.config(id).map { (id, $0) } })
        let primary = environments.primaryId.flatMap { composer?.config($0) }
        c.serverKeybindings = primary?.keybindings ?? []
        c.keybindingsConfigPath = primary?.keybindingsConfigPath
        c.scheduledTasks = ScheduledTasksStore.shared.lists
    }

    /// `useMemberProjectFiles` (SettingsScopeContext.tsx:20-55): each selected checkout's t3.json, so file-backed
    /// settings show the file as a tier. A failed read counts as no file; the page refreshes when one lands.
    private func loadProjectFiles(_ members: [SettingsScopeProject.Member]) {
        for m in members {
            let key = m.physicalKey
            guard projectFiles[key] == nil, !projectFileLoads.contains(key), environments.state(m.environmentId)?.status == .connected else { continue }
            projectFileLoads.insert(key)
            Task { [weak self] in
                let reply = try? await self?.environments.request(m.environmentId, "projects.readFile",
                                                                   .object(["cwd": .string(m.workspaceRoot), "relativePath": .string(T3ProjectFile.fileName)]))
                guard let self, self.projectFileLoads.contains(key) else { return }
                let contents = reply?["truncated"]?.boolValue == true ? nil : reply?["contents"]?.stringValue
                self.projectFiles[key] = .some(contents.flatMap(T3ProjectFile.parse))
                self.refreshPages()
            }
        }
    }

    /// `useSettingsProjectGroups`: the sidebar's logical projects over every environment, by display name.
    private func projectGroups() -> [SettingsScopeProject] {
        var projects: [ProjectShell] = []
        var threads: [String: Int] = [:]
        for id in environments.environmentIds {
            guard let snapshot = environments.snapshot(id) else { continue }
            projects += snapshot.projects.map { EnvironmentScope.scope($0, id) }
            // Loaded threads plus the server's counts of older settled ones it left out.
            for t in snapshot.threads { threads[id + "\u{0}" + t.projectId.rawValue, default: 0] += 1 }
            for c in snapshot.olderSettled?.counts ?? [] { threads[id + "\u{0}" + c.projectId.rawValue, default: 0] += c.count }
        }
        return SidebarModel.buildProjectGroups(projects, preferredEnvironmentId: environments.primaryId).map { g in
            SettingsScopeProject(key: g.key, displayName: g.label, members: g.members.map { p in
                let env = p.id.environmentId ?? ""
                var member = SettingsScopeProject.Member(
                    environmentId: env, projectId: EnvironmentScope.localId(of: p.id.rawValue), title: p.title, workspaceRoot: p.workspaceRoot,
                    environmentLabel: environments.label(env), faviconPath: p.faviconPath, projectIcon: p.projectIcon,
                    scripts: p.scripts.compactMap(ProjectScript.init),
                    legacy: ProjectSettings.Legacy(defaultModelSelection: p.defaultModelSelection.flatMap { try? JSONValue(encoding: $0) },
                                                   defaultThreadEnvMode: p.defaultThreadEnvMode),
                    trackedFolders: p.trackedFolders ?? [])
                member.shell = p
                return member
            }, icon: ProjectIconSource(g.representative),
               threadCount: g.members.reduce(0) { $0 + threads[($1.id.environmentId ?? "") + "\u{0}" + EnvironmentScope.localId(of: $1.id.rawValue), default: 0] },
               pinned: g.members.contains { $0.pinnedAt != nil },
               isScratch: g.members.contains { composer?.isScratch($0) == true },
               archived: g.archived, workspaceRoot: g.representative.workspaceRoot)
        }.sorted { $0.displayName.localizedCompare($1.displayName) == .orderedAscending }
    }

    /// A shell changed: projects, their scripts and thread counts follow.
    func shellChanged() {
        guard isOpen else { return }
        refreshPages()
    }

    /// Connected environments whose providers report MCP servers that failed to start (6316 state/presentation.ts:33-56).
    func mcpIssues() -> [McpAttentionNavRow.Issue] {
        pageContext.scope.connected.compactMap { env in
            guard let raw = env.settings?.raw else { return nil }
            let count = McpStartupFailure.attentionCount(McpStartupFailure.entries(providers: pageContext.configs[env.id]?.providers ?? [], settings: raw))
            return count > 0 ? McpAttentionNavRow.Issue(environmentId: env.id, label: env.label, count: count) : nil
        }
    }

    /// `useAvailableSettingsSearchItems` for this client.
    func searchAvailability() -> SettingsSearchAvailability {
        var a = SettingsSearchAvailability()
        a.redesign = isDither
        a.hasEnvironment = !environments.environmentIds.isEmpty
        a.hasThreadAutoSettlement = environments.environmentIds.contains { composer?.config($0)?.capabilities.contains("threadAutoSettlement") == true }
        a.hasCloudPublicConfig = t3.loaded
        a.hasPeerLinkHost = !peerLinkHosts().isEmpty
        a.hasAgentFeedbackEnvironment = environments.environmentIds.contains {
            environments.state($0)?.status == .connected && scopeCapabilities($0).contains("agentFeedback")
        }
        // From the servers' own configs: the palette searches settings before the Settings page fills `pageContext`.
        a.hasMcpGatewayEnvironment = environments.environmentIds.contains { id in
            guard environments.state(id)?.status == .connected, let config = composer?.config(id), let raw = config.settings.raw.objectValue else { return false }
            return McpServerList.showsTools(raw) || McpStartupFailure.attentionCount(McpStartupFailure.entries(providers: config.providers, settings: raw)) > 0
        }
        a.hasSecretProvidersEnvironment = hasSecretProvidersEnvironment()
        // 6316 useAvailableSettingsSearchItems.ts:60-65: a connected environment honors Fast worktree checkout.
        a.hasFastWorktreeCheckoutEnvironment = environments.environmentIds.contains {
            environments.state($0)?.status == .connected && scopeCapabilities($0).contains("fastWorktreeCheckout")
        }
        return a
    }

    /// The capabilities Settings acts on. Servers CandyWrapper starts lose `agentFeedback`: their reports would go out
    /// through T3's analytics, which CandyWrapper keeps off there (docs/decisions.md, 2026-11-25).
    /// `useHasSecretProvidersEnvironment` (6360 useAvailableSettingsSearchItems.ts:24-29): a connected server with the
    /// `secretProviders` feature flag.
    private func hasSecretProvidersEnvironment() -> Bool {
        environments.environmentIds.contains {
            environments.state($0)?.status == .connected && scopeCapabilities($0).contains("featureFlags.secretProviders")
        }
    }

    private func scopeCapabilities(_ id: String) -> Set<String> {
        var caps = composer?.config(id)?.capabilities ?? []
        if serverUpdates?.isOwnServer(id) == true { caps.remove("agentFeedback") }
        return caps
    }

    // MARK: Writes

    private func writeServer(_ patch: [String: JSONValue]) { run { $0.plan(patch) } }

    /// `useRunScopedPlan`: one `server.updateSettings` per target; the reply's settings apply at once.
    /// Saves wait for the ones before them and plan from the settings those returned, in the scope selected at the
    /// edit, so a quick second edit can't replace the first one's project override entry (audit SU1).
    private func run(_ makePlan: @escaping (SettingsScopeState) -> (writes: [SettingsScopeState.Write], unavailableReason: String?)) {
        let selection = pageContext.scope.selection
        settingsWrites.enqueue { [weak self] in await self?.run(makePlan, selection: selection) }
    }

    private func run(_ makePlan: (SettingsScopeState) -> (writes: [SettingsScopeState.Write], unavailableReason: String?),
                     selection: SettingsScopeSelection) async {
        var scope = pageContext.scope
        scope.selection = selection
        for i in scope.environments.indices {
            if let config = composer?.config(scope.environments[i].id) { scope.environments[i].settings = ServerSettingsValues(config.settings.raw) }
        }
        let plan = makePlan(scope)
        if let reason = plan.unavailableReason {
            pageContext.serverWriteFailureRevision += 1
            refreshPages()
            toast("Setting not saved", reason, .warning)
            return
        }
        var failures: [String] = [], saved: [String] = []
        for w in plan.writes {
            do {
                let previous = composer?.config(w.environmentId)?.settings.raw
                // A save that never answers gives up after 30 s, so the saves queued behind it still run.
                let result = try await environments.request(w.environmentId, "server.updateSettings", .object(["patch": .object(w.patch)]), timeout: .seconds(30))
                composer?.applySettings(w.environmentId, result)
                // An older server drops a key it does not know and still succeeds (scopedSettings.ts, 8ac4b97da).
                if let previous, !SettingsScopeState.droppedKeys(w.patch, previous: previous, saved: result).isEmpty {
                    // A newer server drops keys it retired, so only an older one is fixed by updating it (#55503).
                    let version = serverUpdates?.descriptor(w.environmentId)?.serverVersion
                    let reason = version != nil && !ServerVersionSkewLogic.serverIsBehind(version)
                        ? "This setting no longer exists in the T3 Code version this environment runs."
                        : "This environment does not support this setting. Update T3 Code on it."
                    failures.append("Could not save on \(w.label): \(reason)")
                    continue
                }
                saved.append(w.label)
            } catch {
                failures.append("Could not save on \(w.label): \(Self.rpcMessage(error, fallback: "The save failed. Try reconnecting and saving again."))")
            }
        }
        guard !failures.isEmpty else { return }
        pageContext.serverWriteFailureRevision += 1
        refreshPages()
        toast(saved.isEmpty ? "Setting not saved" : "Setting saved on some environments",
              (failures + (saved.isEmpty ? [] : ["Saved on \(saved.joined(separator: ", "))."])).joined(separator: "\n"), .error)
    }

    // MARK: Projects (ProjectSettingsPanel.tsx)

    /// `updateAllMembers`: `project.update` on every member in turn; a failure names its environment when
    /// the group spans several and stops there.
    private func updateProject(_ members: [SettingsScopeProject.Member], _ fields: [String: JSONValue], failureTitle: String) {
        if let offline = members.first(where: { environments.state($0.environmentId)?.status != .connected }) {
            toast(failureTitle, "Connect \(offline.environmentLabel ?? "the selected environment") and try again.", .error)
            return
        }
        Task {
            for m in members {
                var o = fields
                o["type"] = .string("project.update")
                o["commandId"] = .string(ThreadCommands.newCommandId())
                o["projectId"] = .string(m.projectId)
                do {
                    _ = try await environments.request(m.environmentId, "projects.mutate", .object(o))
                } catch {
                    toast(members.count > 1 ? "\(failureTitle) on \(m.environmentLabel ?? "the current environment")" : failureTitle,
                          Self.rpcMessage(error, fallback: "An error occurred."), .error)
                    return
                }
            }
        }
    }

    /// `removeMembers` after the confirm: `project.delete {force: true}` per member; the whole project goes back
    /// to the thread view.
    private func deleteProjects(_ members: [SettingsScopeProject.Member], leave: Bool, done: (@MainActor (Bool) -> Void)? = nil) {
        let removed = Set(members.map { ProjectId($0.projectId).scoped(to: $0.environmentId) })
        let remaining = composer?.remainingCheckout(after: removed)
        Task {
            for m in members {
                do {
                    _ = try await environments.request(m.environmentId, "projects.mutate",
                                                       ProjectRemoval.command(projectId: m.projectId, commandId: ThreadCommands.newCommandId()))
                } catch {
                    // T3 stops at the first failure; with several machines the title says which one failed.
                    let place = members.count > 1 ? m.environmentLabel.map { " on \($0)" } ?? "" : ""
                    toast("Failed to remove \"\(m.title)\"\(place)", Self.rpcMessage(error, fallback: "An error occurred."), .error)
                    refreshPages()
                    done?(false)
                    return
                }
            }
            if let remaining { composer?.moveDrafts(from: removed, to: remaining) }
            done?(true)
            if leave {
                // `waitForProjectRemoval` (state/entities.ts, T3 3105 11fd54fcb): the delete returns before the shell
                // stream drops the project, and the thread view would open a new draft in it meanwhile. 5 s at most.
                // ponytail: checks the snapshot every 50 ms for those few seconds; observe the shell store if this grows callers
                for _ in 0..<100 where members.contains(where: { m in
                    environments.snapshot(m.environmentId)?.projects.contains { $0.id.rawValue == m.projectId } == true
                }) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                scopeSelection = SettingsScopeSelection(machine: scopeSelection.machine, project: nil)
                close()
            } else {
                refreshPages()
            }
        }
    }

    /// `persist`: each environment's settings write, then its shortcut changes. The first failure stops the rest.
    func saveActions(_ writes: [ProjectActionsLogic.Write]) async -> String? {
        for w in writes {
            do {
                let result = try await environments.request(w.environmentId, "server.updateSettings", .object(["patch": .object(w.patch)]))
                composer?.applySettings(w.environmentId, result)
                for op in w.bindings {
                    let reply: JSONValue
                    switch op {
                    case .upsert(let target, let replace):
                        reply = try await environments.request(w.environmentId, "server.upsertKeybinding", KeybindingsLogic.upsertPayload(target, replace: replace))
                    case .remove(let target):
                        reply = try await environments.request(w.environmentId, "server.removeKeybinding", target.json)
                    }
                    composer?.applyKeybindings(w.environmentId, Keymap.decodeRules(reply["keybindings"]))
                }
            } catch {
                return Self.rpcMessage(error, fallback: "An error occurred.")
            }
        }
        refreshPages()
        return nil
    }

    private static func rpcMessage(_ error: Error, fallback: String) -> String {
        if let e = error as? RPCClientError { return e.description }
        if let e = error as? LocalizedError, let text = e.errorDescription, !text.isEmpty { return text }
        return fallback
    }

    /// `saveKeybinding`: the upsert goes to every connected target; the first failure shows a toast.
    private func saveKeybinding(_ target: KeybindingTarget, replace: KeybindingTarget?) {
        let targets = pageContext.scope.connected
        guard !targets.isEmpty, pageContext.scope.canWrite else { return }
        keybindingsPage?.savingCommand = target.command
        let payload = KeybindingsLogic.upsertPayload(target, replace: replace)
        Task {
            var failure: Error?
            for t in targets {
                do {
                    let result = try await environments.request(t.id, "server.upsertKeybinding", payload)
                    composer?.applyKeybindings(t.id, Keymap.decodeRules(result["keybindings"]))
                } catch { failure = failure ?? error }
            }
            keybindingsPage?.savingCommand = nil
            if let failure {
                toast("Unable to save keybinding", Self.rpcMessage(failure, fallback: "The keybinding was not saved."), .error)
            } else {
                keybindingsPage?.keybindingSaved()
            }
            refreshPages()
        }
    }

    private func removeKeybinding(_ row: KeybindingRow) {
        let targets = pageContext.scope.connected
        guard !targets.isEmpty, pageContext.scope.canWrite else { return }
        keybindingsPage?.savingCommand = row.command
        Task {
            var failure: Error?
            for t in targets {
                do {
                    let result = try await environments.request(t.id, "server.removeKeybinding", KeybindingsLogic.removeInput(row).json)
                    composer?.applyKeybindings(t.id, Keymap.decodeRules(result["keybindings"]))
                } catch { failure = failure ?? error }
            }
            keybindingsPage?.savingCommand = nil
            if let failure { toast("Unable to remove keybinding", Self.rpcMessage(failure, fallback: "The keybinding was not removed."), .error) }
            refreshPages()
        }
    }

    /// "Open keybindings.json" (`openInPreferredEditor`): the file is on the primary environment's machine.
    private func openKeybindingsFile() {
        guard let path = pageContext.keybindingsConfigPath, let env = environments.primaryId,
              let config = pageContext.configs[env],
              let editor = OpenInEditors.preferred(available: config.availableEditors, last: UserDefaults.standard.string(forKey: OpenInEditors.lastEditorKey)) else { return }
        Task { [weak self] in
            do { _ = try await self?.environments.request(env, "shell.openInEditor", OpenInEditors.launchInput(cwd: path, editor: editor)) }
            catch { self?.toast("Unable to open keybindings file", "\(error)", .error) }
        }
    }

    // MARK: Restore device defaults (SettingsPanels.tsx `useSettingsRestore`)

    /// The labels of every changed setting, in T3's order.
    func changedSettingLabels() -> [String] {
        let c = ClientSettingsStore.shared.current
        let s = pageContext.scope.values
        func client(_ key: String, _ label: String) -> [String] { c.isDefault(key) ? [] : [label] }
        func server(_ key: String, _ label: String) -> [String] { s.isDefault(key) ? [] : [label] }
        let themes = ThemeLibrary.shared
        var labels: [String] = themes.preference == "system" ? [] : ["Theme"]
        labels += themes.appearanceMode == "system" ? [] : ["Follow system"]
        labels += themes.halves.light == nil && themes.halves.dark == nil ? [] : ["Theme mix"]
        labels += client("appearanceContrast", "Contrast") + client("glassOpacity", "Glass opacity") + client("diffColorScheme", "Diff colors")
        labels += client("chatWidth", "Chat width") + client("htmlPreviewWidth", "HTML preview width")
        labels += client("panelAnimationDurationMs", "Panel animations")
        labels += client("environmentIdentificationMode", "Environment identification") + client("timestampFormat", "Time format")
        labels += client("notificationMode", "Thread notifications") + client("inAppNotificationsEnabled", "In-app notifications")
        labels += client("sidebarThreadPreviewCount", "Visible threads") + client("sidebarProjectGroupingMode", "Project Grouping")
        labels += client("sidebarProjectSortOrder", "Project order") + client("sidebarWorkingShelfEnabled", "Working section")
        labels += server("sidebarAutoSettleAfterDays", "Auto-settle inactive threads") + server("sidebarAutoSettleOnMerge", "Auto-settle merged threads")
        labels += server("autoResumeLimitedThreads", "Auto-resume limited threads") + server("snoozeLimitedThreads", "Snooze limited threads")
        // `sameSnoozePresets` (#47853): the row order alone is no change.
        labels += SnoozePresets.same(SnoozePresetSetting.decode(s["snoozePresets"]), SnoozePresetSetting.defaults) ? [] : ["Snooze options"]
        labels += client("mathRenderingEnabled", "Render math") + client("wordWrap", "Word wrap") + client("persistComposerContextStrip", "Composer context")
        for (family, size, label) in [("fontFamilySans", "fontSizeInterface", "Interface font"), ("fontFamilyComposer", "fontSizePrompt", "Prompt font"),
                                      ("fontFamilyCode", "fontSizeCode", "Code font"), ("fontFamilyTerminal", "fontSizeTerminal", "Terminal font")]
        where !c.isDefault(family) || !c.isDefault(size) { labels.append(label) }
        labels += client("fontSmoothing", "Font smoothing")  // #47970
        // #47764
        labels += SidebarRowLayouts.isDefault(SidebarRowLayouts.resolve(SidebarRowLayouts.stored(c["sidebarRowLayout"]))) ? [] : ["Sidebar thread rows"]
        labels += ThreadDetailsItems.isDefault(ThreadDetailsItems.visibility(c)) && ThreadDetailsItems.Order.isDefault(ThreadDetailsItems.Order.resolve(c))
            ? [] : ["Thread details"]
        labels += client("diffFilesCollapsed", "Default diff file state") + client("diffIgnoreWhitespace", "Diff whitespace changes")
        labels += client("diffLayout", "Diff layout") + client("proactivePanelsEnabled", "Open pull requests and changes panels proactively")
        labels += client("showSkillsInSlashMenu", "Show skills in slash menu")
        labels += client("composerRichTextEnabled", "Rich text composer") + client("sendShortcut", "Send shortcut")
        labels += client("followUpBehavior", "Follow-up behavior") + client("sideThreadOpenTarget", "Open subagents and side chats in")
        labels += client("toolCallVisibility", "Tool calls in chat")
        labels += server("responseStreamingMode", "Response streaming") + server("enableProviderUpdateChecks", "Provider update checks")
        labels += server("continueThreadsAfterServerUpdate", "Continue threads after restarts")
        labels += BackgroundActivity.isChanged(s) ? ["Background activity"] : []
        labels += server("defaultThreadEnvMode", "New thread mode") + server("newWorktreesStartFromOrigin", "New worktrees start from remote")
        labels += server("addProjectBaseDirectory", "Add project base directory")
        labels += client("language", "Language")  // SettingsPanels.tsx:516
        labels += client("confirmThreadUnpin", "Unpin confirmation") + client("confirmThreadArchive", "Archive confirmation")
        labels += client("confirmTerminalClose", "Terminal close confirmation")
        labels += client("confirmThreadDelete", "Delete confirmation") + client("confirmQuit", "Quit shortcut")
        labels += client("menuBarItemEnabled", "Menu bar icon") + client("trackpadHaptics", "Trackpad haptics")
        labels += client("messageRailHaptic", "Message rail ticks") + client("tooltips", "Tooltips")
        labels += c.isDefault("titleRewriteModel") && c.isDefault("titleRewriteOptions") ? [] : ["Title rewrite model"]
        labels += client("redesignReadingWidth", "Reading width")
        labels += client("redesignPickerPaneWidth", "Model picker details width")
        labels += server("textGenerationModelSelection", "Text generation model")
        labels += server("threadTitleInstructions", "Thread title instructions")  // SettingsPanels.tsx:520-522
        return labels
    }

    /// The confirm dialog, then every changed setting back to its default.
    func confirmRestoreDefaults() {
        let labels = changedSettingLabels()
        guard !labels.isEmpty, let window, modal == nil else { return }
        let dialog = DialogView(kind: .alertDialog, title: "Restore default settings?", message: "This will reset: \(labels.joined(separator: ", ")).")
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Confirm", variant: .destructive)
        dialog.footerButtons = [cancel, ok]
        let host = ModalHost.present(dialog, in: window)
        host.onDismiss = { [weak self] in self?.modal = nil }
        modal = host
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak self, weak host] in host?.close(); self?.restoreDefaults() }
    }

    private func restoreDefaults() {
        let themes = ThemeLibrary.shared
        if themes.preference != "system" { themes.setTheme("system") }
        themes.clearThemeHalves()
        if themes.appearanceMode != "system" { AppearanceMode.system.apply() }
        let clientKeys = ["appearanceContrast", "glassOpacity", "diffColorScheme", "chatWidth", "htmlPreviewWidth", "panelAnimationDurationMs", "environmentIdentificationMode",
                          "timestampFormat", "notificationMode", "inAppNotificationsEnabled", "sidebarThreadPreviewCount", "sidebarProjectGroupingMode",
                          "sidebarProjectSortOrder", "sidebarWorkingShelfEnabled", "mathRenderingEnabled", "wordWrap", "persistComposerContextStrip", "fontFamilySans",
                          "fontSizeInterface", "fontFamilyComposer", "fontSizePrompt", "fontFamilyCode", "fontSizeCode", "fontFamilyTerminal",
                          "fontSizeTerminal", "diffFilesCollapsed", "diffIgnoreWhitespace", "diffLayout", "proactivePanelsEnabled",
                          "showSkillsInSlashMenu", "composerRichTextEnabled", "sendShortcut", "followUpBehavior", "sideThreadOpenTarget",
                          "toolCallVisibility", "confirmThreadUnpin", "confirmThreadArchive", "confirmThreadDelete", "confirmQuit",
                          "confirmTerminalClose", "language",
                          "menuBarItemEnabled", "trackpadHaptics", "messageRailHaptic", "tooltips", "titleRewriteModel", "titleRewriteOptions",
                          "redesignReadingWidth", "redesignPickerPaneWidth", "fontSmoothing", "sidebarRowLayout"]
        ClientSettingsStore.shared.update(Dictionary(uniqueKeysWithValues: clientKeys.map { ($0, ClientSettings.fields[$0]!.defaultValue) })
            .merging(ThreadDetailsItems.reset) { $1 })
        let s = pageContext.scope.values
        var patch: [String: JSONValue] = [:]
        for key in ["sidebarAutoSettleAfterDays", "sidebarAutoSettleOnMerge", "autoResumeLimitedThreads", "snoozeLimitedThreads", "snoozePresets", "responseStreamingMode",
                    "enableProviderUpdateChecks", "continueThreadsAfterServerUpdate", "defaultThreadEnvMode", "newWorktreesStartFromOrigin",
                    "addProjectBaseDirectory", "textGenerationModelSelection", "threadTitleInstructions"] where !s.isDefault(key) {
            patch[key] = ServerSettingsValues.fields[key]!.defaultValue
        }
        if BackgroundActivity.isChanged(s) { patch["backgroundActivity"] = BackgroundActivity.defaultSettings }
        if !patch.isEmpty { writeServer(patch) }
    }

    // MARK: Keys

    /// `/` outside a text field, and Mod+F from anywhere, focus the settings search (SettingsSidebarNav.tsx:141-181
    /// in 2994, f769e01e2). A shortcut recorder keeps both keys.
    func registerShortcuts(_ shortcuts: Shortcuts) {
        shortcuts.onKey { [weak self] event in
            guard let self, self.isOpen, self.modal == nil else { return false }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            // SettingsSidebarNav.tsx (#33395): the layout's key or the physical one, so Cmd+F works on a Cyrillic layout and
            // German Shift+7 types `/`. Shift on the physical slash key types `?` and stays out.
            let stroke = KeyStroke(event)
            let keys = Set([stroke?.key, stroke?.physicalKey].compactMap { $0?.lowercased() })
            let find = flags == [.command] && keys.contains("f")
            let slash = flags.isDisjoint(with: [.command, .control, .option]) && keys.contains("/")
                && (event.charactersIgnoringModifiers == "/" || !flags.contains(.shift))
                && !Shortcuts.editableFocused(in: self.window)
            // An open menu or context menu keeps both keys (SettingsSidebarNav.tsx at 6347, #46597).
            guard find || slash, !PopupHost.hasOpenLayer(in: self.window) else { return false }
            if self.window?.firstResponder is ShortcutCaptureResponder { return false }
            self.nav.focusSearch()
            return true
        }
    }
}

extension SettingsController {
    /// Settings follows the scope's task lists while Scheduled Tasks is open.
    func updateScheduledTaskWatch() {
        let ids = isOpen && section == .scheduledTasks ? Set(pageContext.scope.environmentIds) : []
        ScheduledTasksStore.shared.watch("settings", ids)
    }

    /// `/projects/$projectKey`, which redirects to `/settings/projects?project=<key>` (routes/projects.$projectKey.tsx).
    func openProject(_ key: String) {
        open()
        scopeSelection = SettingsScopeSelection(machine: nil, project: key)
        show(.projects)
    }

    /// Opens Scheduled Tasks for an environment, and a task's editor once its list arrives (the thread automations panel).
    func openScheduledTasks(environmentId: String, taskId: String?) {
        open()
        show(.scheduledTasks)
        if let taskId, let page = extraPages[.scheduledTasks] as? ScheduledTasksSettingsView {
            page.linkedTask = (environmentId, taskId)
            refreshPages()
        }
    }
}
