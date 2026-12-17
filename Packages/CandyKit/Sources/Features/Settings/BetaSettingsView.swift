import AppKit
import CoreImage
import DesignSystem
import T3Protocol

/// One of CandyWrapper's own experimental features. Each keeps its switch in its own store, under the key it always had.
@MainActor
public struct ExperimentalToggle {
    /// The search anchor, `SettingsSearchItem.id`.
    public let id: String
    public let title: String
    public let detail: String
    /// Works only in Redesign: while Redesign is off the switch is disabled and says so.
    public var needsRedesign = false
    public let isOn: () -> Bool
    public let set: (Bool) -> Void
    /// Calls back when the stored value changes elsewhere, such as a sync from another device. Returns the unsubscribe.
    public let observe: (@escaping @MainActor () -> Void) -> () -> Void
}

/// Settings > Beta (BetaSettingsPanel.tsx at 3669, LabsSettingsPanel.tsx at 4928): features still settling in, each off
/// until turned on here. T3's rows come first; CandyWrapper's own experiments follow in a group of their own, which
/// replaced the separate Experimental page in round 3.
/// Working section moved here from General; Guest links is new. Signed out of T3 Connect, Guest links offers
/// Sign in in place of its switch (`GuestLinksRowWithSignIn`), but only once the account has loaded.
public final class BetaSettingsView: SettingsPageBase {
    /// CandyWrapper's own experiments, one entry each. Redesign has its own page.
    public static let candyToggles: [ExperimentalToggle] = [
        ExperimentalToggle(id: "thread-tabs", title: "Tabs", detail: "A tab strip at the top of the window for open threads and other pages. ⌘-click a thread to open it in a new tab.", needsRedesign: true, isOn: { ThreadTabsSetting.isOn }, set: { ThreadTabsSetting.set($0) }, observe: { ThreadTabsSetting.observe($0) }),
    ]
    private var unsubscribe: [() -> Void] = []
    private var sentence: SettingsScopeSentenceView?
    override var scopeItems: [NSView] { sentence.map { [$0] } ?? [] }

    static let deviceReadOnlyReason = "Saved on this device. Select All projects to change it."
    static let guestDetail = "Share a thread with a guest who watches it live in a browser and sends messages you approve. Needs T3 Connect: sign in and link this machine in Sharing & access. Turning it off stops every guest link."
    static var linkedDetail: String {
        "Let agents here work on your other machines, and theirs here. Turn it on for each machine, then link them in \(RedesignCopy.environments). While off, nothing new starts over a link; running tasks finish."
    }
    static let guestSignedOutDetail = "Share a thread with a guest who watches it live in a browser and sends messages you approve. Sign in to T3 Connect to use guest links."

    public override init(context: SettingsPageContext) {
        super.init(context: context)
        // LabsSettingsPanel.tsx:31-51 (4928): the legacy sidebar opt-in is gone (#33131).
        let folders = clientSwitch("boring-sidebar",
            "Group sidebar threads into project folders. Pinned threads stay on top, and Snoozed and Settled stay below the folders.",
            key: "boringSidebarEnabled", label: "Boring sidebar (group by project)", title: "Boring sidebar (group by project)")
        // Redesign names the row for what it does; T3's label stays in the default themes.
        let redesign = ThemeRuntime.isDither(dark: false) || ThemeRuntime.isDither(dark: true)
        if redesign { folders.title = "Project folders in the sidebar" }
        // `BoringSidebarMultilineRow` (LabsSettingsPanel.tsx:54-80 at 4928, #26463), shown while the boring sidebar is on.
        // 6316 (LabsSettingsPanel.tsx:213-235) says "then the items you place on the sidebar thread card in Appearance";
        // CandyWrapper has no sidebar thread rows editor yet, so both themes keep the line that names what the row shows.
        let multiline = clientSwitch("boring-sidebar-multiline",
            "Show folder threads on two lines: the title, then the branch, pull request, and agent.",
            key: "boringSidebarMultilineRows", label: "Two-line folder rows", title: "Two-line folder rows")
        // `ThreadGroupsRow`, `ThreadGroupTintRow`, `ThreadPopoutWindowsRow` (6316 LabsSettingsPanel.tsx:167-256). The
        // sidebar features behind them come separately; the keys and rows land here first. CandyWrapper is a desktop
        // app, so pop-out windows always show (`threadPopoutsSupported`).
        let groups = serverSwitch("thread-groups", Self.threadGroupsDetail, key: "threadGroupsEnabled", reset: nil, label: "Thread groups")
        let groupTint = clientSwitch("thread-group-tint", Self.groupTintDetail, key: "sidebarThreadGroupTint", label: "Group color background")
        let popouts = clientSwitch("thread-popout-windows", Self.popoutsDetail, key: "threadPopoutWindowsEnabled", label: "Thread pop-out windows")
        binder.add { [weak self, weak folders, weak multiline, weak groups, weak groupTint, weak popouts] in
            guard let self, let folders, let multiline, let groups, let groupTint, let popouts else { return }
            multiline.isHidden = !self.context.client.bool("boringSidebarEnabled")
            // Servers before 6316 don't store the key (settings.ts:1608).
            groups.isHidden = !self.context.scope.allStore("threadGroupsEnabled")
            // `devicePreference` (#42884, LabsSettingsPanel.tsx:64, :93, settingsLayout.tsx:384, :476-477).
            let inert = self.context.scope.isProjectScope ? Self.deviceReadOnlyReason : nil
            for r in [folders, multiline, groupTint, popouts] where r.inertReason != inert { r.inertReason = inert }
        }
        let guest = serverSwitch("guest-links", Self.guestDetail, key: "guestSharingEnabled", reset: nil, label: "Guest links")
        guest.title = "Guest links"
        // T3's copy names the Connections group for links and its Sharing & access page for guests (LabsSettingsPanel.tsx at 3814).
        let connections: (title: String, action: @MainActor () -> Void) = (RedesignCopy.environments, { [weak self] in self?.context.openSection?(.connections) })
        let access: (title: String, action: @MainActor () -> Void) = ("Sharing & access", { [weak self] in self?.context.openSection?(.access) })
        // Kept aside, so the row can swap between the switch and Sign in.
        let toggle = guest.control
        let signIn = ButtonView("Sign in", variant: .outline, size: .sm)
        signIn.action = { [weak self] in self?.context.signInToConnect?() }
        binder.add { [weak self, weak guest] in
            guard let self, let guest else { return }
            // Servers before Nightly 3655 have no guest links (settings.ts:1166).
            guest.isHidden = !self.context.scope.allStore("guestSharingEnabled")
            let signedOut = self.context.connectSignedOut
            guest.detail = signedOut ? Self.guestSignedOutDetail : Self.guestDetail
            guest.detailLink = signedOut ? nil : access
            let control = signedOut ? signIn : toggle
            if guest.control !== control { guest.control = control }
        }
        // `LinkedEnvironmentsRow` (LabsSettingsPanel.tsx:101-128 at 3814), per environment like Guest links. 6316 dropped
        // the setting (#52140): links are always on there, so only a 3814 to 5258 server, which stores the key, shows it.
        let linked = serverSwitch("linked-environments-beta", Self.linkedDetail, key: "linkedEnvironmentsEnabled", reset: nil, label: "Linked environments")
        linked.title = "Linked environments"
        linked.detailLink = connections
        binder.add { [weak self, weak linked] in
            guard let self, let linked else { return }
            // Servers before Nightly 3814 can't link (settings.ts:1209, environment.ts:139-142).
            linked.isHidden = !self.context.scope.allStore("linkedEnvironmentsEnabled")
        }
        // Suggest next prompt moved to Threads > Text generation at 6316 (#53066, GeneralSettingsView.promptSuggestionsRow).
        let (workflows, skippedRuns) = workflowRows()
        // `BackgroundCompactionRow`, `McpGatewayRow`, `SimlockHostsRow` (6316 LabsSettingsPanel.tsx:401-490): server
        // switches that wait for a server storing their key. The gateway's servers live on Tools, Simlock pools on Devices.
        let compaction = serverSwitch("background-compaction-beta", Self.compactionDetail, key: "backgroundCompactionEnabled", reset: nil, label: "Background compaction")
        let gateway = serverSwitch("mcp-gateway-beta", Self.gatewayDetail, key: "mcpGatewayEnabled", reset: nil, label: "MCP gateway")
        let simlock = serverSwitch("simlock-hosts", Self.simlockDetail, key: "simlockDeviceHostsEnabled", reset: nil, label: "Simlock device hosts")
        simlock.detailLink = ("Devices", { [weak self] in self?.context.openSection?(.devices) })
        // `FastWorktreeCheckoutRow` (:493-525): never at a project scope, and only while every connected machine in scope
        // honors it (capability `fastWorktreeCheckout`, macOS servers).
        let fastCheckout = serverSwitch("worktree-fast-checkout", Self.fastCheckoutDetail, key: "fastWorktreeCheckout", reset: nil, label: "Fast worktree checkout")
        binder.add { [weak self, weak compaction, weak gateway, weak simlock, weak fastCheckout] in
            guard let self else { return }
            let scope = self.context.scope
            compaction?.isHidden = !scope.allStore("backgroundCompactionEnabled")
            gateway?.isHidden = !scope.allStore("mcpGatewayEnabled")
            simlock?.isHidden = !scope.allStore("simlockDeviceHostsEnabled")
            fastCheckout?.isHidden = scope.isProjectScope || !scope.allSupport("fastWorktreeCheckout")
        }
        let feedback = agentFeedbackRow()
        // #33131 removed the Legacy features section: plan mode and the context window indicator.
        // 6316 order (LabsSettingsPanel.tsx:120-134); Linked environments stays after Guest links for 5258 servers.
        // Labs isn't in `SETTINGS_DEVICE_ONLY_PATHS` (SettingsScopeSentence.tsx:64-74), so the scope row leads it.
        let sentence = SettingsScopeSentenceView(context: context)
        self.sentence = sentence
        binder.add { [weak sentence] in sentence?.refresh() }
        items = [sentence, section("beta", "Beta", [folders, multiline, groups, groupTint, popouts, guest, linked, workflows, skippedRuns,
                                          compaction, gateway, simlock, fastCheckout, feedback]), candySection()]
        warning.goBack.action = { [weak self] in self?.context.openSection?(.general) }
        warning.accept.action = { [weak self] in self?.context.writeClient?(["labsWarningAccepted": .bool(true)]) }
        addSubview(warning)
        binder.add { [weak self] in self?.applyLock() }
        binder.refresh()
    }

    // MARK: The one-time warning

    let warning = LabsWarningView()
    /// `labsWarningAccepted` is off: the rows sit behind the warning (LabsSettingsPanel.tsx:56-64).
    private(set) var isLocked = false

    private func applyLock() {
        let locked = !context.client.bool("labsWarningAccepted")
        guard locked != isLocked || warning.isHidden == locked else { return }
        isLocked = locked
        warning.isHidden = !locked
        // `inert aria-hidden opacity-40 blur-xs` on the rows behind.
        layerUsesCoreImageFilters = locked
        layer?.masksToBounds = locked
        for item in items {
            item.alphaValue = locked ? 0.4 : 1
            item.layerUsesCoreImageFilters = locked
            item.wantsLayer = true
            item.layer?.filters = locked ? CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 4]).map { [$0] } : nil
        }
        if locked { addSubview(warning, positioned: .above, relativeTo: nil) }
        needsLayout = true
        onHeightChange?()
    }

    /// The visible height of the scroll area the page sits in, which the warning centres in.
    private var viewportHeight: CGFloat {
        var v = superview
        while let s = v, !(s is ScrollAreaView) { v = s.superview }
        return (v ?? superview)?.bounds.height ?? 600
    }

    /// While locked the page is one screen tall, so nothing scrolls behind the warning.
    public override func height(forWidth width: CGFloat) -> CGFloat {
        let content = super.height(forWidth: width)
        guard isLocked else { return content }
        return max(min(content, viewportHeight), warning.neededHeight(width: width))
    }

    public override func layout() {
        super.layout()
        guard isLocked else { return }
        warning.viewportWidth = window?.frame.width ?? bounds.width
        warning.frame = bounds
    }

    static let threadGroupsDetail = "In the sidebar, choose Add to group… or Move to group… (under Organize if shown). Forks and agent-started threads join automatically. Subagents stay separate."
    static let groupTintDetail = "Tint a thread group and its threads with the group's icon color."
    static let popoutsDetail = "Open a thread in its own window, from its title or right-click menu."
    /// `backgroundCompactionDescription` (6316 packages/client-runtime/src/contractLabels.ts:197).
    static let compactionDetail = "Prepare context while the agent works with Codex, Claude, Pi, OpenCode 1.x. For OpenCode 2.3.1+, changes apply the next time T3 Code starts the server. In Codex tests, pauses fell from 7–8 seconds to about 20 ms. Codex requires remote compaction v2 and applies changes on the next turn."
    static let gatewayDetail = "Agents reach HTTP MCP servers through T3 Code, which signs them in and keeps the sign-in out of the agent's config. Servers signed in elsewhere sign in again here. Open threads switch over when their agent restarts."
    static let simlockDetail = "Let the Device panel lease simulators and emulators from your own Simlock pool, added in Devices. An alpha that may change or break. T3 Code never installs Simlock."
    static let fastCheckoutDetail = "On a Mac, clone new worktrees from a checkout cached in the T3 home folder instead of writing every file. Uses Git’s normal checkout when it can’t. Turning it off deletes the cache."

    isolated deinit { unsubscribe.forEach { $0() } }

    static let agentFeedbackModes: [(value: String, label: String, detail: String)] = [
        ("off", "Off", "Agents send no feedback to the T3 team."),
        ("on-request", "When I ask", "When you ask, agents show you a short report about T3 Code and send it to the T3 team if you approve."),
        ("auto", "Automatic", "Agents also report T3 Code problems they hit on their own, such as a T3 tool that failed."),
    ]

    /// `AgentFeedbackRow` (5258 LabsSettingsPanel.tsx:398-468): only when every connected machine in scope has
    /// `agentFeedback`, never at a project scope. The server sends reports through its analytics service
    /// (FeedbackStore.ts:208), which servers CandyWrapper starts keep off, so the settings controller drops the
    /// capability for those and the row stays hidden there (docs/decisions.md, 2026-11-25).
    private func agentFeedbackRow() -> SettingsRowView {
        let modes = Self.agentFeedbackModes
        let (row, select) = serverSelect("agent-feedback", nil, key: "agentFeedback", options: modes.map { ($0.value, $0.label) },
                                         width: 160, reset: nil, label: "Agent feedback",
                                         current: { $0["agentFeedback"].objectValue?["mode"]?.stringValue ?? "off" })
        select.onChange = { [weak self] i in self?.context.patchServer(["agentFeedback": .object(["mode": .string(modes[i].value)])]) }
        binder.add { [weak self, weak row] in
            guard let self, let row else { return }
            row.isHidden = self.context.scope.isProjectScope || !self.context.scope.allSupport("agentFeedback")
            let mode = self.server["agentFeedback"].objectValue?["mode"]?.stringValue ?? "off"
            row.detail = self.context.scope.isMixed(["agentFeedback"]) ? "The selected machines use different agent feedback modes."
                : modes.first { $0.value == mode }?.detail ?? modes[0].detail
        }
        return row
    }

    static let workflowsDetail = "Run multi-step workflows from files in the workflows folder of this server's T3 home. Open them from the command palette. While off, nothing in that folder runs; runs wait until it is on again."

    /// `WorkflowsRow` and `WorkflowSkippedRunsRow` (5258 LabsSettingsPanel.tsx:212-290, e414cfd4be #38882, c6162da7ec
    /// #42353). Servers before 5258 don't store the switch, so it waits for one that does; the number shows only
    /// while workflows are on.
    private func workflowRows() -> (SettingsRowView, SettingsRowView) {
        let workflows = serverSwitch("workflows-beta", Self.workflowsDetail, key: "workflowsEnabled", reset: nil, label: "Workflows")
        // A plain `w-24` field: T3's `NumberField` here has no steppers, and commits on Enter or blur.
        let field = InputView(placeholder: "", text: "", size: .sm)
        field.frame.size = NSSize(width: 96, height: 28)
        field.setAccessibilityLabel("Skipped runs kept")
        field.centersText = true  // NumberFieldInput's `text-center tabular-nums` (number-field.tsx:86)
        let kept = row("workflow-skipped-runs",
                       detail: "How many skipped runs each workflow keeps in its history. Older skipped runs are deleted; runs that did something are always kept.",
                       control: field)
        _ = bindServerRow(kept, keys: ["workflowSkippedRunsKept"], reset: "skipped runs kept")
        field.onCommit = { [weak self, weak field] text in
            guard let self else { return }
            let mixed = self.context.scope.isMixed(["workflowSkippedRunsKept"])
            if let n = Int(text.trimmingCharacters(in: .whitespaces)) {
                let value = min(max(n, 0), 10_000)
                if mixed || self.server["workflowSkippedRunsKept"].intValue != value {
                    self.context.patchServer(["workflowSkippedRunsKept": .number(Double(value))])
                }
            }
            field?.text = mixed ? "" : self.server["workflowSkippedRunsKept"].intValue.map(String.init) ?? "500"
        }
        binder.add { [weak self, weak workflows, weak kept, weak field] in
            guard let self, let workflows, let kept, let field else { return }
            workflows.isHidden = !self.context.scope.allStore("workflowsEnabled")
            kept.isHidden = workflows.isHidden || !self.server.bool("workflowsEnabled")
            let mixed = self.context.scope.isMixed(["workflowSkippedRunsKept"])
            field.placeholder = mixed ? "Mixed" : ""
            if !field.state.focused { field.text = mixed ? "" : self.server["workflowSkippedRunsKept"].intValue.map(String.init) ?? "500" }
            field.needsLayout = true
        }
        return (workflows, kept)
    }

    private func candySection() -> SettingsSectionView {
        let rows = Self.candyToggles.map { toggle in
            let sw = SwitchView(isOn: toggle.isOn())
            sw.setAccessibilityLabel(toggle.title)
            sw.onChange = { on in toggle.set(on) }
            let r = row(toggle.id, title: toggle.title, detail: toggle.detail, control: sw)
            binder.add { [weak sw, weak r] in
                sw?.isOn = toggle.isOn()
                let blocked = toggle.needsRedesign && !ThemeLibrary.shared.isRedesignOn
                sw?.isEnabled = !blocked
                r?.detail = blocked ? "\(toggle.detail) Needs Redesign." : toggle.detail
            }
            unsubscribe.append(toggle.observe { [weak self] in self?.refresh() })
            return r
        }
        return section("candywrapper-experiments", "CandyWrapper experiments", rows)
    }
}
