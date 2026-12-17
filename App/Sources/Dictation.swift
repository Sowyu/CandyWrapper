import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol

/// Composer dictation (6316 apps/web/src/speech/useEnvironmentSpeechInput.ts, client-runtime voice-input/controller.ts).
/// One recording at a time for the whole app, since there is one microphone: the composer that owns it shows Stop,
/// the others dim their mic. The microphone opens on the press and closes on Stop, Escape or a change of draft,
/// so at rest nothing runs.
///
/// The environment does the recognition (`POST /api/voice/transcribe` with the framed samples, `Speech.request`);
/// with Clean up transcripts on, it also polishes the text (`POST /api/voice/post-process`). With Raw audio on and a
/// model that takes audio, the recording is attached to the draft as a WAV instead.
@MainActor
final class DictationSession {
    static let shared = DictationSession()

    /// The shortcut's press for Hold and Auto (`voiceShortcutMode`). One for the app, like T3's `held`, since the press
    /// outlives a composer that a thread switch replaces.
    var hold = DictationHold()
    private var stopWhenRecording = false

    private init() {
        // Losing focus mid-press counts as letting go (`releaseHoldOnBlur`).
        for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DictationSession.shared.releaseHold(keyCode: nil, modifiers: nil) }
            }
        }
    }

    /// A key-up, a modifier change or focus loss while the shortcut is held.
    func releaseHold(keyCode: UInt16?, modifiers: NSEvent.ModifierFlags?) {
        guard hold.press != nil, hold.release(keyCode: keyCode, modifiers: modifiers, at: ProcessInfo.processInfo.systemUptime) else { return }
        if phase == .recording { stop() } else if phase == .starting { stopWhenRecording = true }
    }

    private(set) var phase: DictationPhase = .idle
    /// The draft the recording belongs to (`ownerKey`).
    private(set) var ownerKey: String?
    private weak var composer: (any DictationTarget)?
    private var mark: AnyObject?
    private var environmentId: String?
    /// A cloud destination: the environment forwards the recording to this provider with its stored key.
    private var cloud: (provider: String, model: String?)?
    /// Apple Speech on this Mac: the locale it prepared, so the recording never leaves the Mac.
    private var device = false
    private var appleLocale: Locale?
    /// The draft's project: its shared dictionary and its name, which help recognition. Read when a recording starts.
    var project: (words: JSONValue, name: String?) = (.array([]), nil)
    private var options: JSONValue { Speech.options(ClientSettingsStore.shared.current, projectWords: project.words, projectName: project.name) }
    private var attach: ((URL) -> Void)?
    private var stream: SpeechStream?
    private var locale = "auto"
    /// The transcript as heard while the cleanup model works on it, for Skip.
    private var rawTranscript: String?
    private var source: DictationAudioSource?
    private var samples: [Float] = []
    private var work: Task<Void, Never>?
    private var quietClear: DispatchWorkItem?
    /// Each composer's observer lives as long as its controller: an entry whose owner is gone drops out on the next
    /// change, so closed pop-outs and side chats leave nothing behind.
    private var observers: [(owner: Weak, body: () -> Void)] = []
    struct Weak { weak var object: AnyObject? }
    /// Set once by the app delegate, which owns both, so no composer's lifetime decides whether dictation can reach
    /// an environment or open Settings.
    weak var environments: Environments?
    var openVoiceSettings: (() -> Void)?

    func observe(owner: AnyObject, _ body: @escaping () -> Void) {
        observers.removeAll { $0.owner.object == nil }
        observers.append((Weak(object: owner), body))
    }

    private func set(_ next: DictationPhase) {
        phase = next
        let pill: ComposerDictationPill.Content? = switch next {
        case .recording: .level(live: true)
        case .transcribing: .level(live: false)
        case .cleaning: .cleaning
        case .error(let code, let message, let settings):
            .error(label: Self.shortLabel(code), message: message,
                   action: settings ? "Settings" : code == "transcription-failed" ? "Retry" : "Record again")
        case .idle, .starting: nil
        }
        composer?.showDictation(next, pill: pill)
        observers.removeAll { $0.owner.object == nil }
        observers.forEach { $0.body() }
        TextFieldDictation.syncAll()
    }

    /// `ERROR_LABELS` (VoiceInputErrorPill.tsx:11-25).
    static func shortLabel(_ code: String) -> String {
        [
            "microphone-blocked": "Mic blocked", "microphone-missing": "No mic found", "unavailable": "Voice input unavailable",
            "still-transcribing": "Still transcribing", "start-failed": "Couldn’t start", "interrupted": "Recording interrupted",
            "finish-failed": "Couldn’t finish", "transcription-failed": "Transcription failed", "no-speech": "No speech heard",
        ][code] ?? "Voice input failed"
    }

    /// Where samples come from. Debug builds read `CANDY_DICTATION_AUDIO_FILE` instead of the microphone, so a check on
    /// screen never records this Mac.
    func makeSource() -> DictationAudioSource {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["CANDY_DICTATION_AUDIO_FILE"], !path.isEmpty {
            return FileDictationSource(url: URL(fileURLWithPath: path))
        }
        #endif
        return MicrophoneDictationSource(deviceUID: Self.recordingMicrophone())
    }

    /// `chooseRecordingMicrophone` (browserMicrophones.ts:44-51): remembers microphones seen for the first time and
    /// returns the first connected one in the saved order, nil for System default.
    static func recordingMicrophone() -> String? {
        let devices = DictationMicrophoneList.connected()
        let store = ClientSettingsStore.shared
        let saved = SpeechMicrophones.order(store.current)
        let order = SpeechMicrophones.remember(saved, devices: devices)
        if order != saved { store.update(SpeechMicrophones.patch(order)) }
        if case .device(let id, _) = SpeechMicrophones.preferred(order, devices: devices) { return id }
        return nil
    }

    // MARK: Start, stop, cancel

    /// `attach` is set for Raw audio: the recording becomes a WAV attachment and no environment hears it
    /// (`attachRecording`, useEnvironmentSpeechInput.ts:410-422).
    /// `inline`: the environment runs on this Mac, so a missing model downloads beside the mic instead of in a dialog.
    func start(owner: String, composer: any DictationTarget, environmentId: String?, grantFirstUse: Bool, inline: Bool = false,
               cloud: (provider: String, model: String?)? = nil, device: Bool = false, attach: ((URL) -> Void)? = nil) {
        // A failed transcription keeps its audio: the next press sends it again (ComposerSpeechButton.tsx:107-110).
        if case .error(let code, _, _) = phase, code == "transcription-failed", ownerKey == owner, !samples.isEmpty, attach == nil {
            return transcribe()
        }
        if phase == .recording || phase.isBusyPhase { return }
        // A download already running reports in its dialog, or beside the mic when inline (useEnvironmentSpeechInput.ts:571-575).
        if attach == nil, setup.downloading, setupEnvironmentId == environmentId {
            if !setupInline { showSetup(composer: composer) }
            return
        }
        reset()
        ownerKey = owner
        self.composer = composer
        self.environmentId = environmentId
        self.cloud = attach == nil ? cloud : nil
        self.device = attach == nil && device
        self.appleLocale = nil
        self.attach = attach
        if grantFirstUse, let environmentId { ClientSettingsStore.shared.update(Speech.AudioChoice.environment(environmentId).patch) }
        set(.starting)
        work = Task { [weak self] in
            guard let self else { return }
            if attach == nil, device {
                // Apple Speech prepares its locale first, downloading it on first use (browserVoiceInput.ts:189-211).
                let language = ClientSettingsStore.shared.current["speechLanguage"].stringValue ?? "auto"
                guard #available(macOS 26, *) else {
                    return self.set(.error(code: "unavailable", message: AppleSpeech.Failure.unavailable.message, settings: true))
                }
                do {
                    let prepared = try await AppleSpeech.prepare(language)
                    guard !Task.isCancelled, self.ownerKey == owner else { return }
                    self.appleLocale = prepared
                    self.locale = prepared.language.languageCode?.identifier ?? "auto"
                } catch {
                    guard !Task.isCancelled, self.ownerKey == owner else { return }
                    let failure = error as? AppleSpeech.Failure ?? .unavailable
                    return self.set(.error(code: "unavailable", message: failure.message, settings: true))
                }
            } else if attach == nil, let cloud {
                // Cloud recordings skip the model check and the stream, but the key must be set. Asking for OpenRouter's
                // key also warms its model catalog on the server while this records (browserVoiceInput.ts:98-112,
                // client-runtime voice-input/environment.ts:90-124 at 6360).
                if cloud.provider == "openrouter", (cloud.model ?? "").isEmpty {
                    return self.set(.error(code: "unavailable", message: "Choose an OpenRouter model in Settings → Voice.", settings: true))
                }
                let keys: JSONValue?
                do {
                    keys = try await self.request("GET", Speech.cloudKeysPath(warm: cloud.provider))
                } catch {
                    guard !Task.isCancelled, self.ownerKey == owner else { return }
                    return self.set(.error(code: "unavailable", message: "Voice transcription failed. Check the destination in Settings → Voice.", settings: true))
                }
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                guard keys?[cloud.provider]?.boolValue == true else {
                    return self.set(.error(code: "unavailable", message: Speech.cloudFailureMessage(provider: cloud.provider, reason: "missing-key"), settings: true))
                }
                let intent = ClientSettingsStore.shared.current["speechLanguage"].stringValue ?? "auto"
                self.locale = Speech.effectiveLanguage(languages: Speech.cloudLanguages, detects: true, intent: intent)
            } else if attach == nil {
                // The environment's model must be on disk first; T3's setup dialog offers the download (VoiceInputSetup).
                let status = try? await self.request("GET", Speech.statusPath).map(Speech.Status.init)
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                guard let status, status.supported else {
                    return self.set(.error(code: "unavailable", message: "Voice transcription is not available.", settings: true))
                }
                if status.state == "missing-model" {
                    // The first-run setup offers the download; the press records nothing (useEnvironmentSpeechInput.ts:650-653).
                    return await self.beginSetup(status, inline: inline)
                }
                let client = ClientSettingsStore.shared.current
                let streamingOn = client["speechStreaming"].boolValue != false
                self.locale = Speech.locale(status, client: client, nativeStream: status.supportsStreaming && streamingOn)
                if status.streams(enabled: streamingOn) {
                    self.stream = await self.openStream(options: self.options, pcm16: status.supportsStreamPcm16)
                    guard !Task.isCancelled, self.ownerKey == owner else { self.stream?.cancel(); self.stream = nil; return }
                }
            }
            let source = self.makeSource()
            self.source = source
            do {
                try await source.start(onSamples: { [weak self] chunk in self?.received(chunk) },
                                       onEnd: { [weak self] _ in self?.interrupted() })
            } catch let error as DictationAudioError {
                self.source = nil
                switch error {
                case .microphoneBlocked: return self.set(.error(code: "microphone-blocked", message: "Microphone access is required for voice input.", settings: false))
                case .microphoneMissing: return self.set(.error(code: "microphone-missing", message: "No microphone found.", settings: true))
                case .startFailed: return self.set(.error(code: "start-failed", message: "Could not start voice recording.", settings: false))
                }
            } catch {
                self.source = nil
                return self.set(.error(code: "start-failed", message: "Could not start voice recording.", settings: false))
            }
            guard !Task.isCancelled, self.ownerKey == owner else { source.stop(); return }
            self.mark = composer.markDictationPoint()
            composer.dictationLevel(nil)
            self.set(.recording)
            // A Hold or Auto press let go while the microphone was opening stops as soon as it records.
            if self.stopWhenRecording { self.stopWhenRecording = false; self.stop() }
        }
    }

    private func received(_ chunk: [Float]) {
        guard phase == .recording else { return }
        samples += chunk.prefix(Speech.maxRecordingSamples - samples.count)
        stream?.feed(chunk)
        composer?.dictationLevel(chunk.dictationLevel)
        if samples.count >= Speech.maxRecordingSamples { stop() }
    }

    private func interrupted() {
        guard phase == .recording else { return }
        source = nil
        set(.error(code: "interrupted", message: "Voice recording was interrupted.", settings: false))
    }

    /// Stop: the microphone closes at once, then the recording goes to the environment.
    func stop() {
        guard phase == .recording else { return }
        source?.stop()
        source = nil
        if let attach { return attachRecording(attach) }
        transcribe()
    }

    /// Raw audio: the recording goes into the draft as `recording-<ms>.wav`, which the composer uploads like any file.
    private func attachRecording(_ attach: (URL) -> Void) {
        let wav = Speech.wav(samples: samples)
        samples = []
        if let mark { composer?.dropDictationMark(mark) }
        mark = nil
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cw-recordings", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let file = url.appendingPathComponent(Speech.recordingName())
            try wav.write(to: file)
            set(.idle)
            attach(file)
        } catch {
            set(.error(code: "finish-failed", message: "Could not finish voice recording.", settings: false))
        }
    }

    /// Escape, a new draft or a closed window: the recording and anything in flight are dropped.
    func cancel(owner: String? = nil) {
        if let owner, owner != ownerKey { return }
        guard phase != .idle else { return }
        // Escape forgets an inline setup; the environment's download carries on (useEnvironmentSpeechInput.ts:793-797).
        if setupInline { endSetup() }
        reset()
        set(.idle)
    }

    // MARK: First-run setup (useEnvironmentSpeechInput.ts:453-610, VoiceInputSetup.tsx at 6347)

    private var setup = VoiceSetupState()
    private var setupInline = false
    private var setupEnvironmentId: String?
    private var setupStatus: Speech.Status?
    private var setupRequest = 0
    private var setupHost: ModalHost?
    private weak var setupDialog: VoiceInputSetupDialog?
    private weak var setupComposer: (any DictationTarget)?
    private var setupOwner: String?
    /// Polls the catalog once a second while a download runs and someone watches it (useEnvironmentSpeechInput.ts:340-367).
    private var setupPoll: Timer?
    var showToast: ((String, String) -> Void)?
    var openVoiceSettingsAnchor: ((String) -> Void)?

    private func beginSetup(_ status: Speech.Status, inline: Bool) async {
        guard let composer, let owner = ownerKey else { return }
        setupRequest += 1
        let request = setupRequest
        setupStatus = status
        setupEnvironmentId = environmentId
        setupComposer = composer
        setupOwner = owner
        setupInline = inline
        var fresh = VoiceSetupState()
        fresh.environmentLabel = environmentId.flatMap { environments?.label($0) }
        // ponytail: assumes settings write until the server refuses; read the auth session's scopes if a viewer hits it
        fresh.canManage = true
        fresh.supported = status.supported
        setup = fresh
        if inline { set(.starting); composer.showDictation(phase, pill: .download(percent: nil)) } else { set(.idle); showSetup(composer: composer) }
        guard await loadSetupCatalog(status, request: request) else { return }
        if setup.model == nil, setupInline {
            // Without a model to download there is a choice to make, which needs the dialog.
            return openSetupAfterInline()
        }
        if setupInline { await downloadSetupModel() }
    }

    /// `loadSetupCatalog`: offers the model `chooseSetupModel` picks. False when a newer request took over.
    private func loadSetupCatalog(_ status: Speech.Status, request: Int) async -> Bool {
        let catalog = try? await self.setupCall("GET", Speech.modelsPath + "?benchmarks=1")
        guard request == setupRequest else { return false }
        let client = ClientSettingsStore.shared.current
        let choice = Speech.chooseSetupModel(catalog.map { Speech.Model.list($0 ?? .null) } ?? [], selectedModelId: status.modelId,
                                             intent: client["speechLanguage"].stringValue ?? "auto",
                                             preferred: Speech.preferredLanguages(), benchmarkTier: status.benchmarkTier)
        setup.model = choice?.model
        setup.recommended = choice?.recommended ?? false
        setup.language = choice?.language
        setup.catalogFailed = catalog == nil
        setup.error = choice != nil ? nil : catalog != nil
            ? "No model matches your language. Choose a model or change the language in Voice settings."
            : "Could not load transcription models. Check the connection and try again."
        syncSetup()
        return true
    }

    private func downloadSetupModel() async {
        guard let modelId = setup.model?.id, !setup.downloading else { return }
        setupRequest += 1
        let request = setupRequest
        setup.downloading = true
        setup.error = nil
        syncSetup()
        do {
            let reply = try await self.setupCall("POST", Speech.downloadPath, body: .object(["modelId": .string(modelId)]), timeout: 30 * 60)
            guard request == setupRequest else { return }
            let outcome = Speech.downloadOutcome(reply, modelId: modelId)
            if outcome == "needs-selection" {
                do { _ = try await self.setupCall("POST", Speech.selectPath, body: .object(["modelId": .string(modelId)])) } catch {
                    guard request == setupRequest else { return }
                    return failSetup("The model downloaded, but this environment could not select it. Try again.")
                }
            }
            guard request == setupRequest else { return }
            let next = try? await self.setupCall("GET", Speech.statusPath).map(Speech.Status.init)
            guard request == setupRequest else { return }
            let ready = outcome != "incomplete" && next?.supported == true && next?.modelId == modelId && next?.state != "missing-model"
            if ready, setupInline {
                endSetup()
                if phase == .starting { set(.idle) }
                showToast?("Voice input is ready", "Press the microphone to start dictating.")
                return
            }
            // A failed inline download opens the dialog, which explains it and offers the retry.
            setup.downloading = false
            if ready { setup.step = 1; setup.error = nil } else { setup.error = "The model is not ready. Try downloading it again." }
            openSetupAfterInline()
        } catch {
            guard request == setupRequest else { return }
            failSetup("Could not download the model. Check this environment's connection and try again.")
        }
    }

    private func failSetup(_ message: String) {
        setup.downloading = false
        setup.error = message
        openSetupAfterInline()
    }

    private func openSetupAfterInline() {
        if setupInline {
            setupInline = false
            if phase == .starting { set(.idle) }
        }
        syncSetup()
        if let composer = setupComposer { showSetup(composer: composer) }
    }

    private func cancelSetupDownload() {
        guard let modelId = setup.model?.id else { return }
        setupRequest += 1
        let wasInline = setupInline
        setup.downloading = false
        closeSetup()
        if wasInline { endSetup(); if phase == .starting { set(.idle) } }
        Task { [weak self] in
            do { _ = try await self?.setupCall("POST", Speech.cancelPath, body: .object(["modelId": .string(modelId)])) } catch {
                self?.setup.error = String(describing: error)
            }
        }
    }

    private func retrySetupCatalog() {
        guard let status = setupStatus else { return }
        setupRequest += 1
        let request = setupRequest
        Task { [weak self] in _ = await self?.loadSetupCatalog(status, request: request) }
    }

    private func showSetup(composer: any DictationTarget) {
        if let setupDialog { setupDialog.state = setup; return }
        guard let window = composer.window else { return }
        let dialog = VoiceInputSetupDialog(state: setup)
        dialog.onDownload = { [weak self] in Task { await self?.downloadSetupModel() } }
        dialog.onCancelDownload = { [weak self] in self?.cancelSetupDownload() }
        dialog.onRetryCatalog = { [weak self] in self?.retrySetupCatalog() }
        dialog.onOpenSettings = { [weak self] anchor in
            self?.closeSetup()
            if anchor.isEmpty { self?.openVoiceSettings?() } else { self?.openVoiceSettingsAnchor?(anchor) }
        }
        dialog.onStartRecording = { [weak self] in
            guard let self, let composer = self.setupComposer, let owner = self.setupOwner, let env = self.setupEnvironmentId else { return }
            self.closeSetup()
            self.endSetup()
            self.start(owner: owner, composer: composer, environmentId: env, grantFirstUse: false)
        }
        let host = ModalHost.present(dialog, in: window)
        dialog.onClose = { [weak host] in host?.close() }
        host.onDismiss = { [weak self] in
            self?.setupHost = nil
            self?.syncSetupPoll()
        }
        setupHost = host
        setupDialog = dialog
        syncSetupPoll()
    }

    private func closeSetup() {
        setupHost?.close()
        setupHost = nil
        syncSetupPoll()
    }

    /// Forgets the setup once it's done or abandoned.
    private func endSetup() {
        setupRequest += 1
        setup = VoiceSetupState()
        setupInline = false
        setupStatus = nil
        setupEnvironmentId = nil
        syncSetupPoll()
    }

    /// Shows the setup state in the dialog and, when inline, in the pill beside the mic.
    private func syncSetup() {
        setupDialog?.state = setup
        if setupInline, setup.downloading, let composer = setupComposer, phase == .starting {
            let model = setup.model
            let percent = model.flatMap { $0.downloaded > 0 ? Speech.downloadPercent($0.downloaded, $0.size) : nil }
            composer.showDictation(phase, pill: .download(percent: percent))
        }
        syncSetupPoll()
    }

    private func syncSetupPoll() {
        let watching = setupHost != nil || setupInline
        if watching, setup.downloading, setup.model != nil {
            guard setupPoll == nil else { return }
            setupPoll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { DictationSession.shared.pollSetupDownload() }
            }
        } else {
            setupPoll?.invalidate()
            setupPoll = nil
        }
    }

    private var polling = false
    private func pollSetupDownload() {
        guard !polling, let id = setup.model?.id else { return }
        polling = true
        Task { [weak self] in
            let json = try? await self?.setupCall("GET", Speech.modelsPath)
            guard let self else { return }
            self.polling = false
            guard self.setup.downloading, let model = json.flatMap({ Speech.Model.list($0 ?? .null).first { $0.id == id } }) else { return }
            self.setup.model = model
            self.syncSetup()
        }
    }

    /// Setup requests go to the setup's environment, which outlives a cancelled recording.
    private func setupCall(_ method: String, _ path: String, body: JSONValue? = nil, timeout: TimeInterval = 10) async throws -> JSONValue? {
        guard let env = setupEnvironmentId, let session = environments?.session(env) else { throw EnvironmentHTTPError.network("offline") }
        var http = session.http
        http.timeout = timeout
        return try await http.send(method, path, body: body?.utf8, contentType: body == nil ? nil : "application/json", token: session.token)
    }

    private func reset() {
        work?.cancel()
        work = nil
        attach = nil
        rawTranscript = nil
        stream?.cancel()
        stream = nil
        source?.stop()
        source = nil
        samples = []
        if let mark { composer?.dropDictationMark(mark) }
        mark = nil
        quietClear?.cancel()
        quietClear = nil
        stopWhenRecording = false
        composer?.showDictation(phase, pill: nil)
    }

    /// `/ws/voice` for this recording, or nil when the environment can't give a ticket (the upload after Stop does).
    /// The composer asks for no partial text (`readsActivity: false`, ChatComposer.tsx:2305), so the stream only
    /// moves recognition into the recording.
    private func openStream(options: JSONValue, pcm16: Bool) async -> SpeechStream? {
        guard let env = environmentId, let session = environments?.session(env),
              let url = try? await session.http.speechStreamURL(token: session.token) else { return nil }
        return SpeechStream(socket: URLSessionSpeechSocket(url: url), options: options, pcm16: pcm16, partialText: false)
    }

    private func transcribe() {
        let owner = ownerKey
        let cloud = cloud
        let appleLocale = device ? appleLocale : nil
        let recorded = samples
        set(.transcribing)
        // Kept in `self.stream` too, so Escape while it transcribes closes the socket.
        let stream = self.stream
        let body = Speech.request(samples: samples, options: options)
        work = Task { [weak self] in
            guard let self else { return }
            do {
                // A stream that broke along the way falls back to the upload, which has the same samples.
                var text: String
                if let appleLocale {
                    guard #available(macOS 26, *) else { throw AppleSpeech.Failure.unavailable }
                    text = try await AppleSpeech.transcribe(wav: Speech.wav(samples: recorded), locale: appleLocale)
                } else if let streamed = try? await stream?.finish() { text = streamed } else {
                    let path = cloud.map { Speech.cloudTranscribePath($0.provider, model: $0.model) } ?? Speech.transcribePath
                    text = try await self.request("POST", path, body: body, contentType: "application/octet-stream", timeout: 130)?["text"]?.stringValue ?? ""
                }
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                if self.cleansUp(text) {
                    self.rawTranscript = text
                    self.set(.cleaning)
                    text = await self.cleanUp(text)
                    guard !Task.isCancelled, self.ownerKey == owner else { return }
                    self.rawTranscript = nil
                }
                self.finish(text)
            } catch {
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                let reason: String? = if case EnvironmentHTTPError.status(_, let body?) = error { body.reason ?? body.tag } else { nil }
                let code = reason == "speech_busy" ? "still-transcribing" : "transcription-failed"
                if appleLocale != nil {
                    return self.set(.error(code: code, message: "Apple Speech could not transcribe.", settings: false))
                }
                if let cloud {
                    // Key and model problems are fixed in Settings › Voice; the rest can be retried with the same audio.
                    let fix = ["missing-key", "unreadable-key", "rejected-key", "model-unavailable"].contains(reason ?? "")
                    return self.set(.error(code: code, message: Speech.cloudFailureMessage(provider: cloud.provider, reason: reason), settings: fix))
                }
                self.set(.error(code: code, message: Speech.failureMessage(reason: reason), settings: false))
            }
        }
    }

    /// Clean up transcripts (postProcessing.ts): the transcript and the draft around it, never audio. A failure keeps
    /// the raw transcript, as T3 does.
    private func cleansUp(_ transcript: String) -> Bool {
        ClientSettingsStore.shared.current["voiceCleanupGrant"] != .null && composer != nil
            && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Skip (`skipPostProcessing`, controller.ts:569-573): stop waiting for the cleanup and insert what was heard.
    func skipCleanup() {
        guard phase == .cleaning, let raw = rawTranscript else { return }
        work?.cancel()
        work = nil
        rawTranscript = nil
        finish(raw)
    }

    private func cleanUp(_ transcript: String) async -> String {
        let client = ClientSettingsStore.shared.current
        guard let composer else { return transcript }
        let draft = composer.dictationDraft
        let context = Speech.cleanupContext(text: draft.text, selection: NSRange(location: draft.caret, length: 0))
        var options: [String: JSONValue] = [
            "speechCustomWords": Speech.vocabulary(personal: client["speechCustomWords"], project: project.words, hints: []).words,
            "speechPostProcessingPrompt": client["speechPostProcessingPrompt"],
        ]
        let cue = Speech.correctionCue(client)
        if !cue.isEmpty { options["speechCorrectionWord"] = .string(cue) }
        let payload: JSONValue = .object([
            "options": .object(options),
            "transcript": .string(String(transcript.prefix(100_000))),
            "draft": .object(["text": .string(context.text),
                              "selection": .object(["start": .number(Double(context.selection.location)),
                                                    "end": .number(Double(NSMaxRange(context.selection)))])]),
        ])
        let cleaned = try? await request("POST", Speech.postProcessPath, body: payload.utf8, contentType: "application/json", timeout: 60)
        return cleaned?["text"]?.stringValue ?? transcript
    }

    private func finish(_ text: String) {
        guard let composer, let mark else { return set(.idle) }
        self.mark = nil
        samples = []
        if composer.insertDictationTranscript(text, at: mark, locale: locale) {
            set(.idle)
            return
        }
        // Silence is not a failure: the note clears itself (`useQuietNoSpeech`, 2.5 s).
        set(.error(code: "no-speech", message: "No speech was detected.", settings: false))
        let clear = DispatchWorkItem { [weak self] in
            guard let self, case .error("no-speech", _, _) = self.phase else { return }
            self.set(.idle)
        }
        quietClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: clear)
    }

    /// The error pill's action: Settings, Retry (same audio) or Record again.
    func errorAction() {
        guard case .error(let code, _, let settings) = phase else { return }
        if settings {
            cancel()
            openVoiceSettings?()
        } else if code == "transcription-failed", !samples.isEmpty {
            transcribe()
        } else if let owner = ownerKey, let composer, environmentId != nil || attach != nil || device {
            let env = environmentId, attach = attach, cloud = cloud, device = device
            reset()
            set(.idle)
            start(owner: owner, composer: composer, environmentId: env, grantFirstUse: false, cloud: cloud, device: device, attach: attach)
        }
    }

    private func request(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil,
                         timeout: TimeInterval = 10) async throws -> JSONValue? {
        guard let env = environmentId, let session = environments?.session(env) else { throw EnvironmentHTTPError.network("offline") }
        var http = session.http
        http.timeout = timeout
        return try await http.send(method, path, body: body, contentType: contentType, token: session.token)
    }
}

extension DictationPhase {
    var isBusyPhase: Bool { isBusy }
}

// MARK: The composer's side

extension ComposerController {
    /// The environment this composer dictates to, if any: the chosen one, or before any choice its own environment when
    /// that runs on this Mac (`useVoiceTranscriptionDestination`).
    var dictationDestination: (environmentId: String, firstUse: Bool, cloud: (provider: String, model: String?)?)? {
        let choice = Speech.AudioChoice(ClientSettingsStore.shared.current)
        // A cloud grant needs its environment to announce `cloudVoiceTranscription` (useEnvironmentSpeechInput.ts:173-176).
        if case .cloud(let id, let provider, let model) = choice {
            guard config(id)?.capabilities.contains("cloudVoiceTranscription") == true,
                  environments.state(id)?.status == .connected else { return nil }
            return (id, false, (provider, provider == "openrouter" ? model : nil))
        }
        let local: Bool = {
            guard let env = environments.primaryId, config(env)?.capabilities.contains("voiceTranscription") == true,
                  let host = environments.routeInUse(env)?.host else { return false }
            return ["127.0.0.1", "localhost", "::1"].contains(host)
        }()
        let d = Speech.destination(choice, primaryId: environments.primaryId, primaryTranscribesHere: local)
        guard let id = d.environmentId, config(id)?.capabilities.contains("voiceTranscription") == true,
              environments.state(id)?.status == .connected else { return nil }
        return (id, d.firstUse, nil)
    }

    /// The open draft's shared dictionary, with the project's own override, and its name (useEnvironmentSpeechInput.ts:222-225).
    var dictationProject: (words: JSONValue, name: String?) {
        guard let id = activeProjectId, let env = id.environmentId else { return (.array([]), nil) }
        let settings = config(env).map { ServerSettingsValues($0.settings.raw) }
        return (settings.map { ProjectSettings.resolve($0, projectId: id.localId.rawValue).settings["speechProjectCustomWords"] } ?? .array([]),
                sidebar?.snapshot?.projects.first { $0.id == id }?.title)
    }

    /// The selected model takes recorded audio (`acceptsAudio`, ChatComposer.tsx:2283-2290): no open question, a known
    /// upload limit, one model, and the provider lists it with `supportsAudioInput`.
    var dictationAcceptsAudio: Bool {
        guard questionIsOpen == false, pickers.currentMultiple == nil, let env = targetEnvironmentId, fileStagingKnown,
              let selection = selectedModel,
              let provider = config(env)?.providers.first(where: { $0.instanceId == selection.instanceId }) else { return false }
        return provider.models.contains { $0.slug == selection.model && $0.supportsAudioInput }
    }

    /// Apple Speech is chosen and this Mac has it (`onDevice`, useEnvironmentSpeechInput.ts:185 at 6347).
    var dictationOnDevice: Bool {
        Speech.AudioChoice(ClientSettingsStore.shared.current) == .device && AppleSpeech.isAvailable
    }

    /// Raw audio is on and the model takes it: the mic records an attachment instead of a transcript.
    var dictationRawAudio: Bool {
        ClientSettingsStore.shared.current["voiceRawAudio"].boolValue == true && dictationAcceptsAudio
    }

    /// Shows the mic while dictation can start here, and the state of a recording this draft owns.
    func syncDictation() {
        let session = DictationSession.shared
        let owner = dictationOwnerKey
        let owns = owner != nil && session.ownerKey == owner && session.phase != .idle
        // A recording can't outlive its draft (ownerChanged): switching drafts drops it.
        if !owns, session.phase != .idle, session.ownerKey != nil, session.isComposer(composer) { session.cancel() }
        composer.showsDictation = owns || dictationRawAudio || dictationDestination != nil || dictationOnDevice
        composer.dictation.phase = owns ? session.phase : .idle
        composer.dictation.isDisabled = !owns && session.phase != .idle
        composer.dictation.shortcutLabel = ActiveKeymap.label(for: "composer.dictation")
    }

    var dictationOwnerKey: String? {
        switch target {
        case .thread(let id): id.rawValue
        case .draft(let session): session.draftId
        case nil: nil
        }
    }

    func toggleDictation() {
        let session = DictationSession.shared
        guard let owner = dictationOwnerKey else { return }
        if session.ownerKey == owner, session.phase == .recording { return session.stop() }
        guard !composer.dictation.isDisabled else { return }
        session.project = dictationProject
        if dictationRawAudio {
            return session.start(owner: owner, composer: composer, environmentId: nil, grantFirstUse: false,
                                 attach: { [weak self] url in self?.attachDroppedFiles([url]) })
        }
        if dictationOnDevice { return session.start(owner: owner, composer: composer, environmentId: nil, grantFirstUse: false, device: true) }
        guard let destination = dictationDestination else { return }
        // The first press with a model that takes audio records the choice as off and says where to turn it on
        // (useEnvironmentSpeechInput.ts:615-626).
        if ClientSettingsStore.shared.current["voiceRawAudio"] == .null, dictationAcceptsAudio {
            ClientSettingsStore.shared.update(["voiceRawAudio": .bool(false)])
            _ = toasts.show(ToastView(title: "This model accepts audio. You can turn on raw audio in Voice settings.", kind: .info,
                                            actionTitle: "Voice settings", action: { DictationSession.shared.openVoiceSettings?() }),
                                  timeout: 8)
        }
        // On this Mac the recommended model downloads beside the mic (`clientHost && inlineSetup`, ChatComposer.tsx:2308).
        let host = environments.routeInUse(destination.environmentId)?.host
        session.start(owner: owner, composer: composer, environmentId: destination.environmentId, grantFirstUse: destination.firstUse,
                      inline: ["127.0.0.1", "localhost", "::1"].contains(host ?? ""), cloud: destination.cloud)
    }

    func setUpDictation() {
        let session = DictationSession.shared
        composer.dictation.onStart = { [weak self] in self?.toggleDictation() }
        composer.dictation.onStop = { DictationSession.shared.stop() }
        composer.dictationPill.onAction = { DictationSession.shared.errorAction() }
        composer.dictationPill.onDismiss = { DictationSession.shared.cancel() }
        composer.dictationPill.onSkip = { DictationSession.shared.skipCleanup() }
        session.observe(owner: self) { [weak self] in self?.syncDictation() }
    }

    func registerDictationShortcuts(_ shortcuts: Shortcuts) {
        let session = DictationSession.shared
        // `composer.dictation` (shared/keybindings.ts:79): start or finish.
        shortcuts.on("composer.dictation") { [weak self] call in
            // A text field with dictation takes the shortcut while it holds focus (`useDictationShortcut` `targetRef`).
            let field = TextFieldDictation.focused(in: NSApp.keyWindow).flatMap { $0.button.isHidden ? nil : $0 }
            guard let self, field != nil || self.isComposerActive else { return false }
            guard !call.isRepeat else { return true }
            let owner = field?.ownerKey ?? self.dictationOwnerKey
            let wasRecording = session.phase == .recording && session.ownerKey == owner
            session.hold.cancel()
            if let field { self.toggleDictation(field) } else { self.toggleDictation() }
            // A press that started a recording remembers its chord, so Hold and Auto can stop on release.
            if !wasRecording, session.phase == .starting || session.phase == .recording,
               let event = NSApp.currentEvent, event.type == .keyDown {
                session.hold.begin(keyCode: event.keyCode, modifiers: event.modifierFlags, at: ProcessInfo.processInfo.systemUptime,
                                   mode: ClientSettingsStore.shared.current["voiceShortcutMode"].stringValue ?? "auto")
            }
            return true
        }
        shortcuts.onRelease { event in
            switch event.type {
            case .keyUp: session.releaseHold(keyCode: event.keyCode, modifiers: nil)
            case .flagsChanged: session.releaseHold(keyCode: nil, modifiers: event.modifierFlags)
            default: break
            }
        }
        // Escape discards a recording, or dismisses its error, before Escape stops a turn.
        shortcuts.onKey { [weak self] event in
            guard let self, event.type == .keyDown, event.keyCode == 53, session.phase != .idle else { return false }
            let field = TextFieldDictation.focused(in: event.window)
            guard field.map({ session.ownerKey == $0.ownerKey })
                    ?? (self.isComposerActive && self.dictationOwnerKey != nil && session.ownerKey == self.dictationOwnerKey) else { return false }
            session.hold.cancel()
            session.cancel()
            return true
        }
    }
}

extension DictationSession {
    func isComposer(_ view: ComposerView) -> Bool { composer === view }
}

// MARK: Text fields

extension ComposerController {
    /// Connects every `TextFieldDictation` to the one session (useTextFieldSpeech.tsx at 6360). Text fields dictate to
    /// the same destination as the composer, never record raw audio, and offer no first-run setup of their own.
    func wireTextFieldDictation() {
        let session = DictationSession.shared
        TextFieldDictation.session = { (session.ownerKey, session.phase) }
        TextFieldDictation.available = { [weak self] in
            guard let self else { return false }
            return self.dictationOnDevice || self.dictationDestination != nil
        }
        TextFieldDictation.toggle = { [weak self] field in self?.toggleDictation(field) }
        TextFieldDictation.cancel = { owner in session.cancel(owner: owner) }
        TextFieldDictation.skip = { session.skipCleanup() }
        TextFieldDictation.errorAction = { session.errorAction() }
        session.observe(owner: self) { TextFieldDictation.syncAll() }
    }

    func toggleDictation(_ field: TextFieldDictation) {
        let session = DictationSession.shared
        if session.ownerKey == field.ownerKey, session.phase == .recording { return session.stop() }
        if session.ownerKey != field.ownerKey, session.phase != .idle { return }
        session.project = dictationProject
        if dictationOnDevice { return session.start(owner: field.ownerKey, composer: field, environmentId: nil, grantFirstUse: false, device: true) }
        guard let destination = dictationDestination else { return }
        session.start(owner: field.ownerKey, composer: field, environmentId: destination.environmentId,
                      grantFirstUse: destination.firstUse, cloud: destination.cloud)
    }
}
