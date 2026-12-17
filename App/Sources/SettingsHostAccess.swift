import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol

/// What Settings > Connections reads from each environment it shows: the descriptor (machine,
/// capabilities) and this client's session there (`GET /api/auth/session`, the permission list).
struct HostInfo {
    var descriptor: EnvironmentDescriptor?
    var session: AuthSessionState?
    var sessionError: String?
}

/// The host side of Settings > Connections: "This machine" rows, the T3 Connect preferences, the Icon
/// submenu, the Permissions panels and "Authorized clients" (ConnectionsSettings.tsx:2034-3776).
///
/// CandyWrapper never restarts or reconfigures the T3 server process. Rows that T3 Code's desktop app
/// changes through its bridge (Local environment, Network access, Tailscale HTTPS, the T3 Connect link
/// switch) show their state and stay disabled with `bridgeTooltip`. Changes the server applies itself
/// go through its own API: `server.updateSettings` for the icon, `/api/connect/preferences`, and the
/// `/api/auth/*` pairing and revoke routes.
extension SettingsController {
    // ponytail: one tooltip for every bridge-only control; split it per row if users ask what each needs
    static let bridgeTooltip = "Only the T3 Code app can change this. It restarts the server."
    static let linkTooltip = "Only the T3 Code app can link this environment to T3 Connect."

    // MARK: Loading

    /// Page opened: read every connected environment's descriptor and session, the primary's T3 Connect
    /// link, and follow its pairing links and client sessions.
    func startHostAccess() {
        hosts = [:]
        hostLoads = []
        accessShown = false
        linkState = nil
        linkError = nil
        accessLoaded = false
        accessError = nil
        access = AuthAccessSnapshot()
        peerLinks = [:]
        forgettingLinks = []
        loadHosts()
    }

    /// `useRelativeTimeTick(1_000)`: expiry and connected-for labels count down. Only the access
    /// section has them, so only it is rebuilt, and the page updates only when a label changed.
    /// The tick runs only while Connections shows in a visible window and there is a link or session to
    /// count; nothing runs otherwise. Back in view, the labels catch up once before the first tick.
    func updateAccessTicker() {
        let visible = window?.occlusionState.contains(.visible) == true
        let live = isOpen && section == .access && visible
            && (!access.pairingLinks.isEmpty || !access.clientSessions.isEmpty)
        if live, ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAccess() }
            }
            ticker?.tolerance = 0.2
            refreshAccess()
        } else if !live {
            ticker?.invalidate()
            ticker = nil
        }
    }

    /// Page closed: the stream stops and created credentials are forgotten (T3 keeps them only while the
    /// page is open).
    func stopHostAccess() {
        accessTask?.cancel()
        accessTask = nil
        ticker?.invalidate()
        ticker = nil
        linkPoll?.invalidate()
        linkPoll = nil
        credentials = [:]
        accessSettingsSaved = [:]
    }

    /// Reads hosts that are connected and not read yet. Called on each refresh, so a machine that
    /// connects while the page is open gets its permissions.
    func loadHosts() {
        guard isOpen else { return }
        // Development `--server` pairs have no saved record.
        let ids = ([environments.primaryId].compactMap { $0 } + environments.environmentIds + environments.saved.map(\.environmentId))
        for id in ids where hosts[id] == nil && !hostLoads.contains(id) && environments.state(id)?.status == .connected {
            guard let shell = environments.session(id) else { continue }
            hostLoads.insert(id)
            let http = shell.http, token = shell.token
            Task {
                async let d = try? http.descriptor()
                var info = HostInfo()
                do { info.session = try await http.session(token: token) }
                catch { info.sessionError = "Could not read this environment's permissions. \(error)" }
                info.descriptor = await d
                hostLoads.remove(id)
                guard isOpen else { return }
                hosts[id] = info
                if id == environments.primaryId, let machine = info.descriptor?.platform?.machine { environments.setDetectedMachine(id, machine) }
                if id == accessId { hostReady() }
                loadPeerLinks()
                refreshPage()
            }
        }
    }

    /// The primary's session is known: read the link state and subscribe to access changes as its
    /// permissions allow.
    private func hostReady() {
        guard let id = accessId, let session = hosts[id]?.session else { return }
        if session.grants(AuthScopes.relayRead), t3.loaded { loadLinkState() }
        if session.grants(AuthScopes.accessRead), accessTask == nil, let shell = environments.session(id) {
            let env = id
            accessTask = shell.supervisor.subscribe("subscribeAuthAccess", payload: { .object([:]) }, handler: { [weak self] event in
                guard case .value(let json) = event else { return }
                await MainActor.run {
                    guard let self, self.accessId == env else { return }
                    do {
                        try self.access.apply(json)
                        self.accessLoaded = true
                        self.updateAccessTicker()
                    } catch {
                        self.accessError = "Could not read authorized clients."
                    }
                    self.refreshPage()
                }
            })
        }
    }

    func loadLinkState() {
        guard let id = accessId, let shell = environments.session(id), !linkLoading else { return }
        linkLoading = true
        let http = shell.http, token = shell.token
        Task {
            let result = await Result { try await http.cloudLinkState(token: token) }
            // The picker may have moved to another environment while this was in flight.
            guard accessId == id else { return }
            switch result {
            case .success(let state): linkState = state; linkError = nil
            case .failure(let error): linkError = Self.message(error, fallback: "Could not read T3 Connect link state.")
            }
            linkLoading = false
            updateLinkPoll()
            refreshPage()
        }
    }

    /// The server rechecks reachability when the tunnel's readiness changes, so T3 rereads the link state
    /// every 30 s while the row is mounted (SavedEnvironmentRows.tsx:489-494). Here the timer runs only
    /// while the Connections page shows an active tunnel, the only time the reachability line shows.
    /// A hidden, minimized or covered window holds nothing: the poll stops and, back in view, rereads once.
    /// The same occlusion observer re-arms the access ticker (`updateAccessTicker`).
    func updateLinkPoll() {
        if linkPollVisibility == nil, let window {
            linkPollVisibility = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.updateAccessTicker()
                    let wasPolling = self.linkPoll != nil
                    self.updateLinkPoll()
                    if !wasPolling, self.linkPoll != nil { self.loadLinkState() }
                }
            }
        }
        let visible = window?.occlusionState.contains(.visible) == true
        let live = isOpen && section == .access && linkState?.tunnelActive == true && visible
        if live, linkPoll == nil {
            linkPoll = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.loadLinkState() }
            }
            linkPoll?.tolerance = 3
        } else if !live {
            linkPoll?.invalidate()
            linkPoll = nil
        }
    }

    // MARK: Access environment

    /// `useAccessEnvironment`'s candidates: the primary, the requested environment and every switched-on saved one.
    var accessCandidates: [AccessEnvironment.Candidate] {
        let scope = pageContext.scope
        // A development `--server` pair has no saved record and is always on.
        let ids = ([environments.primaryId].compactMap { $0 } + environments.environmentIds + environments.saved.map(\.environmentId)).filter { id in
            id == environments.primaryId || id == accessSelection || (environments.saved.first { $0.environmentId == id }?.enabled ?? true)
        }
        return ids.reduce(into: []) { list, id in
            guard !list.contains(where: { $0.id == id }) else { return }
            let entry = scope.environments.first { $0.id == id }
            let label = entry.map(scope.environmentLabel) ?? (id == environments.primaryId ? primaryDescriptor?.label : nil) ?? environments.label(id) ?? id
            list.append(.init(id: id, label: label, machine: environments.machine(id) ?? hosts[id]?.descriptor?.platform?.machine ?? "server",
                              connected: environments.state(id)?.status == .connected))
        }
    }

    /// The environment Sharing & access shows (`resolveAccessEnvironmentId`).
    var accessId: String? { AccessEnvironment.resolve(primary: environments.primaryId, candidates: accessCandidates, selected: accessSelection) }

    /// The picker chose an environment. T3 remounts the page on a new key, so nothing carries over: the access
    /// stream, created credentials, pending revokes and the T3 Connect link state start again for the new one.
    func pickAccessEnvironment(_ id: String) {
        let before = accessId
        accessSelection = id
        guard accessId != before else { return }
        resetAccessEnvironment()
    }

    /// The toast's Review, or any link to Access for an environment (`/settings/access?machine=`).
    func openAccess(for environmentId: String?) {
        if isOpen, section == .access {
            pickAccessEnvironment(environmentId ?? environments.primaryId ?? "")
        } else {
            pendingAccessMachine = environmentId
            open(.access)
        }
    }

    /// Access came on screen: it opens on the link's environment, or the primary.
    func accessDidShow() {
        accessSelection = pendingAccessMachine
        pendingAccessMachine = nil
        resetAccessEnvironment()
    }

    private func resetAccessEnvironment() {
        accessTask?.cancel()
        accessTask = nil
        access = AuthAccessSnapshot()
        accessLoaded = false
        accessError = nil
        linkState = nil
        linkError = nil
        linkLoading = false
        credentials = [:]
        accessSettingsSaved = [:]
        revokingLink = nil
        revokingClient = nil
        revokingOthers = false
        connectDeviceBusy = nil
        updateAccessTicker()
        updateLinkPoll()
        if let id = accessId, hosts[id] != nil { hostReady() } else { loadHosts() }
        refreshPage()
    }

    // MARK: Model

    private func session(_ id: String) -> AuthSessionState? { hosts[id]?.session }
    private func grants(_ id: String?, _ scope: String) -> Bool { id.flatMap { session($0)?.grants(scope) } ?? false }

    /// "This machine" in T3 desktop's order (ConnectionsSettings.tsx:3613-3734).
    func machineModel(_ id: String, descriptor d: EnvironmentDescriptor?) -> ConnectionsPageModel.Machine {
        let url = environments.routeInUse(id).map(EnvironmentRowStatus.displayURL)
        // The welcome's descriptor follows a restart; the HTTP one is read when Settings opens.
        let version = serverUpdates?.descriptor(id)?.serverVersion ?? d?.serverVersion
        let line = [version, url].compactMap { $0 }.joined(separator: " · ")
        let canMaintain = grants(id, AuthScopes.environmentMaintain)
        let canReadRelay = grants(id, AuthScopes.relayRead)
        let canManageRelay = grants(id, AuthScopes.relayWrite)
        var rows: [ConnectionsPageModel.HostRow] = []
        // `LocalEnvironmentSetting`: CandyWrapper is talking to the local server, so it is on.
        rows.append(.init(id: "local-environment", title: "Local environment",
                          detail: "Run agents on this computer. Turn off to use \(ThemeRuntime.appName(dark: NSApp.effectiveAppearance.isDark)) only with remote environments.",
                          control: .toggle(.init(isOn: true, isEnabled: false, tooltip: Self.bridgeTooltip, label: "Local environment"))))
        // `canManageLocalBackend` (5258 ConnectionsSettings.tsx:438, :1342-1398): the version and network rows belong to
        // the backend this app runs; another environment shows its T3 Connect and preview tunnel rows only.
        if canMaintain, id == environments.primaryId {
            rows.append(versionRow(id, line: line, known: version != nil, label: d?.label ?? environments.label(id)))
            rows.append(networkAccessRow(id))
            rows.append(tailscaleRow())
        }
        if canReadRelay || canManageRelay { rows += cloudRows(canReadRelay: canReadRelay, canManageRelay: canManageRelay) }
        if id == environments.primaryId, let row = mcpURLRow(id) { rows.append(row) }
        if let row = previewTunnelRow(id, descriptor: d) { rows.append(row) }
        var machine = ConnectionsPageModel.Machine(label: d?.label ?? environments.label(id) ?? "This machine",
                                                   machine: environments.machine(id) ?? d?.platform?.machine ?? "desktop",
                                                   rows: rows, permissions: permissions(id, routeContext: false), iconMenu: iconMenu(id))
        machine.pinned = environments.saved.first { $0.environmentId == id }?.pinned
        machine.renameBlocked = renameBlocked(id)
        return machine
    }

    /// The `Version` row (ConnectionsSettings.tsx:3655-3700): the update's progress in place of the version
    /// line, then "Update to <version>", "Retry update", the manual path, or "Up to date".
    private func versionRow(_ id: String, line: String, known: Bool, label: String?) -> ConnectionsPageModel.HostRow {
        let state = serverUpdates?.state(id) ?? .idle
        if let runtime = serverUpdates?.ownRuntimeState(id) {
            let look = DesktopUpdateLogic.settingsButton(runtime)
            return .init(id: "version", title: "Version", detail: "\(line)\n\(DesktopUpdateLogic.buttonTooltip(runtime))",
                control: .update(look.label, enabled: !look.disabled && serverUpdates?.canUpdate(id) == true))
        }
        let serverLabel = label.map { "\($0) server" } ?? "server"
        var control: ConnectionsPageModel.HostRow.Control = .none
        if let updates = serverUpdates, updates.mismatch(id) != nil, !state.isRunning, let denial = updates.updatesDenial(id) {
            // A policy that turns updates off: only its words, muted (ServerUpdateAction.tsx:361-370).
            control = .text(denial)
        } else if let updates = serverUpdates, let mismatch = updates.mismatch(id), !state.isRunning {
            switch updates.offer(id, serverLabel: serverLabel) {
            case .update?: control = .update(state.isFailed ? "Retry update" : "Update to \(mismatch.client)", enabled: updates.canUpdate(id))
            case .manual(let manual)?: control = .copyCommand(manual)
            case .desktopManual?: control = .text(ServerUpdateCopy.desktopManual)
            case nil: break
            }
        } else if state == .idle, known {
            control = .text("Up to date")
        }
        return .init(id: "version", title: "Version", detail: line.isEmpty ? "Loading…" : line, control: control,
                     progress: state == .idle ? nil : state)
    }

    /// `Network access` from the server's auth policy: `remote-reachable` is on (the desktop bridge's
    /// `network-accessible`), anything else is this machine only.
    // ponytail: on reads "Exposed on all interfaces." without the bridge's advertised endpoints; list the LAN address if users miss it
    private func networkAccessRow(_ id: String) -> ConnectionsPageModel.HostRow {
        let policy = session(id)?.auth.policy
        let on = policy == "remote-reachable"
        return .init(id: "network-access", title: "Network access",
                     detail: policy == nil ? "Loading…" : on ? "Exposed on all interfaces." : "Limited to this machine.",
                     control: .toggle(.init(isOn: on, isEnabled: false, tooltip: Self.bridgeTooltip, label: "Enable network access")))
    }

    /// `Tailscale HTTPS`. Without Tailscale T3 shows only the hint; with it, the switch.
    // ponytail: checks that Tailscale is installed, not `tailscale status`; the switch shows off until the Serve state is read
    private func tailscaleRow() -> ConnectionsPageModel.HostRow {
        let paths = ["/Applications/Tailscale.app", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]
        guard paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return .init(id: "tailscale-https", title: "Tailscale HTTPS", detail: "Start Tailscale to set up HTTPS access through MagicDNS.")
        }
        return .init(id: "tailscale-https", title: "Tailscale HTTPS",
                     detail: "Use Tailscale Serve to expose this backend through a MagicDNS HTTPS URL.",
                     control: .toggle(.init(isOn: false, isEnabled: false, tooltip: Self.bridgeTooltip, label: "Enable Tailscale HTTPS")))
    }

    /// `LocalEnvironmentMcpUrlRow` (6316 ConnectionsSettings.tsx:1455-1457, SavedEnvironmentRows.tsx:546-582): this
    /// machine's tunnel address, else its own route, with Copy.
    private func mcpURLRow(_ id: String) -> ConnectionsPageModel.HostRow? {
        let tunnel = UseInAnotherApp.mcpURL(thisMachine: true, tunnelHostname: linkState?.tunnelHostname, relayProviderKind: nil, relayHttpBaseUrl: nil)
        let routes = environments.saved.first { $0.environmentId == id }?.routes ?? environments.routeInUse(id).map { [$0] } ?? []
        guard let url = tunnel ?? UseInAnotherApp.localMcpURL(routes: routes) else { return nil }
        return .init(id: "mcp-url", title: "MCP URL",
                     detail: UseInAnotherApp.mcpURLDetail(url, tunnel: tunnel != nil, reachability: tunnel != nil ? linkState?.reachability?.status : nil),
                     control: .copyCommand(.init(command: url, label: "Copy", toastTitle: "MCP URL copied",
                                                 toastDescription: "Add it to an agent, e.g. claude mcp add --transport http t3 \(url)")))
    }

    /// `Preview tunnel` (5258 ConnectionsSettings.tsx:1414-1431, #39415), only where the server honors
    /// `enablePreviewTunnel` (`previewTunnelSetting`, contracts environment.ts:151). The setting defaults to on
    /// (settings.ts:1447). A managed policy that turns the tunnel off or locks the setting holds the switch, with its
    /// reason (6360 ConnectionsSettings.tsx:1309-1314, 1459-1473; `allowsPreviewTunnel`).
    private func previewTunnelRow(_ id: String, descriptor d: EnvironmentDescriptor?) -> ConnectionsPageModel.HostRow? {
        guard (hosts[id]?.descriptor ?? d)?.capability("previewTunnelSetting") == true else { return nil }
        let config = composer?.config(id)
        let sent = config?.settings.raw["enablePreviewTunnel"]?.boolValue ?? true
        let canWrite = grants(id, AuthScopes.accessWrite)
        let denial = config?.policy.denial(.previewTunnel) ?? config?.managedLock("enablePreviewTunnel")
        let on = (accessSettingsSaved["enablePreviewTunnel"] ?? sent) && config?.policy.denial(.previewTunnel) == nil
        return .init(id: "preview-tunnel", title: "Preview tunnel",
                     detail: "Lets other devices open this machine's local servers: browser tabs loaded on the device, Open on this device, and port forwarding. Off: browser tabs stream from this machine.",
                     control: .toggle(.init(isOn: on, isEnabled: canWrite && denial == nil,
                                            tooltip: denial, label: "Allow the preview tunnel")))
    }

    /// `CloudLinkRow` and `ConfiguredCloudLinkRow` (ConnectionsSettings.tsx:1826-1996).
    private func cloudRows(canReadRelay: Bool, canManageRelay: Bool) -> [ConnectionsPageModel.HostRow] {
        guard canReadRelay else {
            return [.init(id: "t3-connect", title: "T3 Connect",
                          detail: "To edit these settings, pair this connection with both View relay and Manage relay permissions.")]
        }
        let signedIn = t3.signedIn != nil
        // The server unlinks and refuses relay changes under a policy that turns Connect off (SavedEnvironmentRows.tsx:700-706,
        // 838-928 at 6360): every switch holds, with the policy's words.
        let connectDenial = accessId.flatMap { composer?.config($0) }?.policy.denial(.connect)
        let reason: String? = connectDenial ?? (!signedIn ? "Sign in to make this environment available to your other devices through T3 Connect."
            : !canManageRelay ? "Your session does not have permission to manage T3 Connect access." : nil)
        let tunnel = linkState?.tunnelActive ?? false
        let publish = linkState?.publishAgentActivity ?? false
        let disabled = connectDenial != nil || !canManageRelay || !signedIn || linkState == nil || linkLoading || linkBusy
        var rows: [ConnectionsPageModel.HostRow] = []
        // ponytail: the switch needs T3's `reconcileCloudState` (useCloudLinkController.ts:85-190: a managed or
        // publish-only link, unlinked only when neither is wanted) in front of the relay install flow
        // (`DesktopManagedController.ensureRelayClient`); left to T3 Code's app until it is ported and tried on a real account with the user
        // The reachability line and description (SavedEnvironmentRows.tsx:495-515, 585-596).
        let reachability = tunnel ? linkState?.reachability : nil
        let detail = !tunnel ? "Make this environment available to your other devices through T3 Connect."
            : reachability?.status == "unreachable" ? "T3 Connect is on, but other devices cannot reach this environment."
            : reachability?.status == "reachable" ? "This environment is available to your other devices through T3 Connect."
            : "T3 Connect is on. Reachability has not been checked yet."
        let unreachable = linkError == nil && reachability?.status == "unreachable"
        // SavedEnvironmentRows.tsx:765-767 (#26369, #27442): the tunnel meter under the row once signed in.
        rows.append(.init(id: "t3-connect", title: "T3 Connect",
                          detail: detail,
                          status: linkError ?? reachability?.statusLine,
                          statusIsError: unreachable,
                          statusMoreInfoURL: unreachable ? reachability?.helpURL : nil,
                          control: .toggle(.init(isOn: tunnel, isEnabled: false, tooltip: reason ?? Self.bridgeTooltip, label: "Enable T3 Connect")),
                          tunnel: signedIn ? t3.tunnelUsage : nil))
        // Publishing alone needs a publish-only link; with the tunnel up it is a preference the server sets.
        rows.append(.init(id: "publish-agent-activity", title: "Publish agent activity",
                          detail: "Send activity to mobile notifications and Live Activities without T3 Connect.",
                          control: .toggle(.init(isOn: publish, isEnabled: !disabled && tunnel,
                                                 tooltip: reason ?? (tunnel ? nil : Self.linkTooltip),
                                                 label: "Publish agent activity to mobile clients"))))
        if tunnel {
            rows.append(.init(id: "hold-webhooks-while-offline", title: "Hold webhooks while offline",
                              detail: "Keep webhook requests for up to 24 hours while this environment is offline, then deliver them. Off: T3 Connect only forwards requests and stores nothing.",
                              control: .toggle(.init(isOn: linkState?.holdsWebhooks ?? false,
                                                     isEnabled: connectDenial == nil && !(!canManageRelay || !signedIn || linkLoading || linkBusy), tooltip: reason,
                                                     label: "Hold webhook requests while this environment is offline"))))
            // `Require approval for new devices` (4928 SavedEnvironmentRows.tsx:824-848), on servers that have it.
            if let required = connectApprovalRequired {
                let canManage = grants(accessId, AuthScopes.accessWrite)
                rows.append(.init(id: "connect-device-approval", title: "Require approval for new devices",
                                  detail: "Devices that sign in to your T3 Connect account wait until someone already connected here approves them.",
                                  control: .toggle(.init(isOn: required, isEnabled: canManage && !linkBusy,
                                                         tooltip: canManage ? nil : "Your session does not have permission to manage access.",
                                                         label: "Require approval for new T3 Connect devices"))))
            }
        }
        return rows
    }

    /// `SessionPermissions`: the grant list while connected with an authenticated session.
    func permissions(_ id: String, routeContext: Bool) -> ConnectionsPageModel.Permissions {
        guard environments.state(id)?.status == .connected, let s = session(id), s.authenticated else {
            return .init(routeContext: routeContext, grants: nil)
        }
        return .init(routeContext: routeContext, grants: AuthScopes.options.map { .init(title: $0.title, allowed: s.grants($0.scope)) })
    }

    /// `EnvironmentIconMenu` with `resolveEnvironmentIconPickerLock`.
    func iconMenu(_ id: String) -> ConnectionsPageModel.IconMenu {
        let d = hosts[id]?.descriptor ?? (id == environments.primaryId ? primaryDescriptor : nil)
        let connected = environments.state(id)?.status == .connected
        let detected = d?.platform?.machine ?? environments.detectedMachine(id) ?? "server"
        let lock: String? = !connected || d == nil ? "Connect to this environment to change its icon."
            : !d!.capability("environmentIcon") ? "This environment's server is too old to keep an icon. Update it to choose one."
            : hosts[id]?.sessionError != nil ? hosts[id]?.sessionError
            : session(id) == nil ? "Loading this environment's permissions..."
            : !grants(id, AuthScopes.settingsWrite) ? "Your session on this environment cannot change its settings." : nil
        return .init(resolved: environments.machine(id) ?? detected, detected: detected,
                     detectedTag: d?.platform?.machine != nil ? "detected" : "default", lock: lock)
    }

    /// "Authorized clients", with `access:read` or `access:write` on this machine.
    func accessModel() -> ConnectionsPageModel.Access? {
        guard let id = accessId else { return nil }
        let canRead = grants(id, AuthScopes.accessRead), canWrite = grants(id, AuthScopes.accessWrite)
        guard canRead || canWrite else { return nil }
        let now = Date()
        // #45332: access times follow the Time format setting.
        let format = ClientSettingsStore.shared.current.string("timestampFormat")
        let absolute = { (d: Date) in AccessTime.absolute(d, format: format) }
        let route = environments.routeInUse(id)
        // #41655: on this machine's loopback route, the server's LAN, Tailscale and VPN addresses are offered too.
        let onLoopback = route.map { EnvironmentRoute.kind($0) == .loopback } ?? false
        let config = composer?.config(id)
        let addresses = onLoopback ? PairingEndpoints.addresses(direct: config?.directEndpoints ?? [], tailnet: config?.tailnetEndpoints ?? []) : []
        let links = access.sortedLinks.compactMap { l -> ConnectionsPageModel.Access.PairingLink? in
            guard let expires = l.expiresAt.date, expires > now else { return nil }
            let credential = credentials[l.id]
            // `resolveDesktopPairingUrl` on the route in use: `<origin>/pair#token=<credential>`.
            let pair = { (origin: String) in credential.map { origin + "/pair#" + Self.formEncode("token", $0) } ?? "" }
            let share = credential.flatMap { _ in route.map { pair(EnvironmentRoute.origin($0)) } }
            let endpoints = share.map { PairingEndpoints.options(currentURL: $0, addresses: addresses, pairURL: pair) } ?? []
            return .init(id: l.id, label: l.label ?? "Pairing link",
                         createdTooltip: "Link created at \(l.createdAt.date.map(absolute) ?? l.createdAt.raw)",
                         expires: AccessTime.expiresIn(expires, now: now), expiresAbsolute: absolute(expires),
                         scopes: l.granted, credential: credential, shareURL: share,
                         // Every `.localhost` name resolves to loopback (RFC 6761), so it names the scanning device (6360, #58194).
                         qrShareable: route.map { EnvironmentRoute.kind($0) != .loopback && !Self.isDotLocalhost($0.host) } ?? false,
                         revoking: revokingLink == l.id, endpoints: endpoints)
        }
        let clients = access.sortedSessions.map { c -> ConnectionsPageModel.Access.Client in
            let live = c.current || c.connected
            let last = c.lastConnectedAt?.date
            let tooltip = live ? (last.map { "Connected for \(AccessTime.elapsed(since: $0, now: now))" } ?? "Connected")
                : (last.map { "Last connected at \(absolute($0))" } ?? "Not connected yet.")
            let device = c.client.deviceType == "unknown" ? nil : c.client.deviceType.prefix(1).uppercased() + c.client.deviceType.dropFirst()
            let bits = [device, c.client.os, c.client.browser, c.client.ipAddress].compactMap { $0 }
            let fallback = [c.client.os, c.client.browser].compactMap { $0 }.joined(separator: " · ")
            return .init(id: c.sessionId, label: c.client.label ?? (fallback.isEmpty ? c.subject : fallback), live: live,
                         statusTooltip: tooltip, current: c.current, info: bits.isEmpty ? nil : bits.joined(separator: " · "),
                         scopes: c.granted, revoking: revokingClient == c.sessionId)
        }
        let known = canRead && accessError == nil && accessLoaded
        return .init(summary: ConnectionsPageModel.Access.summary(clients: access.clientSessions.count, links: access.sortedLinks.count),
                     canRead: canRead, canWrite: canWrite, loading: canRead && !accessLoaded, error: accessError,
                     links: links, clients: clients, revokingOthers: revokingOthers,
                     canRevokeOthers: !known || access.clientSessions.contains { !$0.current },
                     offersMcp: hosts[id]?.descriptor?.capability("mcpApprovalCodes") == true)
    }

    /// `URLSearchParams([[key, value]]).toString()`.
    /// `t3.localhost` and `t3.localhost.`: `(?:^|\.)localhost\.?$` (ConnectionsSettings.logic.ts:466 at 6360).
    static func isDotLocalhost(_ host: String?) -> Bool {
        var h = (host ?? "").lowercased()
        if h.hasSuffix(".") { h.removeLast() }
        return h == "localhost" || h.hasSuffix(".localhost")
    }

    static func formEncode(_ key: String, _ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._")
        let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        return key + "=" + v
    }

    // MARK: Actions

    func setHostSwitch(_ rowId: String, _ on: Bool) {
        switch rowId {
        case "publish-agent-activity":
            updateCloudPreferences(CloudPreferencesRequest(publishAgentActivity: on)) { [weak self] in
                self?.toast(on ? "Agent activity enabled" : "Agent activity disabled",
                            on ? "This environment publishes agent activity to your mobile clients."
                               : "This environment will stop publishing agent activity.", .success)
            }
        case "hold-webhooks-while-offline":
            updateCloudPreferences(CloudPreferencesRequest(publishAgentActivity: linkState?.publishAgentActivity ?? false,
                                                           holdWebhooksWhileOffline: on)) { [weak self] in
                self?.toast(on ? "Webhooks held while offline" : "Webhooks no longer held",
                            on ? "T3 Connect keeps webhook requests for up to 24 hours while this environment is offline."
                               : "Requests to an offline environment now fail. Anything already held is still delivered.", .success)
            }
        case "connect-device-approval":
            setConnectApproval(on) { _ in }
        case "preview-tunnel":
            setAccessSetting("enablePreviewTunnel", on) { _ in }
        default:
            // Bridge-only rows are disabled; nothing reaches here.
            refreshPage()
        }
    }

    /// `reconcileCloudState` when only preferences change: the server stores them and tells the relay.
    private func updateCloudPreferences(_ request: CloudPreferencesRequest, done: @escaping () -> Void) {
        guard let id = accessId, let shell = environments.session(id), grants(id, AuthScopes.relayWrite), !linkBusy else { return }
        linkBusy = true
        linkError = nil
        refreshPage()
        let http = shell.http, token = shell.token
        Task {
            do {
                linkState = try await http.setCloudPreferences(request, token: token)
                done()
                t3.refreshMachines()
            } catch {
                let message = Self.message(error, fallback: "Could not update T3 Connect access.")
                linkError = message
                toast("Could not update T3 Connect", message, .error)
                loadLinkState()
            }
            linkBusy = false
            refreshPage()
        }
    }

    /// The Icon submenu: `server.updateSettings({environmentIcon})`, null for the detected kind.
    func setIcon(_ id: String, _ kind: String) {
        let menu = iconMenu(id)
        guard menu.lock == nil else { return }
        let value: JSONValue = kind == menu.detected ? .null : .string(kind)
        environments.setIconOverride(id, kind == menu.detected ? nil : kind)
        Task {
            do {
                _ = try await environments.request(id, "server.updateSettings", .object(["patch": .object(["environmentIcon": value])]))
            } catch {
                toast("Could not change icon", "\(error)", .error)
            }
        }
    }

    /// Why `Rename…` can't save (RenameEnvironmentDialog.tsx:45-52): not connected, a server without the
    /// `environmentName` capability (contracts/environment.ts:193), or a session without `settings:write`.
    func renameBlocked(_ id: String) -> String? {
        let d = hosts[id]?.descriptor ?? (id == environments.primaryId ? primaryDescriptor : nil)
        return EnvironmentRenameDialog.blocked(connected: environments.state(id)?.status == .connected && d != nil,
                                               capable: d?.capability("environmentName") == true,
                                               canWrite: grants(id, AuthScopes.settingsWrite))
    }

    /// The rename dialog's Save: `server.updateSettings({environmentName})`, where an empty name restores the machine's
    /// name. The descriptor's label follows the setting, so it is read back for every place that shows the label.
    func renameEnvironment(_ id: String, _ name: String, _ done: @escaping @MainActor (Bool) -> Void) {
        Task {
            do {
                _ = try await environments.request(id, "server.updateSettings", .object(["patch": .object(["environmentName": .string(name)])]))
            } catch {
                toast("Could not rename environment", "\(error)", .error)
                return done(false)
            }
            if let descriptor = try? await environments.session(id)?.http.descriptor() {
                hosts[id]?.descriptor = descriptor
                if id == environments.primaryId { environments.setPrimaryDescriptor(descriptor) }
                else { await environments.setLabel(id, descriptor.label) }
            }
            done(true)
            refreshPage()
        }
    }

    func setPinned(_ id: String, _ pinned: Bool) {
        Task {
            do { try await environments.setPinned(id, pinned) } catch {
                toast(pinned ? "Could not pin environment" : "Could not unpin environment", "\(error)", .error)
            }
            refreshPage()
        }
    }

    func reorderRoutes(_ id: String, _ routes: [URL]) {
        Task {
            do { try await environments.reorderRoutes(routes, environmentId: id) } catch {
                toast("Could not reorder routes", "\(error)", .error)
                refreshPage()
            }
        }
    }

    // MARK: Authorized clients

    /// `Create link`: the dialog with T3's presets, limited to what this session may delegate.
    func presentCreateLink() {
        guard let window, modal == nil, let id = accessId, let shell = environments.session(id) else { return }
        let delegatable = session(id)?.grantedScopes ?? []
        let (dialog, form, cancel, create) = CreatePairingLinkDialog.make(delegatable: delegatable)
        form.onHeightChange = { [weak dialog] in dialog?.superview?.needsLayout = true }
        let host = ModalHost.present(dialog, in: window)
        host.onDismiss = { [weak self] in self?.modal = nil }
        modal = host
        cancel.action = { [weak host] in host?.close() }
        let http = shell.http, token = shell.token
        create.action = { [weak self, weak form, weak host] in
            guard let self, let form, !form.isCreating, !form.selected.isEmpty else { return }
            let label = form.labelInput.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let scopes = form.selected
            form.isCreating = true
            Task {
                do {
                    let created = try await http.createPairingCredential(PairingCredentialRequest(label: label.isEmpty ? nil : label, scopes: scopes), token: token)
                    self.credentials[created.id] = created.credential
                    host?.close()
                    self.refreshPage()
                } catch {
                    form.isCreating = false
                    self.toast("Could not create pairing URL", Self.message(error, fallback: "Failed to create pairing URL."), .error)
                }
            }
        }
        // Return in the label creates the link (6347 AuthorizedClientsSettings.tsx, #45381); AppKit sends no
        // insertNewline while an input method composes.
        form.labelInput.onSubmit = { [weak create] in create?.action?() }
        window.makeFirstResponder(form.labelInput)
    }

    func revokePairingLink(_ linkId: String) {
        guard let id = accessId, let shell = environments.session(id), grants(id, AuthScopes.accessWrite) else { return }
        revokingLink = linkId
        accessError = nil
        refreshPage()
        let http = shell.http, token = shell.token
        Task {
            do { try await http.revokePairingLink(id: linkId, token: token) } catch {
                let message = Self.message(error, fallback: "Failed to revoke pairing link.")
                accessError = message
                toast("Could not revoke pairing link", message, .error)
            }
            revokingLink = nil
            refreshPage()
        }
    }

    func revokeClient(_ sessionId: String) {
        guard let id = accessId, let shell = environments.session(id), grants(id, AuthScopes.accessWrite) else { return }
        revokingClient = sessionId
        accessError = nil
        refreshPage()
        let http = shell.http, token = shell.token
        Task {
            do { try await http.revokeClient(sessionId: sessionId, token: token) } catch {
                let message = Self.message(error, fallback: "Failed to revoke client access.")
                accessError = message
                toast("Could not revoke client access", message, .error)
            }
            revokingClient = nil
            refreshPage()
        }
    }

    func revokeOtherClients() {
        guard let id = accessId, let shell = environments.session(id), grants(id, AuthScopes.accessWrite) else { return }
        revokingOthers = true
        accessError = nil
        refreshPage()
        let http = shell.http, token = shell.token
        Task {
            do {
                let count = try await http.revokeOtherClients(token: token)
                toast(count == 1 ? "Revoked 1 other client" : "Revoked \(count) clients",
                      "Other paired clients will need a new pairing link before reconnecting.", .success)
            } catch {
                let message = Self.message(error, fallback: "Failed to revoke other clients.")
                accessError = message
                toast("Could not revoke other clients", message, .error)
            }
            revokingOthers = false
            refreshPage()
        }
    }

    // MARK: T3 Connect devices

    /// The primary server's `requireConnectDeviceApproval`, nil on servers before 4928 (settings.ts:1393-1396).
    var connectApprovalRequired: Bool? {
        guard let id = accessId else { return nil }
        guard let sent = composer?.config(id)?.settings.raw["requireConnectDeviceApproval"]?.boolValue else { return nil }
        return accessSettingsSaved["requireConnectDeviceApproval"] ?? sent
    }

    /// `ConnectDeviceApprovalSettings`' rows, with `access:read`, once the snapshot has `connectDevices`.
    func connectDevicesModel() -> ConnectionsPageModel.ConnectDevices? {
        guard let id = accessId, grants(id, AuthScopes.accessRead), let devices = access.connectDevices else { return nil }
        let now = Date()
        var rows: [ConnectionsPageModel.ConnectDevices.Row] = access.connectDeviceRequests.compactMap { link in
            guard let request = link.connectDeviceRequest, (link.expiresAt.date ?? now) >= now else { return nil }
            return .init(id: link.id, pending: true, device: ConnectDeviceNames.describe(request.client),
                         code: request.verificationCode, busy: connectDeviceBusy == link.id)
        }
        rows += devices.map { d in
            .init(id: d.proofKeyThumbprint, pending: false, device: ConnectDeviceNames.describe(d.client), code: d.verificationCode,
                  trustedSince: d.approvedAt.date.map { AccessTime.absolute($0, format: ClientSettingsStore.shared.current.string("timestampFormat")) }
                      ?? d.approvedAt.raw, busy: connectDeviceBusy == d.proofKeyThumbprint)
        }
        return .init(rows: rows, canWrite: grants(id, AuthScopes.accessWrite))
    }

    /// `server.updateSettings({requireConnectDeviceApproval})`; `done` gets whether it saved.
    func setConnectApproval(_ on: Bool, done: @escaping (Bool) -> Void) {
        setAccessSetting("requireConnectDeviceApproval", on, done: done)
    }

    /// `useUpdateEnvironmentSettings` for an access key on the primary server: shows the new value at once
    /// and drops it again if the save fails.
    private func setAccessSetting(_ key: String, _ on: Bool, done: @escaping (Bool) -> Void) {
        guard let id = accessId else { return done(false) }
        accessSettingsSaved[key] = on
        refreshPage()
        Task {
            do {
                _ = try await environments.request(id, "server.updateSettings", .object(["patch": .object([key: .bool(on)])]))
                done(true)
            } catch {
                accessSettingsSaved[key] = nil
                toast("Could not save setting", "\(error)", .error)
                refreshPage()
                done(false)
            }
        }
    }

    private func runConnectDevice(_ key: String, failure: String, _ call: @escaping (EnvironmentHTTP, String) async throws -> Void) {
        guard let id = accessId, let shell = environments.session(id), grants(id, AuthScopes.accessWrite) else { return }
        connectDeviceBusy = key
        refreshPage()
        let http = shell.http, token = shell.token
        Task {
            do { try await call(http, token) } catch {
                toast(failure, Self.message(error, fallback: "An error occurred."), .error)
            }
            connectDeviceBusy = nil
            refreshPage()
        }
    }

    func approveConnectDevice(_ linkId: String) {
        runConnectDevice(linkId, failure: "Could not approve the device") { http, token in
            try await http.approveConnectDevice(pairingLinkId: linkId, token: token)
        }
    }

    /// Deny revokes the request's pairing link (ConnectDeviceApprovalSettings.tsx:93-104).
    func denyConnectDevice(_ linkId: String) {
        runConnectDevice(linkId, failure: "Could not deny the device") { http, token in
            try await http.revokePairingLink(id: linkId, token: token)
        }
    }

    func requestRevokeConnectDevice(_ thumbprint: String) {
        let device = access.connectDevices?.first { $0.proofKeyThumbprint == thumbprint }
        requestConnectRevoke("Revoke \(ConnectDeviceNames.name(device?.client))?") { [weak self] in
            self?.runConnectDevice(thumbprint, failure: "Could not revoke the device") { http, token in
                try await http.revokeConnectDevice(proofKeyThumbprint: thumbprint, token: token)
            }
        }
    }

    /// A T3 Connect client's session (ConnectionsSettings.tsx:793-802).
    func requestRevokeClient(_ sessionId: String) {
        guard let session = access.clientSessions.first(where: { $0.sessionId == sessionId }),
              session.subject == ConnectDeviceNames.sessionSubject else { return revokeClient(sessionId) }
        requestConnectRevoke("Revoke \(ConnectDeviceNames.name(session.client))?") { [weak self] in self?.revokeClient(sessionId) }
    }

    /// ConnectionsSettings.tsx:803-814: asks first when other T3 Connect devices would go too.
    func requestRevokeOtherClients() {
        let connect = !(access.connectDevices ?? []).isEmpty
            || access.clientSessions.contains { !$0.current && $0.subject == ConnectDeviceNames.sessionSubject }
        guard connect else { return revokeOtherClients() }
        requestConnectRevoke("Revoke all other clients?") { [weak self] in self?.revokeOtherClients() }
    }

    /// `requestConnectRevoke` (ConnectionsSettings.tsx:777-784): with approval off a revoked device signs
    /// straight back in, so `RevokeConnectDeviceDialog` offers to turn it on first. Otherwise it revokes now.
    func requestConnectRevoke(_ title: String, revoke: @escaping () -> Void) {
        guard connectApprovalRequired == false, grants(accessId, AuthScopes.accessWrite),
              let window, modal == nil else { return revoke() }
        let dialog = DialogView(kind: .alertDialog, title: title,
                                message: "Approval for new devices is off, so a revoked device signed in to your T3 Connect account can connect again on its own.")
        var turnOn = true
        let choice = OnboardingChoiceRowView(title: "Require approval for new devices",
                                             detail: "The device has to be approved here before it can connect again.",
                                             selected: true) { turnOn = $0 }
        choice.bare = true
        dialog.panelContent = [choice]
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Revoke", variant: .destructive)
        dialog.footerButtons = [cancel, ok]
        let host = ModalHost.present(dialog, in: window)
        host.onDismiss = { [weak self] in self?.modal = nil }
        modal = host
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak self, weak host, weak cancel, weak ok] in
            guard let self else { return }
            guard turnOn else { host?.close(); return revoke() }
            cancel?.isEnabled = false
            ok?.isEnabled = false
            self.setConnectApproval(true) { saved in
                cancel?.isEnabled = true
                ok?.isEnabled = true
                guard saved else { return }
                host?.close()
                revoke()
            }
        }
    }

    /// The server's own message when it sent one, else T3's fallback text.
    static func message(_ error: Error, fallback: String) -> String {
        if case EnvironmentHTTPError.status(_, let body?) = error, let text = body.message ?? body.reason, !text.isEmpty { return text }
        return fallback
    }
}
