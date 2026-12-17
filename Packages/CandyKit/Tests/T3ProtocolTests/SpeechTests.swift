import Foundation
import Testing
@testable import T3Protocol

/// Dictation's wire rules (6316 shared/speech.ts, client-runtime voice-input/controller.ts).
struct SpeechTests {
    @Test func requestFramesOptionsThenFloat32Samples() throws {
        let options: JSONValue = .object(["speechLanguage": .string("auto")])
        let body = Speech.request(samples: [0.5, -1], options: options)
        let length = body.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
        // The top bit marks PCM16; Float32 leaves it clear (`PCM16_FLAG`).
        #expect(length & 0x8000_0000 == 0)
        let metadata = body.subdata(in: 4..<(4 + Int(length)))
        #expect(try JSONValue(parsing: metadata) == options)
        let audio = body.subdata(in: (4 + Int(length))..<body.count)
        #expect(audio.count == 8)
        let samples = audio.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(samples == [0.5, -1])
    }

    @Test func optionsCarryTheRecognitionSettings() {
        var client = ClientSettings.defaults
        client.apply(["speechLanguage": .string("de"), "speechRemoveFillerWords": .bool(false)])
        let options = Speech.options(client)
        #expect(options["speechLanguage"]?.stringValue == "de")
        #expect(options["speechRemoveFillerWords"]?.boolValue == false)
        #expect(options["speechSilenceFiltering"]?.boolValue == true)
        #expect(options["speechTranslateToEnglish"]?.boolValue == false)
        #expect(options["speechCustomWords"] == .array([]))
    }

    @Test func transcriptGetsSpacesFromTheWordsBesideIt() {
        // After a word: a space before. Before a word: a space after.
        #expect(Speech.commit(text: "hello", selection: NSRange(location: 5, length: 0), transcript: " there ")! == ("hello there", 11))
        #expect(Speech.commit(text: "world", selection: NSRange(location: 0, length: 0), transcript: "hello")! == ("hello world", 6))
        #expect(Speech.commit(text: "hello world", selection: NSRange(location: 6, length: 0), transcript: "big")! == ("hello big world", 10))
        // Already spaced, or at the edges of an empty draft: nothing added.
        #expect(Speech.commit(text: "", selection: NSRange(location: 0, length: 0), transcript: "hi")! == ("hi", 2))
        #expect(Speech.commit(text: "a ", selection: NSRange(location: 2, length: 0), transcript: "b")! == ("a b", 3))
        // A selection is replaced as is.
        #expect(Speech.commit(text: "say foo now", selection: NSRange(location: 4, length: 3), transcript: "bar")! == ("say bar now", 7))
        // Only whitespace is "No speech was detected."
        #expect(Speech.commit(text: "x", selection: NSRange(location: 1, length: 0), transcript: "  ") == nil)
    }

    @Test func effectiveLanguageFollowsTheModel() {
        #expect(Speech.effectiveLanguage(languages: ["en"], detects: false, intent: "auto") == "en")
        #expect(Speech.effectiveLanguage(languages: ["en", "de"], detects: true, intent: "auto") == "auto")
        #expect(Speech.effectiveLanguage(languages: ["en", "de"], detects: true, intent: "de") == "de")
        #expect(Speech.effectiveLanguage(languages: ["fr", "en"], detects: false, intent: "it") == "en")
    }

    @Test func audioChoiceReadsAndWritesTheGrant() {
        var client = ClientSettings.defaults
        #expect(Speech.AudioChoice(client) == .unset)
        client.apply(Speech.AudioChoice.environment("env-1").patch)
        #expect(Speech.AudioChoice(client) == .environment("env-1"))
        #expect(client["voiceAudioGrant"]["id"]?.stringValue?.isEmpty == false)
        client.apply(Speech.AudioChoice.off.patch)
        #expect(Speech.AudioChoice(client) == .off)
        client.apply(["voiceAudioGrant": .object(["id": .string("x"), "destination": .object(["kind": .string("device")])])])
        #expect(Speech.AudioChoice(client) == .unsupported)
    }

    @Test func firstUseFallsBackToTheEnvironmentOnThisMac() {
        #expect(Speech.destination(.unset, primaryId: "local", primaryTranscribesHere: true) == ("local", true))
        #expect(Speech.destination(.unset, primaryId: "remote", primaryTranscribesHere: false) == (nil, false))
        #expect(Speech.destination(.environment("b"), primaryId: "local", primaryTranscribesHere: true) == ("b", false))
        #expect(Speech.destination(.off, primaryId: "local", primaryTranscribesHere: true) == (nil, false))
    }

    @Test func statusAndModelsDecode() {
        let status = Speech.Status(.object(["supported": .bool(true), "state": .string("missing-model"), "modelId": .string("m"),
                                            "model": .string("Model"), "size": .number(1000), "languages": .array([.string("en")])]))
        #expect(status.supported && status.state == "missing-model" && status.languages == ["en"])
        let unsupported = Speech.Status(.object(["supported": .bool(false), "reason": .string("no GPU")]))
        #expect(!unsupported.supported && unsupported.reason == "no GPU")
        let models = Speech.Model.list(.object(["models": .array([.object(["id": .string("a"), "state": .string("installed"), "active": .bool(true)])])]))
        #expect(models.first?.active == true)
        #expect(Speech.downloadPercent(999, 1000) == 99)
        #expect(Speech.downloadPercent(1000, 1000) == 99)
    }
}
