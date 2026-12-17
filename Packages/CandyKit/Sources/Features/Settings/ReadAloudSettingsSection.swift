import AppKit
import DesignSystem
import T3Protocol

/// The Voice page's Read aloud section (6316 settings/ReadAloudSettingsSection.tsx:650-985), system voices only:
/// provider, voice, speed, Skip code blocks and Play preview. The client setting is `readAloud`.
// ponytail: Off and System voices only; the local model and the hosted providers (key dialog, model and voice catalogs over
// /api/voice/synthesis) come when CandyWrapper plays server audio.
extension SettingsPageBase {
    static let readAloudPreviewId = "settings-preview"

    func readAloudSection() -> SettingsSectionView {
        let write: (_ change: (inout ReadAloudSettings) -> Void) -> Void = { [weak self] change in
            guard let self else { return }
            var next = ReadAloudSettings(decoding: self.client["readAloud"])
            change(&next)
            self.context.writeClient?(["readAloud": next.encoded])
        }

        let providers = [("off", "Off"), ("system", "System voices")]
        let providerSelect = settingsSelect(providers.map(\.1), width: 160)
        providerSelect.setAccessibilityLabel("Speech provider")
        providerSelect.onChange = { i in write { $0.provider = providers[i].0 } }
        // `SpeechProviderIcon`: VolumeX for Off, Volume2 for system voices, in the menu and before the value.
        let providerGlyphs = [DictationIcons.volumeX, IconName.volume2.definition]
        providerSelect.optionGlyphs = providerGlyphs
        var shownGlyph: Int?
        let provider = row(nil, title: "Speech provider",
                           detail: "Read completed replies with the play button beside Copy. Hosted providers receive the response text through the selected environment; a local model runs on it.",
                           control: providerSelect)

        // The voice list is read once the section is built with read aloud on, never before.
        var voices: [(id: String, name: String)]?
        let voiceSelect = settingsSelect(["Default voice"], width: 220)
        voiceSelect.setAccessibilityLabel("Read-aloud voice")
        voiceSelect.onChange = { i in
            let list = voices ?? []
            write { $0.voice = i > 0 && i <= list.count ? list[i - 1].id : "" }
        }
        let voice = row(nil, title: "Read-aloud voice", detail: "An empty value uses the provider’s default voice.", control: voiceSelect)

        let speeds = ReadAloudSettings.speeds
        let speedSelect = settingsSelect(speeds.map(Self.speedLabel), width: 100)
        speedSelect.setAccessibilityLabel("Playback speed")
        speedSelect.onChange = { i in write { $0.speed = speeds[i] } }
        let speed = row(nil, title: "Playback speed", control: speedSelect)

        let skipSwitch = SwitchView(isOn: true)
        skipSwitch.setAccessibilityLabel("Skip code blocks")
        skipSwitch.onChange = { on in write { $0.skipCodeBlocks = on } }
        let skip = row(nil, title: "Skip code blocks",
                       detail: "Read the prose and inline identifiers without narrating fenced code blocks.", control: skipSwitch)

        let previewButton = ButtonView("Play preview", icon: .volume2, variant: .outline, size: .xs)
        previewButton.action = {
            let controller = ReadAloudController.shared
            if controller.readingId == Self.readAloudPreviewId { controller.stop(); return }
            controller.read(id: Self.readAloudPreviewId, text: "This is CandyWrapper. Your agent’s response is ready to read aloud.")
        }
        let preview = row(nil, title: "Preview", control: previewButton)

        binder.add { [weak self] in
            guard let self else { return }
            let s = ReadAloudSettings(decoding: self.client["readAloud"])
            let index = providers.firstIndex { $0.0 == s.provider } ?? 0
            providerSelect.selectedIndex = index
            if shownGlyph != index {
                shownGlyph = index
                providerSelect.leading = IconView(definition: providerGlyphs[index], size: 16, color: Themed.color(\.foreground))
            }
            for r in [voice, speed, skip, preview] { r.isHidden = !s.speaks }
            if s.speaks, voices == nil {
                voices = SystemReadAloudSpeaker.voices()
                voiceSelect.options = ["Default voice"] + (voices ?? []).map(\.name)
            }
            voiceSelect.selectedIndex = s.voice.isEmpty ? 0 : (voices?.firstIndex { $0.id == s.voice }).map { $0 + 1 } ?? 0
            speedSelect.selectedIndex = speeds.firstIndex(of: s.speed) ?? speeds.firstIndex(of: 1)
            skipSwitch.isOn = s.skipCodeBlocks
        }
        return section("read-aloud", "Read aloud", [provider, voice, speed, skip, preview])
    }

    /// "1×", "1.25×" (`READ_ALOUD_SPEEDS` labels).
    static func speedLabel(_ speed: Double) -> String {
        (speed == speed.rounded() ? String(Int(speed)) : String(speed)) + "×"
    }
}
