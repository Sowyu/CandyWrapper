import AppKit
import DesignSystem
import T3Protocol

/// The Voice page's Read aloud section (settings/ReadAloudSettingsSection.tsx:542-985 at 6347): the provider (system
/// voices, an environment's local model, or a hosted provider through an environment), its model and voice, speed,
/// Skip code blocks and a preview. The client setting is `readAloud`. A local provider gets the model browser and the
/// word-timing download (`LocalSpeechModelBrowser`, `WordTimingRow` at 6360).
extension SettingsPageBase {
    static let readAloudPreviewId = "settings-preview"

    /// "1×", "1.25×" (`READ_ALOUD_SPEEDS` labels).
    nonisolated static func speedLabel(_ speed: Double) -> String {
        (speed == speed.rounded() ? String(Int(speed)) : String(speed)) + "×"
    }
}

extension VoiceSettingsView {
    private var readAloud: ReadAloudSettings { ReadAloudSettings(decoding: client["readAloud"]) }

    /// Loads the provider's catalog, and a hosted provider's key state, once per provider and environment.
    private func loadReadAloudCatalog(_ s: ReadAloudSettings, force: Bool = false) {
        guard s.remote, let env = s.environmentId, let request = context.voiceRequest else { return }
        let key = "\(s.provider):\(env)"
        guard force || readAloudCatalog?.key != key else { return }
        // A forced reload keeps what shows until the new catalog arrives.
        if readAloudCatalog?.key != key { readAloudCatalog = (key, nil, false, nil) }
        Task { @MainActor [weak self] in
            let catalog = try? await request(env, "GET", ReadAloudSynthesis.modelsPath(s.provider), nil)
            let keys = s.provider == "local" ? nil : try? await request(env, "GET", Speech.cloudKeysPath, nil)
            guard let self, self.readAloudCatalog?.key == key else { return }
            if force, catalog == nil, self.readAloudCatalog?.catalog != nil { return }
            self.readAloudCatalog = (key, catalog.map(ReadAloudSynthesis.Catalog.init), catalog == nil,
                                     Speech.hasCloudKey(keys, provider: s.provider))
            self.refresh()
        }
    }

    /// Polls once a second while a local model or the word-timing model downloads (`LocalSpeechModel`'s effect).
    private func pollReadAloudCatalog(_ s: ReadAloudSettings, catalog: ReadAloudSynthesis.Catalog?) {
        let moving = readAloudModelBusy || (catalog.map(ReadAloudLocalModels.downloading) ?? false)
        guard moving, window != nil, readAloudPoll == nil else {
            if !moving { readAloudPoll?.cancel(); readAloudPoll = nil }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.readAloudPoll = nil
            self.loadReadAloudCatalog(self.readAloud, force: true)
        }
        readAloudPoll = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Download, cancel, remove or link on the read-aloud environment; the reply is the new catalog.
    private func readAloudModelAction(_ path: String, _ body: JSONValue, download: String? = nil, wordTiming: Bool = false) {
        let s = readAloud
        guard let env = s.environmentId, let request = context.voiceRequest else { return }
        readAloudModelBusy = true
        readAloudWordTimingError = nil
        refresh()
        Task { @MainActor [weak self] in
            var failure: String?
            var reply: JSONValue?
            do { reply = try await request(env, "POST", path, body) } catch {
                failure = ReadAloudLocalModels.failure(error, download: path == ReadAloudLocalModels.downloadPath)
            }
            guard let self else { return }
            self.readAloudModelBusy = false
            if let reply, self.readAloudCatalog?.key == "\(s.provider):\(env)" {
                let catalog = ReadAloudSynthesis.Catalog(reply)
                self.readAloudCatalog?.catalog = catalog
                // `onDownloaded`: a finished download becomes the model, if read aloud still uses this environment.
                let now = self.readAloud
                if let download, now.provider == "local", now.environmentId == env,
                   catalog.models.first(where: { $0.id == download })?.install?["state"]?.stringValue == "installed" {
                    self.writeReadAloud { $0.model = download; $0.voice = "" }
                }
            }
            if let failure {
                if wordTiming { self.readAloudWordTimingError = failure } else { self.context.toast?(failure, nil, .error) }
            }
            self.loadReadAloudCatalog(self.readAloud, force: true)
            self.refresh()
        }
    }

    private func writeReadAloud(_ change: (inout ReadAloudSettings) -> Void) {
        var next = readAloud
        change(&next)
        context.writeClient?(["readAloud": next.encoded])
    }

    func readAloudSection() -> SettingsSectionView {
        let providerSelect = settingsSelect([], width: nil, hideIndicator: false)
        providerSelect.setAccessibilityLabel("Read-aloud provider")
        var values: [(provider: String, environmentId: String?)] = []
        var shownIcon: String?
        // The key button beside the select while a hosted provider is chosen.
        let manageKey = ButtonView(nil, icon: .keyRound, variant: .ghost, size: .iconSm)
        manageKey.setAccessibilityLabel("Manage read-aloud key")
        manageKey.setTooltip("Manage read-aloud key")
        manageKey.action = { [weak self] in
            guard let self, let env = self.readAloud.environmentId else { return }
            self.openCloud(self.readAloud.provider, environmentId: env, readAloud: true)
        }
        let providerGroup = SettingsControlGroup([providerSelect, manageKey])
        let defaultDetail = "Read completed replies with the play button beside Copy. Hosted providers receive the response text through the selected environment; a local model runs on it."
        let provider = row("read-aloud-provider", title: "Speech provider", detail: defaultDetail, control: providerGroup)
        providerSelect.onChange = { [weak self] i in
            guard let self, values.indices.contains(i) else { return }
            let v = values[i]
            ReadAloudController.shared.stop()
            // A hosted provider is confirmed in its key dialog before read aloud switches to it (`setPendingCloud`).
            if let env = v.environmentId, v.provider != "local" {
                self.refresh()
                return self.openCloud(v.provider, environmentId: env, readAloud: true)
            }
            self.writeReadAloud { $0.provider = v.provider; $0.environmentId = v.environmentId; $0.model = ""; $0.voice = "" }
        }

        var modelIds: [String] = []
        let modelSelect = settingsSelect([], width: 256, hideIndicator: false)
        modelSelect.setAccessibilityLabel("Read-aloud model")
        modelSelect.onChange = { [weak self] i in
            guard modelIds.indices.contains(i) else { return }
            self?.writeReadAloud { $0.model = modelIds[i]; $0.voice = "" }
        }
        let model = row(nil, title: "Model", detail: "", control: modelSelect)

        // `LocalSpeechModelBrowser`: the dictation browser's search, language filter and cards, sorted two ways and
        // without the transcription test. Selecting a model writes the client setting.
        let browser = SpeechModelBrowserView()
        browser.sortLabels = Array(SpeechModelBrowserView.allSortLabels.prefix(2))
        browser.showsTest = false
        browser.setAccessibilityLabel("Read-aloud models")
        browser.onHeightChange = { [weak self] in self?.onHeightChange?() }
        let id = { (modelId: String) -> JSONValue in .object(["modelId": .string(modelId)]) }
        browser.actions = SpeechModelActions(
            download: { [weak self] m in self?.readAloudModelAction(ReadAloudLocalModels.downloadPath, id(m), download: m) },
            select: { [weak self] m in self?.writeReadAloud { $0.model = m; $0.voice = "" } },
            cancel: { [weak self] m in self?.readAloudModelAction(ReadAloudLocalModels.cancelPath, id(m)) },
            remove: { [weak self] m in self?.readAloudModelAction(ReadAloudLocalModels.removePath, id(m)) },
            link: { [weak self] path in self?.readAloudModelAction(ReadAloudLocalModels.linkPath, .object(["path": .string(path)])) },
            transcribe: nil,
            // Never called: read aloud shows no transcription test.
            makeSource: { MicrophoneDictationSource() })
        let localModels = row("read-aloud-models", title: "Models",
                              detail: "Downloaded once to the selected environment, which reads replies without the text leaving it.")
        localModels.footer = browser

        // `WordTimingRow`: the environment's model that times words for providers that report none.
        let timingDownload = ButtonView("Download", icon: .download, variant: .outline, size: .sm)
        let timingCancel = ButtonView(nil, icon: .x, variant: .outline, size: .iconSm)
        timingCancel.setAccessibilityLabel("Cancel word timing download")
        let timingRemove = ButtonView(nil, icon: .trash2, variant: .outline, size: .iconSm)
        timingRemove.setAccessibilityLabel("Delete the word timing model")
        timingRemove.setTooltip("Delete the word timing model")
        let timingId = id(ReadAloudSynthesis.Catalog.wordTimingModelId)
        timingDownload.action = { [weak self] in self?.readAloudModelAction(ReadAloudLocalModels.downloadPath, timingId, wordTiming: true) }
        timingCancel.action = { [weak self] in self?.readAloudModelAction(ReadAloudLocalModels.cancelPath, timingId, wordTiming: true) }
        timingRemove.action = { [weak self] in self?.readAloudModelAction(ReadAloudLocalModels.removePath, timingId, wordTiming: true) }
        let wordTiming = row(nil, title: "Word timing", detail: "", control: timingDownload)

        // The system voice list is read once the section shows them, never before.
        var systemVoices: [(id: String, name: String)]?
        var voiceIds: [String] = []
        let voiceSelect = settingsSelect(["Default voice"], width: 220)
        voiceSelect.setAccessibilityLabel("Read-aloud voice")
        voiceSelect.onChange = { [weak self] i in self?.writeReadAloud { $0.voice = i > 0 && i <= voiceIds.count ? voiceIds[i - 1] : "" } }
        let voice = row(nil, title: "Voice", detail: "An empty value uses the provider’s default voice.", control: voiceSelect)

        let speeds = ReadAloudSettings.speeds
        let speedSelect = settingsSelect(speeds.map(Self.speedLabel), width: 100)
        speedSelect.setAccessibilityLabel("Read-aloud speed")
        speedSelect.onChange = { [weak self] i in self?.writeReadAloud { $0.speed = speeds[i] } }
        let speed = row(nil, title: "Speed", detail: "Playback speed.", control: speedSelect)

        let skipSwitch = SwitchView(isOn: true)
        skipSwitch.setAccessibilityLabel("Skip code blocks when reading")
        skipSwitch.onChange = { [weak self] on in self?.writeReadAloud { $0.skipCodeBlocks = on } }
        let skip = row(nil, title: "Skip code blocks",
                       detail: "Read the prose and inline identifiers without narrating fenced code blocks.", control: skipSwitch)

        let previewButton = ButtonView("Play preview", icon: .volume2, variant: .outline, size: .xs)
        previewButton.action = {
            let controller = ReadAloudController.shared
            if controller.readingId == Self.readAloudPreviewId { controller.stop(); return }
            controller.read(id: Self.readAloudPreviewId, text: "This is CandyWrapper. Your agent’s response is ready to read aloud.")
        }
        let preview = row(nil, title: "Preview", detail: "Play a short sample using the selected speech provider.", control: previewButton)

        binder.add { [weak self] in
            guard let self else { return }
            let s = self.readAloud
            // Off, "On this device", "On an environment" and "Cloud via <environment>" (ReadAloudSettingsSection.tsx:733-795),
            // with environments only where the server announces cloud speech.
            let envs = self.cloudForwarders
            var labels = ["Off", "System voices"]
            var glyphs: [IconDefinition?] = [DictationIcons.volumeX, IconName.volume2.definition]
            values = [("off", nil), ("system", nil)]
            var groups: [Int: String] = [1: "On this device"]
            if !envs.isEmpty { groups[labels.count] = "On an environment" }
            for env in envs {
                labels.append(env.label); glyphs.append(IconName.monitor.definition); values.append(("local", env.id))
            }
            for env in envs {
                groups[labels.count] = "Cloud via \(env.label)"
                for p in ReadAloudSynthesis.cloudProviders {
                    labels.append(ReadAloudSynthesis.label(p)); glyphs.append(CloudVoiceIcons.definition(p)); values.append((p, env.id))
                }
            }
            providerSelect.options = labels
            providerSelect.optionGlyphs = glyphs
            providerSelect.groupLabels = groups
            providerSelect.selectedIndex = values.firstIndex { $0.provider == s.provider && $0.environmentId == (s.remote ? s.environmentId : nil) }
            let envLabel = s.environmentId.flatMap { id in self.context.scope.environments.first { $0.id == id }?.label }
            let chosen = s.provider == "local" ? envLabel ?? "Chosen environment (unavailable)"
                : s.remote ? "\(ReadAloudSynthesis.label(s.provider)) via \(envLabel ?? "unavailable environment")"
                : ReadAloudSynthesis.label(s.provider)
            providerSelect.placeholder = chosen
            providerSelect.valueLabels = labels.indices.map { $0 == providerSelect.selectedIndex ? chosen : labels[$0] }
            let icon = s.provider == "local" ? "local" : s.provider
            if icon != shownIcon {
                shownIcon = icon
                providerSelect.leading = switch icon {
                case "off": IconView(definition: DictationIcons.volumeX, size: 16, color: Themed.color(\.foreground))
                case "system": IconView(definition: IconName.volume2.definition, size: 16, color: Themed.color(\.foreground))
                case "local": IconView(definition: IconName.monitor.definition, size: 16, color: Themed.color(\.foreground))
                default: CloudVoiceIcons.view(icon)
                }
            }
            let cloud = s.remote && s.provider != "local"
            manageKey.isHidden = !cloud || envLabel == nil
            providerGroup.invalidateIntrinsicContentSize()

            self.loadReadAloudCatalog(s)
            let loaded = s.remote && self.readAloudCatalog?.key == "\(s.provider):\(s.environmentId ?? "")" ? self.readAloudCatalog : nil
            let catalog = loaded?.catalog
            provider.detail = cloud && loaded?.hasKey == false
                ? "\(envLabel ?? "This environment") has no \(Speech.cloudCompany(s.provider)) API key. Add one with the key button."
                : loaded?.failed == true ? "Could not load speech models. Check the selected environment and provider configuration."
                : catalog?.error ?? defaultDetail

            // Model: a hosted provider's list; a local provider picks from the browser of its downloadable models.
            let models = (catalog?.models ?? []).filter { s.provider != "local" || $0.installed == true }
            let current = s.model.isEmpty ? catalog?.defaultModel ?? "" : s.model
            let local = catalog.map { ReadAloudLocalModels.models($0, selected: current) } ?? []
            localModels.isHidden = s.provider != "local" || local.isEmpty
            browser.models = local
            browser.busy = self.readAloudModelBusy || local.contains { $0.state == "downloading" || $0.state == "verifying" }
            // ponytail: offers "Use existing" to every session; hide it without `filesystem:read` once scopes reach this page
            browser.canLink = true
            model.isHidden = !s.remote || catalog == nil || (s.provider != "local" && !(catalog?.supportsModelSelection ?? false))
                || (s.provider == "local" && !local.isEmpty)
            if let install = s.speaks ? catalog?.wordTimingModel : nil {
                wordTiming.isHidden = false
                wordTiming.detail = self.readAloudWordTimingError ?? ReadAloudLocalModels.wordTimingDetail(install)
                wordTiming.detailIsError = self.readAloudWordTimingError != nil
                let state = install["state"]?.stringValue
                timingDownload.title = "Download \(ReadAloudLocalModels.size(install["size"]?.doubleValue))"
                wordTiming.control = ReadAloudLocalModels.downloading(install) ? timingCancel : state == "installed" ? timingRemove : timingDownload
                timingDownload.isEnabled = !self.readAloudModelBusy
                timingRemove.isEnabled = !self.readAloudModelBusy
            } else {
                wordTiming.isHidden = true
            }
            self.pollReadAloudCatalog(s, catalog: catalog)
            if s.provider == "local", catalog != nil, models.isEmpty, local.isEmpty {
                model.control = nil
                model.detail = "Download a local speech model in Settings → Voice on the environment."
            } else {
                model.control = modelSelect
                model.detail = s.provider == "local" ? "Downloaded once to the selected environment, which reads replies without the text leaving it."
                    : "The \(Speech.cloudCompany(s.provider)) model that reads replies aloud."
                modelIds = models.map(\.id)
                modelSelect.options = models.map(\.name)
                modelSelect.selectedIndex = modelIds.firstIndex(of: current)
                modelSelect.placeholder = current
            }

            // Voice: the system voices, or the chosen model's.
            var voiceNames: [String] = []
            if s.provider == "system" {
                if systemVoices == nil { systemVoices = SystemReadAloudSpeaker.voices() }
                voiceIds = (systemVoices ?? []).map(\.id); voiceNames = (systemVoices ?? []).map(\.name)
            } else if let entry = catalog?.models.first(where: { $0.id == current }) {
                voiceIds = entry.voices; voiceNames = entry.voices.map { entry.voiceNames[$0] ?? $0 }
            } else {
                voiceIds = []
            }
            voiceSelect.options = ["Default voice"] + voiceNames
            voiceSelect.selectedIndex = s.voice.isEmpty ? 0 : voiceIds.firstIndex(of: s.voice).map { $0 + 1 }
            voiceSelect.placeholder = s.voice
            voice.isHidden = !s.speaks || (s.remote && (catalog == nil || voiceIds.isEmpty))

            for r in [speed, skip, preview] { r.isHidden = !s.speaks }
            speedSelect.selectedIndex = speeds.firstIndex(of: s.speed) ?? speeds.firstIndex(of: 1)
            skipSwitch.isOn = s.skipCodeBlocks
        }
        return section("read-aloud", "Read aloud", [provider, localModels, model, voice, speed, wordTiming, skip, preview])
    }
}

/// The local read-aloud models an environment runs (contracts environmentHttp.ts:983-1020 and readAloud.ts:140-190 at 6360).
enum ReadAloudLocalModels {
    static let downloadPath = "api/voice/synthesis/local/models/download"
    static let cancelPath = "api/voice/synthesis/local/models/cancel"
    static let linkPath = "api/voice/synthesis/local/models/link"
    static let removePath = "api/voice/synthesis/local/models/remove"

    /// The catalog's downloadable models as the dictation browser's cards; `selected` reads "Selected".
    static func models(_ catalog: ReadAloudSynthesis.Catalog, selected: String) -> [Speech.Model] {
        catalog.models.compactMap { m in
            guard let install = m.install, let state = install["state"]?.stringValue else { return nil }
            var json: [String: JSONValue] = [
                "id": .string(m.id), "name": .string(m.name), "state": .string(state),
                "size": .number(finite(install["size"]?.doubleValue)), "downloaded": .number(finite(install["downloaded"]?.doubleValue)),
                "active": .bool(m.id == selected), "description": .string(m.description),
                "languages": .array(m.languages.map(JSONValue.string)), "recommended": .bool(m.recommended),
            ]
            if let linked = install["linkedFrom"]?.stringValue { json["linkedFrom"] = .string(linked) }
            return Speech.Model(.object(json))
        }
    }

    private static func finite(_ v: Double?) -> Double { v.map { $0.isFinite ? max(0, $0) : 0 } ?? 0 }

    static func downloading(_ install: JSONValue?) -> Bool {
        let state = install?["state"]?.stringValue
        return state == "downloading" || state == "verifying"
    }

    /// Whether any local model or the word-timing model is downloading, which keeps the catalog polling.
    static func downloading(_ catalog: ReadAloudSynthesis.Catalog) -> Bool {
        downloading(catalog.wordTimingModel) || catalog.models.contains { downloading($0.install) }
    }

    /// `formatSize`: "640 MB".
    /// Clamped to 0...1 PB, so a huge or negative server number can not trap the Int conversion.
    static func size(_ bytes: Double?) -> String { "\(Int((min(max(finite(bytes), 0), 1e15) / 1024 / 1024).rounded())) MB" }

    /// The word-timing row's description: the progress while it downloads, else what the model does.
    static func wordTimingDetail(_ install: JSONValue) -> String {
        if install["state"]?.stringValue == "verifying" { return "Verifying download…" }
        if downloading(install) {
            let size = finite(install["size"]?.doubleValue), done = finite(install["downloaded"]?.doubleValue)
            let percent = size == 0 ? 0 : Int(min(100, max(0, done / size * 100)).rounded())
            return "\(percent)% downloaded"
        }
        return "Follows each spoken word exactly and starts reading right at the word you pick. Without it, the highlight is estimated. The model is for non-commercial use only."
    }

    // ponytail: finds `speech_busy` in the error's text, since Features can't see T3Client's HTTP error; type it if the text changes
    static func failure(_ error: Error, download: Bool) -> String {
        if String(describing: error).contains("speech_busy") {
            return "Only one model can be downloaded or changed at a time. Wait for the current one to finish, then try again."
        }
        return download ? "Could not download the model. Check the environment’s connection and disk space." : "Could not change the model. Try again."
    }
}
