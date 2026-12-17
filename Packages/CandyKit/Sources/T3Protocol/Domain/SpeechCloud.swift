import Foundation

/// Cloud transcription through an environment (contracts speech.ts:7-97, environmentHttp.ts:1022-1090 at 6347). The
/// environment keeps the provider keys; this app only sends one when the person saves it, and never keeps it.
extension Speech {
    public static let cloudProviders = ["openai", "xai", "openrouter", "elevenlabs"]
    /// `CLOUD_SPEECH_LABELS`.
    public static func cloudLabel(_ provider: String) -> String {
        ["openai": "OpenAI", "xai": "Grok Voice Transcribe", "openrouter": "OpenRouter", "elevenlabs": "ElevenLabs"][provider] ?? provider
    }
    /// `CLOUD_SPEECH_PROVIDER_NAMES`.
    public static func cloudCompany(_ provider: String) -> String {
        ["openai": "OpenAI", "xai": "xAI", "openrouter": "OpenRouter", "elevenlabs": "ElevenLabs"][provider] ?? provider
    }
    public static let defaultOpenRouterModel = "openai/whisper-large-v3-turbo"
    /// `cloudSpeechLanguages`: hints every cloud API understands; others are still detected.
    public static let cloudLanguages = "ar bg ca cs da de el en es fa fi fr hi hr hu id it ja ko mk ms nl pl pt ro ru sk sv th tr uk ur vi zh"
        .split(separator: " ").map(String.init)

    /// `{openai, xai, openrouter?, elevenlabs?}` booleans; older servers leave the last two out.
    public static let cloudKeysPath = "api/voice/cloud/keys"
    /// Dictation's key check. `?warm=openrouter` makes the server fetch OpenRouter's catalog while the person records, so
    /// stopping doesn't wait on it (environmentHttp.ts cloudKeys query at 6360); older servers ignore the query.
    public static func cloudKeysPath(warm provider: String) -> String {
        provider == "openrouter" ? cloudKeysPath + "?warm=openrouter" : cloudKeysPath
    }
    /// `{key: string | null}`: null removes it.
    public static func cloudKeyPath(_ provider: String) -> String { "api/voice/cloud/\(provider)/key" }
    public static let openRouterModelsPath = "api/voice/cloud/openrouter/models"
    public static let openRouterSignInPath = "api/voice/cloud/openrouter/sign-in"
    public static let openRouterSignInCodePath = "api/voice/cloud/openrouter/sign-in/code"
    public static let openRouterSignInStatusPath = "api/voice/cloud/openrouter/sign-in/status"
    public static let openRouterCallbackPath = "api/voice/cloud/openrouter/callback"

    /// `POST /api/voice/cloud/:provider/transcribe[?model=]` with the same framed body as `transcribePath`.
    public static func cloudTranscribePath(_ provider: String, model: String?) -> String {
        var path = "api/voice/cloud/\(provider)/transcribe"
        if let model, let q = model.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) {
            path += "?model=" + q
        }
        return path
    }

    /// `CloudSpeechApiKey`: 1 to 4096 printable ASCII characters after trimming, and not a URL.
    public static func isApiKey(_ text: String) -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 4096, key.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else { return false }
        return key.range(of: #"^[a-z][a-z\d+.-]*://"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// `cloudSpeechDisclosure` (shared/speechCopy.ts).
    public static func cloudDisclosure(provider: String, environment: String) -> String {
        provider == "openrouter"
            ? "After you stop, \(environment) sends the recording to OpenRouter. OpenRouter chooses who runs your model. T3 requests zero data retention; your OpenRouter account may allow safety retention."
            : "After you stop, \(environment) sends your recording and vocabulary hints, including project names, to \(cloudCompany(provider))."
    }

    /// `CloudSpeechError.message` for its `reason` (contracts speech.ts:102-137).
    public static func cloudFailureMessage(provider: String, reason: String?) -> String {
        let name = cloudCompany(provider)
        return switch reason {
        case "missing-key": "Add your \(name) API key in Settings → Voice."
        case "key-changed": "The \(name) key changed before your recording was sent. Try again."
        case "unreadable-key": "Couldn’t read the \(name) API key. Unlock the vault on the selected environment or update the key in Settings → Voice. No audio was sent to \(name)."
        case "rejected-key": "\(name) rejected this API key. Check its permissions and billing in Settings → Voice."
        case "rate-limit": "\(name) reached a usage limit. Check the account's quota or try again later."
        case "model-unavailable": "The chosen model isn’t available on \(name). Choose another model in Settings → Voice."
        default: "\(name) couldn’t transcribe this recording. Try again later."
        }
    }

    /// Whether the environment holds a key for `provider`; nil when the server's reply doesn't say (an older server
    /// without OpenRouter or ElevenLabs).
    public static func hasCloudKey(_ keys: JSONValue?, provider: String) -> Bool? { keys?[provider]?.boolValue }

    /// The OpenRouter sign-in comes back to the environment when OpenRouter can reach it: https, or `localhost`
    /// (client-runtime environment.ts:148-165). Otherwise OpenRouter shows a code to paste.
    public static func openRouterCallback(base: URL) -> String? {
        guard let url = URL(string: openRouterCallbackPath, relativeTo: base)?.absoluteURL else { return nil }
        return url.scheme == "https" || url.host == "localhost" ? url.absoluteString : nil
    }
}
