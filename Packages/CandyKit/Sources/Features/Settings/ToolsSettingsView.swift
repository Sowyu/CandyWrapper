import AppKit
import DesignSystem
import T3Protocol

/// Settings > Tools (6316 web/components/settings/ToolsSettingsPanel.tsx:88-400): servers that need attention, a project's
/// own servers, the environment's servers with Add, Edit and Remove, the servers the agents load from their own configs,
/// and the tool approvals Codex remembers. Secrets stay in the server's own fields and never reach a row.
// ponytail: the agent filter lists names without logos, since SelectView options carry no views; add them if SelectView grows icons
public final class ToolsSettingsView: ScopedSettingsPage {
    private(set) var data: McpGatewayServers?
    private var error: String?
    private var loading = false
    private var loadedFor: String?
    /// Each project's own servers, by project id.
    private var projectLists: [String: McpGatewayServers] = [:]
    private var agents: [AgentMcpServer]?
    private var agentsError: String?
    private var agentFilter = "all"
    private var signingOut: Set<String> = []
    /// A server just added at an address signs in as soon as its row shows it offers one.
    private var signInNext: String?
    private var approvalsOpen = false
    private weak var openDialog: McpServerDialog?
    private var loadTask: Task<Void, Never>?

    public init(context: SettingsPageContext) {
        super.init(context: context)
        // Tools is one of the single-environment pages ("on <machine>"), _chat.settings.tsx:193-197 at 6316.
        sentence.singleEnvironment = true
        binder.add { [weak self] in self?.update() }
    }

    var environment: SettingsScopeEnvironment? { context.scope.singleEnvironment }
    /// "Managed by {organization}." for a setting the environment's managed policy locks (ToolsSettingsPanel.tsx:178-181).
    private func locked(_ path: String) -> String? { environment.flatMap { context.configs[$0.id]?.managedLock(path) } }
    /// Add is locked only when the whole `mcpServers` setting is.
    private var addLocked: String? {
        guard let config = environment.flatMap({ context.configs[$0.id] }),
              (config.managedPolicy?["lockedSettings"]?.arrayValue ?? []).contains(.string("mcpServers")) else { return nil }
        return config.managedLock("mcpServers")
    }
    private var settings: [String: JSONValue]? { environment?.settings?.raw }
    private var projectScoped: Bool { context.scope.isProjectScope }
    private var projects: [SettingsScopeProject.Member] {
        guard projectScoped, let env = environment else { return [] }
        return context.scope.members.filter { $0.environmentId == env.id }
    }

    public override func didShow() { reload() }

    public override func refresh() {
        if environment?.id != loadedFor { reload() }
        openDialog?.namesChanged(Set((settings?["mcpServers"]?.objectValue ?? [:]).keys))
        super.refresh()
    }

    /// Fixed lists in place of the RPCs, for references and tests.
    func preview(_ servers: McpGatewayServers?, error: String? = nil, agents: [AgentMcpServer]? = nil, projects: [String: McpGatewayServers] = [:]) {
        loadedFor = environment?.id
        data = servers
        self.error = error
        self.agents = agents
        projectLists = projects
        update()
    }

    func reload() {
        guard let env = environment, env.connected else {
            loadedFor = environment?.id
            data = nil
            update()
            return
        }
        guard let request = context.request else { return }
        loadedFor = env.id
        loading = true
        update()
        let projectIds = projects.map(\.projectId)
        let canManage = env.canWrite
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            var next: McpGatewayServers?, failure: String?
            do { next = McpGatewayServers(try await request(env.id, McpGatewayRPC.servers, McpGatewayRPC.serversInput())) }
            catch { failure = "\(error)" }
            var lists: [String: McpGatewayServers] = [:]
            for id in projectIds {
                if let list = try? await request(env.id, McpGatewayRPC.servers, McpGatewayRPC.serversInput(projectId: id)) {
                    lists[id] = McpGatewayServers(list)
                }
            }
            var found: [AgentMcpServer]?, foundError: String?
            if canManage {
                do { found = AgentMcpServer.list(try await request(env.id, McpGatewayRPC.agentMcpServers, .object([:]))) }
                catch { foundError = "\(error)" }
            }
            guard let self, !Task.isCancelled, self.loadedFor == env.id else { return }
            self.loading = false
            // A failed recheck keeps the last list (T3 keeps `query.data` while it refreshes).
            if let next { self.data = next; self.error = nil } else { self.error = failure }
            self.projectLists = lists
            if canManage { if let found { self.agents = found; self.agentsError = nil } else { self.agentsError = foundError } }
            self.refresh()
        }
    }

    // MARK: Body

    private func update() {
        sentence.impliedMachine = environment?.id
        sentence.refresh()
        guard let env = environment else {
            body = [SettingsSectionView(title: "MCP servers", rows: [])]
            return
        }
        let raw = settings
        let canManage = env.canWrite
        let canEdit = canManage && raw != nil && !projectScoped
        let editDisabledReason = canManage && projectScoped
            ? "These servers apply to the whole environment. Select All projects to change them." : nil
        let configs = McpServerConfig.all(raw ?? [:])
        var sections: [NSView & SettingsGroupRow] = []

        let failures = attention(env: env)
        if canManage, let raw, !failures.isEmpty {
            sections.append(attentionSection(failures, env: env, settings: raw, canEdit: canEdit))
        }
        for project in projects {
            let own = McpServerConfig.project(raw ?? [:], projectId: project.projectId)
            // An older server ignores the project and lists the environment's servers, shown below anyway.
            guard raw != nil, !own.isEmpty, let list = projectLists[project.projectId], list.projectId == project.projectId,
                  !list.servers.isEmpty else { continue }
            let s = serverSection(list, error: nil, configs: own, project: project, canManage: canManage, canEdit: canManage && raw != nil,
                                  editDisabledReason: nil, title: "This project's servers", anchor: "project-mcp-servers-\(project.projectId)")
            s.sectionDescription = "Only agents working in this project get these."
                + (projects.count > 1 ? "\n" + project.workspaceRoot : "")
            sections.append(s)
        }
        let main = serverSection(data, error: error, configs: configs, project: nil, canManage: canManage, canEdit: canEdit,
                                 editDisabledReason: editDisabledReason, title: "MCP servers", anchor: "mcp-servers")
        if canManage {
            let add = ButtonView("Add server", icon: .plus, variant: .outline, size: .sm)
            add.isEnabled = canEdit
            add.action = { [weak self] in self?.presentServerDialog(.add) }
            if let editDisabledReason { TooltipController.attach(to: add, text: editDisabledReason) }
            main.headerAction = McpControls.locked(add, reason: addLocked)
        }
        sections.append(main)
        if canManage, let raw { sections.append(agentSection(env: env, settings: raw, configs: configs, canSwitch: raw.isEmpty == false && !projectScoped,
                                                             canAdd: canEdit, editDisabledReason: editDisabledReason)) }
        if let raw, let fold = approvalsSection(raw, env: env) { sections.append(fold) }
        body = sections
    }

    /// The scope's startup failures: in a project, only that project's and the environment's own.
    private func attention(env: SettingsScopeEnvironment) -> [McpStartupFailure.Entry] {
        guard env.connected, let raw = settings else { return [] }
        let ids = Set(projects.map(\.projectId))
        return McpStartupFailure.entries(providers: context.configs[env.id]?.providers ?? [], settings: raw)
            .filter { !projectScoped || $0.failure.projectId == nil || ids.contains($0.failure.projectId!) }
    }

    /// A checkout's label: the project's name, or its folder when the project has several here.
    private func checkoutLabel(_ projectId: String, env: String) -> String? {
        for group in context.scope.projects {
            let local = group.members.filter { $0.environmentId == env }
            if let m = local.first(where: { $0.projectId == projectId }) { return local.count > 1 ? m.workspaceRoot : group.displayName }
        }
        return nil
    }

    private func checkoutRoot(_ projectId: String, env: String) -> String? {
        context.scope.projects.lazy.flatMap(\.members).first { $0.environmentId == env && $0.projectId == projectId }?.workspaceRoot
    }

    // MARK: Needs attention

    private func attentionSection(_ failures: [McpStartupFailure.Entry], env: SettingsScopeEnvironment, settings raw: [String: JSONValue],
                                  canEdit: Bool) -> SettingsSectionView {
        let configs = McpServerConfig.all(raw)
        let rows: [any SettingsGroupRow] = failures.map { entry in
            let f = entry.failure
            // `flex gap-x-2`: the link follows the text inside the description.
            let detail = f.signIn != nil ? "\(entry.provider) needs a sign-in  Open thread" : "Failed to start in \(entry.provider)"
            let row = SettingsRowView(title: f.name, detail: detail)
            row.titleIcon = McpDot(\.warning)
            row.titleIconSize = 8
            if let projectId = f.projectId { row.status = checkoutLabel(projectId, env: env.id) ?? projectId }
            if let target = f.signIn {
                row.detailLink = ("Open thread", { [weak self] in self?.context.openThread?(env.id, target.threadId) })
            }
            var controls: [NSView] = []
            if let target = f.signIn {
                let b = ButtonView("Sign in", variant: .link, size: .sm)
                b.setAccessibilityLabel("Sign in to \(f.name)")
                b.action = { [weak self] in self?.sessionSignIn(f.name, env: env.id, threadId: target.threadId, providerThreadId: target.providerThreadId) }
                controls.append(b)
            }
            let source: McpRemoval.Source? = switch f.definedBy {
            case .settings: configs[f.name].map { .settings($0.transport) }
            case .project:
                f.projectId.flatMap { id in McpServerConfig.project(raw, projectId: id)[f.name].map {
                    .project(id, label: checkoutRoot(id, env: env.id) ?? id, $0.transport)
                } }
            case .agent: f.canDisable && !McpServerNames.isT3Server(raw, f.name) ? .agent : nil
            }
            if let source {
                let remove = ButtonView("Remove", icon: .trash2, variant: .outline, size: .sm)
                remove.isEnabled = f.definedBy == .project ? env.canWrite : canEdit
                remove.setAccessibilityLabel("Remove \(f.name) from T3 Code")
                remove.action = { [weak self] in self?.confirmRemove(f.name, source: source, env: env.id) }
                controls.append(remove)
            }
            // The Remove control locks with the setting that defines the server (ToolsSettingsPanel.tsx:205-211).
            let path = switch f.definedBy {
            case .agent: "disabledAgentMcpServers"
            case .project: "projectSettingsOverrides.\(f.projectId ?? "").mcpServers.\(f.name)"
            case .settings: "mcpServers.\(f.name)"
            }
            if source != nil, let remove = controls.last {
                controls[controls.count - 1] = McpControls.locked(remove, reason: locked(path))
            }
            if !controls.isEmpty { row.control = McpControls(controls, gap: 12) }
            return row
        }
        let s = SettingsSectionView(title: "Needs attention", rows: rows)
        anchors["mcp-failures"] = s
        return s
    }

    // MARK: Servers

    private func serverSection(_ list: McpGatewayServers?, error: String?, configs: [String: McpServerConfig], project: SettingsScopeProject.Member?,
                               canManage: Bool, canEdit: Bool, editDisabledReason: String?, title: String, anchor: String) -> SettingsSectionView {
        var rows: [any SettingsGroupRow] = []
        let notice = editDisabledReason.map { SettingsGroupNote($0, size: 12) }
        guard let list else {
            notice.map { rows.append($0) }
            if error == nil {
                let row = SettingsRowView(title: "Checking your MCP servers…")
                let spinner = SpinnerView(size: .sm, tone: .muted)
                spinner.frame.size = NSSize(width: 14, height: 14)
                row.titleIcon = spinner
                rows.append(row)
            } else {
                let retry = ButtonView("Try again", variant: .outline, size: .sm)
                retry.action = { [weak self] in self?.reload() }
                rows.append(SettingsRowView(title: "Couldn't check your MCP servers", detail: error, control: retry))
            }
            return mcpSection(title, rows, anchor)
        }
        if list.servers.isEmpty {
            notice.map { rows.append($0) }
            rows.append(SettingsRowView(title: "No MCP servers", detail: canManage
                ? "Add one here, or from the servers your agents use below." : "No MCP servers configured on this environment."))
            return mcpSection(title, rows, anchor)
        }
        if let impact = McpServerList.offImpact(enabled: list.enabled, list.servers) {
            let open = ButtonView("Open Labs", variant: .outline, size: .sm)
            open.action = { [weak self] in self?.context.openSection?(.beta) }
            rows.append(McpGatewayOffRow(text: McpServerList.offText(impact), button: open))
        }
        notice.map { rows.append($0) }
        let (groups, headed) = McpServerList.grouped(list.servers)
        var table: [any SettingsGroupRow] = []
        for g in groups {
            if headed { table.append(McpServerGroupHeading(McpServerList.heading(g.group))) }
            table += g.servers.map { makeRow($0, config: configs[$0.name], project: project, canManage: canManage, canEdit: canEdit) as any SettingsGroupRow }
        }
        rows.append(McpServerTableView(rows: table))
        return mcpSection(title, rows, anchor)
    }

    private func mcpSection(_ title: String, _ rows: [any SettingsGroupRow], _ anchor: String) -> SettingsSectionView {
        let s = SettingsSectionView(title: title, rows: rows)
        anchors[anchor] = s
        return s
    }

    private func makeRow(_ s: McpGatewayServer, config: McpServerConfig?, project: SettingsScopeProject.Member?,
                         canManage: Bool, canEdit: Bool) -> McpServerRowView {
        var headers = false
        if case let .http(_, h, _)? = config?.transport { headers = !h.isEmpty }
        let row = McpServerRowView(s, command: config?.transport.isStdio == true, usesHeaders: headers, project: project != nil)
        guard canManage, let env = environment?.id else { return row }
        let projectId = project?.projectId
        let group = McpServerList.group(s)
        let offersSignIn = s.signIn == .signedOut && s.unavailable == nil
        var controls: [NSView] = []
        if s.signIn == .signedIn {
            let busy = signingOut.contains(s.name)
            let b = ButtonView(busy ? "Signing out…" : "Sign out", variant: .outline, size: .sm)
            b.isEnabled = !busy
            b.setAccessibilityLabel("Sign out of \(s.name)")
            b.action = { [weak self] in self?.signOut(s.name, env: env, projectId: projectId) }
            controls.append(b)
        } else if group == .needsSignIn {
            let b = ButtonView("Sign in", variant: offersSignIn ? .default : .outline, size: .sm)
            b.isEnabled = offersSignIn
            b.setAccessibilityLabel("Sign in to \(s.name)")
            b.action = { [weak self] in self?.signIn(s.name, env: env, projectId: projectId) }
            controls.append(b)
        } else if McpServerList.note(s, usesHeaders: headers)?.kind == .unreachable {
            let b = ButtonView(loading ? "Checking…" : "Check again", variant: .outline, size: .sm)
            b.isEnabled = !loading
            b.setAccessibilityLabel("Check \(s.name) again")
            b.action = { [weak self] in self?.reload() }
            controls.append(b)
        }
        if signInNext == s.name {
            signInNext = nil
            if offersSignIn { DispatchQueue.main.async { [weak self] in self?.signIn(s.name, env: env, projectId: projectId) } }
        }
        let lock = locked(project.map { "projectSettingsOverrides.\($0.projectId).mcpServers.\(s.name)" } ?? "mcpServers.\(s.name)")
        row.lockedReason = lock
        if let config {
            var edits: [NSView] = []
            // A server switched off here gets Turn on beside Edit (6360 ToolsSettingsPanel.tsx:877, #58014).
            if project == nil, !config.enabled, var entry = settings?["mcpServers"]?[s.name]?.objectValue {
                let on = ButtonView("Turn on", variant: .outline, size: .sm)
                on.isEnabled = canEdit
                on.setAccessibilityLabel("Turn \(s.name) back on for agents in T3 Code")
                entry["enabled"] = .bool(true)
                on.action = { [weak self] in self?.write(["mcpServers": .object([s.name: .object(entry)])], env: env) }
                edits.append(on)
            }
            if project == nil {
                let edit = ButtonView(icon: .pencil, variant: .ghost, size: .iconSm)
                edit.isEnabled = canEdit
                edit.setAccessibilityLabel("Edit \(s.name)")
                edit.action = { [weak self] in self?.presentServerDialog(.edit(name: s.name, config: config)) }
                edits.append(edit)
            }
            let remove = ButtonView(icon: .trash2, variant: .ghost, size: .iconSm)
            remove.isEnabled = canEdit
            remove.setAccessibilityLabel("Remove \(s.name) from T3 Code")
            let source: McpRemoval.Source = project.map { .project($0.projectId, label: $0.workspaceRoot, config.transport) } ?? .settings(config.transport)
            remove.action = { [weak self] in self?.confirmRemove(s.name, source: source, env: env) }
            edits.append(remove)
            // `EditControl` wraps Edit and Remove together (ToolsSettingsPanel.tsx:875-898).
            controls.append(lock == nil ? McpControls(edits, gap: 6) : McpControls.locked(McpControls(edits, gap: 6), reason: lock))
        } else {
            controls.append(McpSpacer(width: 28))
        }
        row.control = McpControls(controls, gap: 6)
        return row
    }

    // MARK: Found in your agents

    private func agentSection(env: SettingsScopeEnvironment, settings raw: [String: JSONValue], configs: [String: McpServerConfig],
                              canSwitch: Bool, canAdd: Bool, editDisabledReason: String?) -> SettingsSectionView {
        let title = "Found in your agents"
        let anchor = "agent-mcp-servers"
        func make(_ rows: [any SettingsGroupRow], filter: NSView? = nil) -> SettingsSectionView {
            let s = mcpSection(title, rows, anchor)
            s.sectionDescription = "Servers from your agents' own configs. Adding one copies it to T3 Code without changing their files."
            s.headerAction = filter
            return s
        }
        guard let agents else {
            if agentsError == nil {
                let row = SettingsRowView(title: "Reading your agents' configs…")
                let spinner = SpinnerView(size: .sm, tone: .muted)
                spinner.frame.size = NSSize(width: 14, height: 14)
                row.titleIcon = spinner
                return make([row])
            }
            let retry = ButtonView("Try again", variant: .outline, size: .sm)
            retry.action = { [weak self] in self?.reload() }
            return make([SettingsRowView(title: "Couldn't read your agents' configs", detail: agentsError, control: retry)])
        }
        let names = Set(configs.keys)
        // The agents found, once each, in the order they first appear.
        var found: [AgentMcpServer.Source] = []
        for s in agents.flatMap(\.sources) where !found.contains(where: { $0.driver == s.driver }) { found.append(s) }
        let shown = found.contains { $0.driver == agentFilter } ? agentFilter : "all"
        let servers = AgentMcpServer.sorted(agents.filter { shown == "all" || $0.sources.contains { $0.driver == shown } }, configs)
        // A disabled server may come from a file T3 doesn't read, such as a plugin's.
        let listed = Set(agents.map(\.name))
        let unlisted = shown == "all"
            ? (raw["disabledAgentMcpServers"]?.arrayValue ?? []).compactMap(\.stringValue).filter { McpServerNames.isAgentServerOff(raw, $0) && !listed.contains($0) }
            : []
        if servers.isEmpty && unlisted.isEmpty {
            return make([SettingsRowView(title: "No MCP servers found",
                                         detail: "None of Claude, Codex, Grok Build, Kiro, Antigravity or fx names one in its config.")])
        }
        var filter: NSView?
        if found.count >= 2 {
            let options = ["All agents"] + found.map(\.agent)
            let select = SelectView(options: options, selected: shown == "all" ? 0 : (found.firstIndex { $0.driver == shown } ?? -1) + 1, size: .sm)
            select.setAccessibilityLabel("Show servers from")
            select.onChange = { [weak self] i in
                self?.agentFilter = i == 0 ? "all" : found[i - 1].driver
                self?.update()
            }
            filter = McpFixedWidth(select, width: 160) // `min-w-40`
        }
        let perServer = env.capabilities.contains("agentMcpServerUpdates")
        func turnOn(_ name: String) -> ButtonView {
            let b = ButtonView("Turn on", variant: .outline, size: .sm)
            b.isEnabled = canSwitch
            b.setAccessibilityLabel("Turn \(name) back on for agents in T3 Code")
            if let editDisabledReason { TooltipController.attach(to: b, text: editDisabledReason) }
            b.action = { [weak self] in self?.write(McpServerNames.offPatch(raw, name, off: false, perServer: perServer), env: env.id) }
            return b
        }
        var rows: [McpAgentServerRowView] = servers.map { server in
            let added = server.isInT3(configs)
            let unsupported = server.transport == nil
            let off = McpServerNames.isAgentServerOff(raw, server.name)
            let quiet = added || unsupported || off
            let row = McpAgentServerRowView(server, dimmed: quiet)
            if off { row.control = turnOn(server.name) }
            else if added { row.control = McpStatusLabel(icon: .check, dot: nil, text: "Added", tip: "Already in T3 Code.") }
            else if unsupported { row.control = McpStatusLabel(icon: nil, dot: \.warning, text: "Unsupported", tip: "Uses SSE, which T3 Code doesn't support.") }
            else {
                let add = ButtonView("Add", variant: .outline, size: .sm)
                add.isEnabled = canAdd
                add.setAccessibilityLabel("Add \(server.name) to T3 Code")
                if let editDisabledReason { TooltipController.attach(to: add, text: editDisabledReason) }
                add.action = { [weak self] in
                    self?.presentServerDialog(.importing(name: McpServerNames.suggest(server.name, taken: names), server: server))
                }
                row.control = McpControls.locked(add, reason: addLocked)
            }
            return row
        }
        rows += unlisted.map { name in
            let row = McpAgentServerRowView(AgentMcpServer(name: name, transport: nil, sources: []), dimmed: true)
            row.control = turnOn(name)
            return row
        }
        return make([McpAgentTableView(rows: rows)], filter: filter)
    }

    // MARK: Remembered tool approvals

    private func approvalsSection(_ raw: [String: JSONValue], env: SettingsScopeEnvironment) -> SettingsGroupView? {
        let ids = Set(projects.map(\.projectId))
        let approvals = CodexMcpToolApproval.all(raw).filter { !projectScoped || ids.contains($0.projectId) }
        guard !approvals.isEmpty else { return nil }
        let header = McpFoldHeader(title: "T3 Code tools", summary: "\(approvals.count) always allowed", open: approvalsOpen)
        header.action = { [weak self] in
            guard let self else { return }
            approvalsOpen.toggle()
            update()
        }
        var rows: [any SettingsGroupRow] = [header]
        if approvalsOpen {
            for a in approvals {
                let checkout = checkoutLabel(a.projectId, env: env.id) ?? a.projectId
                let provider = raw["providerInstances"]?[a.instanceId]?["displayName"]?.stringValue
                    ?? (a.instanceId == "codex" ? "Codex" : a.instanceId)
                let detail = "\(checkout) · \(provider)"
                let revoke = ButtonView("Revoke", variant: .outline, size: .sm)
                revoke.isEnabled = env.canWrite
                revoke.setAccessibilityLabel("Revoke approval for \(a.tool) · \(detail)")
                revoke.action = { [weak self] in self?.write(["revokeCodexMcpToolApprovals": .array([a.json])], env: env.id) }
                rows.append(SettingsRowView(title: a.tool, detail: detail, control: revoke))
            }
            let reset = ButtonView("Reset all", variant: .ghost, size: .sm)
            reset.isEnabled = env.canWrite
            reset.action = { [weak self] in self?.write(["revokeCodexMcpToolApprovals": .array(approvals.map(\.json))], env: env.id) }
            rows.append(McpTrailingRow(reset))
        }
        return headless("remembered-tool-approvals", rows)
    }

    // MARK: Actions

    private func save(_ patch: [String: JSONValue], env: String) async throws {
        guard let request = context.request else { return }
        let result = try await request(env, "server.updateSettings", .object(["patch": .object(patch)]))
        context.applySettings?(env, result)
    }

    private func write(_ patch: [String: JSONValue], env: String) {
        Task { [weak self] in
            do { try await self?.save(patch, env: env) }
            catch { self?.context.toast?("Couldn't save settings", "\(error)", .error) }
        }
    }

    private func presentServerDialog(_ mode: McpServerDialog.Mode) {
        guard let env = environment?.id else { return }
        let names = Set((settings?["mcpServers"]?.objectValue ?? [:]).keys)
        let dialog = McpServerDialog(mode: mode, names: names)
        let editing: Bool = if case .edit = mode { true } else { false }
        dialog.save = { [weak self] name, config, previous in
            guard let self, let request = context.request else { return "Not connected." }
            // T3's sign-in belongs to the server's address: a new one would strand the old grant, so it signs out first.
            if let old = previous?.url, config.transport.url != old {
                do { _ = try await request(env, McpGatewayRPC.signOut, McpGatewayRPC.signOutInput(name)) } catch { return "\(error)" }
            }
            do { try await save(["mcpServers": .object([name: config.json])], env: env) } catch { return "\(error)" }
            return nil
        }
        guard let host = context.presentDialog?(dialog) else { return }
        openDialog = dialog
        dialog.onCancel = { [weak host] in host?.close() }
        dialog.onClose = { [weak host] in host?.close() }
        dialog.onSaved = { [weak self, weak host] name, config in
            host?.close()
            guard let self else { return }
            context.toast?(editing ? "Saved \(name)" : "Added \(name)", nil, .success)
            if !editing, !config.transport.isStdio { signInNext = name }
            reload()
        }
        dialog.initialFocus = dialog.form.nameInput?.isEnabled == true ? dialog.form.nameInput : nil
    }

    /// `RemoveMcpServer`: confirm, sign an HTTP server out first (keeping grants other configs share), then drop its config.
    private func confirmRemove(_ name: String, source: McpRemoval.Source, env: String) {
        let dialog = DialogView(kind: .alertDialog, title: "Remove \(name)?", message: McpRemoval.message(source))
        let cancel = ButtonView("Cancel", variant: .outline)
        let remove = ButtonView("Remove", variant: .destructive)
        dialog.footerButtons = [cancel, remove]
        dialog.initialFocus = cancel
        guard let host = context.presentDialog?(dialog) else { return }
        var busy = false
        cancel.action = { [weak host] in if !busy { host?.close() } }
        dialog.onClose = { [weak host] in if !busy { host?.close() } }
        remove.action = { [weak self, weak host] in
            guard let self, !busy, let request = context.request else { return }
            busy = true
            remove.isEnabled = false; cancel.isEnabled = false
            let raw = settings ?? [:]
            let perServer = environment?.capabilities.contains("agentMcpServerUpdates") == true
            Task { [weak self] in
                var failure: String?
                do {
                    for step in McpRemoval.steps(name, source: source, settings: raw, perServer: perServer) {
                        switch step {
                        case let .signOut(input): _ = try await request(env, McpGatewayRPC.signOut, input)
                        case let .patch(patch): try await self?.save(patch, env: env)
                        }
                    }
                } catch { failure = "\(error)" }
                busy = false
                host?.close()
                guard let self else { return }
                if let failure { context.toast?("Couldn't remove \(name)", failure, .error) }
                else { context.toast?("Removed \(name)", nil, .success) }
                reload()
            }
        }
    }

    /// `useMcpSignInDialog` with `mcpGateway.signIn.start` and `.complete` (ToolsSettingsPanel.tsx:770-790).
    private func signIn(_ server: String, env: String, projectId: String?) {
        guard let request = context.request else { return }
        presentSignIn(server,
                      start: { try await request(env, McpGatewayRPC.signInStart, McpGatewayRPC.serverInput(server, projectId: projectId))["authorizationUrl"]?.stringValue },
                      complete: { url in _ = try await request(env, McpGatewayRPC.signInComplete,
                                                               McpGatewayRPC.completeInput(server, projectId: projectId, callbackUrl: url)) })
    }

    /// `McpSessionSignIn`: an agent's own server signs in through the session that reported it.
    private func sessionSignIn(_ server: String, env: String, threadId: String, providerThreadId: String) {
        guard let request = context.request else { return }
        let id = ThreadId(threadId)
        presentSignIn(server,
                      start: { try await request(env, McpSignInRPC.start, McpSignInRPC.startInput(threadId: id, providerThreadId: providerThreadId, server: server))["authorizationUrl"]?.stringValue },
                      complete: { url in _ = try await request(env, McpSignInRPC.complete,
                                                               McpSignInRPC.completeInput(threadId: id, providerThreadId: providerThreadId, server: server, callbackUrl: url)) })
    }

    private func presentSignIn(_ server: String, start: @escaping @MainActor () async throws -> String?, complete: @escaping @MainActor (String) async throws -> Void) {
        let dialog = McpSignInDialog(server: server)
        dialog.start = {
            do { return try await start() } catch { throw McpSignInDialog.Failure("\(error)") }
        }
        dialog.complete = { url in
            do { try await complete(url) } catch { throw McpSignInDialog.Failure("\(error)") }
        }
        // Only an http or https page opens, and only on a click.
        dialog.openURL = { [weak self] url in
            guard McpServerForm.isWebURL(url), let url = URL(string: url) else { return }
            self?.context.openURL?(url)
        }
        guard let host = context.presentDialog?(dialog) else { return }
        host.onDismiss = { [weak dialog] in dialog?.cancelPending() }
        dialog.onClose = { [weak host] in host?.close() }
        dialog.onSignedIn = { [weak self, weak host] in
            host?.close()
            self?.context.toast?("Signed in to \(server)", nil, .success)
            self?.reload()
        }
        dialog.begin()
    }

    private func signOut(_ server: String, env: String, projectId: String?) {
        guard let request = context.request else { return }
        signingOut.insert(server)
        update()
        Task { [weak self] in
            var failure: String?
            do { _ = try await request(env, McpGatewayRPC.signOut, McpGatewayRPC.serverInput(server, projectId: projectId)) } catch { failure = "\(error)" }
            guard let self else { return }
            self.signingOut.remove(server)
            if let failure { self.context.toast?("Couldn't sign out of \(server)", failure, .error) }
            else { self.context.toast?("Signed out of \(server)", nil, .success) }
            self.reload()
        }
    }
}

/// What removing a server does (`RemoveMcpServer`, ToolsSettingsPanel.tsx:628-668).
public enum McpRemoval {
    public enum Source: Sendable {
        /// The agent's own server: turned off for T3's sessions, its config left alone.
        case agent
        case settings(McpServerTransport)
        case project(String, label: String, McpServerTransport)
    }
    public enum Step: Equatable, Sendable {
        case signOut(JSONValue)
        case patch([String: JSONValue])
    }

    public static func steps(_ name: String, source: Source, settings: [String: JSONValue], perServer: Bool) -> [Step] {
        switch source {
        case .agent:
            return [.patch(McpServerNames.offPatch(settings, name, off: true, perServer: perServer))]
        case let .settings(transport):
            let remove = Step.patch(["mcpServers": .object([name: .null])])
            return transport.isStdio ? [remove] : [.signOut(McpGatewayRPC.signOutInput(name, removingFrom: .null)), remove]
        case let .project(id, _, transport):
            let remove = Step.patch(["removeProjectMcpServer": .object(["projectId": .string(id), "name": .string(name)])])
            return transport.isStdio ? [remove] : [.signOut(McpGatewayRPC.signOutInput(name, removingFrom: .string(id))), remove]
        }
    }

    public static func message(_ source: Source) -> String {
        switch source {
        case .agent:
            "Agents in T3 Code will stop loading this server. The original config stays in place. You can turn it back on under Found in your agents."
        case let .settings(t): t.isStdio ? "Agents stop getting it from T3 Code." : "T3 Code signs out unless another configuration uses this sign-in."
        case let .project(_, label, t):
            label + "\n" + (t.isStdio ? "Agents stop getting it from T3 Code." : "T3 Code signs out unless another configuration uses this sign-in.")
        }
    }
}

/// `McpGatewayOffRow`: `px-4 py-2.5`, the reason in `text-xs text-muted-foreground`, then `Open Labs`.
final class McpGatewayOffRow: DSView, SettingsGroupRow {
    let text = TextBlockView()
    let button: ButtonView

    init(text value: String, button: ButtonView) {
        self.button = button
        super.init(frame: .zero)
        text.text = value
        text.font = DSFont.ui(12)
        text.lineHeight = 16
        text.color = Themed.color(\.mutedForeground)
        addSubview(text)
        addSubview(button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func textWidth(_ width: CGFloat) -> CGFloat { max(0, width - 32 - 16 - button.intrinsicContentSize.width) }

    func height(forWidth width: CGFloat) -> CGFloat { 20 + max(button.intrinsicContentSize.height, text.height(forWidth: textWidth(width))) }

    override func layout() {
        super.layout()
        let b = button.intrinsicContentSize, w = textWidth(bounds.width)
        let th = text.height(forWidth: w)
        text.frame = NSRect(x: 16, y: (bounds.height - th) / 2, width: w, height: th)
        button.frame = NSRect(x: bounds.width - 16 - b.width, y: (bounds.height - b.height) / 2, width: b.width, height: b.height)
    }
}

/// `ServerGroupLabel` in its `h3`: `px-4 pt-2.5 pb-1 text-xs font-medium text-muted-foreground`.
final class McpServerGroupHeading: DSView, SettingsGroupRow {
    let label: LabelView

    init(_ title: String) {
        label = LabelView(title, font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        label.lineHeight = 16
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat) -> CGFloat { 10 + 16 + 4 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 16, y: 10, width: bounds.width - 32, height: 16)
    }
}

/// `McpServerIcon` (web/components/McpServerIcon.tsx): the server's data-URL icon, else a globe, or a terminal for a command.
final class McpServerIconView: DSView {
    private let image: NSImage?
    private let glyph: IconView?

    init(icon: String?, command: Bool, dimmed: Bool, size: CGFloat = 16) {
        image = icon.flatMap(Self.image)
        glyph = image == nil ? IconView(name: command ? .terminal : .globe, size: size, strokeColor: Themed.color(\.mutedForeground)) : nil
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        alphaValue = dimmed ? 0.55 : 1
        if let glyph { addSubview(glyph) } else {
            layer?.contents = image
            layer?.contentsGravity = .resizeAspect
            layer?.cornerRadius = 2 // `rounded-sm`
            layer?.masksToBounds = true
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { frame.size }
    override func layout() { super.layout(); glyph?.frame = bounds }

    /// A `data:` URL's image; anything else draws the glyph, so an icon never loads from the network.
    static func image(_ url: String) -> NSImage? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
        let meta = url[..<comma], payload = String(url[url.index(after: comma)...])
        let data = meta.hasSuffix(";base64") ? Data(base64Encoded: payload) : payload.removingPercentEncoding?.data(using: .utf8)
        return data.flatMap(NSImage.init(data:))
    }
}

/// `McpGatewayServerRow`: under 42rem the icon and name with its note badge, the address under it in `font-mono text-xs`
/// and the actions on the right. Wider, one line on `McpServerTableView`'s columns.
final class McpServerRowView: McpTableRow, SettingsGroupRow {
    let server: McpGatewayServer
    let icon: McpServerIconView
    let name: LabelView
    let address: LabelView
    private let dot = CALayer()
    private let noteLabel: LabelView?
    private var noteTip: TooltipController?
    private let tone: McpServerList.Tone?
    var control: NSView? { didSet { oldValue?.removeFromSuperview(); control.map(addSubview); needsLayout = true } }

    init(_ server: McpGatewayServer, command: Bool = false, usesHeaders: Bool = false, project: Bool = false) {
        self.server = server
        let turnedOff = server.unavailable == .turnedOff
        icon = McpServerIconView(icon: server.icon, command: command, dimmed: turnedOff)
        name = LabelView(server.name, font: DSFont.ui(14, weight: .medium),
                         color: turnedOff ? Themed.color(\.mutedForeground) : Themed.color(\.foreground))
        address = LabelView(server.summary, font: DSFont.mono(12), color: Themed.color(\.mutedForeground))
        let note = McpServerList.note(server, usesHeaders: usesHeaders)
        tone = note?.tone
        noteLabel = note.map { LabelView(McpServerList.copy($0.kind, project: project).label, font: DSFont.ui(12), color: Themed.color(\.mutedForeground)) }
        super.init(frame: .zero)
        name.lineHeight = 20
        address.lineHeight = 20
        addSubview(icon)
        addSubview(name)
        addSubview(address)
        TooltipController.attach(to: address, text: server.summary)
        if let noteLabel, let note {
            noteLabel.lineHeight = 20
            addSubview(noteLabel)
            noteTip = TooltipController.attach(to: noteLabel, text: McpServerList.copy(note.kind, project: project).detail)
            dot.cornerRadius = 4
            dot.actions = ["position": NSNull(), "bounds": NSNull()]
            layer?.addSublayer(dot)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// A managed policy locks this server: `BuildingIcon size-3.5` after the name, the reason in its tooltip
    /// (ToolsSettingsPanel.tsx:922-935).
    private var lock: IconView?
    var lockedReason: String? {
        didSet {
            lock?.removeFromSuperview()
            lock = lockedReason.map { reason in
                let v = IconView(name: .building, size: 14, strokeColor: Themed.color(\.mutedForeground))
                v.setAccessibilityElement(true)
                v.setAccessibilityRole(.image)
                v.setAccessibilityLabel(reason)
                addSubview(v)
                TooltipController.attach(to: v, text: reason)
                return v
            }
            needsLayout = true
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        width >= McpTableView.wideWidth ? 12 + max(20, control?.intrinsicContentSize.height ?? 0) : 8 + 20 + 2 + 20 + 8
    }

    /// The note badge: its dot, `gap-1.5` and the label. 0 without one.
    var noteWidth: CGFloat { noteLabel.map { 8 + 6 + ceil($0.textWidth) + 1 } ?? 0 }
    /// The table's note and action columns, each as wide as its widest cell; no action column for a read-only reader.
    var columnWidths: (note: CGFloat, action: CGFloat?) = (0, nil)

    override func updateLayer() {
        super.updateLayer()
        let color: NSColor = switch tone {
        case .ready?: Themed.color(\.mutedForeground, 0.45)
        case .muted?: Themed.color(\.mutedForeground, 0.3)
        case .warning?: Themed.color(\.warning)
        case .error?: Themed.color(\.destructive)
        case nil: .clear
        }
        dot.backgroundColor = color.cgColor(in: self)
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 16
        if let control {
            let s = control.intrinsicContentSize
            control.frame = NSRect(x: right - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
            right -= s.width + 12
        }
        if let c = McpServerTableView.columns(width: bounds.width, note: columnWidths.note, action: columnWidths.action) {
            let y = (bounds.height - 20) / 2
            icon.frame = NSRect(x: 16, y: y + 2, width: 16, height: 16)
            let nameWidth = min(ceil(name.textWidth) + 1, 208 - 24 - (lock == nil ? 0 : 8 + 14))
            name.frame = NSRect(x: 40, y: y, width: nameWidth, height: 20)
            lock?.frame = NSRect(x: 40 + nameWidth + 8, y: y + 3, width: 14, height: 14)
            // Without a note the address also takes the note's column (`col-span-2`).
            let end = noteLabel == nil ? c.note + c.noteWidth : c.note - 16
            address.frame = NSRect(x: c.address, y: y, width: max(0, end - c.address), height: 20)
            dot.frame = CGRect(x: c.note, y: y + 6, width: 8, height: 8)
            noteLabel?.frame = NSRect(x: c.note + 14, y: y, width: max(0, noteWidth - 14), height: 20)
            return
        }
        let textWidth = max(0, right - 16)
        icon.frame = NSRect(x: 16, y: 8 + 2, width: 16, height: 16)
        let nameX: CGFloat = 16 + 16 + 8
        let lockWidth: CGFloat = lock == nil ? 0 : 14 + 8
        let noteWidth = noteLabel.map { ceil($0.textWidth) + 1 + 8 + 6 } ?? 0
        let nameWidth = min(ceil(name.textWidth) + 1, max(0, right - nameX - noteWidth - lockWidth - 8))
        name.frame = NSRect(x: nameX, y: 8, width: nameWidth, height: 20)
        lock?.frame = NSRect(x: nameX + nameWidth + 8, y: 8 + 3, width: 14, height: 14)
        if let noteLabel {
            let x = nameX + nameWidth + lockWidth + 8
            dot.frame = CGRect(x: x, y: 8 + 6, width: 8, height: 8)
            noteLabel.frame = NSRect(x: x + 14, y: 8, width: max(0, min(ceil(noteLabel.textWidth) + 1, right - x - 14)), height: 20)
        }
        address.frame = NSRect(x: 16, y: 30, width: textWidth, height: 20)
    }
}

/// A row of `Found in your agents` in T3's narrow layout: icon and name, the address or `SSE transport`, then the agents
/// whose configs name it (`text-xs`, the files in a tooltip), with the action on the right.
final class McpAgentServerRowView: McpTableRow, SettingsGroupRow {
    let server: AgentMcpServer
    let icon: McpServerIconView
    let name: LabelView
    let address: LabelView?
    let sources: LabelView?
    var control: NSView? { didSet { oldValue?.removeFromSuperview(); control.map(addSubview); needsLayout = true } }

    init(_ server: AgentMcpServer, dimmed: Bool) {
        self.server = server
        icon = McpServerIconView(icon: server.icon, command: server.transport?.isStdio == true, dimmed: dimmed)
        name = LabelView(server.name, font: DSFont.ui(14, weight: .medium), color: Themed.color(dimmed ? \.mutedForeground : \.foreground))
        if let summary = server.transport?.summary {
            address = LabelView(summary, font: DSFont.mono(12), color: Themed.color(\.mutedForeground))
        } else if server.unsupported == "sse" {
            address = LabelView("SSE transport", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        } else { address = nil }
        sources = server.sources.isEmpty ? nil
            : LabelView(AgentMcpServer.sourcesCompact(server.sources), font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        name.lineHeight = 20
        [icon, name].forEach(addSubview)
        if let address { address.lineHeight = 20; addSubview(address); TooltipController.attach(to: address, text: address.text) }
        if let sources { sources.lineHeight = 20; addSubview(sources); TooltipController.attach(to: sources, text: AgentMcpServer.sourcesDetail(server.sources)) }
        // `AgentIcons` (ToolsSettingsPanel.tsx:1465-1490): each agent's logo once, `size-3.5 gap-1`, at 60% when dimmed.
        var drivers: [AgentMcpServer.Source] = []
        for s in server.sources where !drivers.contains(where: { $0.driver == s.driver }) { drivers.append(s) }
        logos = drivers.map { s in
            let v = ProviderIcon.glyphDrivers.contains(s.driver)
                ? ProviderIcon.make(driver: s.driver, displayName: s.agent, size: 14)
                : IconView(name: .bot, size: 14, strokeColor: Themed.color(\.mutedForeground))
            v.setAccessibilityElement(false)
            v.alphaValue = dimmed ? 0.6 : 1
            addSubview(v)
            return v
        }
    }

    private var logos: [NSView] = []

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var lines: Int { 1 + (address == nil ? 0 : 1) + (sources == nil ? 0 : 1) }
    func height(forWidth width: CGFloat) -> CGFloat {
        if width >= McpTableView.wideWidth { return 12 + max(20, control?.intrinsicContentSize.height ?? 0) }
        return 16 + CGFloat(lines) * 20 + CGFloat(lines - 1) * 2
    }

    /// The action column's width, the widest action in the table (`max-content` on a subgrid).
    var actionWidth: CGFloat = 0

    override func layout() {
        super.layout()
        if let columns = McpAgentTableView.columns(width: bounds.width, action: actionWidth) {
            layoutWide(columns)
            return
        }
        var right = bounds.width - 16
        if let control {
            let s = control.intrinsicContentSize
            control.frame = NSRect(x: right - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
            right -= s.width + 12
        }
        let w = max(0, right - 16)
        let top = (bounds.height - (CGFloat(lines) * 20 + CGFloat(lines - 1) * 2)) / 2
        icon.frame = NSRect(x: 16, y: top + 2, width: 16, height: 16)
        name.frame = NSRect(x: 40, y: top, width: max(0, right - 40), height: 20)
        var y = top + 22
        if let address { address.frame = NSRect(x: 16, y: y, width: w, height: 20); y += 22 }
        if let sources {
            var x: CGFloat = 16
            for logo in logos { logo.frame = NSRect(x: x, y: y + 3, width: 14, height: 14); x += 14 + 4 }
            if !logos.isEmpty { x += 2 } // the line's `gap-1.5` after the icons' `gap-1` (:1349)
            sources.frame = NSRect(x: x, y: y, width: max(0, 16 + w - x), height: 20)
        }
    }

    private func layoutWide(_ c: McpAgentTableView.Columns) {
        let y = (bounds.height - 20) / 2
        if let control {
            let s = control.intrinsicContentSize
            control.frame = NSRect(x: c.action + c.actionWidth - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        }
        icon.frame = NSRect(x: c.server, y: y + 2, width: 16, height: 16)
        name.frame = NSRect(x: c.server + 24, y: y, width: max(0, c.address - 16 - c.server - 24), height: 20)
        address?.frame = NSRect(x: c.address, y: y, width: c.from - 16 - c.address, height: 20)
        var x = c.from
        for logo in logos { logo.frame = NSRect(x: x, y: y + 3, width: 14, height: 14); x += 14 + 4 }
        if !logos.isEmpty { x += 2 }
        sources?.frame = NSRect(x: x, y: y, width: max(0, c.from + c.fromWidth - x), height: 20)
    }
}

/// `Found in your agents` at 42rem and wider (`AGENT_GRID`, ToolsSettingsPanel.tsx:78-81 and 1285-1305 at 6316): the rows
/// share four columns, Server `13rem`, Address or command `minmax(0,1fr)`, From `minmax(9rem,11.5rem)` and the action,
/// `gap-x-4` inside `px-4`, under a header row (`px-4 py-2 text-xs text-muted-foreground/75 border-b`). Narrower, each
/// row stacks its lines and the header hides.
final class McpAgentTableView: McpTableView {
    struct Columns: Equatable {
        var server: CGFloat, address: CGFloat, from: CGFloat, fromWidth: CGFloat, action: CGFloat, actionWidth: CGFloat
    }

    /// The grid's columns for a row `width` wide, or nil under 42rem.
    static func columns(width: CGFloat, action: CGFloat) -> Columns? {
        guard width >= wideWidth else { return nil }
        let inner = width - 32, gaps: CGFloat = 48, server: CGFloat = 208
        // `minmax(9rem,11.5rem)` grows to its limit before the `1fr` column takes what is left.
        let fromWidth = max(144, min(184, inner - gaps - server - action))
        let addressWidth = max(0, inner - gaps - server - action - fromWidth)
        let address = 16 + server + 16
        let from = address + addressWidth + 16
        return Columns(server: 16, address: address, from: from, fromWidth: fromWidth, action: from + fromWidth + 16, actionWidth: action)
    }

    private let action: CGFloat

    init(rows: [McpAgentServerRowView]) {
        action = rows.map { $0.control?.intrinsicContentSize.width ?? 0 }.max() ?? 0
        for row in rows { row.actionWidth = action }
        super.init(rows: rows, headings: ["Server", "Address or command", "From"])
    }

    override func headingSpans(width: CGFloat) -> [ClosedRange<CGFloat>]? {
        guard let c = Self.columns(width: width, action: action) else { return nil }
        return [c.server...(c.address - 16), c.address...(c.from - 16), c.from...(c.from + c.fromWidth)]
    }
}

/// `MCP servers` at 42rem and wider (`TOOLS_GRID_ACTIONS` and `TOOLS_GRID_READONLY`, ToolsSettingsPanel.tsx:74-77 and
/// 521-577 at 6316): Server `13rem`, Address or command `minmax(0,1fr)`, the note and, for someone who can manage the
/// servers, the actions, both as wide as their widest cell. A group's heading runs across every column.
final class McpServerTableView: McpTableView {
    struct Columns: Equatable {
        var address: CGFloat, note: CGFloat, noteWidth: CGFloat, actionWidth: CGFloat?
    }

    static func columns(width: CGFloat, note: CGFloat, action: CGFloat?) -> Columns? {
        guard width >= wideWidth else { return nil }
        let end = width - 16 - (action.map { $0 + 16 } ?? 0)
        return Columns(address: 16 + 208 + 16, note: end - note, noteWidth: note, actionWidth: action)
    }

    init(rows: [any SettingsGroupRow]) {
        let servers = rows.compactMap { $0 as? McpServerRowView }
        let note = servers.map(\.noteWidth).max() ?? 0
        let action = servers.compactMap { $0.control?.intrinsicContentSize.width }.max()
        for row in servers { row.columnWidths = (note, action) }
        super.init(rows: rows, headings: ["Server", "Address or command"])
    }

    override func headingSpans(width: CGFloat) -> [ClosedRange<CGFloat>]? {
        guard width >= Self.wideWidth else { return nil }
        return [16...224, 240...max(240, width - 16)]
    }
}

/// A row of either table: `hover:bg-muted/25 transition-colors`, the last one rounded like its card (`last:rounded-b-xl`).
class McpTableRow: DSView {
    private let hover = CALayer()
    var isLast = false { didSet { if isLast != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        hover.opacity = 0
        hover.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
        layer?.insertSublayer(hover, at: 0)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ on: Bool) {
        let to: Float = on ? 1 : 0
        guard hover.opacity != to else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = hover.presentation()?.opacity ?? hover.opacity
        fade.duration = Motion.Durations.default
        fade.timingFunction = Motion.easeInOut
        hover.opacity = to
        hover.add(fade, forKey: "hover")
    }

    override func updateLayer() {
        super.updateLayer()
        hover.backgroundColor = Themed.color(\.muted, 0.25).cgColor(in: self)
        hover.cornerRadius = isLast ? DesignGeometry.radius(14, in: self) - 1 : 0
        hover.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    override func layout() { super.layout(); hover.frame = bounds }
}

/// What both tables share: a header row from 42rem (`px-4 py-2 text-xs text-muted-foreground/75 border-b`), then rows at
/// least `min-h-10.5` tall, their `border-t` included.
class McpTableView: DSView, SettingsGroupRow {
    static let wideWidth: CGFloat = 672
    let rows: [any SettingsGroupRow]
    private let headings: [LabelView]
    private var dividers: [CALayer] = []

    init(rows: [any SettingsGroupRow], headings: [String]) {
        self.rows = rows
        self.headings = headings.map { LabelView($0, font: DSFont.ui(12), color: Themed.color(\.mutedForeground, 0.75)) }
        super.init(frame: .zero)
        for row in rows { addSubview(row) }
        (rows.last as? McpTableRow)?.isLast = true
        for h in self.headings { h.lineHeight = 16; h.setAccessibilityElement(false); addSubview(h) }
        dividers = rows.map { _ in
            let l = CALayer()
            l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(l)
            return l
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Where each heading starts and ends, or nil under 42rem, where the header hides.
    func headingSpans(width: CGFloat) -> [ClosedRange<CGFloat>]? { nil }

    private static let headerHeight: CGFloat = 32

    /// A `border-t` above row `i`: none on the first, nor on a server right under its group's heading.
    private func divided(_ i: Int) -> Bool { i > 0 && !(rows[i - 1] is McpServerGroupHeading) }

    /// A row's height without its border.
    private func rowHeight(_ i: Int, width: CGFloat) -> CGFloat {
        let h = rows[i].height(forWidth: width)
        return rows[i] is McpServerGroupHeading ? h : max(h, divided(i) ? 41 : 42)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        rows.indices.reduce(width >= Self.wideWidth ? Self.headerHeight + 1 : 0) {
            $0 + rowHeight($1, width: width) + (divided($1) ? 1 : 0)
        }
    }

    override func updateLayer() {
        super.updateLayer()
        let color = SettingsGroupView.dividerColor(dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark)).cgColor(in: self)
        for d in dividers { d.backgroundColor = color }
    }

    override func layout() {
        super.layout()
        let spans = headingSpans(width: bounds.width)
        var y: CGFloat = 0
        for h in headings { h.isHidden = spans == nil }
        if let spans {
            for (h, s) in zip(headings, spans) { h.frame = NSRect(x: s.lowerBound, y: 8, width: s.upperBound - s.lowerBound, height: 16) }
            y = Self.headerHeight
        }
        for (i, row) in rows.enumerated() {
            // The header's `border-b`, then each later row's `border-t`.
            let line = divided(i) || (i == 0 && spans != nil)
            dividers[i].isHidden = !line
            if line {
                dividers[i].frame = CGRect(x: 0, y: y, width: bounds.width, height: 1)
                y += 1
            }
            let h = rowHeight(i, width: bounds.width)
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h
        }
    }
}

/// `Added` with a check, or `Unsupported` with a warning dot (`text-xs leading-5 text-muted-foreground`), with a tooltip.
final class McpStatusLabel: DSView {
    private let glyph: NSView
    private let label: LabelView
    init(icon: IconName?, dot: KeyPath<Palette, TokenColor>?, text: String, tip: String) {
        glyph = icon.map { IconView(name: $0, size: 14, strokeColor: Themed.color(\.mutedForeground)) } ?? McpDot(dot ?? \.warning)
        label = LabelView(text, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        label.lineHeight = 20
        addSubview(glyph); addSubview(label)
        TooltipController.attach(to: self, text: tip)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    private var glyphSize: CGFloat { glyph is McpDot ? 8 : 14 }
    private var gap: CGFloat { glyph is McpDot ? 6 : 4 }
    override var intrinsicContentSize: NSSize { NSSize(width: glyphSize + gap + ceil(label.textWidth) + 1, height: 20) }
    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: 0, y: (20 - glyphSize) / 2, width: glyphSize, height: glyphSize)
        label.frame = NSRect(x: glyphSize + gap, y: 0, width: bounds.width - glyphSize - gap, height: 20)
    }
}

/// A `size-2 rounded-full` dot in a theme color.
final class McpDot: DSView {
    let color: KeyPath<Palette, TokenColor>
    init(_ color: KeyPath<Palette, TokenColor>) { self.color = color; super.init(frame: NSRect(x: 0, y: 0, width: 8, height: 8)) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 8, height: 8) }
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = Themed.color(color).cgColor(in: self)
    }
}

/// Controls side by side, vertically centered, as a row's action column.
final class McpControls: DSView {
    let views: [NSView]
    let gap: CGFloat
    init(_ views: [NSView], gap: CGFloat) {
        self.views = views; self.gap = gap
        super.init(frame: .zero)
        views.forEach(addSubview)
    }

    /// `ManagedControl` (ManagedPolicy.tsx:11-37): the controls go inert at half opacity and the group explains why.
    static func locked(_ view: NSView, reason: String?) -> NSView {
        guard let reason else { return view }
        let group = McpControls([view], gap: 0)
        func disable(_ v: NSView) {
            if let b = v as? ButtonView { b.isEnabled = false }
            v.subviews.forEach(disable)
        }
        disable(view)
        view.alphaValue = 0.5
        group.setAccessibilityElement(true)
        group.setAccessibilityRole(.group)
        group.setAccessibilityLabel(reason)
        TooltipController.attach(to: group, text: reason)
        return group
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let sizes = views.map(\.intrinsicContentSize)
        return NSSize(width: sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, views.count - 1)) * gap, height: sizes.map(\.height).max() ?? 0)
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for v in views {
            let s = v.intrinsicContentSize
            v.frame = NSRect(x: x, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
            x += s.width + gap
        }
    }
}

/// A control at a set width, such as the agent filter's `min-w-40` select.
final class McpFixedWidth: DSView {
    let view: NSView
    let width: CGFloat
    init(_ view: NSView, width: CGFloat) { self.view = view; self.width = width; super.init(frame: .zero); addSubview(view) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: width, height: view.intrinsicContentSize.height) }
    override func layout() { super.layout(); view.frame = bounds }
}

/// The empty `size-7` slot that keeps a server without a config's actions aligned.
final class McpSpacer: DSView {
    let width: CGFloat
    init(width: CGFloat) { self.width = width; super.init(frame: .zero) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: width, height: width) }
}

/// `FoldedSettingsSection` with its header inside the card: a chevron, the title in `font-medium` and the summary in
/// `text-xs text-muted-foreground`, `min-h-11`.
final class McpFoldHeader: ControlView, SettingsGroupRow {
    let title: LabelView
    let summary: LabelView
    let chevron: IconView
    init(title t: String, summary s: String, open: Bool) {
        title = LabelView(t, font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
        summary = LabelView(s, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        chevron = IconView(name: .chevronRight, size: 16, strokeColor: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        scalesWhenPressed = false
        title.lineHeight = 20; summary.lineHeight = 16
        [chevron, title, summary].forEach(addSubview)
        chevron.setRotation(open ? 90 : 0, motion: .none)
        setAccessibilityRole(.button)
        setAccessibilityLabel(t)
        setAccessibilityExpanded(open)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { 44 }
    override func layout() {
        super.layout()
        chevron.frame = NSRect(x: 16, y: 14, width: 16, height: 16)
        let tw = ceil(title.textWidth) + 1
        title.frame = NSRect(x: 40, y: 12, width: tw, height: 20)
        summary.frame = NSRect(x: 40 + tw + 8, y: 14, width: max(0, bounds.width - 40 - tw - 8 - 16), height: 16)
    }
}

/// `flex justify-end px-3 py-2 sm:px-4`: one button at the card's right.
final class McpTrailingRow: DSView, SettingsGroupRow {
    let button: ButtonView
    init(_ button: ButtonView) { self.button = button; super.init(frame: .zero); addSubview(button) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func height(forWidth width: CGFloat) -> CGFloat { 16 + button.intrinsicContentSize.height }
    override func layout() {
        super.layout()
        let s = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - 16 - s.width, y: 8, width: s.width, height: s.height)
    }
}

/// The settings nav's warning (SettingsSidebarNav.tsx:476-505): `SidebarMenuButton size="lg"` with a warning
/// `CircleAlertIcon`, the count in `text-xs leading-tight`, and the environment's name under it when several have one.
public final class McpAttentionNavRow: DSView {
    public struct Issue: Equatable, Sendable {
        public var environmentId: String, label: String, count: Int
        public init(environmentId: String, label: String, count: Int) { self.environmentId = environmentId; self.label = label; self.count = count }
    }
    static let height: CGFloat = 48
    let issue: Issue
    private let hover = HoverFillControl(fill: Themed.color(\.sidebarRowHover, sidebar: true))
    private let icon = IconView(name: .circleAlert, size: 16, strokeColor: Themed.color(\.warning))
    let message: TextBlockView
    private let label: LabelView?
    var action: (@MainActor () -> Void)? { get { hover.action } set { hover.action = newValue } }

    init(_ issue: Issue, showsLabel: Bool) {
        self.issue = issue
        let text = McpStartupFailure.attentionText(issue.count)
        message = TextBlockView(text, font: DSFont.ui(12), lineHeight: 15, color: Themed.color(\.sidebarForeground, sidebar: true))
        label = showsLabel ? LabelView(issue.label, font: DSFont.ui(12), color: Themed.color(\.sidebarMutedForeground, sidebar: true)) : nil
        super.init(frame: .zero)
        hover.layer?.cornerRadius = 6
        hover.setAccessibilityRole(.button)
        hover.setAccessibilityLabel(showsLabel ? "\(text) (\(issue.label))" : text)
        label?.lineHeight = 15
        [hover, icon, message].forEach(addSubview)
        label.map(addSubview)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override func layout() {
        super.layout()
        hover.frame = bounds
        icon.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let w = max(0, bounds.width - 32 - 8)
        let mh = min(30, message.height(forWidth: w)), total = mh + (label == nil ? 0 : 15)
        message.frame = NSRect(x: 32, y: (bounds.height - total) / 2, width: w, height: mh)
        label?.frame = NSRect(x: 32, y: message.frame.maxY, width: w, height: 15)
    }
}
