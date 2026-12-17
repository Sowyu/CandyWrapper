import Foundation
import Testing
@testable import T3Protocol

/// Cloud transcription's wire shapes at 6347 (contracts speech.ts, settings.ts:415-431, environmentHttp.ts:1022-1090).
struct SpeechCloudTests {
    private func choice(_ destination: [String: JSONValue]) -> Speech.AudioChoice {
        Speech.AudioChoice(ClientSettings(decoding: .object(["voiceAudioGrant": .object(["id": .string("g"), "destination": .object(destination)])])))
    }

    @Test func cloudGrantParsesAndRoundTrips() {
        #expect(choice(["kind": .string("cloud"), "environmentId": .string("e"), "provider": .string("xai")])
            == .cloud(environmentId: "e", provider: "xai", model: nil))
        // OpenRouter has no default model on the wire, and unknown providers are left alone.
        #expect(choice(["kind": .string("cloud"), "environmentId": .string("e"), "provider": .string("openrouter")]) == .unsupported)
        #expect(choice(["kind": .string("cloud"), "environmentId": .string("e"), "provider": .string("acme")]) == .unsupported)
        let routed = Speech.AudioChoice.cloud(environmentId: "e", provider: "openrouter", model: nil)
        #expect(Speech.AudioChoice(ClientSettings(decoding: .object(routed.patch)))
            == .cloud(environmentId: "e", provider: "openrouter", model: Speech.defaultOpenRouterModel))
        #expect(Speech.destination(routed, primaryId: "p", primaryTranscribesHere: true) == ("e", false))
    }

    /// Apple Speech's grant stays on this device (voiceConsent.ts:21-25) and transcribes on no environment.
    @Test func deviceGrantRoundTrips() {
        #expect(choice(["kind": .string("device")]) == .device)
        #expect(Speech.AudioChoice(ClientSettings(decoding: .object(Speech.AudioChoice.device.patch))) == .device)
        #expect(Speech.destination(.device, primaryId: "p", primaryTranscribesHere: true) == (nil, false))
        #expect(Speech.AudioChoice.device.environmentId == nil)
    }

    @Test func keysAndPaths() {
        #expect(Speech.isApiKey("  sk-abc_123  "))
        #expect(!Speech.isApiKey(""))
        #expect(!Speech.isApiKey("sk abc"))
        #expect(!Speech.isApiKey("https://example.com/key"))
        #expect(!Speech.isApiKey(String(repeating: "a", count: 4097)))
        #expect(Speech.cloudTranscribePath("openai", model: nil) == "api/voice/cloud/openai/transcribe")
        #expect(Speech.cloudTranscribePath("openrouter", model: "openai/whisper-large-v3-turbo")
            == "api/voice/cloud/openrouter/transcribe?model=openai%2Fwhisper-large-v3-turbo")
        // Only OpenRouter has a catalog to warm (environment.test.ts requireCloudSpeechKey at 6360).
        #expect(Speech.cloudKeysPath(warm: "openai") == "api/voice/cloud/keys")
        #expect(Speech.cloudKeysPath(warm: "openrouter") == "api/voice/cloud/keys?warm=openrouter")
        #expect(Speech.openRouterCallback(base: URL(string: "http://192.168.1.2:3773/")!) == nil)
        #expect(Speech.openRouterCallback(base: URL(string: "http://localhost:3773/")!) == "http://localhost:3773/api/voice/cloud/openrouter/callback")
        #expect(Speech.openRouterCallback(base: URL(string: "https://t3.example.com/")!) == "https://t3.example.com/api/voice/cloud/openrouter/callback")
        #expect(Speech.hasCloudKey(.object(["openai": .bool(true)]), provider: "elevenlabs") == nil)
        #expect(Speech.cloudFailureMessage(provider: "xai", reason: "missing-key") == "Add your xAI API key in Settings → Voice.")
    }
}
