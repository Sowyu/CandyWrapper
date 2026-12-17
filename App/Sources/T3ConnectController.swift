import AppKit
import ImageIO
import DesignSystem
import Features
import T3Client
import T3Protocol

/// T3 Connect in the app: the account (Clerk session, relay, authorizer), the sign-in sheet, the account
/// menu and its "T3 Connect" page, and the account's machines for Settings > Connections. Machines added
/// from the account become catalog entries with a relay route, so `Environments` connects them like any
/// other environment and their threads join the sidebar.
@MainActor
final class T3ConnectController {
    private let environments: Environments
    private let fake: Bool
    private let identity = ClientIdentity(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
    private(set) var account: T3ConnectAccount?
    private(set) var signedIn: ClerkAccount?
    private(set) var loaded = false
    /// The account's machines, nil before the first discovery.
    private(set) var machines: [T3ConnectMachine]? {
        didSet { environments.connectEndpoints = Dictionary((machines ?? []).map { ($0.environmentId, $0.record.endpoint.httpBaseUrl) }) { a, _ in a } }
    }
    private(set) var discovering = false
    /// The account's T3 Chat link, which sets the tunnel cap, and the cap the relay named when it refused a tunnel.
    private(set) var t3ChatLink: RelayT3ChatLinkResponse?
    private var refusal: (limit: Int, used: Int?)?
    private(set) var discoveryError: String?
    private(set) var adding: Set<String> = []
    /// The signed-in user's Clerk profile and image, read once per sign-in and kept in memory only.
    private(set) var profile: ClerkProfile?
    private(set) var avatar: CGImage?
    private var observers: [UUID: () -> Void] = [:]
    /// The account being created, so concurrent callers share it.
    private var creating: Task<T3ConnectAccount?, Never>?

    private var modal: ModalHost?
    var onOnboardingReturn: (() -> Void)?
    private weak var onboardingDevices: ConnectOnboardingDevicesView?
    private var flow: T3ConnectSignInFlow?
    private var accountPage: (page: T3ConnectAccountView, model: T3ConnectAccountModel)?
    private weak var accountIdentity: AccountIdentityView?

    /// Shows a toast on the open settings page.
    var toast: ((String, String?, ToastQueue.Kind) -> Void)?

    init(environments: Environments, fake: Bool) {
        self.environments = environments
        self.fake = fake
        // `shouldRelistAccountAfterWakeup` (connection/wakeups.ts, #29788): coming back to the app lists the account
        // again, so a machine linked meanwhile shows without signing in again. One request per activation, no timer.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // `FOCUS_CHECK_COOLDOWN_MS` (relay/discovery.ts:120, 57a9002ae4): a clean check holds activation
                // checks off for 30 s. ponytail: T3 runs the skipped check when the cooldown ends; this waits for the
                // next activation, add a one-shot delay if hosts updated inside those 30 s show stale.
                guard let self, self.signedIn != nil, ProcessInfo.processInfo.systemUptime >= self.focusCooldownEnds else { return }
                self.refreshMachines()
            }
        }
    }

    private var activeObserver: NSObjectProtocol?
    /// Uptime until which app activation doesn't list again. Monotonic, so a clock set backwards can't extend it.
    private var focusCooldownEnds: TimeInterval = 0

    @discardableResult
    func observe(_ change: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = change
        return id
    }

    private func changed() {
        updateIdentity()
        onboardingDevices?.set(cloudModel(primaryId: environments.primaryId))
        // Setup re-reads an empty list every 5 s, so a machine published while it is open shows up
        // (`refreshWhileEmpty`, 6347 CloudEnvironmentConnectList.tsx, #51819).
        if onboardingDevices != nil, !emptyRefreshPending, !discovering, discoveryError == nil,
           let machines, !machines.contains(where: { $0.environmentId != environments.primaryId }) {
            emptyRefreshPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self else { return }
                emptyRefreshPending = false
                if onboardingDevices != nil { refreshMachines() }
            }
        }
        for o in observers.values { o() }
    }
    private var emptyRefreshPending = false

    /// The account page's avatar, name and address.
    private func updateIdentity() {
        guard let accountIdentity, let signedIn else { return }
        let email = profile?.identifier ?? signedIn.identifier ?? ""
        let name = [profile?.firstName, profile?.lastName].compactMap { $0 }.joined(separator: " ")
        accountIdentity.set(name: name.isEmpty ? nil : name, email: email, image: avatar,
                            initials: profile?.initials ?? email.first.map { String($0).uppercased() } ?? "", seed: signedIn.userId ?? "")
    }

    // MARK: Account

    /// Reads a stored session at launch. The DPoP key is created only once someone signs in, so a user
    /// who never does gets no Keychain item.
    func start() {
        if fake {
            account = try? FakeT3Connect.makeAccount(identity: identity)
            finishLoading()
            return
        }
        Task {
            let stored = await Task.detached { (try? ClerkKeychainStore().load())?.sessionId != nil }.value
            if stored { _ = await ensureAccount() }
            finishLoading()
        }
    }

    private func finishLoading() {
        Task {
            signedIn = await account?.account()
            loaded = true
            environments.t3Connect = account?.authorizer
            changed()
            // Stored environment tokens whose account is no longer the signed-in one go at launch.
            switch (account, signedIn) {
            case (let account?, let user?): if let id = user.userId { await account.authorizer.keepStoredTokens(forAccount: id) }
            case (let account?, nil): await account.authorizer.keepStoredTokens(forAccount: nil)
            case (nil, _): if !fake { ConnectTokenStore().deleteAll(keepingAccount: nil) }
            }
            if signedIn != nil { refreshMachines(); loadProfile() }
        }
    }

    // MARK: Profile image

    /// Clerk's `UserButton` avatar: `GET /v1/client` for the user's `image_url`, then the image once,
    /// decoded off the main thread at 80 px (Clerk's `imageFetchSize`, enough for a 28 or 40 pt circle at 2x).
    /// No image or a failed load leaves the initials, as Clerk's `Avatar` does.
    private func loadProfile() {
        guard let account, signedIn != nil, profile == nil else { return }
        let clerk = account.clerk
        Task {
            guard let profile = try? await clerk.profile() else { return }
            self.profile = profile
            changed()
            guard let url = profile.fetchURL, let data = try? await clerk.image(url) else { return }
            let image = await Task.detached(priority: .utility) { Self.decodeAvatar(data, pixels: 80) }.value
            guard self.profile == profile else { return }
            avatar = image
            changed()
        }
    }

    nonisolated static func decodeAvatar(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The account, created on first use. Keychain work runs off the main thread.
    /// Single flight: launch and a quick sign-in click share one creation.
    private func ensureAccount() async -> T3ConnectAccount? {
        if let account { return account }
        if let creating { return await creating.value }
        let identity = self.identity
        let task = Task { () -> T3ConnectAccount? in
            do {
                let made = try await Task.detached { try T3ConnectAccount.production(identity: identity, device: .current) }.value
                account = made
                environments.t3Connect = made.authorizer
                return made
            } catch {
                NSLog("T3 Connect unavailable: %@", String(describing: error))
                return nil
            }
        }
        creating = task
        defer { creating = nil }
        return await task.value
    }

    // MARK: Sign in

    func presentSignIn(in window: NSWindow) {
        guard modal == nil else { return }
        Task {
            guard let account = await ensureAccount() else {
                toast?("Could not start T3 Connect sign-in", "Couldn't create this device's T3 Connect key in the Keychain.", .error)
                return
            }
            showSignIn(account, in: window)
        }
    }

    private func showSignIn(_ account: T3ConnectAccount, in window: NSWindow) {
        guard modal == nil else { return }
        let (dialog, form) = T3ConnectSignInDialog.make()
        let flow = T3ConnectSignInFlow(clerk: account.clerk)
        self.flow = flow
        form.onHeightChange = { [weak dialog] in dialog?.superview?.needsLayout = true }
        form.onSubmitEmail = { [weak flow] email in Task { await flow?.submitEmail(email) } }
        form.onSubmitCode = { [weak flow] code in Task { await flow?.submitCode(code) } }
        form.onSubmitPassword = { [weak flow] password in Task { await flow?.submitPassword(password) } }
        form.onResend = { [weak flow] in Task { await flow?.resend() } }
        form.onEditEmail = { [weak flow] in flow?.editEmail() }
        form.onOtherMethod = { [weak flow] in
            guard let flow else { return }
            if flow.step == .password { Task { await flow.useEmailCode() } } else { flow.usePassword() }
        }
        flow.onChange = { [weak self, weak flow, weak form, weak window] in
            guard let self, let flow, let form else { return }
            let before = form.model.step
            let step: T3ConnectSignInModel.Step
            switch flow.step {
            case .email: step = .email
            case .code(let sentTo): step = .code(sentTo: sentTo)
            case .password: step = .password
            case .signedIn(let account):
                self.didSignIn(account, window: window)
                return
            }
            form.set(T3ConnectSignInModel(step: step, email: flow.email, busy: flow.isBusy, resending: flow.busy == .resending,
                                          error: flow.error, notice: flow.notice))
            if step != before { window?.makeFirstResponder(form.focusTarget) }
        }
        let host = ModalHost.present(dialog, in: window)
        host.onDismiss = { [weak self] in
            // A request still in flight must not sign in after its sheet is gone.
            Task { await account.clerk.cancelSignIn() }
            self?.modal = nil; self?.flow = nil
            let callback = self?.onOnboardingReturn; self?.onOnboardingReturn = nil; callback?()
        }
        modal = host
        window.makeFirstResponder(form.emailField)
    }

    private func didSignIn(_ clerkAccount: ClerkAccount, window: NSWindow?) {
        modal?.close()
        signedIn = clerkAccount
        machines = nil
        t3ChatLink = nil; refusal = nil
        profile = nil
        avatar = nil
        changed()
        loadProfile()
        // Clerk ended the last session server-side and another account signed in: the old account's
        // relay routes would be refused forever (managedAuth.tsx:46-57 drops them on an account switch).
        if let userId = clerkAccount.userId {
            let catalog = environments.catalog, environments = self.environments, authorizer = account?.authorizer
            Task {
                await authorizer?.keepStoredTokens(forAccount: userId)
                guard let result = try? await Task.detached(operation: { try catalog.removeRelay(keepingAccount: userId) }).value,
                      !result.removed.isEmpty || !result.updated.isEmpty else { return }
                await environments.appliedRelayRemoval(removed: result.removed, updated: result.updated)
            }
        }
        refreshMachines()
        if let window { presentConnectOnboarding(in: window) }
    }

    // ponytail: devices step only; publish toggles need the scoped host-link controller shared with Connections
    private func presentConnectOnboarding(in window: NSWindow) {
        guard let user = signedIn?.userId, !(UserDefaults.standard.stringArray(forKey: "connect.onboarding.optOutAccounts") ?? []).contains(user) else { return }
        let dialog = DialogView(title: "Set up T3 Connect", message: "Mesh your devices together: publish this environment and connect the rest, all in one place.")
        dialog.maxWidth = 512
        let devices = ConnectOnboardingDevicesView()
        devices.onAdd = { [weak self] id in self?.add(id) }
        devices.onRetry = { [weak self] in self?.refreshMachines() }
        devices.onHeightChange = { [weak dialog] in dialog?.superview?.needsLayout = true }
        devices.set(cloudModel(primaryId: environments.primaryId))
        let optOut = ToggleView("Don't show this again", variant: .ghost, size: .sm)
        let done = ButtonView("Done", size: .sm)
        dialog.panelContent = [devices]; dialog.footerButtons = [optOut, done]
        let host = ModalHost.present(dialog, in: window)
        done.action = { [weak host] in host?.close() }
        host.onDismiss = { [weak self, weak optOut] in
            if optOut?.isPressed == true {
                var users = UserDefaults.standard.stringArray(forKey: "connect.onboarding.optOutAccounts") ?? []
                if !users.contains(user) { users.append(user) }
                UserDefaults.standard.set(users, forKey: "connect.onboarding.optOutAccounts")
            }
            self?.onboardingDevices = nil; self?.modal = nil
        }
        onboardingDevices = devices; modal = host
    }

    // MARK: Account menu

    /// Clerk's `UserButton` menu: the signed-in address, the "T3 Connect" page, "Sign out".
    // ponytail: no menu icons (Clerk has a cog and a log-out glyph); add them with the icon set update
    func showAccountMenu(from trigger: NSView, window: NSWindow) {
        guard let signedIn else { return }
        let items: [MenuItem] = [
            .label(signedIn.identifier ?? "Signed in"),
            .separator,
            MenuItem("T3 Connect", action: { [weak self, weak window] in
                guard let window else { return }
                self?.presentAccountPage(in: window)
            }),
            .separator,
            MenuItem("Sign out", action: { [weak self] in self?.signOut() }),
        ]
        MenuPopupView.show(items, from: trigger, placement: PopupPlacement(side: .top, align: .end, sideOffset: 4))
    }

    func signOut() {
        guard let account else { return }
        let catalog = environments.catalog
        Task {
            do {
                let result = try await account.signOut(catalog: catalog)
                await environments.appliedRelayRemoval(removed: result.removed, updated: result.updated)
            } catch {
                environments.detachRelaySessions()
                toast?("Could not sign out", "\(error)", .error)
            }
            signedIn = nil
            machines = nil
            t3ChatLink = nil; refusal = nil
            discoveryError = nil
            profile = nil
            avatar = nil
            changed()
        }
    }

    // MARK: Machines

    func refreshMachines() {
        guard let account, signedIn != nil, !discovering else { return }
        discovering = true
        changed()
        updateRefreshButton()
        Task {
            let generation = await account.generation
            // `refreshManagedTunnelUsage` (managedRelayState.ts:174-180): the environments and the T3 Chat plan together.
            async let link = try? account.t3ChatLink()
            do {
                let listed = try await account.discover()
                machines = listed
                discoveryError = nil
                // A failed listing or status lookup leaves the cooldown off, so the next activation retries at once
                // (discovery.ts:236).
                let clean = !listed.contains { if case .error = $0.availability { true } else { false } }
                focusCooldownEnds = clean ? ProcessInfo.processInfo.systemUptime + 30 : 0
                adopt(listed, listedIn: generation)
                t3ChatLink = await link
            } catch CloudSessionError.signedOut {
                signedIn = nil
                machines = nil
            } catch {
                noteTunnelRefusal(error)
                focusCooldownEnds = 0
                discoveryError = T3Connect.failure(for: error).detail
                t3ChatLink = await link
            }
            discovering = false
            changed()
            refreshAccountPage()
            updateRefreshButton()
        }
    }

    /// `adoptDiscoveredEnvironments` (layer.ts:122-185, #49797): every listing saves the account's compatible
    /// machines that aren't saved or removed here, and connects them, one after another with no toast, as T3
    /// registers them in a loop. It rides on listings that already happen (launch, sign-in, app activation,
    /// the Connections page), so it adds no timer.
    private func adopt(_ listed: [T3ConnectMachine], listedIn generation: Int) {
        // T3 applies this device's own environment first, or the account's listing of it would be saved as a
        // T3 Connect one (layer.ts:224-240). The catalog must be loaded too, or restoreSaved would connect twice.
        // ponytail: an unknown primary (first launch, server still starting) skips this listing; the next
        // activation lists again. Wait on the primary with a deadline if first launches miss machines.
        guard let account, let primary = environments.primaryId, environments.catalogReady,
              listed.contains(where: { m in !environments.saved.contains { $0.environmentId == m.environmentId } }) else { return }
        let catalog = environments.catalog
        Task {
            do {
                for saved in try await account.adopt(listed, listedIn: generation, skipping: primary, to: catalog) {
                    environments.addedRelay(saved)
                }
            } catch {
                // T3 logs a failed save and moves on; the next listing tries again.
                NSLog("T3 Connect: could not save the account's machines: %@", "\(error)")
            }
            changed()
        }
    }

    /// `Add` on a T3 Connect row: save the machine with a relay route and connect it.
    func add(_ environmentId: String) {
        guard let account, let machine = machines?.first(where: { $0.environmentId == environmentId }), !adding.contains(environmentId) else { return }
        let routeOnly = environments.saved.contains { $0.environmentId == environmentId }
        adding.insert(environmentId)
        changed()
        let catalog = environments.catalog
        Task {
            do {
                let saved = try await account.add(machine, to: catalog)
                environments.addedRelay(saved)
                if routeOnly {
                    toast?("T3 Connect route added", "\(machine.record.label) falls back to T3 Connect when its other routes are unreachable.", .success)
                } else {
                    toast?("Environment added", "Connecting to \(machine.record.label) through T3 Connect.", .success)
                }
            } catch {
                toast?("Could not connect environment", T3Connect.failure(for: error).detail, .error)
            }
            adding.remove(environmentId)
            changed()
        }
    }

    /// Rows for the machines not saved over T3 Connect (CloudEnvironmentConnectRows).
    func cloudModel(primaryId: String?) -> ConnectionsPageModel.Cloud {
        guard signedIn != nil else { return .idle }
        guard let machines else { return discoveryError.map { .failed($0) } ?? .loading }
        let saved = environments.saved
        let rows = machines.compactMap { m -> ConnectionsPageModel.CloudMachine? in
            let registration = saved.first { $0.environmentId == m.environmentId }
            if m.environmentId == primaryId || registration?.relay != nil { return nil }
            let notAdded = registration != nil ? "Saved without T3 Connect" : "Not added"
            let action: ConnectionsPageModel.CloudMachine.Action = adding.contains(m.environmentId) ? .adding
                : m.unsupportedReason.map { .unsupported($0) } ?? .add(registration != nil ? "Add route" : "Add")
            let (status, dot, tip, isError): (String, ConnectionsPageModel.CloudMachine.Dot, String, Bool) = switch m.availability {
            case .online: ("T3 Connect · \(notAdded) · Relay online", .success, "Relay online", false)
            case .offline: (m.offlineReason ?? "T3 Connect · \(notAdded) · Relay offline", .idle, m.offlineReason ?? "Relay offline", false)
            case .checking: ("T3 Connect · \(notAdded) · Checking relay status…", .warning, "Checking relay status", false)
            case .error(let message): (message, .destructive, message, true)
            }
            let unsupported = m.unsupportedReason.map { _ in "T3 Connect · \(notAdded) · Client not supported" }
            return ConnectionsPageModel.CloudMachine(
                id: m.environmentId, label: m.record.label, machine: m.machine ?? registration?.machine ?? "server",
                status: unsupported ?? status, statusIsError: unsupported == nil && isError, dot: dot,
                dotTooltip: m.unsupportedReason ?? tip, action: action)
        }
        if rows.isEmpty, let discoveryError { return .failed(discoveryError) }
        return .machines(rows)
    }

    // MARK: Tunnels (TunnelUsage.tsx, SavedEnvironmentRows.tsx:506-560)

    /// Managed tunnels on the account against its cap; nil fields are loading or failed (`useManagedTunnelUsage`).
    var tunnelUsage: TunnelUsageState {
        let used = machines.map { TunnelUsageLogic.used(providerKinds: $0.map(\.record.endpoint.providerKind)) }
        let cap = t3ChatLink.map { TunnelUsageLogic.cap(available: $0.available, plan: $0.link?.plan,
                                                        override: $0.maxTunnelsOverride.flatMap { Int(exactly: $0.rounded()) }) }
        return TunnelUsageState(used: used, limit: cap?.limit, upgrade: cap?.upgrade, tunnelLimit: refusal?.limit,
                                usedAtRefusal: refusal?.used ?? used)
    }

    /// A relay refusal at the tunnel cap shows the limit alert instead of an error (useCloudLinkController.ts:212-220).
    @discardableResult
    func noteTunnelRefusal(_ error: Error) -> Bool {
        guard let limit = (error as? RelayError)?.tunnelLimit else { return false }
        refusal = (limit, machines.map { TunnelUsageLogic.used(providerKinds: $0.map(\.record.endpoint.providerKind)) })
        changed()
        return true
    }

    /// The meter's and alert's actions: the account's T3 Chat page to link or upgrade, else its T3 Connect page to deregister.
    func manageTunnels(chat: Bool, window: NSWindow) {
        presentAccountPage(in: window, page: chat && tunnelUsage.upgrade != nil ? .t3Chat : .t3Connect)
    }

    // MARK: The account dialog: Mobile clients, T3 Connect, T3 Chat

    func presentAccountPage(in window: NSWindow, page start: AccountPage = .t3Connect) {
        guard modal == nil else { return }
        let pages = AccountPagesDialog(page: start)
        accountIdentity = pages.identity
        updateIdentity()
        pages.t3Connect.onConfirm = { [weak self] id in self?.updateAccountPage { $0.confirming = id } }
        pages.t3Connect.onDeregister = { [weak self] id in self?.deregister(id) }
        pages.mobileClients.onRetry = { [weak self] in self?.refreshMobileClients() }
        pages.t3Chat.onLink = { [weak self] in self?.linkT3Chat() }
        pages.t3Chat.onUnlink = { [weak self] in self?.unlinkT3Chat() }
        pages.t3Chat.onOpenDetail = { [weak self] in
            NSWorkspace.shared.open(self?.chatModel.linkURL ?? TunnelUsageLogic.subscriptionURL)
        }
        pages.onRefresh = { [weak self] page in
            switch page {
            case .mobileClients: self?.refreshMobileClients()
            case .t3Connect: self?.refreshMachines()
            case .t3Chat: self?.refreshT3Chat()
            }
        }
        accountPages = pages
        accountPage = (pages.t3Connect, T3ConnectAccountModel())
        mobileModel = MobileClientsAccountModel()
        chatModel = T3ChatAccountModel()
        let host = ModalHost.present(pages.dialog, in: window)
        host.onDismiss = { [weak self] in self?.modal = nil; self?.accountPage = nil; self?.accountPages = nil }
        modal = host
        refreshAccountPage()
        // Each page loads when it first shows, as Clerk mounts it.
        var loaded: Set<AccountPage> = []
        pages.onPage = { [weak self] page in
            guard let self, loaded.insert(page).inserted else { self?.updateRefreshButton(); return }
            switch page {
            case .mobileClients: refreshMobileClients()
            case .t3Connect: refreshMachines()
            case .t3Chat: refreshT3Chat()
            }
            updateRefreshButton()
        }
        pages.onPage?(start)
    }

    private var accountPages: AccountPagesDialog?
    private var mobileModel = MobileClientsAccountModel() { didSet { accountPages?.mobileClients.set(mobileModel); updateRefreshButton() } }
    private var chatModel = T3ChatAccountModel() { didSet { accountPages?.t3Chat.set(chatModel); updateRefreshButton() } }
    private var loadingMobile = false { didSet { updateRefreshButton() } }
    private var loadingChat = false { didSet { updateRefreshButton() } }

    private func updateRefreshButton() {
        guard let pages = accountPages else { return }
        let busy = switch pages.page {
        case .mobileClients: loadingMobile
        case .t3Connect: discovering || accountPage?.model.deregistering != nil
        case .t3Chat: loadingChat || chatModel.pending != nil
        }
        pages.setRefreshing(busy)
    }

    /// `useManagedRelayDevices`: a failed refresh keeps the devices it had and shows the error above them.
    private func refreshMobileClients() {
        guard let account, !loadingMobile else { return }
        loadingMobile = true
        Task {
            do {
                let format = ClientSettingsStore.shared.current.string("timestampFormat")
                mobileModel = MobileClientsAccountModel(devices: try await account.devices().map { d in
                    .init(id: d.deviceId, label: d.label,
                          platform: MobileClientsAccountModel.platformLabel(platform: d.platform, iosMajorVersion: d.iosMajorVersion,
                                                                             appVersion: d.appVersion),
                          updated: MobileClientsAccountModel.updatedLabel(d.updatedAt, format: format),
                          notifications: d.notifications.enabled, liveActivities: d.liveActivities.enabled,
                          detail: MobileClientsAccountModel.notificationDetail(
                            enabled: d.notifications.enabled, approval: d.notifications.notifyOnApproval,
                            input: d.notifications.notifyOnInput, completion: d.notifications.notifyOnCompletion,
                            failure: d.notifications.notifyOnFailure))
                })
            } catch {
                mobileModel.error = T3Connect.failure(for: error).detail
            }
            loadingMobile = false
        }
    }

    private func refreshT3Chat() {
        guard let account, !loadingChat else { return }
        loadingChat = true
        Task {
            do {
                let link = try await account.t3ChatLink()
                t3ChatLink = link
                chatModel.content = link.available ? .link(link.link.map { .init(email: $0.email, plan: $0.plan) }) : .unavailable
                changed()
            } catch {
                chatModel.content = .failed(T3Connect.failure(for: error).detail)
            }
            loadingChat = false
        }
    }

    /// `useT3ChatLink().link`: opens the T3 Chat page that finishes linking and keeps its address.
    private func linkT3Chat() {
        guard let account, chatModel.pending == nil else { return }
        chatModel.pending = .link
        Task {
            do {
                let url = try await account.t3ChatLinkRequest()
                chatModel.linkURL = url
                NSWorkspace.shared.open(url)
            } catch {
                toast?("Could not start linking", T3Connect.failure(for: error).detail, .error)
            }
            chatModel.pending = nil
        }
    }

    private func unlinkT3Chat() {
        guard let account, chatModel.pending == nil else { return }
        chatModel.pending = .unlink
        Task {
            do {
                try await account.unlinkT3Chat()
                chatModel.linkURL = nil
                chatModel.pending = nil
                refreshT3Chat()
            } catch {
                chatModel.pending = nil
                toast?("Could not unlink T3 Chat", T3Connect.failure(for: error).detail, .error)
            }
        }
    }

    private func refreshAccountPage() {
        updateAccountPage { model in
            if let machines {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                model.content = .environments(machines.map { m in
                    let date = formatter.date(from: m.record.linkedAt) ?? ISO8601DateFormatter().date(from: m.record.linkedAt)
                    return .init(id: m.environmentId, label: m.record.label,
                                 detail: T3ConnectAccountModel.detail(linkedAt: date, providerKind: m.record.endpoint.providerKind))
                })
            } else if let discoveryError {
                model.content = .failed(discoveryError)
            } else {
                model.content = .loading
            }
        }
    }

    private func updateAccountPage(_ change: (inout T3ConnectAccountModel) -> Void) {
        guard var current = accountPage else { return }
        change(&current.model)
        accountPage = current
        current.page.set(current.model)
    }

    private func deregister(_ environmentId: String) {
        guard let account, accountPage?.model.deregistering == nil else { return }
        updateAccountPage { $0.deregistering = environmentId }
        Task {
            do {
                try await account.deregister(environmentId: environmentId)
                machines?.removeAll { $0.environmentId == environmentId }
                updateAccountPage { $0.deregistering = nil; $0.confirming = nil }
                refreshAccountPage()
                changed()
                toast?("Server deregistered", "T3 Connect access was revoked and a host space is now available.", .success)
                refreshMachines()
            } catch {
                updateAccountPage { $0.deregistering = nil }
                toast?("Could not deregister server", T3Connect.failure(for: error).detail, .error)
            }
        }
    }
}
