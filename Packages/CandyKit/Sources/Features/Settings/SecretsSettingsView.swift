import AppKit
import DesignSystem
import T3Protocol

/// Secret providers an environment's settings read secrets from (contracts secretReference.ts, settings.ts:1104-1116,
/// secret-provider-onepassword shared/definition.ts at 6360). Only 1Password exists. The secrets themselves stay with
/// the provider; settings hold `{provider, reference}`.
enum SecretProviders {
    /// `SecretReference`: `{provider, reference}` with a provider slug and a one-line path.
    static func isReference(_ value: JSONValue?) -> Bool {
        guard let provider = value?["provider"]?.stringValue, let reference = value?["reference"]?.stringValue else { return false }
        return isSlug(provider) && !reference.trimmingCharacters(in: .whitespaces).isEmpty && reference.count <= 1024
            && !reference.contains(where: \.isNewline)
    }

    /// `SecretProviderSlug`: 1 to 64 of `[a-zA-Z0-9_-]`, starting with a letter or digit.
    static func isSlug(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, s.count <= 64, isAlnum(first) else { return false }
        return s.unicodeScalars.allSatisfy { isAlnum($0) || $0 == "_" || $0 == "-" }
    }
    private static func isAlnum(_ c: Unicode.Scalar) -> Bool { c.isASCII && (CharacterSet.alphanumerics.contains(c)) }

    /// `OnePasswordAccount`: what `op --account` takes, never starting with `-`.
    static func isOnePasswordAccount(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, s.count <= 253, isAlnum(first) else { return false }
        return s.unicodeScalars.allSatisfy { isAlnum($0) || $0 == "." || $0 == "_" || $0 == "-" }
    }

    // ponytail: compiled once; 1Password's reference syntax (shared/definition.ts:27-32)
    private static let opName = #"[A-Za-z0-9._-](?:[A-Za-z0-9 ._-]*[A-Za-z0-9._-])?"#
    private static let opReference = try! NSRegularExpression(pattern: "^op://\(opName)(?:/\(opName)){2,3}(?:\\?[a-z-]+=[A-Za-z0-9_-]+)?$")
    static let onePasswordPlaceholder = "op://vault/item/field"
    static let onePasswordInvalid = "Use a 1Password reference like op://vault/item/field."

    /// `isReference` of the 1Password definition.
    static func isOnePasswordReference(_ s: String) -> Bool {
        s.count <= 1024 && opReference.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// `classifySecretProvider`: a 1Password provider's account, or nil for a kind or config this app can't read.
    static func onePasswordAccount(_ config: JSONValue) -> String? {
        guard config["kind"]?.stringValue == "one_password", let account = config["config"]?["account"]?.stringValue,
              isOnePasswordAccount(account) else { return nil }
        return account
    }

    /// `secretProviderIdFromName`: lowercase, runs of anything else to one dash, trimmed, 64 at most.
    static func id(fromName name: String) -> String? {
        var slug = "", dash = false
        for c in name.lowercased().unicodeScalars {
            if c.isASCII, CharacterSet.alphanumerics.contains(c) { slug.unicodeScalars.append(c); dash = false }
            else if !dash { slug += "-"; dash = true }
        }
        slug = String(slug.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(64))
        while slug.hasSuffix("-") { slug.removeLast() }
        return isSlug(slug) ? slug : nil
    }

    /// `fallbackSecretProviderId` (#47240): names with no Latin letter or digit take the first free generic id.
    static func fallbackId(_ existing: Set<String>) -> String {
        var n = 1
        while true {
            let id = n == 1 ? "one-password" : "one-password-\(n)"
            if !existing.contains(id) { return id }
            n += 1
        }
    }

    struct Issues: Equatable { var name: String?; var account: String? }

    /// `secretProviderFromDraft`: the entry Save writes, or a message per field that blocks it. `editing` keeps its id.
    static func fromDraft(name: String, account: String, existing: Set<String>, editing: String?) -> Result<(id: String, config: JSONValue), IssuesError> {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let acct = account.trimmingCharacters(in: .whitespacesAndNewlines)
        var issues = Issues()
        var id: String?
        if label.isEmpty { issues.name = "Enter a name." }
        else if label.count > 64 { issues.name = "Use 64 characters or fewer." }
        else if let editing { id = editing }
        else {
            let candidate = Self.id(fromName: label) ?? fallbackId(existing)
            if existing.contains(candidate) { issues.name = "A secret provider with this name exists." } else { id = candidate }
        }
        if acct.isEmpty { issues.account = "Enter the 1Password account." }
        else if !isOnePasswordAccount(acct) { issues.account = "1Password account must be a shorthand, sign-in address, or ID with no spaces." }
        guard let id, issues == Issues() else { return .failure(IssuesError(issues: issues)) }
        return .success((id, .object(["kind": .string("one_password"), "label": .string(label), "config": .object(["account": .string(acct)])])))
    }
    struct IssuesError: Error, Equatable { var issues: Issues }

    struct Use: Equatable { var id: String; var label: String }

    /// `secretProviderUses` (SecretsSettings.logic.ts:36-128): what reads from `providerId`, in settings order. Each
    /// owner's fields and their keyed entries hold the references.
    // ponytail: a field shows its key name, not the form's label ("apiKey", not "API key"); add the labels if users ask
    static func uses(_ settings: JSONValue, providerId: String) -> [Use] {
        func refs(_ value: JSONValue?, ownerId: String, owner: String) -> [Use] {
            guard let fields = value?.objectValue else { return [] }
            return fields.keys.sorted().flatMap { field -> [Use] in
                let v = fields[field]
                if isReference(v) { return v?["provider"]?.stringValue == providerId ? [Use(id: "\(ownerId):\(field):", label: "\(owner) · \(field)")] : [] }
                return (v?.objectValue ?? [:]).keys.sorted().compactMap { key in
                    let entry = v?[key]
                    return isReference(entry) && entry?["provider"]?.stringValue == providerId
                        ? Use(id: "\(ownerId):\(field):\(key)", label: "\(owner) · \(key)") : nil
                }
            }
        }
        var out: [Use] = []
        let instances = settings["providerInstances"]?.objectValue ?? [:]
        for id in instances.keys.sorted() {
            let instance = instances[id]
            let owner = instance?["displayName"]?.stringValue ?? instance?["driver"]?.stringValue.map(ProviderStatusBannerLogic.driverLabel) ?? id
            out += refs(instance?["config"], ownerId: "provider:\(id)", owner: owner)
            for variable in instance?["environment"]?.arrayValue ?? [] {
                guard let name = variable["name"]?.stringValue, isReference(variable["value"]),
                      variable["value"]?["provider"]?.stringValue == providerId else { continue }
                out.append(Use(id: "provider:\(id):env:\(name)", label: "\(owner) · \(name)"))
            }
        }
        let hosts = settings["sourceControlHosts"]?.objectValue ?? [:]
        for kind in hosts.keys.sorted() {
            out += refs(hosts[kind], ownerId: "source-control:\(kind)", owner: ["github": "GitHub", "bitbucket": "Bitbucket", "gitlab": "GitLab"][kind] ?? kind)
        }
        let quotas = settings["usageLimitSources"]?.objectValue ?? [:]
        for id in quotas.keys.sorted() {
            out += refs(quotas[id], ownerId: "usage-limit:\(id)", owner: quotas[id]?["label"]?.stringValue ?? quotas[id]?["url"]?.stringValue ?? id)
        }
        let generators = settings["textGenerators"]?.objectValue ?? [:]
        for id in generators.keys.sorted() {
            out += refs(generators[id], ownerId: "text-generator:\(id)", owner: generators[id]?["label"]?.stringValue ?? generators[id]?["baseUrl"]?.stringValue ?? id)
        }
        for (key, prefix) in [("easDeviceHosts", "eas"), ("simlockDeviceHosts", "simlock")] {
            for host in settings[key]?.arrayValue ?? [] {
                let id = host["id"]?.stringValue ?? ""
                out += refs(host, ownerId: "\(prefix):\(id)", owner: host["label"]?.stringValue ?? id)
            }
        }
        for provider in Speech.cloudProviders {
            let credential = settings["cloudSpeechCredentials"]?[provider]
            if isReference(credential), credential?["provider"]?.stringValue == providerId {
                out.append(Use(id: "voice:\(provider)", label: "Voice · \(Speech.cloudLabel(provider))"))
            }
        }
        return out
    }

    /// The providers a key field can read from (`configuredSecretSources`): none unless the environment has the
    /// `secretProviders` flag and takes `secretReferences`.
    static func sources(_ config: ServerProviderConfig?) -> [(id: String, label: String)] {
        guard let config, config.capabilities.contains("featureFlags.secretProviders"), config.capabilities.contains("secretReferences") else { return [] }
        let providers = config.settings.raw["secretProviders"]?.objectValue ?? [:]
        return providers.keys.sorted().compactMap { id in
            guard let p = providers[id], onePasswordAccount(p) != nil else { return nil }
            return (id, p["label"]?.stringValue ?? id)
        }
    }
}

/// Settings > Secrets (SecretsSettings.tsx at 6360): the environment's secret providers with Add, Edit and Remove.
public final class SecretsSettingsView: ScopedSettingsPage {
    public init(context: SettingsPageContext) {
        super.init(context: context)
        sentence.singleEnvironment = true
        binder.add { [weak self] in self?.update() }
    }

    private var environment: SettingsScopeEnvironment? { context.scope.singleEnvironment }
    private var config: ServerProviderConfig? { environment.flatMap { context.configs[$0.id] } }
    private var providers: [String: JSONValue] { config?.settings.raw["secretProviders"]?.objectValue ?? [:] }

    private func note(_ text: String) -> SettingsSectionView {
        let s = SettingsSectionView(title: "Secret providers", rows: [SettingsGroupNote(text)])
        anchors["secret-providers"] = s
        return s
    }

    private func update() {
        sentence.impliedMachine = environment?.id
        sentence.refresh()
        guard let env = environment, env.connected, let config else {
            body = [note("Connect an environment to manage the secret providers its provider variables read from.")]
            return
        }
        guard config.capabilities.contains("secretProviderSettings") else {
            body = [note("Update T3 Code on \(env.label) to manage its secret providers.")]
            return
        }
        let readOnly = !env.canWrite || context.scope.isProjectScope
        var rows: [any SettingsGroupRow] = []
        if context.scope.isProjectScope { rows.append(SettingsGroupNote("Environment-wide setting. Select an environment to change it.")) }
        let entries = providers.sorted { ($0.value["label"]?.stringValue ?? $0.key) < ($1.value["label"]?.stringValue ?? $1.key) }
        if entries.isEmpty {
            rows.append(SettingsRowView(title: "No secret providers configured.", detail: "Add a 1Password account, then pick it as the source of a provider variable."))
        }
        for (id, provider) in entries {
            let label = provider["label"]?.stringValue ?? id
            let account = SecretProviders.onePasswordAccount(provider)
            let row = SettingsRowView(title: label, detail: account == nil ? "Unsupported provider (\(provider["kind"]?.stringValue ?? "unknown"))" : nil)
            row.titleIcon = account == nil ? nil : IconView(definition: SecretProviderIcon.onePassword, size: 18, color: Themed.color(\.foreground, 0.8))
            if let account { row.detailView = SecretAccountLine(account) }
            if !readOnly {
                var buttons: [NSView] = []
                if account != nil {
                    let edit = ButtonView("Edit", variant: .ghost, size: .xs)
                    edit.action = { [weak self] in self?.presentDialog(editing: id) }
                    buttons.append(edit)
                }
                let remove = ButtonView("Remove", variant: .ghost, size: .xs)
                remove.action = { [weak self] in self?.confirmRemove(id: id, label: label) }
                buttons.append(remove)
                row.control = SecretRowButtons(buttons)
            }
            rows.append(row)
        }
        let section = SettingsSectionView(title: "Secret providers", rows: rows)
        if !readOnly {
            let add = ButtonView("Add provider", icon: .plus, variant: .outline, size: .xs)
            add.action = { [weak self] in self?.presentDialog(editing: nil) }
            section.headerAction = add
        }
        anchors["secret-providers"] = section
        body = [section]
    }

    /// `updateSettings({secretProviders: {[id]: config | null}})` on the environment.
    private func write(_ id: String, _ value: JSONValue) {
        guard let env = environment?.id, let request = context.request else { return }
        Task { [weak self] in
            do {
                let result = try await request(env, "server.updateSettings", .object(["patch": .object(["secretProviders": .object([id: value])])]))
                self?.context.applySettings?(env, result)
            } catch {
                self?.context.toast?("Setting not saved", "\(error)", .error)
            }
        }
    }

    /// `SecretProviderDialog`: name and account, checked on Save, errors under each field once submitted.
    func presentDialog(editing: String?) {
        guard let env = environment else { return }
        let existing = editing.flatMap { providers[$0] }
        let dialog = DialogView(title: existing.map { "Edit \($0["label"]?.stringValue ?? editing ?? "")" } ?? "Add a 1Password provider",
                                message: "Provider variables on \(env.label) can read values from it by name. Values are read with the op CLI on that server when a provider starts.")
        dialog.maxWidth = 448
        let form = SecretProviderForm(name: existing?["label"]?.stringValue ?? "", account: existing.flatMap(SecretProviders.onePasswordAccount) ?? "")
        dialog.panelContent = [form]
        let cancel = ButtonView("Cancel", variant: .outline)
        let save = ButtonView(existing == nil ? "Add provider" : "Save changes")
        dialog.footerVariant = .bare
        dialog.footerButtons = [cancel, save]
        dialog.initialFocus = form.name
        guard let host = context.presentDialog?(dialog) else { return }
        cancel.action = { [weak host] in host?.close() }
        let ids = Set(providers.keys)
        let submit: @MainActor () -> Void = { [weak self, weak host, weak form, weak dialog, weak save] in
            guard let form else { return }
            switch SecretProviders.fromDraft(name: form.name.text, account: form.account.text, existing: ids, editing: editing) {
            case .success(let entry):
                host?.close()
                self?.write(entry.id, entry.config)
            case .failure(let e):
                form.show(e.issues)
                save?.isEnabled = false
                dialog?.needsLayout = true
            }
        }
        save.action = submit
        form.onSubmit = submit
        form.onChange = { [weak form, weak save, weak dialog] in
            guard let form, form.submitted else { return }
            let result = SecretProviders.fromDraft(name: form.name.text, account: form.account.text, existing: ids, editing: editing)
            if case .failure(let e) = result { form.show(e.issues) } else { form.show(.init()) }
            save?.isEnabled = (try? result.get()) != nil
            dialog?.needsLayout = true
        }
    }

    /// `RemoveSecretProviderButton` with `SecretProviderUses`: what reads from it gets unset; the secrets stay.
    private func confirmRemove(id: String, label: String) {
        let uses = SecretProviders.uses(config?.settings.raw ?? .null, providerId: id)
        let dialog = DialogView(kind: .alertDialog, title: "Remove \(label)?",
                                message: uses.isEmpty ? "Nothing reads from \(label). The secrets themselves are untouched."
                                    : "These read from \(label) and will be unset. The secrets themselves are untouched.")
        if !uses.isEmpty {
            let list = TextBlockView()
            list.font = DSFont.ui(14)
            list.lineHeight = 20
            list.text = uses.map { "• \($0.label)" }.joined(separator: "\n")
            list.maxLines = 9
            dialog.panelContent = [list]
        }
        let cancel = ButtonView("Cancel", variant: .outline)
        let remove = ButtonView("Remove provider", variant: .destructive)
        dialog.footerButtons = [cancel, remove]
        guard let host = context.presentDialog?(dialog) else { return }
        cancel.action = { [weak host] in host?.close() }
        remove.action = { [weak self, weak host] in host?.close(); self?.write(id, .null) }
    }
}

/// The 1Password glyph (Icons.tsx:552-559 `OnePasswordIcon`).
enum SecretProviderIcon {
    static let onePassword = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M12 0c6.627 0 12 5.373 12 12 0 6.628-5.373 12-12 12S0 18.628 0 12C0 5.373 5.373 0 12 0m-.893 4.86c-.485 0-.727.001-.913.095a.87.87 0 0 0-.378.379c-.094.185-.095.428-.095.912v2.747c0 .12 0 .182.016.238q.02.075.065.138a1 1 0 0 0 .175.162l.695.564c.113.092.17.139.19.194a.22.22 0 0 1 0 .15c-.02.056-.077.102-.19.194l-.695.564a1 1 0 0 0-.175.162.4.4 0 0 0-.065.138 1 1 0 0 0-.016.238v6.019c0 .485 0 .728.095.913a.87.87 0 0 0 .378.378c.186.094.428.094.913.094h1.786c.485 0 .727 0 .913-.094a.87.87 0 0 0 .378-.378c.095-.185.095-.428.095-.913v-2.747c0-.12 0-.182-.016-.238a.4.4 0 0 0-.065-.138 1 1 0 0 0-.175-.162l-.695-.564c-.113-.092-.17-.138-.191-.193a.22.22 0 0 1 0-.152c.02-.055.078-.1.19-.193l.696-.564a1 1 0 0 0 .175-.162.4.4 0 0 0 .065-.138 1 1 0 0 0 .016-.238V6.246c0-.484 0-.727-.095-.912a.87.87 0 0 0-.378-.379c-.186-.094-.428-.094-.913-.094Z"),
                     IconPaint(fill: .current)),
    ])
}

/// "1Password ·" then the account, blurred until clicked (`RedactedSensitiveText`).
final class SecretAccountLine: DSView {
    private let lead = LabelView("1Password ·", font: DSFont.ui(12), color: Themed.color(\.contrastMutedForeground, 0.8))
    private let account: UsageRedactedTextView
    init(_ value: String) {
        account = UsageRedactedTextView(value, font: DSFont.ui(12), lineHeight: 16, revealTooltip: "Click to reveal account", hideTooltip: "Click to hide account")
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 16))
        lead.lineHeight = 16
        account.setAccessibilityLabel("Toggle account visibility")
        addSubview(lead)
        addSubview(account)
    }
    override func layout() {
        super.layout()
        let lw = ceil(lead.textWidth)
        lead.frame = NSRect(x: 0, y: 0, width: lw, height: 16)
        account.frame = NSRect(x: lw + 4, y: 0, width: min(account.intrinsicContentSize.width, max(0, bounds.width - lw - 4)), height: 16)
    }
}

/// Edit and Remove (`flex items-center gap-1`).
final class SecretRowButtons: DSView {
    private let buttons: [NSView]
    init(_ buttons: [NSView]) {
        self.buttons = buttons
        super.init(frame: .zero)
        buttons.forEach(addSubview)
        frame.size = intrinsicContentSize
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: buttons.reduce(0) { $0 + $1.intrinsicContentSize.width } + CGFloat(max(0, buttons.count - 1)) * 4, height: 24)
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for b in buttons { let w = b.intrinsicContentSize.width; b.frame = NSRect(x: x, y: 0, width: w, height: 24); x += w + 4 }
    }
}

/// The dialog's form: Name, then Account with its hint (`grid gap-4`, each `grid gap-1.5`).
final class SecretProviderForm: DSView {
    let name = InputView(placeholder: "Personal", text: "")
    let account = InputView(placeholder: "my.1password.com", text: "")
    private let nameLabel = LabelView("Name", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let accountLabel = LabelView("Account", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let nameError = TextBlockView()
    private let accountError = TextBlockView()
    private let hint = TextBlockView()
    private(set) var submitted = false
    var onSubmit: (@MainActor () -> Void)?
    var onChange: (@MainActor () -> Void)?

    init(name: String, account: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 0))
        self.name.text = name
        self.account.text = account
        self.name.setAccessibilityLabel("Name")
        self.account.setAccessibilityLabel("Account")
        for l in [nameLabel, accountLabel] { l.lineHeight = 16 }
        for t in [nameError, accountError, hint] { t.font = DSFont.ui(12); t.lineHeight = 16; t.color = Themed.color(\.mutedForeground) }
        nameError.color = Themed.color(\.destructive)
        accountError.color = Themed.color(\.destructive)
        hint.text = "The account shorthand, sign-in address without https://, or ID that op account list shows."
        for f in [self.name, self.account] {
            f.onChange = { [weak self] _ in self?.onChange?() }
            f.onSubmit = { [weak self] in self?.submitted = true; self?.onSubmit?() }
        }
        for v in [nameLabel, self.name, nameError, accountLabel, self.account, accountError, hint] as [NSView] { addSubview(v) }
    }

    func show(_ issues: SecretProviders.Issues) {
        submitted = true
        nameError.text = issues.name ?? ""
        accountError.text = issues.account ?? ""
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func rows(_ w: CGFloat) -> [(NSView, CGFloat)] {
        var r: [(NSView, CGFloat)] = [(nameLabel, 16), (name, 32)]
        if !nameError.text.isEmpty { r.append((nameError, nameError.height(forWidth: w))) }
        r.append((accountLabel, 16)); r.append((account, 32))
        if !accountError.text.isEmpty { r.append((accountError, accountError.height(forWidth: w))) }
        r.append((hint, hint.height(forWidth: w)))
        return r
    }

    override var intrinsicContentSize: NSSize {
        let w = bounds.width > 0 ? bounds.width : 400
        let r = rows(w)
        // gap-1.5 inside a field, gap-4 between Name and Account.
        return NSSize(width: NSView.noIntrinsicMetric, height: r.reduce(0) { $0 + $1.1 } + CGFloat(r.count - 1) * 6 + 10)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for (view, h) in rows(bounds.width) {
            if view === accountLabel { y += 10 }
            view.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h + 6
        }
        nameError.isHidden = nameError.text.isEmpty
        accountError.isHidden = accountError.text.isEmpty
    }
}
