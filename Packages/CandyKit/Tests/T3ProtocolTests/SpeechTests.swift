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

    /// `resolveSpeechVocabulary` (shared/speech.test.ts): project words first, each spelling once, hints apart.
    @Test func projectWordsTravelWithEveryRecording() {
        func word(_ term: String, _ aliases: String...) -> JSONValue { .object(["term": .string(term), "aliases": .array(aliases.map { .string($0) })]) }
        var client = ClientSettings.defaults
        client.apply(["speechCustomWords": .array([word("candy wrapper", "candy rapper"), word("Nitro", "night row", "T three")]), "speechCorrectionWord": .string("sorry")])
        let project: JSONValue = .array([word("CandyWrapper", "candy wrapper"), word("T3", "t three")])
        let options = Speech.options(client, projectWords: project, projectName: "  my   app ")
        #expect(options["speechCustomWords"] == .array([word("CandyWrapper", "candy wrapper"), word("T3", "t three"), word("Nitro", "night row")]))
        // No cue without the cleanup, which is off.
        #expect(options["speechHints"] == .array([.string("my app")]) && options["speechCorrectionWord"] == nil)
        // A name the dictionary already spells is no hint.
        #expect(Speech.options(client, projectWords: project, projectName: "candywrapper")["speechHints"] == nil)
        client.apply(["voiceCleanupGrant": .string("env")])
        let cued = Speech.options(client, projectName: "app")
        #expect(cued["speechHints"] == .array([.string("sorry"), .string("app")]) && cued["speechCorrectionWord"] == .string("sorry"))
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

    /// controller.test.ts:224-275, case for case.
    @Test func transcriptSpacingFollowsTheLanguage() {
        let atEnd: [(String, String, String)] = [
            ("Hello", "world", "Hello world"), ("আগে", "কোড দেখো", "আগে কোড দেখো"), ("पहले", "कोड देखो", "पहले कोड देखो"),
            ("मैं ठीक हूँ।", "आप कैसे हैं", "मैं ठीक हूँ। आप कैसे हैं"), ("مرحبا", "كيف حالك", "مرحبا كيف حالك"),
            ("كيف حالك؟", "أنا بخير", "كيف حالك؟ أنا بخير"), ("你好", "世界", "你好世界"),
        ]
        for (text, spoken, expected) in atEnd {
            let caret = (text as NSString).length
            #expect(Speech.commit(text: text, selection: NSRange(location: caret, length: 0), transcript: spoken)?.text == expected)
        }
        let cases: [(String, Int, String, String, String)] = [
            ("코드를", 3, "검토해 주세요", "ko_KR", "코드를 검토해 주세요"),
            ("Änderungen", 0, "Weitere", "de_DE", "Weitere Änderungen"),
            ("কোডটা", 0, "আগে", "auto", "আগে কোডটা"),
            ("कोड देखो", 0, "पहले", "auto", "पहले कोड देखो"),
            ("श्लोक॥", 6, "अगला", "hi-IN", "श्लोक॥ अगला"),
            ("كيف حالك", 0, "مرحبا", "auto", "مرحبا كيف حالك"),
            ("ٹھیک ہے۔", 8, "آپ کیسے ہیں", "ur-PK", "ٹھیک ہے۔ آپ کیسے ہیں"),
            ("ٹھیک ۔", 5, "تھا", "auto", "ٹھیک تھا۔"),
            ("ٹھیک ہے", 7, "۔", "auto", "ٹھیک ہے۔"),
            ("He said “hi”", 12, "then", "en-US", "He said “hi” then"),
            ("He said “hi”", 12, ".", "en-US", "He said “hi”."),
            ("Han sa: ”", 9, "hej", "sv-SE", "Han sa: ”hej"),
            ("Wait…", 5, "then", "auto", "Wait… then"),
            ("“hi”", 0, "then", "auto", "then “hi”"),
            ("«bonjour»", 9, "puis", "fr-FR", "«bonjour» puis"),
            ("«bonjour»", 0, "puis", "auto", "puis «bonjour»"),
            ("Il dit «", 8, "bonjour", "fr-FR", "Il dit « bonjour"),
            ("Han sagde »", 11, "hej", "da-DK", "Han sagde »hej"),
            ("„Hallo “", 7, "Welt", "de-DE", "„Hallo Welt“"),
            ("修正キャッシュ", 7, "テストも", "ja-JP", "修正キャッシュテストも"),
        ]
        for (text, caret, spoken, locale, expected) in cases {
            #expect(Speech.commit(text: text, selection: NSRange(location: caret, length: 0), transcript: spoken, locale: locale)?.text == expected, "\(text) + \(spoken) in \(locale)")
        }
    }

    /// The engine rows read `acceleration`, `gpuDevices` and `modelUnloadTimeout` (contracts speech.ts:302-306).
    @Test func statusReadsTheEngineFields() {
        var status = Speech.Status(.object([
            "supported": .bool(true), "acceleration": .string("gpu:0"), "modelUnloadTimeout": .string("min_15"), "modelLoadState": .string("loaded"),
            "gpuDevices": .array([.object(["id": .string("0"), "name": .string("Apple M4")])]),
        ]))
        #expect(status.accelerationLabel == "Apple M4")
        #expect(status.modelUnloadTimeout == "min_15" && status.modelLoadState == "loaded")
        status.acceleration = "gpu:9"
        #expect(status.accelerationLabel == "Selected GPU")
        #expect(Speech.Status(.object(["supported": .bool(true)])).accelerationLabel == "Auto")
        #expect(Speech.sizeLabel(50_466_000) == "48 MB")
        #expect(Speech.unloadTimeouts.map(\.value) == ["never", "immediately", "min_2", "min_5", "min_10", "min_15", "hour_1"])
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
        #expect(Speech.AudioChoice(client) == .device)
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

    /// Raw audio's attachment is `encodeSpeechWav`: a 44-byte header, then clamped little-endian PCM16.
    @Test func wavHasT3sHeaderAndPcm16() {
        let wav = Speech.wav(samples: [0, 1, -1, 2])
        #expect(wav.count == 44 + 8)
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
        let u32 = { (at: Int) in wav[at..<at + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian }
        #expect(u32(4) == UInt32(wav.count - 8))
        #expect(u32(24) == 16_000 && u32(28) == 32_000 && u32(40) == 8)
        let pcm = wav[44...].withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(pcm == [0, 32767, -32768, 32767])
        #expect(Speech.recordingName(at: Date(timeIntervalSince1970: 1_765_000_000.123)) == "recording-1765000000123.wav")
    }

    /// Cleanup sees 1,024 units either side of the caret (`cleanupContext`), and a recording stops at the body limit.
    @Test func cleanupContextAndRecordingLimit() {
        let text = String(repeating: "a", count: 2_000) + "|" + String(repeating: "b", count: 2_000)
        let context = Speech.cleanupContext(text: text, selection: NSRange(location: 2_000, length: 1))
        #expect(context.text.count == 1_024 + 1 + 1_024)
        #expect(context.selection == NSRange(location: 1_024, length: 1))
        #expect(Speech.cleanupContext(text: "hi", selection: NSRange(location: 9, length: 0)).selection == NSRange(location: 2, length: 0))
        #expect(4 + 300_000 + Speech.maxRecordingSamples * 4 <= 1 << 30)
    }

    @Test func modelDecodesAudioInput() throws {
        let json = #"{"slug":"m","name":"M","isCustom":false,"capabilities":null,"supportsAudioInput":true}"#
        #expect(try JSONDecoder().decode(ServerProviderModel.self, from: Data(json.utf8)).supportsAudioInput)
        let plain = #"{"slug":"m","name":"M","isCustom":false,"capabilities":null}"#
        #expect(try !JSONDecoder().decode(ServerProviderModel.self, from: Data(plain.utf8)).supportsAudioInput)
    }

    /// microphoneOrder.ts: one System default, new devices below it, the first connected entry records.
    @Test func microphoneOrderFollowsT3() {
        typealias M = SpeechMicrophones
        var client = ClientSettings.defaults
        #expect(M.order(client) == [.systemDefault])
        _ = client.apply(["voiceMicrophone": .string("old")])
        #expect(M.order(client) == [.device(id: "old", label: ""), .systemDefault])

        let usb = M.Device(id: "usb", label: "USB Mic"), built = M.Device(id: "built", label: "MacBook Microphone")
        var order = M.remember([.systemDefault], devices: [usb, built])
        #expect(order == [.systemDefault, .device(id: "usb", label: "USB Mic"), .device(id: "built", label: "MacBook Microphone")])
        #expect(M.preferred(order, devices: [usb]) == .systemDefault)
        order = M.move(order, key: "device:usb", steps: -1)
        #expect(order.first == .device(id: "usb", label: "USB Mic"))
        #expect(M.preferred(order, devices: [usb]).key == "device:usb")
        #expect(M.preferred(order, devices: [built]) == .systemDefault)
        #expect(M.forget(order, key: "default") == order)
        #expect(M.forget(order, key: "device:usb").count == 2)

        let saved = ClientSettings(decoding: .object(M.patch([.device(id: "usb", label: "USB Mic"), .device(id: "usb", label: "USB Mic")])))
        #expect(M.order(saved) == [.device(id: "usb", label: "USB Mic"), .systemDefault])
    }
}
