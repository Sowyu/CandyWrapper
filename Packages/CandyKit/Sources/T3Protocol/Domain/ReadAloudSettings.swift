import Foundation

/// The client setting `readAloud` (6347 packages/contracts/src/readAloud.ts:24-62).
public struct ReadAloudSettings: Equatable, Sendable {
    public static let providers = ["off", "system", "local", "xai", "openrouter", "elevenlabs"]
    /// `READ_ALOUD_SPEEDS`.
    public static let speeds: [Double] = [0.75, 1, 1.25, 1.5]

    public var provider = "off"
    public var environmentId: String?
    public var model = ""
    public var voice = ""
    public var speed: Double = 1
    public var language = "auto"
    public var skipCodeBlocks = true
    public var backgroundPlayback = true

    public init() {}

    /// Invalid fields fall back one by one; `openai` and `chatgpt` decode as off, as T3's schema does.
    public init(decoding json: JSONValue?) {
        if let p = json?["provider"]?.stringValue { provider = Self.providers.contains(p) ? p : "off" }
        environmentId = json?["environmentId"]?.stringValue
        if let m = json?["model"]?.stringValue, m.count <= 160 { model = m }
        if let v = json?["voice"]?.stringValue, v.count <= 160 { voice = v }
        if let s = json?["speed"]?.doubleValue, (0.7...1.5).contains(s) { speed = s }
        if let l = json?["language"]?.stringValue, (2...16).contains(l.count) { language = l }
        if let b = json?["skipCodeBlocks"]?.boolValue { skipCodeBlocks = b }
        if let b = json?["backgroundPlayback"]?.boolValue { backgroundPlayback = b }
    }

    /// Read aloud is on: the system voices, or an environment's local model or hosted provider.
    public var speaks: Bool { provider == "system" || (remote && environmentId != nil) }
    /// An environment makes the speech (`remote`, ReadAloudSettingsSection.tsx at 6347).
    public var remote: Bool { provider != "off" && provider != "system" }

    public var encoded: JSONValue {
        var o: [String: JSONValue] = [:]
        o["provider"] = .string(provider)
        o["environmentId"] = environmentId.map { .string($0) } ?? .null
        o["model"] = .string(model)
        o["voice"] = .string(voice)
        o["speed"] = .number(speed)
        o["language"] = .string(language)
        o["skipCodeBlocks"] = .bool(skipCodeBlocks)
        o["backgroundPlayback"] = .bool(backgroundPlayback)
        return .object(o)
    }
}
