import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// Read aloud through an environment at 6347: the wire shapes, the controller's pause and resume, and the environment
/// speaker against a stand-in environment whose audio is a generated tone played muted.
@MainActor
struct ReadAloudPlaybackTests {
    @Test func catalogTimingsAndWordIndex() {
        let catalog = ReadAloudSynthesis.Catalog(.object([
            "defaultModel": .string("grok"), "apiKeyProvider": .string("xai"), "supportsModelSelection": .bool(true),
            "supportsVoiceSelection": .bool(true), "speedAppliedByProvider": .bool(false),
            "models": .array([.object(["id": .string("grok"), "name": .string("Grok"), "voices": .array([.string("eve")]),
                                       "voiceNames": .object(["eve": .string("Eve")]), "speedAppliedByProvider": .bool(true)])]),
        ]))
        #expect(catalog.models.first?.voiceNames["eve"] == "Eve" && catalog.speedApplied("grok") && !catalog.speedApplied("other"))
        let words = ReadAloudSynthesis.estimate("Hi there. Bye", duration: 3)
        #expect(words.map(\.start) == [0, 3, 10] && words.last?.endSeconds == 3)
        // The pause after "there." makes that word longer than its letters alone.
        #expect(words[1].endSeconds - words[1].startSeconds > words[0].endSeconds - words[0].startSeconds)
        #expect(ReadAloudSynthesis.wordIndex(words, at: 0) == 0)
        #expect(ReadAloudSynthesis.wordIndex([ReadAloudSynthesis.Word(start: 0, end: 1, startSeconds: 1, endSeconds: 2)], at: 0.5) == -1)
        #expect(ReadAloudSynthesis.wordIndex(words, at: words[2].startSeconds - 0.05) == 2)
        // Offsets a server got wrong are dropped, never converted.
        let bad: [(Double, Double)] = [(-1, 2), (5, 2), (0, 1e300), (1e300, 1e301)]
        let wrong = bad.map { JSONValue.object(["start": .number($0.0), "end": .number($0.1), "startSeconds": .number(0), "endSeconds": .number(1)]) }
        #expect(ReadAloudSynthesis.timings(.object(["words": .array(wrong)])).words.isEmpty)
        let t = ReadAloudSynthesis.timings(.object(["words": .array([]), "done": .bool(true), "durationSeconds": .number(2)]))
        #expect(t.words.isEmpty && t.done && t.duration == 2)
        #expect(ReadAloudSynthesis.failureMessage(provider: "xai", reason: "missing-key") == "Add your Grok TTS API key in Settings → Voice.")
    }

    @Test func pauseResumeAndTheButtonsAction() {
        let (controller, _, speaker) = ReadAloudTests.controller(ReadAloudTests.system)
        controller.toggle(id: "m", markdown: "Hello")
        #expect(controller.action(for: "m") == .cancel && controller.action(for: "other") == .read)
        speaker()?.events.first?(.playing)
        #expect(controller.status == .playing && controller.action(for: "m") == .stop)
        controller.pause()
        #expect(controller.status == .paused && speaker()?.pauses == 1 && controller.action(for: "m") == .resume)
        controller.toggle(id: "m", markdown: "Hello")
        #expect(controller.status == .playing && speaker()?.resumes == 1)
        speaker()?.events.first?(.failed("No key"))
        #expect(controller.status == .idle && controller.failure?.message == "No key")
    }

    @Test func remoteSettingsSpeakOnlyWithAnEnvironment() {
        #expect(!ReadAloudSettings(decoding: .object(["provider": .string("xai")])).speaks)
        let s = ReadAloudSettings(decoding: .object(["provider": .string("local"), "environmentId": .string("e")]))
        #expect(s.speaks && s.remote)
    }

    @Test func environmentSpeakerAgainstAStandIn() async throws {
        let tone = try DictationTests.tone()
        var calls: [(path: String, body: JSONValue?)] = []
        let access = ReadAloudEnvironmentAccess(
            request: { env, _, path, body, _ in
                #expect(env == "e")
                calls.append((path, body))
                switch path {
                case ReadAloudSynthesis.modelsPath("xai"): return .object(["defaultModel": .string("grok"), "models": .array([])])
                case ReadAloudSynthesis.streamPath("xai"): return .object(["token": .string("t/1")])
                default:
                    return .object(["words": .array([.object(["start": .number(0), "end": .number(5), "startSeconds": .number(0),
                                                              "endSeconds": .number(0.2)])]), "done": .bool(true)])
                }
            },
            url: { _, path in
                #expect(path == ReadAloudSynthesis.audioPath + "?token=t%2F1")
                return tone
            })
        let speaker = EnvironmentReadAloudSpeaker(access: access)
        speaker.muted = true
        speaker.reportsWords = true
        var events: [String] = []
        var settings = ReadAloudSettings()
        settings.provider = "xai"
        settings.environmentId = "e"
        speaker.speak("Hello world.", settings: settings) { e in
            switch e {
            case .playing: events.append("playing")
            case .word(let r): events.append("word \(r.map { "\($0.location)" } ?? "-")")
            case .ended: events.append("ended")
            case .failed(let m): events.append("failed \(m)")
            }
        }
        for _ in 0..<300 where !events.contains("ended") && !events.contains(where: { $0.hasPrefix("failed") }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(events.first == "playing" && events.contains("word 0") && events.last == "ended")
        #expect(calls.map(\.path).prefix(3) == [ReadAloudSynthesis.modelsPath("xai"), ReadAloudSynthesis.streamPath("xai"), ReadAloudSynthesis.timingsPath])
        #expect(calls[1].body?["model"] == .string("grok") && calls[1].body?["text"] == .string("Hello world."))
    }
}
