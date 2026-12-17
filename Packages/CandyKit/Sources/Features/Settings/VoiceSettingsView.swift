import AppKit
import DesignSystem
import T3Protocol

/// Settings > Voice (6316 settings/VoiceSettingsPanel.tsx:1399-2063): the scope sentence, Transcription with Transcribe
/// with, Model, Language, Your dictionary, Clean up transcripts, Raw audio and a folded Advanced, then Read aloud.
/// Dictation goes to an environment that transcribes (`voiceTranscription`); its status and models load from
/// `/api/voice/*` when the page opens.
// ponytail: environment transcription only. Apple Speech ("On this Mac"), the cloud providers with their key
// dialogs, the model browser and the transcription test come when someone asks for them.
public final class VoiceSettingsView: ScopedSettingsPage {
    private var advanced: SettingsAdvancedRows?
    /// The status and models of the environment the page describes, by environment id.
    private var status: (environmentId: String, value: Speech.Status?)?
    private var models: [Speech.Model] = []
    private var loading: String?
    private var downloadPoll: Timer?
    private var requestedDownload: String?

    public init(context: SettingsPageContext) {
        super.init(context: context, sentence: true)
        usesBoundary = false
        body = [transcriptionSection(), readAloudSection()]
    }
    required init?(coder: NSCoder) { fatalError() }
    isolated deinit { downloadPoll?.invalidate(); memoryPoll?.invalidate() }

    // MARK: Destination

    /// Environments that can take dictation (`voiceTranscription`), in the scope's order.
    private var transcribers: [SettingsScopeEnvironment] {
        context.scope.environments.filter { $0.connected && $0.capabilities.contains("voiceTranscription") }
    }

    private var choice: Speech.AudioChoice { Speech.AudioChoice(client) }

    /// The environment the page shows a model for: the chosen one, or the same-machine default before any choice.
    private var describedEnvironment: (id: String?, firstUse: Bool) {
        let primary = context.scope.primaryId
        let local = primary.map { id in transcribers.contains { $0.id == id } && (context.isClientHost?(id) ?? false) } ?? false
        // A cloud provider transcribes, not the environment's model, so no local model is described.
        if case .cloud = choice { return (nil, false) }
        let d = Speech.destination(choice, primaryId: primary, primaryTranscribesHere: local)
        return (d.environmentId, d.firstUse)
    }

    /// Environments that forward audio to cloud providers (`cloudVoiceTranscription`).
    var cloudForwarders: [SettingsScopeEnvironment] {
        context.scope.environments.filter { $0.connected && $0.capabilities.contains("cloudVoiceTranscription") }
    }

    private var cloudModal: ModalHost?

    /// The locales Apple Speech transcribes, read once Apple Speech is chosen.
    private var appleSpeechLocales: [String]?

    private func loadAppleSpeechLocales() {
        guard appleSpeechLocales == nil, let load = context.appleSpeechLocales else { return }
        appleSpeechLocales = []
        Task { @MainActor [weak self] in
            let locales = await load()
            self?.appleSpeechLocales = locales
            self?.refresh()
        }
    }

    /// The read-aloud catalog for `provider:environmentId`, and whether that environment holds the provider's key.
    var readAloudCatalog: (key: String, catalog: ReadAloudSynthesis.Catalog?, failed: Bool, hasKey: Bool?)?
    /// Reloads the read-aloud catalog a second after a local model or word-timing download moved, while it runs.
    var readAloudPoll: DispatchWorkItem?
    /// A read-aloud model request in flight, and the message of the last one that failed.
    var readAloudModelBusy = false
    var readAloudWordTimingError: String?

    /// `CloudVoiceConfiguration` for `provider` through `environment`, or with `readAloud` the `ReadAloudKeyDialog`.
    func openCloud(_ provider: String, environmentId: String, readAloud: Bool = false) {
        guard cloudModal == nil, let env = context.scope.environments.first(where: { $0.id == environmentId }) else { return }
        var active = false
        if case .cloud(environmentId, provider, _) = choice, !readAloud { active = true }
        let reading = ReadAloudSettings(decoding: client["readAloud"])
        if readAloud, reading.provider == provider, reading.environmentId == environmentId { active = true }
        let dialog = CloudVoiceDialog(context: context, environmentId: environmentId, label: env.label, provider: provider, active: active,
                                      connected: env.connected && context.voiceRequest != nil, canManage: env.canWrite)
        if readAloud {
            dialog.readAloudEnable = { [weak self] in
                guard let self else { return }
                var next = ReadAloudSettings(decoding: self.client["readAloud"])
                next.provider = provider
                next.environmentId = environmentId
                next.model = ""
                next.voice = ""
                self.context.writeClient?(["readAloud": next.encoded])
            }
        }
        guard let host = context.presentDialog?(dialog) else { return }
        cloudModal = host
        dialog.close = { [weak host] in host?.close() }
        let previous = host.onDismiss
        host.onDismiss = { [weak self, weak dialog] in
            dialog?.keyField.text = ""
            self?.cloudModal = nil
            if readAloud { self?.readAloudCatalog = nil }
            previous?()
            self?.refresh()
        }
    }

    /// The OpenRouter models the environment lists, loaded once per environment while OpenRouter is chosen.
    private var openRouterModels: (environmentId: String, models: [(id: String, name: String)]?, failed: Bool)?

    private func loadOpenRouterModels(_ environmentId: String, force: Bool = false) {
        guard force || openRouterModels?.environmentId != environmentId, let request = context.voiceRequest else { return }
        openRouterModels = (environmentId, nil, false)
        Task { @MainActor [weak self] in
            let reply = try? await request(environmentId, "GET", Speech.openRouterModelsPath, nil)
            guard let self, self.openRouterModels?.environmentId == environmentId else { return }
            let models = reply?["models"]?.arrayValue?.compactMap { m in m["id"]?.stringValue.map { ($0, m["name"]?.stringValue ?? $0) } }
            self.openRouterModels = (environmentId, models, models == nil)
            self.refresh()
        }
    }

    public override func didShow() {
        super.didShow()
        loadStatus(force: true)
    }

    private func loadStatus(force: Bool = false) {
        guard let env = describedEnvironment.id, let request = context.voiceRequest else {
            status = nil
            return
        }
        guard force || status?.environmentId != env, loading != env else { return }
        loading = env
        if status?.environmentId != env { status = (env, nil) }
        Task { @MainActor [weak self] in
            let statusJSON = try? await request(env, "GET", Speech.statusPath, nil)
            // The browser ranks by benchmark, which only `?benchmarks=1` carries.
            let modelsJSON = try? await request(env, "GET", Speech.modelsPath + "?benchmarks=1", nil)
            guard let self, self.loading == env else { return }
            self.loading = nil
            self.status = (env, statusJSON.map(Speech.Status.init) ?? Speech.Status(.object(["supported": .bool(false), "reason": .string("status unavailable")])))
            self.models = modelsJSON.map(Speech.Model.list) ?? []
            self.pollWhileDownloading()
            self.refresh()
        }
    }

    /// T3 polls the catalog every second while a model downloads (useEnvironmentSpeechInput.ts:338-367).
    private func pollWhileDownloading() {
        let downloading = models.contains { $0.state == "downloading" || $0.state == "verifying" } || requestedDownload != nil
        if downloading, downloadPoll == nil, window != nil {
            downloadPoll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.loadStatus(force: true) }
            }
        } else if !downloading || window == nil {
            downloadPoll?.invalidate()
            downloadPoll = nil
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { downloadPoll?.invalidate(); downloadPoll = nil; readAloudPoll?.cancel(); readAloudPoll = nil }
        syncMemoryPoll()
    }

    /// A POST to the described environment; a failure is a toast titled `failure`. The status reloads after either.
    private func send(_ failure: String, _ path: String, _ body: JSONValue?) {
        guard let env = describedEnvironment.id, let request = context.voiceRequest else { return }
        Task { @MainActor [weak self] in
            do { _ = try await request(env, "POST", path, body) } catch { self?.context.toast?(failure, "\(error)", .error) }
            self?.loadStatus(force: true)
        }
    }

    // MARK: Model memory

    private var memoryRow: (row: SettingsRowView, button: ButtonView)?
    /// `modelLoadState`: "loaded", "unloaded" or "busy"; "unavailable" when a poll fails; nil right after Unload now.
    private var memoryState: String? { didSet { applyMemory() } }
    private var memoryPoll: Timer?

    /// `SpeechModelMemoryRow` (VoiceSettingsPanel.tsx:793-855).
    private func applyMemory() {
        guard let (row, button) = memoryRow else { return }
        row.detail = switch memoryState {
        case "busy": "The speech engine is busy."
        case "unloaded": "No speech model is loaded."
        case "unavailable": "Model memory status is unavailable."
        default: "The model reloads the next time you transcribe."
        }
        button.isEnabled = memoryState == "loaded"
    }

    /// T3 polls the status every second while Advanced is open; here only while the page is on screen too.
    private func syncMemoryPoll() {
        let wanted = advanced?.isOpen == true && window != nil && memoryRow?.row.isHidden == false
        if wanted, memoryPoll == nil {
            memoryPoll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollMemory() }
            }
        } else if !wanted, let poll = memoryPoll {
            poll.invalidate()
            memoryPoll = nil
        }
    }

    private func pollMemory() {
        guard let env = describedEnvironment.id, let request = context.voiceRequest else { return }
        Task { @MainActor [weak self] in
            let json = try? await request(env, "GET", Speech.statusPath, nil)
            guard let self, self.memoryPoll != nil else { return }
            let status = json.map(Speech.Status.init)
            self.memoryState = status?.supported == true ? status?.modelLoadState ?? "unavailable" : "unavailable"
        }
    }

    /// A run in flight disables the model controls (`busy`, VoiceSettingsPanel.tsx:760-790).
    private var running = false
    // ponytail: assumes settings write; read the auth session's scopes (`canManage`) if a viewer-only session hits it
    private var controlsDisabled: Bool {
        running || requestedDownload != nil || models.contains { $0.state == "downloading" || $0.state == "verifying" }
    }

    /// The browser's actions on the described environment.
    private func browserActions() -> SpeechModelActions {
        SpeechModelActions(
            download: { [weak self] id in self?.run("Could not download the model", Speech.downloadPath, modelId: id) },
            select: { [weak self] id in self?.run("Could not select the model", Speech.selectPath, modelId: id) },
            cancel: { [weak self] id in self?.run("Could not cancel the download", Speech.cancelPath, modelId: id) },
            remove: { [weak self] id in self?.run("Could not delete the model", Speech.removePath, modelId: id) },
            link: { [weak self] path in self?.run("Could not use a model from that path", Speech.linkPath, body: .object(["path": .string(path)])) },
            transcribe: { [weak self] samples in
                guard let self, let env = self.describedEnvironment.id, let upload = self.context.voiceUpload else { throw CancellationError() }
                // Cleanup is skipped, so the test shows exactly what the model heard.
                let body = Speech.request(samples: samples, options: Speech.options(self.client))
                return try await upload(env, Speech.transcribePath, body)["text"]?.stringValue ?? ""
            },
            makeSource: { [weak self] in self?.context.dictationSource?() ?? MicrophoneDictationSource() })
    }

    /// `install`: the summary row's Download also selects the model once it's on disk (`installEnvironmentSpeechModel`);
    /// the browser's Download only downloads.
    private func run(_ failure: String, _ path: String, modelId: String? = nil, body: JSONValue? = nil, install: Bool = false) {
        guard let env = describedEnvironment.id, let request = context.voiceRequest else { return }
        if path == Speech.downloadPath { requestedDownload = modelId }
        running = true
        refresh()
        pollWhileDownloading()
        Task { @MainActor [weak self] in
            do {
                let reply = try await request(env, "POST", path, body ?? .object(["modelId": .string(modelId ?? "")]))
                if install, let modelId, Speech.downloadOutcome(reply, modelId: modelId) == "needs-selection" {
                    _ = try await request(env, "POST", Speech.selectPath, .object(["modelId": .string(modelId)]))
                }
            } catch {
                self?.context.toast?(failure, "\(error)", .error)
            }
            self?.running = false
            self?.requestedDownload = nil
            self?.loadStatus(force: true)
        }
    }

    // MARK: Rows

    private func transcriptionSection() -> SettingsSectionView {
        let destinationSelect = settingsSelect([], width: nil, hideIndicator: false)
        destinationSelect.setAccessibilityLabel("Transcribe with")
        var destinationIcon: String?
        // The key button beside the select while a cloud provider is chosen (VoiceSettingsPanel.tsx:1693-1716).
        let manageKey = ButtonView(nil, icon: .keyRound, variant: .ghost, size: .iconSm)
        manageKey.setAccessibilityLabel("Manage key")
        manageKey.setTooltip("Manage key")
        manageKey.action = { [weak self] in
            guard let self, case .cloud(let env, let provider, _) = self.choice else { return }
            self.openCloud(provider, environmentId: env)
        }
        let destinationGroup = SettingsControlGroup([destinationSelect, manageKey])
        let destination = row("voice-transcription-destination", title: "Transcribe with", detail: "Where your speech is turned into text.", control: destinationGroup)
        var values: [Speech.AudioChoice] = []

        // OpenRouter has no default model, so the grant names one (VoiceSettingsPanel.tsx:1730-1744).
        // `CatalogCombobox` (6360 CloudVoiceConfiguration.tsx:83-125): OpenRouter lists hundreds, so it searches by name or id.
        let openRouterSelect = ComboboxView(options: [], placeholder: "Search transcription models")
        openRouterSelect.input.size = .sm
        openRouterSelect.frame.size = NSSize(width: 256, height: 28)
        openRouterSelect.emptyText = "No transcription model matches."
        openRouterSelect.input.setAccessibilityLabel("OpenRouter model")
        let openRouterRetry = ButtonView("Retry loading models", variant: .outline, size: .sm)
        var openRouterIds: [String] = []
        let openRouterModel = row(nil, title: "Model", detail: "The OpenRouter model that transcribes your dictation.", control: openRouterSelect)
        openRouterSelect.onChange = { [weak self] i in
            guard let self, openRouterIds.indices.contains(i), case .cloud(let env, "openrouter", let current) = self.choice,
                  openRouterIds[i] != current else { return }
            self.context.writeClient?(Speech.AudioChoice.cloud(environmentId: env, provider: "openrouter", model: openRouterIds[i]).patch)
        }
        openRouterRetry.action = { [weak self] in
            guard let self, case .cloud(let env, "openrouter", _) = self.choice else { return }
            self.loadOpenRouterModels(env, force: true)
        }

        let modelButton = ButtonView("Download", icon: .download, variant: .outline, size: .sm)
        let model = row(nil, title: "Model", detail: "", control: modelButton)

        let languageSelect = settingsSelect(["Auto"], width: nil, hideIndicator: false)
        languageSelect.setAccessibilityLabel("Transcription language")
        let language = row("speech-language", title: "Language", detail: "", control: languageSelect)
        var languageCodes: [String] = []
        languageSelect.onChange = { [weak self] i in
            self?.context.writeClient?(["speechLanguage": .string(i == 0 ? "auto" : languageCodes[i - 1])])
        }

        let dictionaryEditor = SpeechDictionaryEditor(label: "dictionary")
        dictionaryEditor.onChange = { [weak self] words in self?.context.writeClient?(["speechCustomWords": words]) }
        let dictionary = row("speech-dictionary", title: "Your dictionary", detail: "Names and terms to spell your way, saved on this device.")
        dictionary.footer = dictionaryEditor

        let cleanupSwitch = SwitchView(isOn: false)
        cleanupSwitch.setAccessibilityLabel("Clean up transcripts")
        cleanupSwitch.onChange = { [weak self] on in
            self?.context.writeClient?(["voiceCleanupGrant": on ? .string(UUID().uuidString.lowercased()) : .null])
        }
        let cleanup = row("speech-post-processing", title: "Clean up transcripts",
                          detail: "Off by default. Sends the transcript and nearby draft text, never audio, to the cleanup model.", control: cleanupSwitch)

        let rawSwitch = SwitchView(isOn: false)
        rawSwitch.setAccessibilityLabel("Raw audio")
        rawSwitch.onChange = { [weak self] on in self?.context.writeClient?(["voiceRawAudio": .bool(on)]) }
        let raw = row("voice-raw-audio", title: "Raw audio", detail: "Attach a recording instead of transcribing it when the model supports audio.", control: rawSwitch)

        let advancedRows = advancedRows(cleanupOn: { [weak self] in self?.client["voiceCleanupGrant"] != .null })
        let advanced = SettingsAdvancedRows(rows: advancedRows.rows)
        advanced.onHeightChange = { [weak self] in self?.syncMemoryPoll(); self?.onHeightChange?() }
        self.advanced = advanced

        destinationSelect.onChange = { [weak self] i in
            guard let self, values.indices.contains(i) else { return }
            // A cloud provider needs its key first; the dialog turns it on (`setPendingCloud`).
            if case .cloud(let env, let provider, _) = values[i] {
                self.refresh()
                return self.openCloud(provider, environmentId: env)
            }
            self.context.writeClient?(values[i].patch)
            self.loadStatus()
        }

        binder.add { [weak self] in
            guard let self else { return }
            let envs = self.transcribers
            let described = self.describedEnvironment
            let choice = self.choice
            // Off, then "On an environment" (VoiceSettingsPanel.tsx:1620-1680). Before any choice the same-machine
            // environment stands in, or "Not set".
            var labels = ["Off"], glyphs: [IconDefinition?] = [DictationIcons.micOff]
            values = [.off]
            var groups: [Int: String] = [:]
            // "On this Mac": Apple Speech where macOS 26 offers it, or kept visible while chosen (VoiceSettingsPanel.tsx:1634-1647).
            let appleSpeech = self.context.appleSpeechAvailable?() == true
            if appleSpeech || choice == .device {
                groups[labels.count] = "On this Mac"
                labels.append(appleSpeech ? "Apple Speech" : "Apple Speech (unavailable)")
                glyphs.append(IconName.laptop.definition)
                values.append(.device)
            }
            if !envs.isEmpty { groups[labels.count] = "On an environment" }
            for env in envs {
                labels.append(env.label)
                glyphs.append(IconName.monitor.definition)
                values.append(.environment(env.id))
            }
            // "Cloud via <environment>" for each environment that forwards, only on servers that announce it.
            for env in self.cloudForwarders {
                groups[labels.count] = "Cloud via \(env.label)"
                for provider in Speech.cloudProviders {
                    labels.append(Speech.cloudLabel(provider))
                    glyphs.append(CloudVoiceIcons.definition(provider))
                    values.append(.cloud(environmentId: env.id, provider: provider, model: nil))
                }
            }
            destinationSelect.options = labels
            destinationSelect.optionGlyphs = glyphs
            destinationSelect.groupLabels = groups
            let chosenLabel: String
            manageKey.isHidden = true
            openRouterModel.isHidden = true
            switch choice {
            case .cloud(let id, let provider, let model):
                destinationSelect.selectedIndex = values.firstIndex { if case .cloud(id, provider, _) = $0 { true } else { false } }
                let via = self.context.scope.environments.first { $0.id == id }
                chosenLabel = "\(Speech.cloudLabel(provider)) via \(via?.label ?? "unavailable environment")"
                manageKey.isHidden = via == nil || via?.canWrite != true
                if provider == "openrouter" {
                    openRouterModel.isHidden = false
                    self.loadOpenRouterModels(id)
                    let current = model ?? Speech.defaultOpenRouterModel
                    let loaded = self.openRouterModels?.environmentId == id ? self.openRouterModels : nil
                    if let models = loaded?.models {
                        openRouterIds = models.map(\.id)
                        openRouterModel.control = openRouterSelect
                        openRouterSelect.options = models.map(\.name)
                        openRouterSelect.optionKeys = openRouterIds
                        openRouterSelect.optionDetails = models.map { $0.id == $0.name ? nil : $0.id }
                        // The typed query stays while the list reloads; an untouched field shows the chosen model.
                        if !openRouterSelect.input.state.focused {
                            openRouterSelect.setValue(models.first { $0.id == current }?.name ?? "")
                        }
                        // A grant whose model OpenRouter no longer lists keeps dictation off until another is chosen.
                        openRouterModel.detail = openRouterIds.contains(current) ? "The OpenRouter model that transcribes your dictation."
                            : "OpenRouter no longer lists \(current). Dictation stays off until you choose another model."
                    } else if loaded?.failed == true {
                        openRouterModel.control = openRouterRetry
                    } else {
                        openRouterModel.control = nil
                        openRouterModel.detail = "Loading transcription models…"
                    }
                }
            case .environment(let id):
                destinationSelect.selectedIndex = values.firstIndex(of: .environment(id))
                chosenLabel = self.context.scope.environments.first { $0.id == id }?.label ?? "Chosen environment (unavailable)"
            case .unset:
                destinationSelect.selectedIndex = nil
                chosenLabel = described.id.flatMap { id in envs.first { $0.id == id }?.label } ?? "Not set"
            case .device:
                destinationSelect.selectedIndex = values.firstIndex(of: .device)
                chosenLabel = appleSpeech ? "Apple Speech" : "Apple Speech (unavailable)"
            case .off, .unsupported:
                destinationSelect.selectedIndex = 0
                chosenLabel = "Off"
            }
            destinationSelect.placeholder = chosenLabel
            destinationSelect.valueLabels = labels.indices.map { i in i == destinationSelect.selectedIndex ? chosenLabel : labels[i] }
            let icon: String = if case .cloud(_, let p, _) = choice { p } else if choice == .device { "device" }
                else { described.id == nil ? "off" : "environment" }
            if icon != destinationIcon {
                destinationIcon = icon
                destinationSelect.leading = switch icon {
                case "off": IconView(definition: DictationIcons.micOff, size: 16, color: Themed.color(\.foreground))
                case "device": IconView(definition: IconName.laptop.definition, size: 16, color: Themed.color(\.foreground))
                case "environment": IconView(definition: IconName.monitor.definition, size: 16, color: Themed.color(\.foreground))
                default: CloudVoiceIcons.view(icon)
                }
            }
            destinationGroup.invalidateIntrinsicContentSize()
            let chosen: SettingsScopeEnvironment? = if case .environment(let id) = choice { self.context.scope.environments.first { $0.id == id } } else { nil }
            if let chosen, !chosen.capabilities.contains("voiceTranscription") {
                destination.detail = "\(chosen.label) can’t transcribe audio locally. Choose another destination."
            } else if described.firstUse, let id = described.id, let env = envs.first(where: { $0.id == id }) {
                destination.detail = "Your first dictation uses \(env.label), so audio stays on this computer."
            } else {
                destination.detail = "Where your speech is turned into text."
            }

            // Model and Language follow the described environment's status.
            let status = self.status?.environmentId == described.id ? self.status?.value : nil
            let loadingStatus = described.id != nil && status == nil
            model.isHidden = status == nil
            if let status {
                if !status.supported {
                    model.detail = "This environment can’t transcribe audio: \(status.reason ?? "unknown reason")."
                    modelButton.isHidden = true
                } else {
                    // With nothing installed, offer what first-use setup would: a model that hears their language.
                    let setupChoice = status.state == "missing-model"
                        ? Speech.chooseSetupModel(self.models, selectedModelId: status.modelId, intent: self.client.string("speechLanguage"),
                                                  preferred: Speech.preferredLanguages(), benchmarkTier: status.benchmarkTier)
                        : nil
                    let listed = self.models.first(where: \.active) ?? setupChoice?.model ?? self.models.first { $0.id == status.modelId }
                    let id = listed?.id ?? status.modelId
                    let name = listed?.name ?? status.model, size = listed?.size ?? status.size
                    var state = listed?.state ?? (status.state == "missing-model" ? "downloadable" : "installed")
                    if self.requestedDownload == id, state == "downloadable" { state = "downloading" }
                    let needsSelection = state == "installed" && listed != nil && listed?.active == false
                    let stateLabel: String? = switch state {
                    case "verifying": "Verifying download…"
                    case "downloading": "\(Speech.downloadPercent(listed?.downloaded ?? 0, size))% downloaded"
                    case "downloadable": "Not downloaded"
                    default: needsSelection ? nil : "Ready"
                    }
                    model.detail = "\(name) · \(Speech.sizeLabel(size))" + (stateLabel.map { " · \($0)" } ?? "")
                    modelButton.isHidden = state != "downloadable" && !needsSelection
                    modelButton.title = needsSelection ? "Use model" : "Download"
                    modelButton.icon = needsSelection ? nil : .download
                    modelButton.isEnabled = !self.controlsDisabled
                    modelButton.action = { [weak self] in
                        if needsSelection { self?.run("Could not select the model", Speech.selectPath, modelId: id) }
                        else { self?.run("Could not download the model", Speech.downloadPath, modelId: id, install: true) }
                    }
                }
            }
            let isCloud: Bool = if case .cloud = choice { true } else { false }
            let isDevice = choice == .device
            if isDevice { self.loadAppleSpeechLocales() }
            language.isHidden = !isCloud && !isDevice && (described.id == nil || (status != nil && status?.supported != true))
            // The languages the select offers: the model's, every cloud API's shared hints (`cloudSpeechLanguages`), or
            // the locales Apple Speech knows.
            let offered: (languages: [String], detects: Bool, detail: String)? = isDevice
                ? (self.appleSpeechLocales ?? [], true, "Automatic uses your Mac’s language. The first use of a language downloads it.")
                : isCloud
                ? (Speech.cloudLanguages, true, "The provider detects your language automatically.")
                : status.flatMap { s in s.supported ? (s.languages, s.supportsLanguageDetection,
                                                       s.supportsLanguageDetection ? "\(s.model) detects the language automatically." : "\(s.model) uses one fixed language.") : nil }
            if loadingStatus, !isCloud, !isDevice {
                language.detail = "Checking which languages the model supports…"
                languageSelect.isEnabled = false
                languageSelect.options = [""]
                languageSelect.selectedIndex = nil
            } else if let offered {
                languageSelect.isEnabled = true
                let intent = self.client.string("speechLanguage")
                let resolved = Speech.effectiveLanguage(languages: offered.languages, detects: offered.detects, intent: intent)
                language.detail = offered.detail
                languageCodes = offered.languages.sorted { Self.languageName($0).localizedCompare(Self.languageName($1)) == .orderedAscending }
                languageSelect.options = ["Auto"] + languageCodes.map(Self.languageName)
                languageSelect.selectedIndex = intent == "auto" ? 0 : languageCodes.firstIndex(of: intent).map { $0 + 1 }
                // `SpeechLanguageSelect`'s value: "Auto (English)" when auto resolves to one language.
                let value = resolved == "auto" ? "Auto-detect" : Self.languageName(resolved)
                let shown = intent == "auto" && resolved != "auto" ? "Auto (\(value))" : value
                languageSelect.valueLabels = languageSelect.options.indices.map { $0 == languageSelect.selectedIndex ? shown : languageSelect.options[$0] }
            }

            dictionaryEditor.words = self.client["speechCustomWords"]
            cleanupSwitch.isOn = self.client["voiceCleanupGrant"] != .null
            rawSwitch.isOn = self.client["voiceRawAudio"].boolValue == true
            advancedRows.refresh()
            // Translate and Cleanup come and go with the model and the grant, which changes the fold's height.
            if advanced.isOpen { advanced.needsLayout = true; advanced.needsDisplay = true; self.onHeightChange?() }
            self.loadStatus()
        }
        return section("voice-transcription", "Transcription", [destination, openRouterModel, model, language, dictionary, cleanup, raw, advanced])
    }

    /// The groups under Advanced (VoiceSettingsPanel.tsx:1825-2058): Microphone, Recognition and, with cleanup on, Cleanup.
    private func advancedRows(cleanupOn: @escaping () -> Bool) -> (rows: [any SettingsGroupRow], refresh: () -> Void) {
        let micHeader = SettingsAdvancedGroupHeader("Microphone")
        // The list reads Core Audio's device list only, which opens no microphone and asks for nothing.
        let micList = MicrophoneOrderListView()
        micList.onChange = { [weak self] order in self?.context.writeClient?(SpeechMicrophones.patch(order)) }
        let refreshMics = ButtonView(icon: .refreshCw, variant: .outline, size: .iconSm)
        refreshMics.setAccessibilityLabel("Refresh microphones")
        refreshMics.setTooltip("Refresh microphones")  // SharedTooltipTrigger, VoiceSettingsPanel.tsx:1832-1848
        refreshMics.action = { [weak self, weak micList] in
            guard let self, let micList else { return }
            let devices = DictationMicrophoneList.connected()
            micList.devices = devices
            let saved = SpeechMicrophones.order(self.client)
            let next = SpeechMicrophones.remember(saved, devices: devices)
            if next != saved { self.context.writeClient?(SpeechMicrophones.patch(next)) }
            micList.order = next
        }
        let microphone = row("voice-microphone", title: "Microphone", detail: "Voice input uses the first connected microphone in this list.",
                             control: refreshMics)
        microphone.footer = micList
        micList.devices = DictationMicrophoneList.connected()
        let micTest = MicrophoneTestPanel()
        micTest.makeSource = { [weak self] in self?.context.dictationSource?() ?? MicrophoneDictationSource() }
        let testRow = row("microphone-test", title: "Test microphone",
                          detail: "Record ten seconds and play it back. The audio stays on this device.", control: micTest.control)
        // The panel joins the row only while it shows something, so an idle row keeps its plain height.
        micTest.onHeightChange = { [weak self, weak testRow, weak micTest] in
            guard let testRow, let micTest else { return }
            let shows = micTest.phase != .idle || micTest.error != nil
            if shows, testRow.footer == nil { testRow.footer = micTest } else if !shows, testRow.footer != nil { testRow.footer = nil }
            self?.onHeightChange?()
        }
        let modes: [(value: String, label: String, hint: String)] = [
            ("auto", "Auto", "Tap to toggle, hold to talk"), ("hold", "Hold", "Record while held"), ("toggle", "Toggle", "Tap to start, tap to stop"),
        ]
        let shortcut = clientSelect("dictation-shortcut-mode", nil, key: "voiceShortcutMode", options: modes.map { ($0.value, $0.label) },
                                    width: nil, hideIndicator: false, label: "Dictation shortcut mode")
        shortcut.title = "Dictation shortcut"
        (shortcut.control as? SelectView)?.optionDetails = modes.map(\.hint)

        let recognitionHeader = SettingsAdvancedGroupHeader("Recognition")
        let translate = clientSwitch("speech-translate", "Speak any language and get English text.", key: "speechTranslateToEnglish",
                                     label: "Translate to English", title: "Translate to English")
        let silence = clientSwitch("speech-silence-filtering", "Skip silence and background noise before transcribing.",
                                   key: "speechSilenceFiltering", label: "Silence filtering", title: "Silence filtering")
        let filler = clientSwitch("remove-filler-words", "Drop “um” and “uh” from transcripts.", key: "speechRemoveFillerWords",
                                  label: "Remove filler words", title: "Remove filler words")

        // `SpeechEngineRows` (VoiceSettingsPanel.tsx:858-972): only while the environment's model is supported.
        let streaming = clientSwitch("speech-streaming", "", key: "speechStreaming", label: "Streaming transcription", title: "Streaming transcription")
        let hardwareSelect = settingsSelect([], width: nil, hideIndicator: false)
        hardwareSelect.setAccessibilityLabel("Transcription hardware")
        let hardware = row("speech-hardware", title: "Hardware", detail: "Auto uses the environment’s GPU when it has one.", control: hardwareSelect)
        hardwareSelect.onChange = { [weak self] i in
            guard let self, let status = self.status?.value else { return }
            let values = ["auto", "cpu"] + status.gpuDevices.map { "gpu:\($0.id)" }
            guard values.indices.contains(i), values[i] != status.acceleration else { return }
            self.send("Could not change transcription hardware", Speech.accelerationPath, .object(["acceleration": .string(values[i])]))
        }
        let unloadSelect = settingsSelect(Speech.unloadTimeouts.map(\.label), width: nil, hideIndicator: false)
        unloadSelect.setAccessibilityLabel("Unload model")
        let unload = row(nil, title: "Unload model", detail: "Release the model’s memory on the environment after it sits idle.", control: unloadSelect)
        unloadSelect.onChange = { [weak self] i in
            guard let self, Speech.unloadTimeouts.indices.contains(i), Speech.unloadTimeouts[i].value != self.status?.value?.modelUnloadTimeout else { return }
            self.send("Could not change when the model unloads", Speech.unloadTimeoutPath, .object(["timeout": .string(Speech.unloadTimeouts[i].value)]))
        }
        let unloadNow = ButtonView("Unload now", variant: .outline, size: .sm)
        let memory = row(nil, title: "Model memory", detail: "", control: unloadNow)
        unloadNow.action = { [weak self] in
            self?.memoryState = nil
            self?.send("Could not unload the model", Speech.unloadPath, nil)
        }
        memoryRow = (memory, unloadNow)
        let engineRows: [NSView] = [streaming, hardware, unload, memory]

        // `SpeechModelBrowser` under its own heading, once the environment's status is in (VoiceSettingsPanel.tsx:1955-1968).
        let modelsHeader = SettingsAdvancedGroupHeader("Models")
        let browser = SpeechModelBrowserView()
        browser.actions = browserActions()
        browser.onHeightChange = { [weak self] in self?.onHeightChange?() }
        let modelsRow = row("speech-models", title: "Models", detail: "")
        modelsRow.footer = browser
        anchors["transcription-test"] = modelsRow

        // `ProjectDictionaryRow` (VoiceSettingsPanel.tsx:516-547): the environment's words, per project at a project scope.
        let dictionaryHeader = SettingsAdvancedGroupHeader("Dictionary")
        let shared = row("speech-project-dictionary", title: "Shared dictionary", detail: "Used by everyone who dictates on this environment.")
        let sharedEditor = SpeechDictionaryEditor(label: "shared dictionary")
        sharedEditor.onChange = { [weak self] words in self?.context.patchServer(["speechProjectCustomWords": words]) }
        shared.footer = sharedEditor
        _ = bindServerRow(shared, keys: ["speechProjectCustomWords"], reset: nil)

        // `CleanupModelRow` (VoiceSettingsPanel.tsx:549-673): off uses the environment's text generation model.
        let cleanupModelSwitch = SwitchView(isOn: false)
        cleanupModelSwitch.setAccessibilityLabel("Use a separate cleanup model")
        let cleanupModelPicker = SettingsModelPickerControl(context: context, key: "speechPostProcessingModelSelection")
        let cleanupModelGroup = SettingsControlGroup([cleanupModelPicker, cleanupModelSwitch])
        let cleanupModel = row("speech-post-processing-model", title: "Cleanup model",
                               detail: "Model for transcript cleanup, such as a cheaper or faster one. When disabled, use the text generation model configured for this environment.",
                               control: cleanupModelGroup)
        _ = bindServerRow(cleanupModel, keys: ["speechPostProcessingModelSelection"], reset: nil)
        cleanupModelSwitch.onChange = { [weak self] on in
            guard let self else { return }
            self.context.patchServer(["speechPostProcessingModelSelection": on ? self.server["textGenerationModelSelection"] : .null])
        }

        let cleanupHeader = SettingsAdvancedGroupHeader("Cleanup")
        let instructions = clientSelect("speech-post-processing-instructions", nil, key: "speechPostProcessingPrompt",
                                        options: [], width: nil, hideIndicator: false, label: "Cleanup instructions")
        instructions.title = "Instructions"
        let instructionsSelect = settingsSelect(["Built-in", "Custom"], width: nil, hideIndicator: false)
        instructionsSelect.setAccessibilityLabel("Cleanup instructions")
        instructions.control = instructionsSelect
        instructions.accessories = []
        instructionsSelect.onChange = { [weak self] i in
            guard let self else { return }
            let prompt = self.client["speechPostProcessingPrompt"]
            var custom = prompt["customInstructions"]?.stringValue ?? ""
            if i == 1, custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { custom = Speech.defaultCleanupPrompt }
            self.context.writeClient?(["speechPostProcessingPrompt": .object(["mode": .string(i == 1 ? "custom" : "default"), "customInstructions": .string(custom)])])
        }
        let cue = InputView(placeholder: "sorry")
        cue.setAccessibilityLabel("Correction cue")
        cue.frame.size = NSSize(width: 160, height: 28)
        cue.onCommit = { [weak self] text in
            let next = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
            if next != self?.client.string("speechCorrectionWord") { self?.context.writeClient?(["speechCorrectionWord": .string(next)]) }
        }
        let correction = row("speech-correction-word", title: "Correction cue", detail: "The phrase you say to fix a mistake, like “scratch that”.", control: cue)

        let rows: [any SettingsGroupRow] = [micHeader, microphone, testRow, shortcut, recognitionHeader, translate, silence, filler,
                                              streaming, hardware, unload, memory, modelsHeader, modelsRow, dictionaryHeader, shared,
                                              cleanupHeader, instructions, cleanupModel, correction]
        let refresh = { [weak self] in
            guard let self else { return }
            let status = self.status?.value
            micList.order = SpeechMicrophones.order(self.client)
            translate.isHidden = status?.supportsTranslation != true
            let supported = status?.supported == true
            engineRows.forEach { $0.isHidden = !supported }
            if let status, supported {
                (streaming.control as? SwitchView)?.isEnabled = status.supportsStreaming
                streaming.detail = status.supportsStreaming
                    ? "Transcribe while recording. Either way, the draft updates after you stop. Turn off to transcribe after stopping, which may help when transcription falls behind."
                    : "This model doesn’t support native streaming."
                hardwareSelect.options = ["Auto", "CPU"] + status.gpuDevices.map(\.name)
                hardwareSelect.selectedIndex = status.acceleration == "auto" ? 0 : status.acceleration == "cpu" ? 1
                    : status.gpuDevices.firstIndex { "gpu:\($0.id)" == status.acceleration }.map { $0 + 2 }
                hardwareSelect.valueLabels = hardwareSelect.options.indices.map { $0 == hardwareSelect.selectedIndex ? status.accelerationLabel : hardwareSelect.options[$0] }
                unloadSelect.selectedIndex = Speech.unloadTimeouts.firstIndex { $0.value == status.modelUnloadTimeout }
                memory.isHidden = status.modelLoadState == nil
                if self.memoryPoll == nil { self.memoryState = status.modelLoadState }
            }
            self.syncMemoryPoll()
            modelsHeader.isHidden = status == nil
            modelsRow.isHidden = status == nil
            if let status {
                modelsRow.detail = status.supported
                    ? "Grades and seconds per 30 s use Handy’s reference \(status.benchmarkTier == "cpu" ? "CPU" : "GPU"), not your hardware. Select languages for balanced recommendations."
                    : "This environment can’t transcribe audio: \(status.reason ?? "unknown reason")."
                browser.isHidden = !status.supported
                browser.status = status
                browser.models = self.models
                browser.requestedDownload = self.requestedDownload
                browser.busy = self.controlsDisabled
                browser.canLink = status.supportsModelLinking
            }
            let on = cleanupOn()
            for r in [cleanupHeader, instructions, cleanupModel, correction] as [NSView] { r.isHidden = !on }
            let project = self.context.scope.isProjectScope
            shared.title = project ? "Project dictionary" : "Shared dictionary"
            shared.detail = project ? "Used by everyone who dictates in \(self.context.scope.label)." : "Used by everyone who dictates on this environment."
            sharedEditor.label = project ? "project dictionary" : "shared dictionary"
            sharedEditor.words = self.server["speechProjectCustomWords"]
            sharedEditor.isDisabled = !self.context.scope.environments.contains { $0.connected }
            let separate = self.server["speechPostProcessingModelSelection"] != .null
            cleanupModelSwitch.isOn = separate
            cleanupModelPicker.isHidden = !separate
            cleanupModelPicker.refresh()
            cleanupModelGroup.invalidateIntrinsicContentSize()
            let custom = self.client["speechPostProcessingPrompt"]["mode"]?.stringValue == "custom"
            instructionsSelect.selectedIndex = custom ? 1 : 0
            instructions.detail = custom ? "Your own instructions for cleanup." : "Fix punctuation, numbers, lists, and spoken corrections."
            if cue.window?.firstResponder !== cue { cue.text = self.client.string("speechCorrectionWord") }
            shortcut.detail = (modes.first { $0.value == self.client.string("voiceShortcutMode") }?.hint ?? modes[0].hint) + "."
        }
        return (rows, refresh)
    }

    /// Search targets under Advanced open it first (`advancedTargetIds`, VoiceSettingsPanel.tsx:1508-1523).
    public override func anchor(_ id: String) -> NSView? {
        if ["voice-input", "voice-microphone", "microphone-test", "dictation-shortcut-mode", "speech-silence-filtering", "remove-filler-words",
            "speech-streaming", "speech-hardware", "speech-models", "transcription-test", "speech-project-dictionary", "speech-correction-word", "speech-post-processing-model"].contains(id) { advanced?.setOpen(true) }
        return super.anchor(id)
    }

    /// `languageLabel`: the language's English name.
    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
}

extension SettingsSection {
    /// lucide `mic` (lucide-static 0.564.0), outside the generated icon set.
    static let micIcon = DictationIcons.mic
}

/// `AdvancedGroup`'s heading inside the fold: `px-4 pt-4 pb-1 text-xs font-semibold text-muted-foreground`.
final class SettingsAdvancedGroupHeader: DSView, SettingsGroupRow {
    private let label: LabelView

    init(_ title: String) {
        label = LabelView(title, font: DSFont.ui(12, weight: .semibold), color: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        label.lineHeight = 16
        addSubview(label)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat) -> CGFloat { 36 }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 16, y: 16, width: max(0, bounds.width - 32), height: 16)
    }
}

/// `DictionaryEditor` (VoiceSettingsPanel.tsx:380-470): a field that takes words separated by commas, Add, and the
/// saved terms as removable chips (`rounded-md border border-border/60 bg-muted/30 py-0.5 pl-2 pr-0.5 text-xs`).
final class SpeechDictionaryEditor: DSView, SettingsGroupRow {
    private let input = InputView(placeholder: "Add words, separated by commas")
    private let add = ButtonView("Add", icon: .plus, variant: .outline, size: .default)
    private var chips: [Chip] = []
    var onChange: ((JSONValue) -> Void)?
    var words: JSONValue = .array([]) { didSet { if words != oldValue { rebuild() } } }
    var label: String { didSet { input.setAccessibilityLabel("Add a word or phrase to the \(label)") } }
    /// No connected environment to save to (`disabled={scope.connectedEnvironments.length === 0}`).
    var isDisabled = false { didSet { add.isEnabled = !isDisabled; input.isEnabled = !isDisabled } }

    init(label: String) {
        self.label = label
        super.init(frame: .zero)
        input.setAccessibilityLabel("Add a word or phrase to the \(label)")
        input.onSubmit = { [weak self] in self?.commit() }
        add.action = { [weak self] in self?.commit() }
        [input, add].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Adds the typed words: trimmed, at most 50 characters, without spellings already saved (`SpeechCustomWords`).
    func commit() {
        let next = Self.adding(input.text, to: words)
        input.text = ""
        if next != words { onChange?(next) }
        // The Add button took focus; the next word goes in the same field (#57897).
        window?.makeFirstResponder(input)
    }

    static func adding(_ typed: String, to words: JSONValue) -> JSONValue {
        var list = words.arrayValue ?? []
        var seen = Set(list.flatMap { entry in [entry["term"]?.stringValue ?? ""] + (entry["aliases"]?.arrayValue?.compactMap(\.stringValue) ?? []) }
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        for part in typed.split(separator: ",") {
            let term = String(part.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
            guard !term.isEmpty, list.count < 100, seen.insert(term.lowercased()).inserted else { continue }
            list.append(.object(["term": .string(term), "aliases": .array([])]))
        }
        return .array(list)
    }

    private func rebuild() {
        chips.forEach { $0.removeFromSuperview() }
        chips = (words.arrayValue ?? []).enumerated().map { i, entry in
            let chip = Chip(entry["term"]?.stringValue ?? "")
            chip.remove.action = { [weak self] in
                guard let self, var list = self.words.arrayValue, list.indices.contains(i) else { return }
                list.remove(at: i)
                self.onChange?(.array(list))
            }
            addSubview(chip)
            return chip
        }
        needsLayout = true
    }

    private func chipFrames(width: CGFloat) -> [NSRect] {
        // mt-2.5 under the 32 pt field, gap-1.5 between chips.
        var x: CGFloat = 0, y: CGFloat = 42
        return chips.map { chip in
            let w = min(width, chip.intrinsicContentSize.width)
            if x > 0, x + w > width { x = 0; y += 30 }
            defer { x += w + 6 }
            return NSRect(x: x, y: y, width: w, height: 24)
        }
    }

    /// The row's footer already sits at the text edge, so the field starts at x 0 (VoiceSettingsPanel.tsx:411).
    func height(forWidth width: CGFloat) -> CGFloat {
        (chipFrames(width: width).last?.maxY ?? 32) + 8
    }

    override func layout() {
        super.layout()
        let aw = add.intrinsicContentSize.width
        input.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - aw - 8), height: 32)
        add.frame = NSRect(x: bounds.width - aw, y: 0, width: aw, height: 32)
        for (chip, frame) in zip(chips, chipFrames(width: bounds.width)) { chip.frame = frame }
    }

    final class Chip: DSView {
        let label: LabelView
        let remove = ButtonView(nil, icon: .x, variant: .ghost, size: .iconMicro)
        init(_ text: String) {
            label = LabelView(text, font: DSFont.ui(12), color: Themed.color(\.foreground))
            super.init(frame: .zero)
            label.lineHeight = 16
            addSubview(label)
            addSubview(remove)
            remove.setAccessibilityLabel("Remove \(text)")
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize {
            NSSize(width: 8 + label.intrinsicContentSize.width + 4 + 20 + 2, height: 24)
        }
        override func updateLayer() {
            layer?.cornerRadius = 6
            layer?.borderWidth = 1
            layer?.borderColor = Themed.color(\.border, 0.6).cgColor(in: self)
            layer?.backgroundColor = Themed.color(\.muted, 0.3).cgColor(in: self)
        }
        override func layout() {
            super.layout()
            label.frame = NSRect(x: 8, y: 4, width: max(0, bounds.width - 34), height: 16)
            remove.frame = NSRect(x: bounds.width - 22, y: 2, width: 20, height: 20)
        }
    }
}
