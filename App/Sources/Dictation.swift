import AppKit
import Features
import T3Client
import T3Protocol

/// Composer dictation (6316 apps/web/src/speech/useEnvironmentSpeechInput.ts, client-runtime voice-input/controller.ts).
/// One recording at a time for the whole app, since there is one microphone: the composer that owns it shows Stop,
/// the others dim their mic. The microphone opens on the press and closes on Stop, Escape or a change of draft,
/// so at rest nothing runs.
///
/// The environment does the recognition (`POST /api/voice/transcribe` with the framed samples, `Speech.request`);
/// with Clean up transcripts on, it also polishes the text (`POST /api/voice/post-process`).
// ponytail: buffered upload after Stop; T3's live stream over /ws/voice (partial text while speaking), the Hold and Auto
// shortcut modes (all three toggle here), Raw audio attachments, Apple Speech and the cloud providers wait for a user who
// needs them.
@MainActor
final class DictationSession {
    static let shared = DictationSession()

    private(set) var phase: DictationPhase = .idle
    /// The draft the recording belongs to (`ownerKey`).
    private(set) var ownerKey: String?
    private weak var composer: ComposerView?
    private var mark: ComposerView.InsertionMark?
    private var environmentId: String?
    private var source: DictationAudioSource?
    private var samples: [Float] = []
    private var work: Task<Void, Never>?
    private var quietClear: DispatchWorkItem?
    private var observers: [UUID: () -> Void] = [:]
    var environments: (() -> Environments?)?
    var openVoiceSettings: (() -> Void)?

    func observe(_ body: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = body
        return id
    }
    func removeObserver(_ id: UUID) { observers[id] = nil }

    private func set(_ next: DictationPhase) {
        phase = next
        composer?.dictation.phase = next
        switch next {
        case .recording: composer?.setDictationPill(.level(live: true))
        case .transcribing: composer?.setDictationPill(.level(live: false))
        case .error(let code, let message, let settings):
            composer?.setDictationPill(.error(label: Self.shortLabel(code), message: message,
                                              action: settings ? "Settings" : code == "transcription-failed" ? "Retry" : "Record again"))
        case .idle, .starting: composer?.setDictationPill(nil)
        }
        observers.values.forEach { $0() }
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
    private func makeSource() -> DictationAudioSource {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["CANDY_DICTATION_AUDIO_FILE"], !path.isEmpty {
            return FileDictationSource(url: URL(fileURLWithPath: path))
        }
        #endif
        return MicrophoneDictationSource()
    }

    // MARK: Start, stop, cancel

    func start(owner: String, composer: ComposerView, environmentId: String, grantFirstUse: Bool) {
        // A failed transcription keeps its audio: the next press sends it again (ComposerSpeechButton.tsx:107-110).
        if case .error(let code, _, _) = phase, code == "transcription-failed", ownerKey == owner, !samples.isEmpty {
            return transcribe()
        }
        if phase == .recording || phase.isBusyPhase { return }
        reset()
        ownerKey = owner
        self.composer = composer
        self.environmentId = environmentId
        if grantFirstUse { ClientSettingsStore.shared.update(Speech.AudioChoice.environment(environmentId).patch) }
        set(.starting)
        work = Task { [weak self] in
            guard let self else { return }
            // The environment's model must be on disk first; T3's setup dialog offers the download (VoiceInputSetup).
            let status = try? await self.request("GET", Speech.statusPath).map(Speech.Status.init)
            guard !Task.isCancelled, self.ownerKey == owner else { return }
            guard let status, status.supported else {
                return self.set(.error(code: "unavailable", message: "Voice transcription is not available.", settings: true))
            }
            if status.state == "missing-model" {
                return self.set(.error(code: "unavailable", message: "Download the speech model in Settings → Voice first.", settings: true))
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
            self.mark = composer.markInsertionPoint()
            composer.dictationPill.resetLevels()
            self.set(.recording)
        }
    }

    private func received(_ chunk: [Float]) {
        guard phase == .recording else { return }
        samples += chunk
        composer?.dictationPill.push(level: chunk.dictationLevel)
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
        transcribe()
    }

    /// Escape, a new draft or a closed window: the recording and anything in flight are dropped.
    func cancel(owner: String? = nil) {
        if let owner, owner != ownerKey { return }
        guard phase != .idle else { return }
        reset()
        set(.idle)
    }

    private func reset() {
        work?.cancel()
        work = nil
        source?.stop()
        source = nil
        samples = []
        if let mark { composer?.dropInsertionMark(mark) }
        mark = nil
        quietClear?.cancel()
        quietClear = nil
        composer?.setDictationPill(nil)
    }

    private func transcribe() {
        let owner = ownerKey
        set(.transcribing)
        let body = Speech.request(samples: samples, options: Speech.options(ClientSettingsStore.shared.current))
        work = Task { [weak self] in
            guard let self else { return }
            do {
                var text = try await self.request("POST", Speech.transcribePath, body: body, contentType: "application/octet-stream", timeout: 130)?["text"]?.stringValue ?? ""
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                text = await self.cleanUp(text)
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                self.finish(text)
            } catch {
                guard !Task.isCancelled, self.ownerKey == owner else { return }
                let reason: String? = if case EnvironmentHTTPError.status(_, let body?) = error { body.reason ?? body.tag } else { nil }
                let code = reason == "speech_busy" ? "still-transcribing" : "transcription-failed"
                self.set(.error(code: code, message: Speech.failureMessage(reason: reason), settings: false))
            }
        }
    }

    /// Clean up transcripts (postProcessing.ts): the transcript and the draft around it, never audio. A failure keeps
    /// the raw transcript, as T3 does.
    private func cleanUp(_ transcript: String) async -> String {
        let client = ClientSettingsStore.shared.current
        guard client["voiceCleanupGrant"] != .null, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let composer else { return transcript }
        let draft = composer.text as NSString
        let caret = min(composer.expandedCaret, draft.length)
        let payload: JSONValue = .object([
            "options": .object([
                "speechCustomWords": client["speechCustomWords"],
                "speechPostProcessingPrompt": client["speechPostProcessingPrompt"],
                "speechCorrectionWord": client["speechCorrectionWord"],
            ]),
            "transcript": .string(String(transcript.prefix(100_000))),
            "draft": .object(["text": .string(String((draft as String).prefix(100_000))),
                              "selection": .object(["start": .number(Double(caret)), "end": .number(Double(caret))])]),
        ])
        let cleaned = try? await request("POST", Speech.postProcessPath, body: payload.utf8, contentType: "application/json", timeout: 60)
        return cleaned?["text"]?.stringValue ?? transcript
    }

    private func finish(_ text: String) {
        guard let composer, let mark else { return set(.idle) }
        self.mark = nil
        samples = []
        if composer.insertTranscript(text, at: mark) {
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
        } else if let owner = ownerKey, let composer, let env = environmentId {
            reset()
            set(.idle)
            start(owner: owner, composer: composer, environmentId: env, grantFirstUse: false)
        }
    }

    private func request(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil,
                         timeout: TimeInterval = 10) async throws -> JSONValue? {
        guard let env = environmentId, let session = environments?()?.session(env) else { throw EnvironmentHTTPError.network("offline") }
        var http = session.http
        http.timeout = timeout
        return try await http.send(method, path, body: body, contentType: contentType, token: session.token)
    }
}

extension DictationPhase {
    var isBusyPhase: Bool { self == .starting || self == .transcribing }
}

// MARK: The composer's side

extension ComposerController {
    /// The environment this composer dictates to, if any: the chosen one, or before any choice its own environment when
    /// that runs on this Mac (`useVoiceTranscriptionDestination`).
    var dictationDestination: (environmentId: String, firstUse: Bool)? {
        let choice = Speech.AudioChoice(ClientSettingsStore.shared.current)
        let local: Bool = {
            guard let env = environments.primaryId, config(env)?.capabilities.contains("voiceTranscription") == true,
                  let host = environments.routeInUse(env)?.host else { return false }
            return ["127.0.0.1", "localhost", "::1"].contains(host)
        }()
        let d = Speech.destination(choice, primaryId: environments.primaryId, primaryTranscribesHere: local)
        guard let id = d.environmentId, config(id)?.capabilities.contains("voiceTranscription") == true,
              environments.state(id)?.status == .connected else { return nil }
        return (id, d.firstUse)
    }

    /// Shows the mic while dictation can start here, and the state of a recording this draft owns.
    func syncDictation() {
        let session = DictationSession.shared
        let owner = dictationOwnerKey
        let owns = owner != nil && session.ownerKey == owner && session.phase != .idle
        // A recording can't outlive its draft (ownerChanged): switching drafts drops it.
        if !owns, session.phase != .idle, session.ownerKey != nil, session.isComposer(composer) { session.cancel() }
        composer.showsDictation = owns || dictationDestination != nil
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
        guard let destination = dictationDestination, !composer.dictation.isDisabled else { return }
        session.start(owner: owner, composer: composer, environmentId: destination.environmentId, grantFirstUse: destination.firstUse)
    }

    func setUpDictation() {
        let session = DictationSession.shared
        session.environments = { [weak self] in self?.environments }
        if let open = openVoiceSettings { session.openVoiceSettings = open }
        composer.dictation.onStart = { [weak self] in self?.toggleDictation() }
        composer.dictation.onStop = { DictationSession.shared.stop() }
        composer.dictationPill.onAction = { DictationSession.shared.errorAction() }
        composer.dictationPill.onDismiss = { DictationSession.shared.cancel() }
        dictationObserver = session.observe { [weak self] in self?.syncDictation() }
    }

    func registerDictationShortcuts(_ shortcuts: Shortcuts) {
        let session = DictationSession.shared
        // `composer.dictation` (shared/keybindings.ts:79): start or finish.
        shortcuts.on("composer.dictation") { [weak self] call in
            guard let self, self.isComposerActive else { return false }
            if !call.isRepeat { self.toggleDictation() }
            return true
        }
        // Escape discards a recording, or dismisses its error, before Escape stops a turn.
        shortcuts.onKey { [weak self] event in
            guard let self, event.type == .keyDown, event.keyCode == 53, self.isComposerActive,
                  let owner = self.dictationOwnerKey, session.ownerKey == owner, session.phase != .idle else { return false }
            session.cancel()
            return true
        }
    }
}

extension DictationSession {
    func isComposer(_ view: ComposerView) -> Bool { composer === view }
}
