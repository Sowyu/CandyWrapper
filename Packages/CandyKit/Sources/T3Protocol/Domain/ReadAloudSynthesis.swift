import Foundation

/// Speech an environment makes for read aloud (6347 packages/contracts/src/readAloud.ts, environmentHttp.ts:944-1020,
/// client-runtime/src/readAloud.ts). The environment streams MP3 at a token URL and reports word timings beside it.
public enum ReadAloudSynthesis {
    /// `READ_ALOUD_LABELS`.
    public static func label(_ provider: String) -> String {
        ["off": "Off", "system": "System voices", "local": "Local model", "xai": "Grok TTS", "openrouter": "OpenRouter",
         "elevenlabs": "ElevenLabs"][provider] ?? provider
    }
    /// `CloudSpeechSynthesisProvider`.
    public static let cloudProviders = ["xai", "openrouter", "elevenlabs"]
    public static let maxText = 32_000

    public static func modelsPath(_ provider: String) -> String { "api/voice/synthesis/\(provider)/models" }
    public static func streamPath(_ provider: String) -> String { "api/voice/synthesis/\(provider)/stream" }
    public static let timingsPath = "api/voice/synthesis/timings"
    public static let preparePath = "api/voice/synthesis/local/prepare"
    public static let audioPath = "api/voice/synthesis/audio"

    /// `SpeechSynthesisCatalog`.
    public struct Catalog: Equatable, Sendable {
        public struct Model: Equatable, Sendable {
            public var id = "", name = ""
            public var voices: [String] = []
            public var voiceNames: [String: String] = [:]
            public var installed: Bool?
            public var speedAppliedByProvider: Bool?
        }
        public var defaultModel = ""
        public var apiKeyProvider: String?
        public var supportsModelSelection = false
        public var supportsVoiceSelection = false
        public var speedAppliedByProvider = false
        public var error: String?
        public var models: [Model] = []

        public init() {}
        public init(_ json: JSONValue) {
            defaultModel = json["defaultModel"]?.stringValue ?? ""
            apiKeyProvider = json["apiKeyProvider"]?.stringValue
            supportsModelSelection = json["supportsModelSelection"]?.boolValue ?? false
            supportsVoiceSelection = json["supportsVoiceSelection"]?.boolValue ?? false
            speedAppliedByProvider = json["speedAppliedByProvider"]?.boolValue ?? false
            error = json["error"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            models = (json["models"]?.arrayValue ?? []).compactMap { m in
                guard let id = m["id"]?.stringValue else { return nil }
                var model = Model()
                model.id = id
                model.name = m["name"]?.stringValue ?? id
                model.voices = (m["voices"]?.arrayValue ?? []).compactMap(\.stringValue)
                if case .object(let names)? = m["voiceNames"] { model.voiceNames = names.compactMapValues(\.stringValue) }
                if let install = m["install"]?["state"]?.stringValue { model.installed = install == "installed" }
                model.speedAppliedByProvider = m["speedAppliedByProvider"]?.boolValue
                return model
            }
        }

        /// `speechSpeedAppliedByProvider`: audio the provider already sped up plays at 1×.
        public func speedApplied(_ model: String) -> Bool {
            models.first { $0.id == model }?.speedAppliedByProvider ?? speedAppliedByProvider
        }
    }

    /// `SpeechSynthesisRequest`.
    public static func request(text: String, settings: ReadAloudSettings, model: String) -> JSONValue {
        .object(["text": .string(String(text.prefix(maxText))), "model": .string(model), "voice": .string(settings.voice),
                 "speed": .number(settings.speed), "language": .string(settings.language)])
    }

    /// A word as UTF-16 offsets in the spoken text and seconds in its audio (`SpeechSynthesisWord`).
    public struct Word: Equatable, Sendable {
        public var start: Int, end: Int
        public var startSeconds: Double, endSeconds: Double
        public init(start: Int, end: Int, startSeconds: Double, endSeconds: Double) {
            self.start = start; self.end = end; self.startSeconds = startSeconds; self.endSeconds = endSeconds
        }
        init?(_ json: JSONValue) {
            guard let s = json["start"]?.doubleValue, let e = json["end"]?.doubleValue,
                  let a = json["startSeconds"]?.doubleValue, let b = json["endSeconds"]?.doubleValue,
                  // Offsets outside the text, backwards or too large for Int would trap here or in the highlight.
                  s >= 0, e >= s, e <= Double(Int32.max) else { return nil }
            self.init(start: Int(s), end: Int(e), startSeconds: a, endSeconds: b)
        }
    }

    /// `SpeechSynthesisTimings`: words after the ones asked past, whether more come, and the audio's length once known.
    public static func timings(_ json: JSONValue?) -> (words: [Word], done: Bool, duration: Double?) {
        ((json?["words"]?.arrayValue ?? []).compactMap(Word.init), json?["done"]?.boolValue ?? true, json?["durationSeconds"]?.doubleValue)
    }

    /// `estimateWordTimings`: spreads the words over the audio by length, with longer pauses after punctuation.
    public static func estimate(_ text: String, duration: Double) -> [Word] {
        let ns = text as NSString
        let regex = try! NSRegularExpression(pattern: #"\S+"#)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        let weights = matches.map { m -> Double in
            let word = ns.substring(with: m.range)
            let last = word.last.map(String.init) ?? ""
            return Double(m.range.length + 1) + (".!?。！？".contains(last) ? 4 : ",;:，、；：".contains(last) ? 2 : 0)
        }
        let total = max(1, weights.reduce(0, +))
        var elapsed = 0.0
        return zip(matches, weights).map { m, w in
            let start = elapsed / total * duration
            elapsed += w
            return Word(start: m.range.location, end: NSMaxRange(m.range), startSeconds: start, endSeconds: elapsed / total * duration)
        }
    }

    /// `wordIndexAt`: the last word started by `seconds`, -1 before the first. A word counts as started a little early
    /// (`WORD_START_TOLERANCE_SECONDS`), so the highlight never trails the voice.
    public static let startTolerance = 0.06
    public static func wordIndex(_ words: [Word], at seconds: Double) -> Int {
        var low = 0, high = words.count - 1, found = -1
        while low <= high {
            let mid = (low + high) / 2
            if words[mid].startSeconds <= seconds + startTolerance { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }

    /// `SpeechSynthesisError.message`.
    public static func failureMessage(provider: String, reason: String?) -> String {
        let name = label(provider)
        return switch reason {
        case "missing-key": "Add your \(name) API key in Settings → Voice."
        case "unreadable-key": "Unlock the API key vault on the selected environment. No text was sent to \(name)."
        case "key-changed": "The \(name) API key changed. Start reading again."
        case "rejected-key": "\(name) rejected the API key. Check its permissions and billing."
        case "rate-limit": "\(name) reached a usage limit. Try again later."
        case "model-unavailable": "Choose an available \(name) speech model in Settings → Voice."
        case "missing-model": "Download a local speech model in Settings → Voice."
        default: "\(name) could not generate speech. Try again later."
        }
    }
}
