import AppKit
import DesignSystem
import T3Protocol

/// Expo hosts in Settings > Devices (6360 settings/easDeviceHostsSettings.logic.ts, contracts/device.ts:37-70).
/// A host is `{kind: "eas", id, label, appId?, accessToken, maxSessionMinutes 1-115, idleMinutes 1-60,
/// maxConcurrentSessions 1-20}` with idle minutes under session minutes. The token is a settings secret, so a saved
/// one arrives redacted.
public enum EasHosts {
    /// `newEasDeviceHost`.
    public static func new(id: String) -> JSONValue {
        .object(["kind": .string("eas"), "id": .string(id), "label": .string("Expo Simulators"), "accessToken": .string(""),
                 "maxSessionMinutes": .number(30), "idleMinutes": .number(10), "maxConcurrentSessions": .number(2)])
    }

    /// `updateEasDeviceHosts`: adds, replaces or removes one host. With `keepToken` the environment keeps the token it
    /// holds, since a saved token arrives redacted and one environment's token says nothing about another's.
    public static func update(_ hosts: [JSONValue], _ host: JSONValue, remove: Bool, keepToken: Bool = false) -> [JSONValue] {
        let id = host["id"]?.stringValue
        if remove { return hosts.filter { $0["id"]?.stringValue != id } }
        let existing = hosts.first { $0["id"]?.stringValue == id }
        var next = host
        if keepToken, var o = host.objectValue {
            o["accessToken"] = existing?["accessToken"] ?? .string("")
            next = .object(o)
        }
        return existing != nil ? hosts.map { $0["id"]?.stringValue == id ? next : $0 } : hosts + [next]
    }

    /// `easDeviceHostRemoved` (6cd4f631cc): true once no loaded environment lists the host, so saving it would add it back.
    public static func removed(_ lists: [[JSONValue]], id: String) -> Bool {
        !lists.isEmpty && !lists.contains { $0.contains { $0["id"]?.stringValue == id } }
    }

    static func int(_ v: JSONValue?) -> Int? {
        v?.doubleValue.flatMap { $0.isFinite && $0 == $0.rounded() && abs($0) < 1e9 ? Int($0) : nil }
    }

    /// Why Save is off, or nil (`EasDeviceHostEditor` `problem`).
    public static func problem(_ host: JSONValue) -> String? {
        let label = (host["label"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        let n = int(host["maxConcurrentSessions"]), session = int(host["maxSessionMinutes"]), idle = int(host["idleMinutes"])
        if !label.isEmpty, let n, (1...20).contains(n), let session, (1...115).contains(session), let idle, (1...60).contains(idle),
           idle < session { return nil }
        if let session, session > 0, let idle, idle >= session { return "Idle minutes must be smaller than session minutes." }
        return "Give the host a label and limits within the ranges shown."
    }

    /// `easSessionLimits`.
    public static func limits(_ host: JSONValue) -> String {
        let n = int(host["maxConcurrentSessions"]) ?? 2, session = int(host["maxSessionMinutes"]) ?? 30, idle = int(host["idleMinutes"]) ?? 10
        return "Up to \(n) \(n == 1 ? "session" : "sessions") at once, each stopped after \(session) min or \(idle) idle min"
    }

    /// `DeviceEasAccount` (contracts/device.ts:127-131).
    public struct Account: Equatable, Sendable {
        public var signedInAs: String
        /// `settings`, `env` or `eas-login`.
        public var credentialSource: String
        public var apps: [(id: String, fullName: String)]
        public static func == (a: Account, b: Account) -> Bool {
            a.signedInAs == b.signedInAs && a.credentialSource == b.credentialSource && a.apps.map(\.id) == b.apps.map(\.id)
        }

        /// The server's answer, with at most 500 projects.
        public init?(_ value: JSONValue) {
            guard let who = value["signedInAs"]?.stringValue, let source = value["credentialSource"]?.stringValue else { return nil }
            signedInAs = who
            credentialSource = source
            apps = (value["apps"]?.arrayValue ?? []).prefix(500).compactMap { app in
                guard let id = app["id"]?.stringValue, let name = app["fullName"]?.stringValue else { return nil }
                return (id, name)
            }
        }

        /// `SIGNED_IN_MESSAGES`.
        public var message: String {
            switch credentialSource {
            case "settings": "Signed in as \(signedInAs) with the access token saved here."
            case "env": "Signed in as \(signedInAs) with EXPO_TOKEN on the server."
            default: "Signed in as \(signedInAs) with the server's eas login."
            }
        }
    }

    /// The `device.easAccount` input: a saved host's own token, a new one, or an empty one for a cleared token so the
    /// check doesn't fall back to the token Save is about to drop.
    public static func checkInput(token: SimlockHosts.Token, hostId: String, isNew: Bool) -> JSONValue {
        switch token {
        case .saved: isNew ? .object([:]) : .object(["hostId": .string(hostId)])
        case .new(let value): .object(["accessToken": .string(value)])
        case .cleared: .object(["accessToken": .string("")])
        }
    }
}

/// `EasDeviceHostEditor`: Name, an Expo access token with Clear, the account check, the Expo project, three limits,
/// Save host. A host that another client removed while it is open can't be saved back (6cd4f631cc).
// ponytail: plain token only, no secret references from the Secrets providers; add the source picker when a provider is configured here
@MainActor
final class EasHostEditor {
    let dialog: DialogView
    let form: EasHostEditorForm
    private let save = ButtonView("Save host")
    private let cancel = ButtonView("Cancel", variant: .ghost)
    private weak var host: ModalHost?
    private let context: SettingsPageContext
    private let original: JSONValue
    private let isNew: Bool
    /// The environment the account check runs on.
    private let environmentId: String
    private var token: SimlockHosts.Token
    private var account: Check = .checking
    private var latestCheck = 0
    private var task: Task<Void, Never>?
    private var busy = false { didSet { refresh() } }
    private var appId: String?

    enum Check: Equatable { case idle, checking, signedIn(EasHosts.Account), failed(String) }

    init(context: SettingsPageContext, original: JSONValue?, environmentId: String) {
        self.context = context
        self.environmentId = environmentId
        isNew = original == nil
        self.original = original ?? EasHosts.new(id: UUID().uuidString.lowercased())
        let saved = !(self.original["accessToken"]?.stringValue ?? "").isEmpty
        token = saved ? .saved : .cleared
        appId = self.original["appId"]?.stringValue
        dialog = DialogView(title: isNew ? "Add Expo host" : "Edit Expo host",
                            message: "The environment's server signs in to Expo and starts the sessions. Without a token here it uses EXPO_TOKEN, then its eas login.")
        form = EasHostEditorForm(saved: saved, isNew: isNew)
        form.name.text = self.original["label"]?.stringValue ?? ""
        form.sessions.text = EasHosts.int(self.original["maxConcurrentSessions"]).map(String.init) ?? ""
        form.minutes.text = EasHosts.int(self.original["maxSessionMinutes"]).map(String.init) ?? ""
        form.idle.text = EasHosts.int(self.original["idleMinutes"]).map(String.init) ?? ""
        dialog.panelContent = [form]
        dialog.footerButtons = [cancel, save]
        dialog.initialFocus = form.name
        cancel.action = { [weak self] in if self?.busy == false { self?.host?.close() } }
        save.action = { [weak self] in self?.submit() }
        for input in [form.name, form.sessions, form.minutes, form.idle] { input.onChange = { [weak self] _ in self?.refresh() } }
        form.token.onChange = { [weak self] value in
            guard let self else { return }
            // Emptying the field keeps a saved token; Clear drops it.
            token = !value.isEmpty ? .new(value) : (form.saved ? .saved : .cleared)
            resetAccount()
        }
        form.clear.action = { [weak self] in
            guard let self else { return }
            token = .cleared
            form.saved = false
            form.token.text = ""
            resetAccount()
        }
        form.check.action = { [weak self] in self?.checkAccount() }
        form.project.onChange = { [weak self] index in
            guard let self else { return }
            appId = index == 0 ? nil : projectIds[safe: index - 1]
            refresh()
        }
        refresh()
    }

    func present() {
        host = context.presentDialog?(dialog)
        let previous = host?.onDismiss
        host?.onDismiss = { [weak self] in self?.task?.cancel(); previous?() }
        // Checking on open names the saved project and shows a rejected credential before anything changes.
        checkAccount()
    }

    /// `appId` first when the account doesn't list it, then the account's projects.
    private var projectIds: [String] {
        let apps = if case .signedIn(let a) = account { a.apps } else { [(id: String, fullName: String)]() }
        return (appId.map { id in apps.contains { $0.id == id } ? [] : [id] } ?? []) + apps.map(\.id)
    }

    /// `easDeviceHostRemoved` over the environments the editor saves to.
    var removed: Bool {
        guard !isNew, let id = original["id"]?.stringValue else { return false }
        return EasHosts.removed(context.scope.targets.map { $0.settings["easDeviceHosts"].arrayValue ?? [] }, id: id)
    }

    var draft: JSONValue {
        var h = original.objectValue ?? [:]
        h["label"] = .string(form.name.text.trimmingCharacters(in: .whitespaces))
        h["maxConcurrentSessions"] = Int(form.sessions.text.trimmingCharacters(in: .whitespaces)).map { .number(Double($0)) } ?? .null
        h["maxSessionMinutes"] = Int(form.minutes.text.trimmingCharacters(in: .whitespaces)).map { .number(Double($0)) } ?? .null
        h["idleMinutes"] = Int(form.idle.text.trimmingCharacters(in: .whitespaces)).map { .number(Double($0)) } ?? .null
        h["appId"] = appId.map(JSONValue.string)
        if h["appId"] == nil { h.removeValue(forKey: "appId") }
        switch token {
        case .saved: break
        case .new(let value): h["accessToken"] = .string(value.trimmingCharacters(in: .whitespacesAndNewlines))
        case .cleared: h["accessToken"] = .string("")
        }
        return .object(h)
    }

    func refresh() {
        let problem = EasHosts.problem(draft)
        let gone = removed
        save.isEnabled = !busy && problem == nil && !gone && context.scope.canWrite
        cancel.isEnabled = !busy
        dialog.showsCloseButton = !busy
        form.setProblem(problem, removed: gone)
        form.clear.isHidden = token == .cleared
        form.clear.isEnabled = !busy
        form.check.isEnabled = !busy && account != .checking
        form.check.title = account == .checking ? "Checking…" : "Check account"
        let status = switch account {
        case .signedIn(let a): a.message
        case .failed(let error): error
        case .checking: "Checking the Expo account…"
        case .idle: "Check the Expo account before choosing a project."
        }
        form.setStatus(status)
        let apps = if case .signedIn(let a) = account { a.apps } else { [(id: String, fullName: String)]() }
        let ids = projectIds
        form.project.options = ["From the thread's project"] + ids.map { id in apps.first { $0.id == id }?.fullName ?? id }
        form.project.selectedIndex = appId.flatMap { id in ids.firstIndex(of: id).map { $0 + 1 } } ?? 0
        form.project.isEnabled = !busy
    }

    /// A check answers for the credential it was asked about: a later check or a token edit makes it stale.
    private func resetAccount() {
        latestCheck += 1
        account = .idle
        refresh()
    }

    private func checkAccount() {
        guard let request = context.request, let id = original["id"]?.stringValue else { return }
        latestCheck += 1
        let run = latestCheck
        account = .checking
        refresh()
        let input = EasHosts.checkInput(token: token, hostId: id, isNew: isNew)
        Task { [weak self] in
            let result: Check
            do {
                let value = try await request(self?.environmentId ?? "", "device.easAccount", input)
                result = EasHosts.Account(value).map(Check.signedIn) ?? .failed("The server sent an Expo account this app can't read.")
            } catch {
                result = .failed("\(error)")
            }
            guard let self, run == latestCheck else { return }
            account = result
            refresh()
        }
    }

    func submit() {
        guard !busy, !removed, EasHosts.problem(draft) == nil, let request = context.request else { return }
        let next = draft
        let keepToken = !isNew && token == .saved
        let patches = context.scope.targets.map { t in
            (t.environmentId, t.label, EasHosts.update(t.settings["easDeviceHosts"].arrayValue ?? [], next, remove: false, keepToken: keepToken))
        }
        busy = true
        task = Task { [weak self] in
            var failed: [String] = []
            for (envId, label, hosts) in patches {
                do {
                    let result = try await request(envId, "server.updateSettings", .object(["patch": .object(["easDeviceHosts": .array(hosts)])]))
                    self?.context.applySettings?(envId, result)
                } catch {
                    if Task.isCancelled { return }
                    failed.append("\(label): \(error)")
                }
            }
            guard let self, !Task.isCancelled else { return }
            busy = false
            if failed.isEmpty { host?.close() }
            else { context.toast?("Expo host not saved everywhere", failed.joined(separator: "\n"), .error) }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// The editor's fields top down.
final class EasHostEditorForm: DSView {
    let name = InputView(placeholder: "")
    let token: SecureInputView
    let clear = ButtonView(icon: .x, variant: .ghostDestructive, size: .iconSm)
    var saved: Bool
    let check = ButtonView("Check account", variant: .outline, size: .sm)
    let project = SelectView(options: ["From the thread's project"], selected: 0, size: .sm)
    let sessions = InputView(placeholder: "1–20")
    let minutes = InputView(placeholder: "1–115")
    let idle = InputView(placeholder: "1–60")
    private let labels = ["Name", "Expo access token", "Expo project", "Sessions at once", "Session minutes", "Idle minutes"]
        .map { LabelView($0, font: DSFont.ui(14)) }
    private let statusBox = BoxDecorationLayer()
    private let status = TextBlockView("", font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
    private let projectHelp = TextBlockView("Sessions bill the project's Expo account. \"From the thread's project\" reads extra.eas.projectId from the project's app config.",
                                            font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
    private let note: TextBlockView
    private let problem = TextBlockView("", font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.destructive))
    private let removedLine = TextBlockView("This device host no longer exists.", font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.destructive))

    init(saved: Bool, isNew: Bool) {
        self.saved = saved
        token = SecureInputView(placeholder: saved ? "Saved. Type to replace it." : "Optional")
        note = TextBlockView("Expo Simulators needs a paid Expo account. A session runs for up to 115 minutes and stops early when it is idle for the idle minutes, so idle minutes must be less than session minutes."
                             + (isNew ? "" : " Saving restarts this host and stops its running sessions."),
                             font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        var style = BoxStyle()
        style.radius = 8
        style.border = Themed.color(\.border, 0.6)
        statusBox.boxStyle = style
        statusBox.host = self
        layer?.addSublayer(statusBox)
        clear.setAccessibilityLabel("Clear access token")
        token.setAccessibilityLabel("Expo access token")
        project.setAccessibilityLabel("Expo project")
        sessions.setAccessibilityLabel("Sessions at once")
        minutes.setAccessibilityLabel("Session minutes")
        idle.setAccessibilityLabel("Idle minutes")
        status.setAccessibilityRole(.staticText)
        ([name, token, clear, check, project, sessions, minutes, idle, status, projectHelp, note, problem, removedLine] as [NSView] + labels)
            .forEach(addSubview)
        setProblem(nil, removed: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setStatus(_ text: String) {
        guard status.text != text else { return }
        status.text = text
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func setProblem(_ text: String?, removed: Bool) {
        problem.text = text ?? ""
        problem.isHidden = text == nil
        removedLine.isHidden = !removed
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// `space-y-1.5` label over field, 16pt between blocks (DialogPanel's `gap-4`).
    private func frames(width: CGFloat) -> (rects: [(NSView, NSRect)], box: NSRect, height: CGFloat) {
        var y: CGFloat = 0
        var out: [(NSView, NSRect)] = []
        func field(_ label: NSView, _ input: NSView, x: CGFloat = 0, w: CGFloat, trailing: NSView? = nil) {
            out.append((label, NSRect(x: x, y: y, width: w, height: 20)))
            let inputWidth = trailing?.isHidden == false ? w - 36 : w
            out.append((input, NSRect(x: x, y: y + 26, width: inputWidth, height: 32)))
            if let trailing { out.append((trailing, NSRect(x: x + w - 28, y: y + 28, width: 28, height: 28))) }
        }
        field(labels[0], name, w: width); y += 58 + 16
        field(labels[1], token, w: width, trailing: clear); y += 58 + 16
        // `rounded-lg border px-3 py-2.5`, the status beside Check account.
        let cs = check.intrinsicContentSize
        let sw = max(0, width - 24 - 12 - cs.width)
        let sh = status.height(forWidth: sw)
        let boxH = max(sh, cs.height) + 20
        let box = NSRect(x: 0, y: y, width: width, height: boxH)
        out.append((status, NSRect(x: 12, y: y + (boxH - sh) / 2, width: sw, height: sh)))
        out.append((check, NSRect(x: width - 12 - cs.width, y: y + (boxH - cs.height) / 2, width: cs.width, height: cs.height)))
        y += boxH + 16
        out.append((labels[2], NSRect(x: 0, y: y, width: width, height: 20)))
        out.append((project, NSRect(x: 0, y: y + 26, width: width, height: project.intrinsicContentSize.height)))
        y += 26 + project.intrinsicContentSize.height + 6
        let helpH = projectHelp.height(forWidth: width)
        out.append((projectHelp, NSRect(x: 0, y: y, width: width, height: helpH))); y += helpH + 16
        let third = (width - 24) / 3
        field(labels[3], sessions, w: third)
        field(labels[4], minutes, x: third + 12, w: third)
        field(labels[5], idle, x: 2 * (third + 12), w: third)
        y += 58 + 16
        let noteH = note.height(forWidth: width)
        out.append((note, NSRect(x: 0, y: y, width: width, height: noteH))); y += noteH
        for line in [problem, removedLine] where !line.isHidden {
            y += 16
            let h = line.height(forWidth: width)
            out.append((line, NSRect(x: 0, y: y, width: width, height: h))); y += h
        }
        return (out, box, y)
    }

    func height(forWidth width: CGFloat) -> CGFloat { frames(width: width).height }
    override var intrinsicContentSize: NSSize { NSSize(width: 464, height: height(forWidth: bounds.width > 0 ? bounds.width : 464)) }

    override func layout() {
        super.layout()
        let f = frames(width: bounds.width)
        for (v, r) in f.rects { v.frame = r }
        statusBox.layout(boxSize: f.box.size)
        statusBox.frame.origin = CGPoint(x: f.box.minX - statusBox.outset, y: f.box.minY - statusBox.outset)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); statusBox.setNeedsDisplay() }
}
