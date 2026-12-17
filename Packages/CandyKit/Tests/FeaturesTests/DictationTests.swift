import AVFoundation
import AppKit
import Testing
import T3Protocol
import DesignSystem
@testable import Features

/// The composer's dictation: samples come from a generated sound file, never the microphone.
@MainActor
struct DictationTests {
    /// A 0.5 s 440 Hz tone at 44.1 kHz stereo, the kind of input the microphone gives.
    static func tone() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cw-dictation-\(UUID().uuidString).caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(22_050)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            for i in 0..<Int(frames) { buffer.floatChannelData![channel][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / 44_100) }
        }
        try file.write(from: buffer)
        return url
    }

    @Test func fileSourceResamplesTo16kMono() async throws {
        let url = try Self.tone()
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = try FileDictationSource.samples(of: url)
        // 0.5 s at 16 kHz, give or take the converter's edge.
        #expect(abs(samples.count - 8_000) < 200)
        #expect(samples.dictationLevel > 0.5)
        #expect([Float](repeating: 0, count: 100).dictationLevel == 0)

        var got: [Float] = []
        let source = FileDictationSource(url: url, paced: false)
        try await source.start(onSamples: { got += $0 }, onEnd: { _ in })
        #expect(got.count == samples.count)
    }

    @Test func transcriptLandsWhereTheCaretWas() {
        let composer = ComposerView(frame: NSRect(x: 0, y: 0, width: 600, height: 160))
        composer.text = "hello world"
        composer.expandedCaret = 5
        let mark = composer.markInsertionPoint()
        // Typing at the end while recording doesn't move the transcript.
        composer.expandedCaret = 11
        composer.insertAtCaret("!")
        #expect(composer.insertTranscript("big", at: mark))
        #expect(composer.text == "hello big world !")
        let silent = composer.markInsertionPoint()
        #expect(!composer.insertTranscript("   ", at: silent))
    }

    @Test func micShowsBesideSendOnlyWhenOffered() {
        let composer = ComposerView(frame: NSRect(x: 0, y: 0, width: 600, height: 160))
        composer.layoutSubtreeIfNeeded()
        #expect(composer.dictation.isHidden)
        composer.showsDictation = true
        composer.layoutSubtreeIfNeeded()
        #expect(!composer.dictation.isHidden)
        #expect(composer.dictation.frame.maxX <= composer.primary.frame.minX - 8)
        #expect(composer.dictation.frame.width == 28)
    }

    @Test func buttonFollowsThePhase() {
        let button = ComposerDictationButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        var started = 0, stopped = 0
        button.onStart = { started += 1 }
        button.onStop = { stopped += 1 }
        #expect(button.label == "Start voice input")
        button.button.action?()
        button.phase = .recording
        #expect(button.label == "Stop voice input")
        button.button.action?()
        button.phase = .transcribing
        #expect(button.label == "Transcribing…")
        button.button.action?()
        #expect(started == 1 && stopped == 1)
        button.phase = .idle
        button.isDisabled = true
        button.button.action?()
        #expect(started == 1)
    }

    @Test func pillShowsLevelThenError() {
        let pill = ComposerDictationPill(frame: .zero)
        pill.content = .level(live: true)
        #expect(pill.intrinsicContentSize == NSSize(width: 188, height: 32))
        pill.content = .error(label: "No speech heard", message: "No speech was detected.", action: "Record again")
        #expect(pill.intrinsicContentSize.width > 120)

        // The pill fits its label (max-w-fit), so "Voice input unavailable" with Settings shows in full.
        pill.content = .error(label: "Voice input unavailable", message: "Download the model.", action: "Settings")
        pill.frame = NSRect(origin: .zero, size: pill.intrinsicContentSize)
        pill.layoutSubtreeIfNeeded()
        let label = pill.subviews.compactMap { $0 as? LabelView }.first { $0.text == "Voice input unavailable" }
        let needed = ("Voice input unavailable" as NSString).size(withAttributes: [.font: DSFont.ui(14, weight: .medium)]).width
        #expect((label?.frame.width ?? 0) >= needed)
    }

    /// Going from a wide pill to a narrow one leaves spare bar layers; laying those out once trapped on an index.
    @Test func pillShrinksWithoutReadingPastTheLevels() {
        let pill = ComposerDictationPill(frame: NSRect(x: 0, y: 0, width: 320, height: 32))
        pill.content = .level(live: true)
        for _ in 0..<10 { pill.push(level: 0.5) }
        pill.layoutSubtreeIfNeeded()
        pill.frame.size.width = 120
        pill.needsLayout = true
        pill.layoutSubtreeIfNeeded()
        #expect(pill.frame.width == 120)
    }

    @Test func dictionaryAddsTrimmedUniqueWords() {
        let start: JSONValue = .array([.object(["term": .string("CandyWrapper"), "aliases": .array([])])])
        let next = SpeechDictionaryEditor.adding(" Effect, candywrapper ,, T3 ", to: start)
        #expect(next.arrayValue?.compactMap { $0["term"]?.stringValue } == ["CandyWrapper", "Effect", "T3"])
    }
}
