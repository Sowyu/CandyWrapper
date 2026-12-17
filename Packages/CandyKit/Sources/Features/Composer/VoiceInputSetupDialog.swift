import AppKit
import DesignSystem
import T3Protocol

/// What the first-run voice setup shows (`VoiceInputSetup` props, VoiceInputSetup.tsx:35-50 at 6347).
public struct VoiceSetupState: Equatable {
    /// 0 offers the model download, 1 picks a microphone once it's ready.
    public var step = 0
    public var model: Speech.Model?
    public var recommended = false
    /// The language the offered model was chosen for.
    public var language: String?
    public var downloading = false
    public var error: String?
    public var catalogFailed = false
    /// The environment can transcribe at all (`status.supported`).
    public var supported = true
    /// The person may change the environment's settings (`AuthSettingsWriteScope`).
    public var canManage = true
    public var environmentLabel: String?
    public init() {}
}

/// `VoiceInputSetup`: the dialog a first mic press opens when the environment has no speech model, with the download
/// and its progress, then the microphone choice and Start dictating.
public final class VoiceInputSetupDialog: DialogView {
    public var state: VoiceSetupState { didSet { if state != oldValue { apply(old: oldValue) } } }
    public var onDownload: (() -> Void)?
    public var onCancelDownload: (() -> Void)?
    public var onRetryCatalog: (() -> Void)?
    /// Opens Settings › Voice at an anchor ("" for the top).
    public var onOpenSettings: ((String) -> Void)?
    public var onStartRecording: (() -> Void)?

    private let panel = VoiceSetupModelPanel()
    private let microphone = VoiceSetupMicrophoneRow()
    private let otherModels = ButtonView("Other models", variant: .ghost)
    private let retry = ButtonView("Retry loading models")
    private let cancelDownload = ButtonView("Cancel download", variant: .outline)
    private let download = ButtonView("Download model")
    private let voiceSettings = ButtonView("Voice settings", variant: .ghost)
    private let startDictating = ButtonView("Start dictating", icon: nil)

    public init(state: VoiceSetupState) {
        self.state = state
        super.init(title: "Set up voice input")
        footerVariant = .bare
        isWizardPanel = true
        maxWidth = 576 // WizardPopup: max-w-xl
        startDictating.iconDefinition = DictationIcons.mic
        otherModels.action = { [weak self] in self?.onOpenSettings?("speech-models") }
        voiceSettings.action = { [weak self] in self?.onOpenSettings?("") }
        retry.action = { [weak self] in self?.onRetryCatalog?() }
        cancelDownload.action = { [weak self] in self?.onCancelDownload?() }
        download.action = { [weak self] in self?.onDownload?() }
        startDictating.action = { [weak self] in self?.onStartRecording?() }
        apply(old: nil)
    }

    private func apply(old: VoiceSetupState?) {
        let s = state
        if s.step == 0 {
            title = "Set up voice input"
            message = s.environmentLabel.map { "Download a speech model once. Your audio is transcribed on \($0)." }
                ?? "Download a speech model once. Your audio is transcribed on your transcription environment."
            panel.state = s
            if old?.step != 0 { panelContent = [panel] }
            otherModels.title = s.model == nil ? "Choose a model" : "Other models"
            var buttons: [NSView] = [otherModels]
            if s.catalogFailed, onRetryCatalog != nil { buttons.append(retry) }
            if s.downloading {
                cancelDownload.isEnabled = s.canManage
                buttons.append(cancelDownload)
            }
            if s.model != nil {
                download.title = s.downloading ? "Downloading…" : s.error != nil ? "Try again"
                    : s.canManage ? "Download model" : "Needs an admin to download"
                download.isEnabled = s.canManage && !s.downloading && s.supported
                buttons.append(download)
            }
            footerLeadingCount = 1
            footerButtons = buttons
        } else {
            title = "Voice input is ready"
            message = "Pick a microphone, then start talking."
            if old?.step != 1 {
                panelContent = [microphone]
                microphone.refresh()
            }
            footerLeadingCount = 1
            footerButtons = [voiceSettings, startDictating]
            initialFocus = startDictating
        }
        panel.invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }
}

/// Step one's body: the offered model's card with its size, note and download progress, or "Loading transcription
/// models…", and the error line.
final class VoiceSetupModelPanel: DSView {
    var state = VoiceSetupState() { didSet { if state != oldValue { apply() } } }

    private let card = CALayer()
    private let name = LabelView("", font: DSFont.ui(14, weight: .medium))
    private let size = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let note = TextBlockView("", font: DSFont.ui(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
    private let track = CALayer()
    private let fill = CALayer()
    private let progress = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let loading = LabelView("Loading transcription models…", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
    private let alertIcon = IconView(definition: DictationIcons.circleAlert, size: 14, color: Themed.color(\.destructive))
    private let error = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.destructive))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [card, track, fill] { l.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull()] }
        card.cornerRadius = 8
        card.borderWidth = 1
        track.cornerRadius = 2
        fill.cornerRadius = 2
        layer?.addSublayer(card)
        layer?.addSublayer(track)
        layer?.addSublayer(fill)
        [name, size, note, progress, loading, alertIcon, error].forEach(addSubview)
        size.alignment = .right
        progress.setAccessibilityRole(.staticText)
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var percent: Int? {
        guard let model = state.model, model.downloaded > 0 || model.state == "downloading" || model.state == "verifying" else { return nil }
        return Speech.downloadPercent(model.downloaded, model.size)
    }

    private func apply() {
        let model = state.model
        [name, size, note].forEach { $0.isHidden = model == nil }
        name.text = model?.name ?? ""
        size.text = model.map { Speech.sizeLabel($0.size) } ?? ""
        note.text = state.recommended && state.language != nil
            ? "Recommended for \(VoiceInputSetupCopy.languageName(state.language!)). Includes a 1.2 MB silence detector."
            : "Includes a 1.2 MB silence detector."
        let showsProgress = model != nil && state.downloading
        progress.isHidden = !showsProgress
        track.isHidden = !showsProgress
        fill.isHidden = !showsProgress
        progress.text = model?.state == "verifying" ? "Verifying…" : percent.map { "\($0)% downloaded" } ?? "Starting download…"
        progress.setAccessibilityLabel("Speech model download progress")
        progress.setAccessibilityValue(progress.text)
        loading.isHidden = model != nil || state.error != nil
        error.text = state.error ?? ""
        error.isHidden = state.error == nil
        alertIcon.isHidden = state.error == nil
        if !error.isHidden { error.setAccessibilityRoleDescription("alert") }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private func cardHeight(_ width: CGFloat) -> CGFloat {
        guard state.model != nil else { return 0 }
        var h: CGFloat = 12 + 20 + 12 + note.height(forWidth: width - 24)
        if state.downloading { h += 12 + 4 + 6 + 16 }
        return h + 12
    }

    private func errorHeight(_ width: CGFloat) -> CGFloat { state.error == nil ? 0 : error.height(forWidth: width - 20) }

    override var intrinsicContentSize: NSSize {
        let w = bounds.width > 0 ? bounds.width : 480
        var h = cardHeight(w)
        if state.model == nil, state.error == nil { h = 20 }
        let e = errorHeight(w)
        if e > 0 { h += (h > 0 ? 12 : 0) + e }
        return NSSize(width: NSView.noIntrinsicMetric, height: h)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let ch = cardHeight(w)
        card.frame = CGRect(x: 0, y: 0, width: w, height: ch)
        func top(_ y: CGFloat, _ h: CGFloat) -> CGFloat { y } // DSView is flipped
        card.frame.origin.y = top(0, ch)
        let sizeWidth = size.intrinsicContentSize.width.rounded(.up)
        size.frame = CGRect(x: w - 12 - sizeWidth, y: top(14, 16), width: sizeWidth, height: 16)
        name.frame = CGRect(x: 12, y: top(12, 20), width: max(0, size.frame.minX - 12 - 12), height: 20)
        let noteH = note.height(forWidth: w - 24)
        note.frame = CGRect(x: 12, y: top(44, noteH), width: w - 24, height: noteH)
        let barY = 44 + noteH + 12
        track.frame = CGRect(x: 12, y: top(barY, 4), width: w - 24, height: 4)
        let fraction = CGFloat(percent ?? 0) / 100
        fill.frame = CGRect(x: 12, y: top(barY, 4), width: (w - 24) * fraction, height: 4)
        progress.frame = CGRect(x: 12, y: top(barY + 10, 16), width: w - 24, height: 16)
        loading.frame = CGRect(x: 0, y: top(0, 20), width: w, height: 20)
        let errorTop = ch > 0 ? ch + 12 : 0
        let eh = errorHeight(w)
        alertIcon.frame = CGRect(x: 0, y: top(errorTop + 3, 14), width: 14, height: 14)
        error.frame = CGRect(x: 20, y: top(errorTop, eh), width: max(0, w - 20), height: eh)
    }

    override func updateLayer() {
        super.updateLayer()
        card.backgroundColor = Themed.color(\.card, 0.6).cgColor(in: self)
        card.borderColor = Themed.color(\.border, 0.7).cgColor(in: self)
        track.backgroundColor = Themed.color(\.muted).cgColor(in: self)
        fill.backgroundColor = Themed.color(\.primary).cgColor(in: self)
        alertIcon.strokeColor = Themed.color(\.destructive)
    }
}

/// Step two's microphone picker: System default, a saved microphone that isn't connected, then the connected inputs,
/// with a refresh button. Picking one moves it to the top of the saved order (`preferMicrophone`).
final class VoiceSetupMicrophoneRow: DSView {
    private let select = SelectView(options: [], size: .sm)
    private let reload = ButtonView(nil, icon: .refreshCw, variant: .ghost, size: .iconSm)
    private var keys: [SpeechMicrophones.Entry] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        select.leading = IconView(definition: DictationIcons.mic, size: 14, color: Themed.color(\.mutedForeground))
        select.setAccessibilityLabel("Microphone")
        select.popupAlign = .end
        select.alignItemWithTrigger = false
        select.onChange = { [weak self] index in self?.pick(index) }
        reload.setAccessibilityLabel("Refresh microphones")
        reload.action = { [weak self] in self?.refresh() }
        addSubview(select)
        addSubview(reload)
    }
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        let devices = DictationMicrophoneList.connected()
        let store = ClientSettingsStore.shared
        let order = SpeechMicrophones.order(store.current)
        let preferred = SpeechMicrophones.preferred(order, devices: devices)
        var entries: [SpeechMicrophones.Entry] = [.systemDefault]
        // The saved first choice stays listed when it isn't connected (VoiceInputSetup.tsx:206-210).
        if case .device(let id, _) = order.first, !devices.contains(where: { $0.id == id }), let first = order.first { entries.append(first) }
        entries += devices.map { .device(id: $0.id, label: $0.label) }
        keys = entries
        select.options = entries.map { entry in
            switch entry {
            case .systemDefault: "System default"
            case .device(_, let label): label.isEmpty ? "Saved microphone" : label
            }
        }
        select.selectedIndex = entries.firstIndex { $0.key == preferred.key } ?? 0
    }

    private func pick(_ index: Int) {
        guard keys.indices.contains(index) else { return }
        let entry = keys[index]
        let store = ClientSettingsStore.shared
        var order = SpeechMicrophones.order(store.current)
        let existing = order.first { $0.key == entry.key }
        order.removeAll { $0.key == entry.key }
        order.insert(existing ?? entry, at: 0)
        store.update(SpeechMicrophones.patch(order))
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 32) }

    override func layout() {
        super.layout()
        reload.frame = CGRect(x: bounds.width - 32, y: 0, width: 32, height: 32)
        select.frame = CGRect(x: 0, y: 0, width: max(0, reload.frame.minX - 8), height: 32)
    }
}

enum VoiceInputSetupCopy {
    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
}
