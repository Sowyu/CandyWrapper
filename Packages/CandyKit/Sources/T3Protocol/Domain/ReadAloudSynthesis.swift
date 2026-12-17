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
            /// `install` for a model the environment runs (state, size, downloaded, linkedFrom), as sent.
            public var install: JSONValue?
            public var description = ""
            public var languages: [String] = []
            public var recommended = false
            public var speedAppliedByProvider: Bool?
        }
        public var defaultModel = ""
        public var apiKeyProvider: String?
        public var supportsModelSelection = false
        public var supportsVoiceSelection = false
        public var speedAppliedByProvider = false
        public var error: String?
        public var models: [Model] = []
        /// `wordTimingModel`: the environment can time estimated words once this downloads (`WORD_TIMING_MODEL_ID`).
        public var wordTimingModel: JSONValue?
        public static let wordTimingModelId = "word-timing"

        public init() {}
        public init(_ json: JSONValue) {
            defaultModel = json["defaultModel"]?.stringValue ?? ""
            apiKeyProvider = json["apiKeyProvider"]?.stringValue
            supportsModelSelection = json["supportsModelSelection"]?.boolValue ?? false
            supportsVoiceSelection = json["supportsVoiceSelection"]?.boolValue ?? false
            speedAppliedByProvider = json["speedAppliedByProvider"]?.boolValue ?? false
            error = json["error"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            wordTimingModel = json["wordTimingModel"]?["state"]?.stringValue == nil ? nil : json["wordTimingModel"]
            models = (json["models"]?.arrayValue ?? []).compactMap { m in
                guard let id = m["id"]?.stringValue else { return nil }
                var model = Model()
                model.id = id
                model.name = m["name"]?.stringValue ?? id
                model.voices = (m["voices"]?.arrayValue ?? []).compactMap(\.stringValue)
                if case .object(let names)? = m["voiceNames"] { model.voiceNames = names.compactMapValues(\.stringValue) }
                if let install = m["install"]?["state"]?.stringValue { model.installed = install == "installed"; model.install = m["install"] }
                model.description = m["description"]?.stringValue ?? ""
                model.languages = (m["languages"]?.arrayValue ?? []).prefix(200).compactMap(\.stringValue)
                model.recommended = m["recommended"]?.boolValue ?? false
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

    /// `SpeechSynthesisLevel` (6360 contracts readAloud.ts:100-104): how loud the audio is around `seconds`, 0 to 1.
    public struct Level: Equatable, Sendable {
        public var seconds: Double
        public var level: Double
        public init(seconds: Double, level: Double) { self.seconds = seconds; self.level = level }
    }

    /// The `levels` a timings reply carries when asked with `levelsAfter`. Untrusted: finite values only, clamped.
    public static func levels(_ json: JSONValue?) -> [Level] {
        (json?["levels"]?.arrayValue ?? []).prefix(100_000).compactMap { l in
            guard let s = l["seconds"]?.doubleValue, let v = l["level"]?.doubleValue, s.isFinite, v.isFinite else { return nil }
            return Level(seconds: s, level: min(1, max(0, v)))
        }
    }

    /// `READ_ALOUD_LEVEL_INTERVAL_MS` (shared readAloud.ts:808): the meter samples every 50 ms.
    public static let levelInterval = 0.05

    /// `smoothReadAloudLevel`: quick to rise (75 ms), slower to fall (200 ms).
    public static func smoothLevel(_ previous: Double, _ target: Double) -> Double {
        let k = target > previous ? exp(-levelInterval / 0.075) : exp(-levelInterval / 0.2)
        return target + (previous - target) * k
    }

    /// `levelAt` (client-runtime readAloud.ts:124-140): the nearest level, or 0 past the ones that have arrived.
    public static func level(_ levels: [Level], at seconds: Double) -> Double {
        var low = 0, high = levels.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            if levels[mid].seconds <= seconds { low = mid + 1 } else { high = mid - 1 }
        }
        let before = high >= 0 ? levels[high] : nil
        guard low < levels.count else {
            let spacing = high >= 1 ? levels[high].seconds - levels[high - 1].seconds : 0
            return before.map { seconds - $0.seconds <= spacing ? $0.level : 0 } ?? 0
        }
        let after = levels[low]
        guard let before else { return after.level }
        return after.seconds - seconds < seconds - before.seconds ? after.level : before.level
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
