import AppKit
import DesignSystem
import T3Protocol

/// Settings > Tools (6316 web/components/settings/ToolsSettingsPanel.tsx:88-583): the environment's own MCP servers and
/// the sign-ins T3 holds for them, read from `mcpGateway.servers`, with Sign in, Sign out and Check again.
// ponytail: step 1 of S1 only; Needs attention, project servers, Found in your agents, tool approvals and Add/Edit/Remove
// wait for step 2 (docs/research/nightly-diff-6316-settings-panels.md S1).
public final class ToolsSettingsView: ScopedSettingsPage {
    private var data: McpGatewayServers?
    private var error: String?
    private var loading = false
    private var loadedFor: String?
    private var signingOut: Set<String> = []

    public init(context: SettingsPageContext) {
        super.init(context: context)
        binder.add { [weak self] in self?.update() }
    }

    var environment: SettingsScopeEnvironment? { context.scope.representative }

    public override func didShow() { reload() }

    public override func refresh() {
        if environment?.id != loadedFor { reload() }
        super.refresh()
    }

    /// A fixed list in place of `mcpGateway.servers`, for references and tests.
    func preview(_ servers: McpGatewayServers?, error: String? = nil) {
        loadedFor = environment?.id
        data = servers
        self.error = error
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
        Task { [weak self] in
            var next: McpGatewayServers?, failure: String?
            do { next = McpGatewayServers(try await request(env.id, McpGatewayRPC.servers, .object([:]))) }
            catch { failure = "\(error)" }
            guard let self, self.loadedFor == env.id else { return }
            self.loading = false
            // A failed recheck keeps the last list (T3 keeps `query.data` while it refreshes).
            if let next { self.data = next; self.error = nil } else { self.error = failure }
            self.refresh()
        }
    }

    private func update() {
        guard let env = environment else {
            body = [SettingsSectionView(title: "MCP servers", rows: [])]
            return
        }
        let canManage = env.canWrite
        guard let data else {
            let row: SettingsRowView
            if error == nil {
                row = SettingsRowView(title: "Checking your MCP servers…")
                let spinner = SpinnerView(size: .sm, tone: .muted)
                spinner.frame.size = NSSize(width: 14, height: 14)
                row.titleIcon = spinner
            } else {
                let retry = ButtonView("Try again", variant: .outline, size: .sm)
                retry.action = { [weak self] in self?.reload() }
                row = SettingsRowView(title: "Couldn't check your MCP servers", detail: error, control: retry)
            }
            body = [section([row])]
            return
        }
        if data.servers.isEmpty {
            // T3's "Add one here" text waits for Add server (step 2).
            body = [section([SettingsRowView(title: "No MCP servers", detail: "No MCP servers configured on this environment.")])]
            return
        }
        var rows: [any SettingsGroupRow] = []
        if let impact = McpServerList.offImpact(enabled: data.enabled, data.servers) {
            let open = ButtonView("Open Labs", variant: .outline, size: .sm)
            open.action = { [weak self] in self?.context.openSection?(.beta) }
            rows.append(McpGatewayOffRow(text: McpServerList.offText(impact), button: open))
        }
        let (groups, headed) = McpServerList.grouped(data.servers)
        for g in groups {
            if headed { rows.append(McpServerGroupHeading(McpServerList.heading(g.group))) }
            rows += g.servers.map { makeRow($0, env: env.id, canManage: canManage) }
        }
        body = [section(rows)]
    }

    private func section(_ rows: [any SettingsGroupRow]) -> SettingsSectionView {
        let s = SettingsSectionView(title: "MCP servers", rows: rows)
        anchors["mcp-servers"] = s
        return s
    }

    private func makeRow(_ s: McpGatewayServer, env: String, canManage: Bool) -> McpServerRowView {
        let row = McpServerRowView(s)
        guard canManage else { return row }
        let group = McpServerList.group(s)
        let offersSignIn = s.signIn == .signedOut && s.unavailable == nil
        if s.signIn == .signedIn {
            let busy = signingOut.contains(s.name)
            let b = ButtonView(busy ? "Signing out…" : "Sign out", variant: .outline, size: .sm)
            b.isEnabled = !busy
            b.setAccessibilityLabel("Sign out of \(s.name)")
            b.action = { [weak self] in self?.signOut(s.name, env: env) }
            row.control = b
        } else if group == .needsSignIn {
            let b = ButtonView("Sign in", variant: offersSignIn ? .default : .outline, size: .sm)
            b.isEnabled = offersSignIn
            b.setAccessibilityLabel("Sign in to \(s.name)")
            b.action = { [weak self] in self?.signIn(s.name, env: env) }
            row.control = b
        } else if McpServerList.note(s)?.kind == .unreachable {
            let b = ButtonView(loading ? "Checking…" : "Check again", variant: .outline, size: .sm)
            b.isEnabled = !loading
            b.setAccessibilityLabel("Check \(s.name) again")
            b.action = { [weak self] in self?.reload() }
            row.control = b
        }
        return row
    }

    /// `useMcpSignInDialog` with `mcpGateway.signIn.start` and `.complete` (ToolsSettingsPanel.tsx:800-820).
    private func signIn(_ server: String, env: String) {
        guard let request = context.request else { return }
        let dialog = McpSignInDialog(server: server)
        dialog.start = {
            do { return try await request(env, McpGatewayRPC.signInStart, McpGatewayRPC.serverInput(server))["authorizationUrl"]?.stringValue }
            catch { throw McpSignInDialog.Failure("\(error)") }
        }
        dialog.complete = { url in
            do { _ = try await request(env, McpGatewayRPC.signInComplete, McpGatewayRPC.completeInput(server, callbackUrl: url)) }
            catch { throw McpSignInDialog.Failure("\(error)") }
        }
        dialog.openURL = { [weak self] url in if let url = URL(string: url) { self?.context.openURL?(url) } }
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

    private func signOut(_ server: String, env: String) {
        guard let request = context.request else { return }
        signingOut.insert(server)
        update()
        Task { [weak self] in
            var failure: String?
            do { _ = try await request(env, McpGatewayRPC.signOut, McpGatewayRPC.serverInput(server)) } catch { failure = "\(error)" }
            guard let self else { return }
            self.signingOut.remove(server)
            if let failure { self.context.toast?("Couldn't sign out of \(server)", failure, .error) }
            else { self.context.toast?("Signed out of \(server)", nil, .success) }
            self.reload()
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

/// `McpGatewayServerRow` in T3's narrow layout (under 42rem): the name with its note badge, the address under it in
/// `font-mono text-xs`, the action on the right.
// ponytail: the narrow stacked layout at every width; T3 switches to a four-column table at 42rem. Add the table if
// several servers make the stacked list hard to scan.
final class McpServerRowView: DSView, SettingsGroupRow {
    let server: McpGatewayServer
    let name: LabelView
    let address: LabelView
    private let dot = CALayer()
    private let noteLabel: LabelView?
    private var noteTip: TooltipController?
    private let tone: McpServerList.Tone?
    var control: NSView? { didSet { oldValue?.removeFromSuperview(); control.map(addSubview); needsLayout = true } }

    init(_ server: McpGatewayServer) {
        self.server = server
        let turnedOff = server.unavailable == .turnedOff
        name = LabelView(server.name, font: DSFont.ui(14, weight: .medium),
                         color: turnedOff ? Themed.color(\.mutedForeground) : Themed.color(\.foreground))
        address = LabelView(server.summary, font: DSFont.mono(12), color: Themed.color(\.mutedForeground))
        let note = McpServerList.note(server)
        tone = note?.tone
        noteLabel = note.map { LabelView(McpServerList.copy($0.kind).label, font: DSFont.ui(12), color: Themed.color(\.mutedForeground)) }
        super.init(frame: .zero)
        name.lineHeight = 20
        address.lineHeight = 20
        addSubview(name)
        addSubview(address)
        TooltipController.attach(to: address, text: server.summary)
        if let noteLabel, let note {
            noteLabel.lineHeight = 20
            addSubview(noteLabel)
            noteTip = TooltipController.attach(to: noteLabel, text: McpServerList.copy(note.kind).detail)
            dot.cornerRadius = 4
            dot.actions = ["position": NSNull(), "bounds": NSNull()]
            layer?.addSublayer(dot)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat) -> CGFloat { 8 + 20 + 2 + 20 + 8 }

    override func updateLayer() {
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
        let textWidth = max(0, right - 16)
        let noteWidth = noteLabel.map { ceil($0.textWidth) + 1 + 8 + 6 } ?? 0
        let nameWidth = min(ceil(name.textWidth) + 1, max(0, textWidth - noteWidth - 8))
        name.frame = NSRect(x: 16, y: 8, width: nameWidth, height: 20)
        if let noteLabel {
            let x = 16 + nameWidth + 8
            dot.frame = CGRect(x: x, y: 8 + 6, width: 8, height: 8)
            noteLabel.frame = NSRect(x: x + 14, y: 8, width: max(0, min(ceil(noteLabel.textWidth) + 1, right - x - 14)), height: 20)
        }
        address.frame = NSRect(x: 16, y: 30, width: textWidth, height: 20)
    }
}
