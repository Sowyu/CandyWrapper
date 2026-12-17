import AppKit
import DesignSystem
import T3Protocol

/// `ProviderSetupSection` (6316 ProviderSetupSection.tsx:57-370): install and sign-in for a provider whose server
/// reports `setup.canInstall`, and for Antigravity. The Environment row, then the Runtime row and the Account rows.
enum ProviderSetupRows {
    @MainActor
    static func rows(context: SettingsPageContext, environment: String, environmentLabel: String, instance: String,
                     provider: ServerProvider?, binaryPath: String, enabled: Bool, readOnly: Bool, name: String,
                     managedRuntime: Bool, onEnable: @escaping @MainActor () -> Void,
                     onHeightChange: @escaping @MainActor () -> Void) -> [any SettingsGroupRow] {
        let label = LabelView(environmentLabel, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        label.lineHeight = 16
        label.frame.size = NSSize(width: ceil(label.textWidth) + 1, height: 16)
        var envControls: [NSView] = [label]
        if !enabled && !readOnly {
            let enable = ButtonView("Enable \(name)", variant: .outline, size: .sm)
            enable.action = onEnable
            envControls.append(enable)
        }
        let env = SettingsRowView(title: "Environment", detail: "Device that runs this provider.", control: ProviderSetupColumn(envControls))
        if readOnly { return [env, SettingsRowView(title: "Setup unavailable", detail: "Provider setup is read-only.")] }
        guard let provider, provider.setup != nil else {
            return [env, SettingsRowView(title: "Update required", detail: "Update this environment to manage \(name).")]
        }
        let runtime = ProviderRuntimeRow(context: context, environment: environment, environmentLabel: environmentLabel, instance: instance,
                                         provider: provider, binaryPath: binaryPath, enabled: enabled, name: name, managedRuntime: managedRuntime)
        runtime.onHeightChange = onHeightChange
        let auth = ProviderAuthenticationView(context: context, environment: environment, label: environmentLabel, instance: instance,
                                              provider: provider, readOnly: false)
        auth.onHeightChange = onHeightChange
        return [env, runtime, auth]
    }

    /// `installationStatusMessage` (ProviderSetupSection.tsx:163-182).
    static func statusMessage(install: JSONValue?, installed: Bool, customBinary: Bool, enabled: Bool, name: String) -> String {
        guard let install, install != .null else { return "Checking \(name)." }
        let mb = { (bytes: Double) in String(format: "%.1f", bytes / 1_000_000) }
        switch install["phase"]?.stringValue {
        case "downloading":
            let done = mb(install["downloadedBytes"]?.doubleValue ?? 0)
            if let total = install["totalBytes"]?.doubleValue { return "Downloading \(done) MB of \(mb(total)) MB." }
            return "Downloading \(done) MB."
        case "extracting": return "Extracting \(name)."
        case "verifying": return "Checking \(name)."
        default:
            if installed { return "Installed." }
            if customBinary { return enabled ? "The configured \(name) binary is unavailable." : "The configured \(name) binary has not been checked." }
            if let total = install["totalBytes"]?.doubleValue, total > 0 { return "\(Int((total / 1_000_000).rounded(.up))) MB download." }
            return "Not installed."
        }
    }

    /// The install button's label, or nil when it hides (ProviderSetupSection.tsx:283-317).
    static func installTitle(install: JSONValue?, provider: ServerProvider, installed: Bool, customBinary: Bool,
                             managedRuntime: Bool, name: String) -> String? {
        let installedVersion = install?["installedVersion"]?.stringValue
        guard provider.setup?["canInstall"]?.boolValue == true, !customBinary,
              managedRuntime || !installed || (installedVersion != nil && provider.driver != "claudeAgent" && provider.driver != "codex")
        else { return nil }
        if let installedVersion {
            let version = install?["version"]?.stringValue
            return version != nil && version != installedVersion ? "Update \(name)" : "Reinstall \(name)"
        }
        if ["failed", "cancelled"].contains(install?["phase"]?.stringValue ?? "") { return "Retry installation" }
        return installed ? "Install managed runtime" : "Install \(name)"
    }
}

/// `flex min-w-0 flex-col gap-2 sm:items-end`.
private final class ProviderSetupColumn: DSView {
    let views: [NSView]
    init(_ views: [NSView]) {
        self.views = views
        super.init(frame: .zero)
        views.forEach(addSubview)
    }
    private func size(_ v: NSView) -> NSSize {
        let s = v.intrinsicContentSize
        return NSSize(width: s.width == NSView.noIntrinsicMetric ? v.frame.width : s.width, height: s.height == NSView.noIntrinsicMetric ? v.frame.height : s.height)
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: views.map { size($0).width }.max() ?? 0, height: views.map { size($0).height }.reduce(0, +) + 8 * CGFloat(max(0, views.count - 1)))
    }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for v in views {
            let s = size(v)
            v.frame = NSRect(x: bounds.width - s.width, y: y, width: s.width, height: s.height)
            y += s.height + 8
        }
    }
}

/// The Runtime row: the install state stream, its status line, progress, and install, cancel or remove.
final class ProviderRuntimeRow: DSView, SettingsGroupRow {
    private let context: SettingsPageContext
    private let environment: String, environmentLabel: String, instance: String, name: String
    private let provider: ServerProvider
    private let customBinary: Bool, enabled: Bool, managedRuntime: Bool
    private var install: JSONValue?
    private var subscription: Task<Void, Never>?
    private var pending = false
    private var error: String?
    private let row = SettingsRowView(title: "Runtime")
    private let control = RuntimeControl()
    var onHeightChange: (() -> Void)?

    init(context: SettingsPageContext, environment: String, environmentLabel: String, instance: String, provider: ServerProvider,
         binaryPath: String, enabled: Bool, name: String, managedRuntime: Bool) {
        self.context = context; self.environment = environment; self.environmentLabel = environmentLabel
        self.instance = instance; self.provider = provider; self.name = name
        customBinary = !binaryPath.trimmingCharacters(in: .whitespaces).isEmpty
        self.enabled = enabled; self.managedRuntime = managedRuntime
        super.init(frame: .zero)
        row.detail = "Install and manage \(name)."
        row.control = control
        addSubview(row)
        control.primary.action = { [weak self] in self?.primaryAction() }
        control.remove.action = { [weak self] in self?.removeRuntime() }
        rebuild()
    }
    deinit { subscription?.cancel() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { subscription?.cancel(); subscription = nil; return }
        guard subscription == nil else { return }
        subscription = context.subscribe?(environment, "provider.install.subscribe", .object(["instanceId": .string(instance)])) { [weak self] value in
            self?.install = value; self?.rebuild()
        }
    }

    private var installActive: Bool { ["downloading", "extracting", "verifying"].contains(install?["phase"]?.stringValue ?? "") }
    private var installed: Bool { provider.installed || (!customBinary && install?["installedVersion"]?.stringValue != nil) }

    private func rebuild() {
        let message = ProviderSetupRows.statusMessage(install: install, installed: installed, customBinary: customBinary, enabled: enabled, name: name)
        var notes: [String] = []
        if customBinary { notes.append("Uses the custom binary path below. Installation keeps that path.") }
        if !installed && provider.setup?["canInstall"]?.boolValue != true && !customBinary {
            notes.append("Automatic installation unavailable. Set a binary path or use another environment.")
        }
        row.status = notes.isEmpty ? nil : notes.joined(separator: "\n")
        control.status.text = message
        let extra = install?["message"]?.stringValue
        control.message.text = !installActive && extra != nil && extra != message ? extra ?? "" : ""
        if let total = install?["totalBytes"]?.doubleValue, total > 0, install?["phase"]?.stringValue == "downloading" {
            control.progress = min(1, (install?["downloadedBytes"]?.doubleValue ?? 0) / total)
        } else { control.progress = nil }
        let title = installActive && install?["operationId"]?.stringValue != nil ? "Cancel installation"
            : installActive ? nil
            : ProviderSetupRows.installTitle(install: install, provider: provider, installed: installed, customBinary: customBinary,
                                             managedRuntime: managedRuntime, name: name)
        control.primary.isHidden = title == nil
        control.primary.title = title ?? ""
        control.primary.isEnabled = !pending
        control.remove.isHidden = !(install?["canRemove"]?.boolValue == true && !installActive)
        control.remove.isEnabled = !pending
        control.error.text = error ?? ""
        control.invalidateIntrinsicContentSize()
        row.control = control
        needsLayout = true
        onHeightChange?()
    }

    private func primaryAction() {
        let payload: [String: JSONValue] = ["instanceId": .string(instance)]
        if installActive, let operation = install?["operationId"]?.stringValue {
            var cancel = payload
            cancel["operationId"] = .string(operation)
            run("provider.install.cancel", .object(cancel))
        } else {
            run("provider.install.start", .object(payload))
        }
    }

    private func removeRuntime() {
        context.confirm?("Remove the downloaded Antigravity runtime from \(environmentLabel)? Google sign-in and thread history are kept.", true) { [weak self] in
            guard let self else { return }
            self.run("provider.install.remove", .object(["instanceId": .string(self.instance)]))
        }
    }

    private func run(_ method: String, _ payload: JSONValue) {
        guard !pending, let request = context.request else { return }
        pending = true; error = nil; rebuild()
        let environment = environment
        Task { [weak self] in
            do { _ = try await request(environment, method, payload) }
            catch { self?.error = "\(error)" }
            self?.pending = false
            self?.rebuild()
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat { row.height(forWidth: width) }
    override func layout() {
        super.layout()
        row.frame = bounds
    }

    /// `w-56 text-right flex-col gap-2`: the status, a 4pt progress track, any message, then a `1.75rem 1fr` grid of
    /// the remove button and the full-width install button.
    final class RuntimeControl: DSView {
        let status = TextBlockView()
        let message = TextBlockView()
        let error = TextBlockView()
        let primary = ButtonView("", variant: .outline, size: .sm)
        let remove = ButtonView(nil, icon: .trash2, variant: .ghost, size: .iconSm)
        private let track = CALayer()
        private let fill = CALayer()
        var progress: Double? { didSet { needsLayout = true } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            for t in [status, message, error] {
                t.font = DSFont.ui(12); t.lineHeight = 16; t.alignment = .right
                t.color = Themed.color(\.mutedForeground)
                addSubview(t)
            }
            error.color = Themed.color(\.destructive)
            remove.iconSize = 14
            remove.setAccessibilityLabel("Remove downloaded runtime")
            _ = TooltipController.attach(to: remove, text: "Remove downloaded runtime")
            addSubview(primary); addSubview(remove)
            track.cornerRadius = 2; fill.cornerRadius = 2
            layer?.addSublayer(track); track.addSublayer(fill)
        }

        private static let width: CGFloat = 224
        private func textHeight(_ t: TextBlockView) -> CGFloat { t.text.isEmpty ? 0 : t.height(forWidth: Self.width) + 8 }
        override var intrinsicContentSize: NSSize {
            NSSize(width: Self.width, height: 16 + 8 + 4 + textHeight(message) + 8 + 28 + textHeight(error))
        }
        override func layout() {
            super.layout()
            let w = bounds.width
            status.frame = NSRect(x: 0, y: 0, width: w, height: 16)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            track.frame = CGRect(x: 0, y: 24, width: w, height: 4)
            track.isHidden = progress == nil
            fill.frame = CGRect(x: 0, y: 0, width: w * (progress ?? 0), height: 4)
            CATransaction.commit()
            var y: CGFloat = 36
            if !message.text.isEmpty {
                let h = message.height(forWidth: w)
                message.frame = NSRect(x: 0, y: y, width: w, height: h)
                y += h + 8
            }
            remove.frame = NSRect(x: 0, y: y, width: 28, height: 28)
            primary.frame = NSRect(x: 36, y: y, width: w - 36, height: 28)
            y += 36
            error.frame = NSRect(x: 0, y: y, width: w, height: error.text.isEmpty ? 0 : error.height(forWidth: w))
        }
        override func updateLayer() {
            super.updateLayer()
            track.backgroundColor = Themed.color(\.muted).cgColor(in: self)
            fill.backgroundColor = Themed.color(\.primary).cgColor(in: self)
        }
    }
}
