# Dictation at 6316: what runs where

Traced 2026-12-17 against `~/CandyWrapper-research/t3code` at the 6316 tag, for the dictation-6316 port.

## Server (the environment)

The environment owns everything about speech models and recognition. Routes are in `packages/contracts/src/environmentHttp.ts:1081-1192`, handlers in `apps/server/src/speech/http.ts`.

- `GET /api/voice/status` says whether the environment can transcribe, which model is selected, its languages and whether it is downloaded (`state: "missing-model" | "ready" | "transcribing"`).
- `GET /api/voice/models` lists the catalog. `POST /api/voice/models/download`, `select`, `cancel`, `remove` and `link` manage it. Downloads go into the server's home.
- `POST /api/voice/transcribe` takes the framed body (four-byte little-endian JSON length, the `SpeechTranscriptionOptions` JSON, then 16 kHz mono Float32 or, with the length's top bit set, PCM16) and returns `{text}` (`shared/src/speech.ts:279-314`).
- `POST /api/voice/post-process` cleans a transcript with the text generation model, given the transcript and the draft around the caret. It never sees audio.
- `/ws/voice` streams the same samples for live partial text, and `/api/voice/cloud/*` forwards audio to OpenAI, xAI, OpenRouter or ElevenLabs with keys the environment stores. CandyWrapper doesn't use either yet.
- Server settings: `speechModelId`, `speechAcceleration`, `speechModelUnloadTimeout`, `speechProjectCustomWords`, `speechPostProcessingModelSelection`, `cloudSpeechCredentials`.

## Client

- The destination choice, the cleanup grant and the Raw audio choice are device-local (`apps/web/src/speech/voiceConsent.ts`). Before any choice, the environment on the same machine is used and the first press grants it (`useVoiceTranscriptionDestination`).
- The recognition preferences are client settings (`speechLanguage`, `speechTranslateToEnglish`, `speechCustomWords`, `speechSilenceFiltering`, `speechRemoveFillerWords`, `speechPostProcessingPrompt`, `speechCorrectionWord`, `voiceShortcutMode`, `voiceMicrophones`) and travel with every recording.
- The client records the microphone, resamples to 16 kHz mono, uploads after Stop (or streams), and inserts the text where the caret was when recording started (`resolveTranscriptCommit`, client-runtime voice-input/controller.ts:190-290).
- The composer shows a mic beside send, a level meter above the composer while recording, and errors in a pill with Retry, Record again or Settings. `mod+shift+d` (`composer.dictation`) starts or finishes; Escape discards.

## In CandyWrapper

- `T3Protocol/Domain/Speech.swift` holds the wire types, the framing, the options and the insertion rule.
- `Features/Composer/DictationAudio.swift` records through AVAudioEngine only between the press and Stop. `FileDictationSource` stands in for the microphone in tests and, in Debug builds, when `CW_DICTATION_AUDIO_FILE` names a sound file.
- `App/Sources/Dictation.swift` runs one recording for the app and talks to the environment.
- `Features/Settings/VoiceSettingsView.swift` is the page.
