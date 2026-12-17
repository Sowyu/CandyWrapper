import AppKit
import DesignSystem
import T3Protocol

/// `CloudVoiceConfiguration` (CloudVoiceConfiguration.tsx:164-504 at 6347): turns on dictation through a cloud provider
/// the environment forwards to, with the key it needs. The key goes to the environment in
/// `POST /api/voice/cloud/:provider/key` and nowhere else: not settings, drafts or logs. Closing the dialog clears the
/// field. OpenRouter can also sign in, which makes the environment create its own key.
// ponytail: plain keys only; secret-manager references (SecretSourceSelect) come with secret providers
final class CloudVoiceDialog: DialogView {
    var close: (() -> Void)?

    private let context: SettingsPageContext
    private let environmentId: String
    private let label: String
    private let provider: String
    private let active: Bool
    private let connected: Bool
    private let canManage: Bool
    /// `ReadAloudKeyDialog` (ReadAloudKeyDialog.tsx at 6347): the same key, shared with dictation, turning on read aloud
    /// instead. OpenRouter then takes a pasted key like the others.
    var readAloudEnable: (() -> Void)? { didSet { apply() } }
    private var routed: Bool { provider == "openrouter" && readAloudEnable == nil }

    /// nil while loading; `.failed` after a failed read; `.absent` when an older server doesn't know the provider.
    private enum Saved: Equatable { case loading, failed, absent, value(Bool) }
    private var saved: Saved = .loading
    private var removing = false
    private var busy = false
    private var error = ""
    private var signIn: (state: String, pasteCode: Bool)?
    private var signInError = ""
    private var activeObserver: NSObjectProtocol?

    private let stack = CloudVoiceStack()
    private let note = TextBlockView("", font: DSFont.ui(14), lineHeight: 20)
    private let retry = ButtonView("Retry loading API key", variant: .outline, size: .sm)
    private let keyLabel = LabelView("API key", font: DSFont.ui(14, weight: .medium))
    let keyField = SecureInputView(placeholder: "Enter API key")
    private let keyHint = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.mutedForeground))
    private let signInButton = ButtonView("Sign in with OpenRouter", variant: .outline)
    private let signInStatus = TextBlockView("Finish signing in on OpenRouter, then come back here.", font: DSFont.ui(14), lineHeight: 20,
                                             color: Themed.color(\.mutedForeground))
    private let codeLabel = LabelView("Code from OpenRouter", font: DSFont.ui(14, weight: .medium))
    private let codeField = InputView(placeholder: "")
    private let finish = ButtonView("Finish", variant: .outline)
    private let signInErrorText = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.destructive))
    private let orPaste = CloudVoiceDivider("or paste an API key")
    private let errorText = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.destructive))

    private let removeLink = ButtonView("Remove key…", variant: .ghost, size: .sm)
    private let cancelButton = ButtonView("Cancel", variant: .outline, size: .sm)
    let primary = ButtonView("Save and enable", size: .sm)

    init(context: SettingsPageContext, environmentId: String, label: String, provider: String, active: Bool, connected: Bool, canManage: Bool = true) {
        self.context = context
        self.environmentId = environmentId
        self.label = label
        self.provider = provider
        self.active = active
        self.connected = connected
        self.canManage = canManage
        super.init(title: "")
        maxWidth = 448 // max-w-md
        keyField.setAccessibilityLabel("\(Speech.cloudCompany(provider)) API key")
        keyField.revealLabel = "Show key"
        keyField.onChange = { [weak self] _ in self?.apply() }
        keyField.onSubmit = { [weak self] in self?.submit() }
        referenceField.setAccessibilityLabel("\(Speech.cloudCompany(provider)) API key reference")
        referenceField.onChange = { [weak self] _ in self?.apply() }
        referenceField.onSubmit = { [weak self] in self?.submit() }
        sourceSelect.setAccessibilityLabel("\(Speech.cloudCompany(provider)) API key source")
        if let saved = savedReference, let i = sources.firstIndex(where: { $0.id == saved["provider"]?.stringValue }) {
            sourceId = sources[i].id
            sourceSelect.selectedIndex = i + 1
            referenceField.text = saved["reference"]?.stringValue ?? ""
        }
        sourceSelect.onChange = { [weak self] i in
            guard let self else { return }
            self.sourceId = i > 0 && i <= self.sources.count ? self.sources[i - 1].id : nil
            self.keyField.text = ""
            self.referenceField.text = ""
            self.error = ""
            self.apply()
        }
        codeField.setAccessibilityLabel("Code from OpenRouter")
        codeField.onChange = { [weak self] _ in self?.apply() }
        codeField.onSubmit = { [weak self] in self?.finishSignIn() }
        retry.action = { [weak self] in self?.loadKeys() }
        signInButton.iconDefinition = CloudVoiceIcons.openRouter
        signInButton.action = { [weak self] in self?.startSignIn() }
        finish.action = { [weak self] in self?.finishSignIn() }
        removeLink.action = { [weak self] in self?.removing = true; self?.apply() }
        cancelButton.action = { [weak self] in self?.dismiss() }
        primary.action = { [weak self] in self?.primaryPressed() }
        panelContent = [stack]
        apply()
        loadKeys()
    }

    isolated deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    /// Clears the key and anything the sign-in started before the dialog goes.
    func dismiss() {
        guard !busy else { return }
        keyField.text = ""
        referenceField.text = ""
        codeField.text = ""
        signIn = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver); self.activeObserver = nil }
        close?()
    }

    private func call(_ method: String, _ path: String, _ body: JSONValue?) async throws -> JSONValue {
        guard let request = context.voiceRequest else { throw CancellationError() }
        return try await request(environmentId, method, path, body)
    }

    private func loadKeys() {
        guard connected else { return }
        saved = .loading
        apply()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let keys = try await self.call("GET", Speech.cloudKeysPath, nil)
                self.saved = Speech.hasCloudKey(keys, provider: self.provider).map(Saved.value) ?? .absent
            } catch {
                self.saved = .failed
            }
            self.apply()
        }
    }

    private var savedValue: Bool? { if case .value(let v) = saved { v } else { nil } }
    private var draft: String { (sourceId == nil ? keyField.text : referenceField.text).trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The key, or a reference into a secret provider (`secretRequestReference`), as the environment takes it.
    private var credential: JSONValue? {
        guard let sourceId else { return Speech.isApiKey(draft) ? .string(draft) : nil }
        guard sources.contains(where: { $0.id == sourceId }), SecretProviders.isOnePasswordReference(draft) else { return nil }
        return .object(["provider": .string(sourceId), "reference": .string(draft)])
    }
    /// The saved credential when it reads from a provider this environment still has.
    private var savedReference: JSONValue? {
        let existing = context.configs[environmentId]?.settings.raw["cloudSpeechCredentials"]?[provider]
        guard SecretProviders.isReference(existing), sources.contains(where: { $0.id == existing?["provider"]?.stringValue }) else { return nil }
        return existing
    }
    /// Providers a key can be read from (`configuredSecretSources`), for those who manage this environment.
    private lazy var sources: [(id: String, label: String)] = canManage ? SecretProviders.sources(context.configs[environmentId]) : []
    private var sourceId: String?
    private let referenceField = InputView(placeholder: SecretProviders.onePasswordPlaceholder)
    private lazy var sourceSelect = SelectView(options: ["Value"] + sources.map(\.label), selected: 0, size: .sm)
    private lazy var keyRow = SecretSourceRow(select: sourceSelect, field: keyField)
    /// Fixed providers edit the key only when nothing is saved or this device already uses them.
    private var editingKey: Bool { canManage && savedValue != nil && (routed || active || savedValue == false) }
    private var keyReady: Bool { !draft.isEmpty ? credential != nil : savedValue == true }
    private var keyChanged: Bool { credential != nil && credential != savedReference }
    private var canSubmit: Bool { routed ? keyReady && (!active || keyChanged) : credential != nil }

    private func destination() -> Speech.AudioChoice {
        .cloud(environmentId: environmentId, provider: provider, model: routed ? currentModel ?? Speech.defaultOpenRouterModel : nil)
    }

    private var currentModel: String? {
        if active, case .cloud(_, "openrouter", let model) = Speech.AudioChoice(ClientSettingsStore.shared.current) { return model }
        return nil
    }

    private func enable() {
        if let readAloudEnable { return readAloudEnable() }
        context.writeClient?(destination().patch)
    }

    private func submit() {
        guard canSubmit, !busy else { return }
        if let credential, !routed || keyChanged { return saveKey(credential, thenEnable: !active) }
        if !active { enable() }
        dismiss()
    }

    private func primaryPressed() {
        if removing { return saveKey(.null, thenEnable: false) }
        if editingKey || routed { return submit() }
        if savedValue == true, !active { enable(); dismiss() }
    }

    /// Sends the key, or null to remove it, then enables the provider for this device once the environment took it.
    private func saveKey(_ value: JSONValue, thenEnable: Bool) {
        guard connected, canManage, !busy else { return }
        error = ""
        busy = true
        apply()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.call("POST", Speech.cloudKeyPath(self.provider), .object(["key": value]))
                if thenEnable { self.enable() }
                self.busy = false
                self.dismiss()
            } catch {
                self.busy = false
                self.error = "Couldn’t save this change. Check your connection and try again."
                self.apply()
            }
        }
    }

    // MARK: OpenRouter sign-in (OpenRouterSignIn.tsx)

    private func startSignIn() {
        signInError = ""
        busy = true
        apply()
        let callback = context.httpBaseURL?(environmentId).flatMap(Speech.openRouterCallback(base:))
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let reply = try await self.call("POST", Speech.openRouterSignInPath, .object(["callbackUrl": callback.map(JSONValue.string) ?? .null]))
                guard let state = reply["state"]?.stringValue, let url = reply["authorizationUrl"]?.stringValue.flatMap(URL.init(string:)),
                      url.scheme == "https" else { throw CancellationError() }
                self.context.openURL?(url)
                self.signIn = (state, callback == nil)
                if callback != nil { self.watchReturn() }
            } catch {
                self.signInError = "Couldn’t start signing in with OpenRouter. Try again."
                self.signIn = nil
            }
            self.busy = false
            self.apply()
        }
    }

    /// OpenRouter finishes in the browser; coming back to the app is when it may be done. No polling.
    private func watchReturn() {
        if activeObserver != nil { return }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkSignIn() }
        }
    }

    private var checking = false
    private func checkSignIn() {
        guard let state = signIn?.state, !checking else { return }
        checking = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let reply = try? await self.call("POST", Speech.openRouterSignInStatusPath, .object(["state": .string(state)]))
            self.checking = false
            guard let status = reply?["status"]?.stringValue, status != "pending" else { return }
            if status == "signed-in" { return self.signedIn() }
            self.signInError = status == "rejected" ? "OpenRouter didn’t accept this sign-in. Sign in again."
                : status == "unavailable" ? "Couldn’t reach OpenRouter. Try again." : "This OpenRouter sign-in expired. Sign in again."
            self.signIn = nil
            self.apply()
        }
    }

    private func finishSignIn() {
        let code = codeField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let state = signIn?.state, !code.isEmpty, !busy else { return }
        signInError = ""
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.call("POST", Speech.openRouterSignInCodePath, .object(["state": .string(state), "code": .string(code)]))
                self.signedIn()
            } catch {
                self.signInError = "OpenRouter didn’t accept this code. Sign in again."
                self.apply()
            }
        }
    }

    private func signedIn() {
        if !active { enable() }
        dismiss()
    }

    // MARK: Layout

    private func apply() {
        let company = Speech.cloudCompany(provider), name = Speech.cloudLabel(provider)
        if readAloudEnable != nil {
            title = removing ? "Remove the \(company) key?" : active ? "Manage \(company) key"
                : "Read replies aloud with \(ReadAloudSynthesis.label(provider))?"
            message = removing ? "Everyone using \(company) for dictation or read aloud on \(label) will lose access."
                : "Replies you play are sent to \(company) through \(label), which bills its API key. The key is shared with dictation."
        } else {
            title = removing ? "Remove the \(company) key?" : active ? "Manage \(company) key" : "Use \(name) for dictation?"
            message = removing ? "Everyone using \(name) for dictation on \(label) will lose access."
                : active && !routed ? "Anyone with dictation access to \(label) can use this API key."
                : Speech.cloudDisclosure(provider: provider, environment: label)
        }
        var rows: [NSView] = []
        func text(_ s: String) { note.text = s; rows.append(note) }
        if !removing {
            if !connected { text("Connect to \(label) with dictation access to continue.") }
            else if saved == .failed { rows.append(retry) }
            else if routed, saved == .absent { text("Update \(label) to use OpenRouter dictation.") }
            else if saved == .loading { text("Checking for an API key…") }
            else if routed {
                if editingKey { rows += signInRows() }
                if editingKey { rows += keyRows() }
                else if savedValue == false { text("Ask an administrator on \(label) to add an API key.") }
                else { text("Uses the API key saved on \(label). This choice applies only to this device.") }
            } else if editingKey { rows += keyRows() }
            else if savedValue == false { text("Ask an administrator on \(label) to add an API key.") }
            else { text("This choice applies only to this device. Choose Off to stop sharing.") }
        }
        errorText.text = error
        if !error.isEmpty { rows.append(errorText) }
        stack.rows = rows

        var buttons: [NSView] = []
        let showsRemove = connected && canManage && savedValue == true && (active || routed) && !removing
        if showsRemove { buttons.append(removeLink) }
        footerLeadingCount = showsRemove ? 1 : 0
        buttons.append(cancelButton)
        if connected {
            if removing {
                primary.title = "Remove key"; primary.variant = .destructive; primary.isEnabled = !busy; buttons.append(primary)
            } else if routed {
                if savedValue != nil, savedValue == true || canManage {
                    primary.title = active ? "Save" : "Save and enable"; primary.variant = .default
                    primary.isEnabled = !busy && canSubmit
                    buttons.append(primary)
                }
            } else if editingKey {
                primary.title = active ? "Save key" : "Save and enable"; primary.variant = .default
                primary.isEnabled = !busy && credential != nil
                buttons.append(primary)
            } else if savedValue == true, !active {
                primary.title = "Use \(name)"; primary.variant = .default; primary.isEnabled = true
                buttons.append(primary)
            }
        }
        [removeLink, cancelButton].forEach { $0.isEnabled = !busy }
        showsCloseButton = !busy
        footerButtons = buttons
        initialFocus = routed ? nil : keyField
        needsLayout = true
        superview?.needsLayout = true
    }

    private func keyRows() -> [NSView] {
        var rows: [NSView] = []
        if !routed { rows.append(keyLabel) }
        keyField.isEnabled = !busy
        referenceField.isEnabled = !busy
        sourceSelect.isEnabled = !busy
        if sources.isEmpty { rows.append(keyField) } else { keyRow.field = sourceId == nil ? keyField : referenceField; rows.append(keyRow) }
        if !draft.isEmpty, credential == nil {
            keyHint.text = sourceId != nil ? SecretProviders.onePasswordInvalid : "Enter an API key, not a URL or secret reference."
        }
        else if active, !routed { keyHint.text = "Updating the key keeps dictation enabled." }
        else if routed, savedValue == true { keyHint.text = "Leave blank to keep the saved key." }
        else { keyHint.text = "" }
        if !keyHint.text.isEmpty { rows.append(keyHint) }
        return rows
    }

    private func signInRows() -> [NSView] {
        var rows: [NSView] = []
        signInErrorText.text = signInError
        if let signIn, signIn.pasteCode {
            rows += [codeLabel, CloudVoiceInputRow(codeField, finish)]
            finish.isEnabled = !busy && !codeField.text.trimmingCharacters(in: .whitespaces).isEmpty
        } else {
            signInButton.title = signIn != nil ? "Sign in again" : "Sign in with OpenRouter"
            signInButton.isEnabled = !busy
            rows.append(CloudVoiceInputRow(nil, signInButton))
            if signIn != nil { rows.append(signInStatus) }
        }
        if !signInError.isEmpty { rows.append(signInErrorText) }
        rows.append(orPaste)
        return rows
    }
}

/// Rows 8pt apart (`grid gap-2`), each as tall as it says for the width.
final class CloudVoiceStack: DSView {
    var rows: [NSView] = [] {
        didSet {
            for v in oldValue where !rows.contains(where: { $0 === v }) { v.removeFromSuperview() }
            for v in rows where v.superview !== self { addSubview(v) }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    static func height(_ v: NSView, _ width: CGFloat) -> CGFloat {
        if let t = v as? TextBlockView { return t.height(forWidth: width) }
        if let r = v as? CloudVoiceInputRow { return r.intrinsicContentSize.height }
        if v is SecretSourceRow { return 32 }
        let h = v.intrinsicContentSize.height
        return h > 0 ? h : 20
    }

    override var intrinsicContentSize: NSSize {
        let w = bounds.width > 0 ? bounds.width : 400
        let total = rows.reduce(0) { $0 + Self.height($1, w) } + CGFloat(max(0, rows.count - 1)) * 8
        return NSSize(width: NSView.noIntrinsicMetric, height: total)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for v in rows {
            let h = Self.height(v, bounds.width)
            let w = v is ButtonView ? min(bounds.width, v.intrinsicContentSize.width) : bounds.width
            v.frame = CGRect(x: 0, y: y, width: w, height: h)
            y += h + 8
        }
    }
}

/// The key's source select with its field after it (`flex items-start gap-2`).
final class SecretSourceRow: DSView {
    private let select: SelectView
    var field: NSView {
        didSet {
            guard field !== oldValue else { return }
            oldValue.removeFromSuperview()
            addSubview(field)
            needsLayout = true
        }
    }
    init(select: SelectView, field: NSView) {
        self.select = select
        self.field = field
        super.init(frame: .zero)
        addSubview(select)
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 32) }
    override func layout() {
        super.layout()
        let sw = min(select.intrinsicContentSize.width, bounds.width / 2)
        select.frame = CGRect(x: 0, y: 0, width: sw, height: 32)
        field.frame = CGRect(x: sw + 8, y: 0, width: max(0, bounds.width - sw - 8), height: 32)
    }
}

/// A field with its button after it (`flex gap-2`), or a button alone.
final class CloudVoiceInputRow: DSView {
    private let field: NSView?
    private let button: ButtonView
    init(_ field: NSView?, _ button: ButtonView) {
        self.field = field
        self.button = button
        super.init(frame: .zero)
        field.map(addSubview)
        addSubview(button)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 32) }
    override func layout() {
        super.layout()
        let bw = button.intrinsicContentSize.width
        if let field {
            button.frame = CGRect(x: bounds.width - bw, y: 0, width: bw, height: 32)
            field.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - bw - 8), height: 32)
        } else {
            button.frame = CGRect(x: 0, y: 0, width: bw, height: 32)
        }
    }
}

/// `OrPasteKey`: "or paste an API key" between two hairlines.
final class CloudVoiceDivider: DSView {
    private let text: LabelView
    private let left = CALayer(), right = CALayer()
    init(_ title: String) {
        text = LabelView(title, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        [left, right].forEach { $0.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]; layer?.addSublayer($0) }
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 16) }
    override func layout() {
        super.layout()
        let tw = text.intrinsicContentSize.width.rounded(.up)
        text.frame = CGRect(x: (bounds.width - tw) / 2, y: 0, width: tw, height: 16)
        left.frame = CGRect(x: 0, y: 8, width: max(0, text.frame.minX - 12), height: 1)
        right.frame = CGRect(x: text.frame.maxX + 12, y: 8, width: max(0, bounds.width - text.frame.maxX - 12), height: 1)
    }
    override func updateLayer() {
        super.updateLayer()
        [left, right].forEach { $0.backgroundColor = Themed.color(\.border).cgColor(in: self) }
    }
}

/// Provider marks (client-runtime providerClients.ts:18-50 at 6347), drawn in the text color.
enum CloudVoiceIcons {
    static let openRouter = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 1024, height: 730), elements: [
        IconElement(.path(d: "M795.893 0C915.776 0 1012.95 97.9963 1012.95 218.88C1012.95 339.764 915.776 437.76 795.893 437.76L1011.2 654.869C1038.55 682.447 1019.18 729.6 980.504 729.6H361.77C161.97 729.6 0 566.273 0 364.8C0 163.327 161.97 0 361.77 0L795.893 0ZM361.77 145.92C241.89 145.92 144.708 243.916 144.708 364.8C144.708 485.684 241.89 583.68 361.77 583.68C481.649 583.68 578.831 485.684 578.831 364.8C578.831 243.916 481.649 145.92 361.77 145.92Z"),
                    IconPaint(fill: .current, stroke: .none)),
    ])
    static let elevenLabs = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M7 3h3.5v18H7zM13.5 3H17v18h-3.5z"), IconPaint(fill: .current, stroke: .none)),
    ])
    static let xai = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M9.26905 15.284L17.2479 9.36086C17.6391 9.07047 18.1981 9.18374 18.3845 9.63478C19.3655 12.0135 18.9272 14.8721 16.9755 16.8349C15.0238 18.7976 12.3082 19.228 9.8261 18.2477L7.1146 19.5102C11.0037 22.1834 15.7263 21.5223 18.6774 18.5525C21.0182 16.1985 21.7432 12.9897 21.0653 10.0961L21.0714 10.1023C20.0884 5.85143 21.3131 4.15233 23.8218 0.677913C23.8812 0.595532 23.9406 0.513151 24 0.428711L20.6987 3.74866V3.73836L9.267 15.2861"),
                    IconPaint(fill: .current, stroke: .none)),
        IconElement(.path(d: "M7.62249 16.7237C4.83113 14.0422 5.3124 9.89222 7.69417 7.49905C9.45541 5.72786 12.341 5.00497 14.86 6.06768L17.5653 4.81138C17.0779 4.45714 16.4533 4.07613 15.7365 3.80839C12.4966 2.46764 8.6178 3.13492 5.98413 5.78141C3.45081 8.32904 2.65415 12.2463 4.02219 15.5889C5.04412 18.0871 3.36889 19.8541 1.68137 21.6377C1.08337 22.2699 0.483318 22.9022 0 23.5716L7.62045 16.7257"),
                    IconPaint(fill: .current, stroke: .none)),
    ])

    /// `SpeechProviderIcon`: OpenAI's mark, or the others' brand glyphs.
    static func definition(_ provider: String) -> IconDefinition {
        switch provider {
        case "openrouter": openRouter
        case "elevenlabs": elevenLabs
        case "xai": xai
        default: IconName.brandOpenAI.definition
        }
    }

    @MainActor static func view(_ provider: String, size: CGFloat = 16) -> IconView {
        provider == "openai" ? IconView(name: .brandOpenAI, size: size, strokeColor: Themed.color(\.foreground))
            : IconView(definition: definition(provider), size: size, color: Themed.color(\.foreground))
    }
}
