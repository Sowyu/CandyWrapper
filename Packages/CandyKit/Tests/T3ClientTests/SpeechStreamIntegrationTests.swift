import AVFoundation
import Foundation
import Testing
import T3Protocol
@testable import T3Client
@testable import T3Transport

/// One spoken sentence over the 6316 sandbox's real `/ws/voice` (127.0.0.1:47392), from a `say` file, never the
/// microphone. Needs a streaming model selected in the sandbox. Opt-in: scripts/test-integration.
@Suite(.serialized, .integration)
@MainActor
struct SpeechStreamIntegrationTests {
    static let baseURL = URL(string: ProcessInfo.processInfo.environment["CW_TUNNEL_SANDBOX_URL"] ?? "http://127.0.0.1:47392")!
    static let tokenFile = ProcessInfo.processInfo.environment["CW_TUNNEL_SANDBOX_TOKEN"].map { URL(filePath: $0) }
        ?? URL(filePath: NSHomeDirectory()).appending(path: "CandyWrapper-research/sandbox-6316/session.token")

    /// `say` into a temporary file, read back as 16 kHz mono Float32.
    static func spoken(_ text: String) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cw-say-\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-o", url.path, text]
        try say.run()
        say.waitUntilExit()
        let file = try AVAudioFile(forReading: url)
        let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: input)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let converter = AVAudioConverter(from: file.processingFormat, to: format)!
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(file.length) * 16_000 / file.processingFormat.sampleRate) + 64)!
        var given = false
        _ = converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return input
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSentenceStreamsToText() async throws {
        let token = try #require(try? String(contentsOf: Self.tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                                 "start the 6316 sandbox server first")
        var http = EnvironmentHTTP(baseURL: Self.baseURL)
        http.timeout = 10
        let status = Speech.Status(try await http.send("GET", Speech.statusPath, body: nil, contentType: nil, token: token))
        try #require(status.state == "ready" && status.streams(enabled: true), "select a streaming model in the sandbox")

        let url = try await http.speechStreamURL(token: token)
        var partial = ""
        // `DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS` (contracts speech.ts:372-379); the server refuses a start without them.
        let options: JSONValue = .object(["speechLanguage": .string("auto"), "speechTranslateToEnglish": .bool(false),
                                          "speechCustomWords": .array([]), "speechRemoveFillerWords": .bool(true),
                                          "speechSilenceFiltering": .bool(true)])
        let stream = SpeechStream(socket: URLSessionSpeechSocket(url: url), options: options,
                                  pcm16: status.supportsStreamPcm16, partialText: true,
                                  onText: { partial = $0 + $1 })
        let samples = try Self.spoken("Please rename the sidebar button to archive.")
        for start in stride(from: 0, to: samples.count, by: 1_600) {
            stream.feed(Array(samples[start..<min(samples.count, start + 1_600)]))
            try await Task.sleep(for: .milliseconds(5))
        }
        let text = try await stream.finish()
        #expect(text.lowercased().contains("sidebar"))
        #expect(!partial.isEmpty)
    }
}
