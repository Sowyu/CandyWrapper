import AppKit
import DesignSystem
import T3Protocol

/// Simlock pools (alpha) in Settings > Devices (6316 settings/simlockDeviceHostsSettings.logic.ts, contracts/device.ts:70-100).
/// A host is `{kind: "simlock", id, label, gatewayUrl, agentToken, maxLeases 1-20, maxLeaseMinutes 5-240}`; the token is a
/// settings secret, so a saved one arrives as `SimlockHosts.redacted` and sending that back keeps it.
public enum SimlockHosts {
    /// `SECRET_REDACTED` (server settingsSecrets.ts:32).
    public static let redacted = "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}"

    /// `newSimlockDeviceHost`.
    public static func new(id: String) -> JSONValue {
        .object(["kind": .string("simlock"), "id": .string(id), "label": .string("Simlock"), "gatewayUrl": .string(""),
                 "agentToken": .string(""), "maxLeases": .number(2), "maxLeaseMinutes": .number(60)])
    }

    /// `updateSimlockDeviceHosts`: adds, replaces or removes one host by id.
    public static func update(_ hosts: [JSONValue], _ host: JSONValue, remove: Bool) -> [JSONValue] {
        let id = host["id"]?.stringValue
        if remove { return hosts.filter { $0["id"]?.stringValue != id } }
        return hosts.contains { $0["id"]?.stringValue == id } ? hosts.map { $0["id"]?.stringValue == id ? host : $0 } : hosts + [host]
    }

    static func int(_ v: JSONValue?) -> Int? { v?.doubleValue.flatMap { $0 == $0.rounded() ? Int($0) : nil } }

    /// `simlockDeviceHostProblem`: why the shared fields keep a draft from saving, or nil.
    public static func problem(_ host: JSONValue) -> String? {
        if (host["label"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).isEmpty { return "Give the host a label." }
        let url = (host["gatewayUrl"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        if url.range(of: #"^https?://[^\s/]+/?$"#, options: .regularExpression) == nil {
            return "Enter the gateway's origin, such as https://gateway.example.ts.net:4700."
        }
        guard let n = int(host["maxLeases"]), (1...20).contains(n), let m = int(host["maxLeaseMinutes"]), (5...240).contains(m) else {
            return "Keep the limits within the ranges shown."
        }
        return nil
    }

    /// `simlockLeaseLimits`.
    public static func leaseLimits(_ host: JSONValue) -> String {
        let n = int(host["maxLeases"]) ?? 2, m = int(host["maxLeaseMinutes"]) ?? 60
        return "Up to \(n) \(n == 1 ? "device" : "devices") at once, each released after \(m) min"
    }

    /// The row's description: the gateway without its scheme, then the limits.
    public static func summary(_ host: JSONValue) -> String {
        let url = host["gatewayUrl"]?.stringValue ?? ""
        return url.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression) + " · " + leaseLimits(host)
    }

    /// `SimlockTokenEntry`: the environment's saved token, a replacement, or none.
    public enum Token: Equatable, Sendable { case saved, new(String), cleared }

    /// `planSimlockDeviceHostSave`: each environment's host list, with the shared fields and that environment's own token.
    public static func plan(_ environments: [(environmentId: String, hosts: [JSONValue])], draft: JSONValue,
                            tokens: [String: Token]) -> Result<[(environmentId: String, hosts: [JSONValue])], PlanProblem> {
        if let p = problem(draft) { return .failure(PlanProblem(message: p)) }
        let id = draft["id"]?.stringValue
        return .success(environments.map { env in
            let saved = env.hosts.first { $0["id"]?.stringValue == id }?["agentToken"] ?? .string("")
            let token: JSONValue = switch tokens[env.environmentId] ?? .cleared {
            case .saved: saved
            case .cleared: .string("")
            case let .new(value): .string(value.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            var host = draft.objectValue ?? [:]
            host["agentToken"] = token
            return (env.environmentId, update(env.hosts, .object(host), remove: false))
        })
    }

    public struct PlanProblem: Error, Equatable { public var message: String }
}

/// `SimlockDeviceHostEditor`: name, gateway URL, an agent token per environment (blank keeps a saved one, Clear drops it),
/// the two limits and Save host.
// ponytail: no secret references, no gateway detection and no `device.simlockIdentity` check line; add them with a pool to test against.
@MainActor
final class SimlockHostEditor {
    let dialog: DialogView
    let form: SimlockHostEditorForm
    private let save = ButtonView("Save host")
    private let cancel = ButtonView("Cancel", variant: .ghost)
    private weak var host: ModalHost?
    private let context: SettingsPageContext
    private let original: JSONValue
    private let isNew: Bool
    private(set) var tokens: [String: SimlockHosts.Token] = [:]
    private var task: Task<Void, Never>?
    private var busy = false { didSet { refresh() } }

    private var environments: [(environmentId: String, label: String, hosts: [JSONValue])] {
        context.scope.targets.map { ($0.environmentId, $0.label, $0.settings["simlockDeviceHosts"].arrayValue ?? []) }
    }

    init(context: SettingsPageContext, original: JSONValue?) {
        self.context = context
        isNew = original == nil
        self.original = original ?? SimlockHosts.new(id: UUID().uuidString.lowercased())
        let targets = context.scope.targets
        let several = targets.count > 1
        dialog = DialogView(title: isNew ? "Add Simlock host" : "Edit Simlock host",
                            message: several ? "Each selected environment's server leases devices from your Simlock gateway with its own agent token, and releases them when they close."
                                : "The environment's server leases devices from your Simlock gateway and releases them when they close.")
        let id = self.original["id"]?.stringValue
        var saved: [Bool] = []
        for t in targets {
            let token = (t.settings["simlockDeviceHosts"].arrayValue ?? []).first { $0["id"]?.stringValue == id }?["agentToken"]?.stringValue ?? ""
            tokens[t.environmentId] = token.isEmpty ? .cleared : .saved
            saved.append(!token.isEmpty)
        }
        form = SimlockHostEditorForm(tokenLabels: targets.map { several ? "Agent token · \($0.label)" : "Agent token" }, saved: saved,
                                     several: several, isNew: isNew)
        form.name.text = self.original["label"]?.stringValue ?? ""
        form.url.text = self.original["gatewayUrl"]?.stringValue ?? ""
        form.leases.text = SimlockHosts.int(self.original["maxLeases"]).map(String.init) ?? ""
        form.minutes.text = SimlockHosts.int(self.original["maxLeaseMinutes"]).map(String.init) ?? ""
        dialog.panelContent = [form]
        dialog.footerButtons = [cancel, save]
        dialog.initialFocus = form.name
        cancel.action = { [weak self] in if self?.busy == false { self?.host?.close() } }
        save.action = { [weak self] in self?.submit() }
        for input in [form.name, form.url, form.leases, form.minutes] { input.onChange = { [weak self] _ in self?.refresh() } }
        for (i, t) in targets.enumerated() {
            let envId = t.environmentId
            form.tokens[i].onChange = { [weak self] value in
                guard let self else { return }
                // Emptying the field keeps a saved token; Clear drops it.
                tokens[envId] = !value.isEmpty ? .new(value) : (form.saved[i] ? .saved : .cleared)
                refresh()
            }
            form.clears[i].action = { [weak self] in
                guard let self else { return }
                tokens[envId] = .cleared
                form.saved[i] = false
                form.tokens[i].text = ""
                refresh()
            }
        }
        refresh()
    }

    func present() {
        host = context.presentDialog?(dialog)
        let previous = host?.onDismiss
        host?.onDismiss = { [weak self] in self?.task?.cancel(); previous?() }
    }

    var draft: JSONValue {
        var h = original.objectValue ?? [:]
        h["label"] = .string(form.name.text.trimmingCharacters(in: .whitespaces))
        h["gatewayUrl"] = .string(form.url.text.trimmingCharacters(in: .whitespaces))
        h["maxLeases"] = Int(form.leases.text.trimmingCharacters(in: .whitespaces)).map { .number(Double($0)) } ?? .null
        h["maxLeaseMinutes"] = Int(form.minutes.text.trimmingCharacters(in: .whitespaces)).map { .number(Double($0)) } ?? .null
        return .object(h)
    }

    private func refresh() {
        let problem = SimlockHosts.problem(draft)
        save.isEnabled = !busy && problem == nil && context.scope.canWrite
        cancel.isEnabled = !busy
        // T3 shows the problem once there is a gateway URL to judge.
        form.setProblem(form.url.text.isEmpty ? nil : problem)
        form.setClears(context.scope.targets.map { tokens[$0.environmentId] != .cleared }, enabled: !busy)
    }

    func submit() {
        guard !busy, let request = context.request,
              case let .success(patches) = SimlockHosts.plan(environments.map { ($0.environmentId, $0.hosts) }, draft: draft, tokens: tokens)
        else { return }
        let labels = Dictionary(environments.map { ($0.environmentId, $0.label) }, uniquingKeysWith: { a, _ in a })
        busy = true
        task = Task { [weak self] in
            var failed: [String] = []
            for p in patches {
                do {
                    let result = try await request(p.environmentId, "server.updateSettings",
                                                   .object(["patch": .object(["simlockDeviceHosts": .array(p.hosts)])]))
                    self?.context.applySettings?(p.environmentId, result)
                } catch {
                    if Task.isCancelled { return }
                    failed.append("\(labels[p.environmentId] ?? p.environmentId): \(error)")
                }
            }
            guard let self, !Task.isCancelled else { return }
            busy = false
            if failed.isEmpty { host?.close() }
            else { context.toast?("Simlock host not saved everywhere", failed.joined(separator: "\n"), .error) }
        }
    }
}

/// The editor's fields top down: Name, Gateway URL, a token per environment with Clear, the token help, the two limits
/// side by side, the lease note and the problem line.
final class SimlockHostEditorForm: DSView {
    let name = InputView(placeholder: "")
    let url = InputView(placeholder: "https://gateway.example.ts.net:4700")
    let tokens: [SecureInputView]
    let clears: [ButtonView]
    var saved: [Bool]
    let leases = InputView(placeholder: "1–20")
    let minutes = InputView(placeholder: "5–240")
    private let labels: [LabelView]
    private let tokenLabels: [LabelView]
    private let help: TextBlockView
    private let note: TextBlockView
    private let problem = TextBlockView("", font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.destructive))

    init(tokenLabels: [String], saved: [Bool], several: Bool, isNew: Bool) {
        self.saved = saved
        tokens = saved.map { SecureInputView(placeholder: $0 ? "Saved. Type to replace it." : "Optional") }
        clears = tokenLabels.map { label in
            let b = ButtonView(icon: .x, variant: .ghostDestructive, size: .iconSm)
            b.setAccessibilityLabel("Clear agent token")
            return b
        }
        labels = ["Name", "Gateway URL", "Devices at once", "Lease minutes"].map { LabelView($0, font: DSFont.ui(14)) }
        self.tokenLabels = tokenLabels.map { LabelView($0, font: DSFont.ui(14)) }
        help = TextBlockView((several ? "Leases, drives, and streams devices. Create one per environment with " : "Leases, drives, and streams devices. Create one with ")
                             + "simlock --gateway token create --role agent, or leave it blank to add it later. A blank token uses the machine's "
                             + "AGENT_DEVICE_DAEMON_AUTH_TOKEN when its AGENT_DEVICE_DAEMON_BASE_URL is this gateway.",
                             font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
        note = TextBlockView(isNew ? "A lease ends after the lease minutes even while in use."
                                 : "A lease ends after the lease minutes even while in use. Saving restarts this host, which releases its devices.",
                             font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        ([name, url, leases, minutes, help, note, problem] as [NSView] + labels + self.tokenLabels + tokens + clears).forEach(addSubview)
        leases.setAccessibilityLabel("Devices at once")
        minutes.setAccessibilityLabel("Lease minutes")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setProblem(_ text: String?) {
        problem.text = text ?? ""
        problem.isHidden = text == nil
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func setClears(_ shown: [Bool], enabled: Bool) {
        for (b, s) in zip(clears, shown) { b.isHidden = !s; b.isEnabled = enabled }
        needsLayout = true
    }

    /// `space-y-1.5` label over field, 16pt between fields (DialogPanel's `gap-4`).
    private func frames(width: CGFloat) -> (rects: [(NSView, NSRect)], height: CGFloat) {
        var y: CGFloat = 0
        var out: [(NSView, NSRect)] = []
        func field(_ label: NSView, _ input: NSView, x: CGFloat = 0, w: CGFloat, trailing: NSView? = nil) {
            out.append((label, NSRect(x: x, y: y, width: w, height: 20)))
            let inputWidth = trailing?.isHidden == false ? w - 36 : w
            out.append((input, NSRect(x: x, y: y + 26, width: inputWidth, height: 32)))
            if let trailing { out.append((trailing, NSRect(x: x + w - 28, y: y + 28, width: 28, height: 28))) }
        }
        field(labels[0], name, w: width); y += 58 + 16
        field(labels[1], url, w: width); y += 58 + 16
        for i in tokens.indices { field(tokenLabels[i], tokens[i], w: width, trailing: clears[i]); y += 58 + 12 }
        let helpH = help.height(forWidth: width)
        out.append((help, NSRect(x: 0, y: y, width: width, height: helpH))); y += helpH + 16
        let half = (width - 12) / 2
        field(labels[2], leases, w: half); field(labels[3], minutes, x: half + 12, w: half); y += 58 + 16
        let noteH = note.height(forWidth: width)
        out.append((note, NSRect(x: 0, y: y, width: width, height: noteH))); y += noteH
        if !problem.isHidden {
            y += 16
            let h = problem.height(forWidth: width)
            out.append((problem, NSRect(x: 0, y: y, width: width, height: h))); y += h
        }
        return (out, y)
    }

    func height(forWidth width: CGFloat) -> CGFloat { frames(width: width).height }
    override var intrinsicContentSize: NSSize { NSSize(width: 464, height: height(forWidth: bounds.width > 0 ? bounds.width : 464)) }

    override func layout() {
        super.layout()
        for (v, r) in frames(width: bounds.width).rects { v.frame = r }
    }
}
