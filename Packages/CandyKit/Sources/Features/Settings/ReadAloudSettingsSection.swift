import AppKit
import DesignSystem
import T3Protocol

/// The Voice page's Read aloud section (settings/ReadAloudSettingsSection.tsx:542-985 at 6347): the provider (system
/// voices, an environment's local model, or a hosted provider through an environment), its model and voice, speed,
/// Skip code blocks and a preview. The client setting is `readAloud`.
// ponytail: no local model browser or word-timing download here; a local provider with nothing installed says to download
// one. Port `LocalSpeechModels` when someone reads aloud with a local model from CandyWrapper.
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
    private func loadReadAloudCatalog(_ s: ReadAloudSettings) {
        guard s.remote, let env = s.environmentId, let request = context.voiceRequest else { return }
        let key = "\(s.provider):\(env)"
        guard readAloudCatalog?.key != key else { return }
        readAloudCatalog = (key, nil, false, nil)
        Task { @MainActor [weak self] in
            let catalog = try? await request(env, "GET", ReadAloudSynthesis.modelsPath(s.provider), nil)
            let keys = s.provider == "local" ? nil : try? await request(env, "GET", Speech.cloudKeysPath, nil)
            guard let self, self.readAloudCatalog?.key == key else { return }
            self.readAloudCatalog = (key, catalog.map(ReadAloudSynthesis.Catalog.init), catalog == nil,
                                     Speech.hasCloudKey(keys, provider: s.provider))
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

            // Model: a hosted provider's list, or a local model already downloaded to the environment.
            let models = (catalog?.models ?? []).filter { s.provider != "local" || $0.installed == true }
            let current = s.model.isEmpty ? catalog?.defaultModel ?? "" : s.model
            model.isHidden = !s.remote || catalog == nil || (s.provider != "local" && !(catalog?.supportsModelSelection ?? false))
            if s.provider == "local", catalog != nil, models.isEmpty {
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
        return section("read-aloud", "Read aloud", [provider, model, voice, speed, skip, preview])
    }
}
