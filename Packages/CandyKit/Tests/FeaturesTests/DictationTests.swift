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

    /// The microphone's tap block runs on Core Audio's thread. Here an engine in offline manual rendering mode drives
    /// the same block from a detached task, so a block that inherited the main actor would trap.
    @Test func tapBlockRunsOffTheMainThread() async throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let engine = AVAudioEngine()
        // Written inside this @MainActor test, the render block would itself trap on Core Audio's thread, which is
        // the bug this test guards against.
        let tone = Self.toneNode()
        engine.attach(tone)
        engine.connect(tone, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        var got = 0
        tone.installTap(onBus: 0, bufferSize: 4096, format: format,
                        block: dictationTap(DictationResampler(from: format)!) { got += $0.count })
        try engine.start()
        let output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
        let rendered = OfflineRender(engine: engine, output: output)
        let offMain = await Task.detached {
            for _ in 0..<24 { _ = try? rendered.engine.renderOffline(4096, to: rendered.output) }
            return pthread_main_np() == 0
        }.value
        #expect(offMain)
        // Each chunk hops to the main actor; give them a moment to land.
        for _ in 0..<50 where got == 0 { try await Task.sleep(for: .milliseconds(20)) }
        tone.removeTap(onBus: 0)
        engine.stop()
        #expect(got > 0)

        // The same block called from a plain thread, as Core Audio's I/O thread calls a live input's tap.
        var direct = 0
        let call = OfflineRender(engine: engine, output: output)
        call.block = dictationTap(DictationResampler(from: format)!) { direct += $0.count }
        output.frameLength = 4096
        let thread = Thread { call.block?(call.output, AVAudioTime(sampleTime: 0, atRate: 48_000)) }
        thread.start()
        for _ in 0..<50 where direct == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(direct > 1_000)
    }

    nonisolated static func toneNode() -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frames, list -> OSStatus in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                let out = buffer.mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(frames) { out[i] = 0.5 * sin(Float(i) * 0.06) }
            }
            return noErr
        }
    }

    /// `shouldFinishDictationOnRelease`: Hold always, Auto after 300 ms, Toggle never; a chord modifier's release counts.
    @Test func holdAndAutoStopOnRelease() {
        let d: UInt16 = 2
        var hold = DictationHold()
        hold.begin(keyCode: d, modifiers: [.command, .shift], at: 10, mode: "auto")
        let otherKey = hold.release(keyCode: 3, at: 11)
        let stillHeld = hold.release(modifiers: [.command, .shift], at: 11)
        #expect(!otherKey && !stillHeld && hold.press != nil)
        let tap = hold.release(keyCode: d, at: 10.2)
        #expect(!tap && hold.press == nil)
        hold.begin(keyCode: d, modifiers: [.command, .shift], at: 10, mode: "auto")
        let shiftUp = hold.release(modifiers: [.command], at: 10.5)
        #expect(shiftUp)
        hold.begin(keyCode: d, modifiers: [.command], at: 10, mode: "hold")
        let blur = hold.release(at: 10.01)
        #expect(blur)
        hold.begin(keyCode: d, modifiers: [.command], at: 10, mode: "toggle")
        let toggle = hold.release(keyCode: d, at: 20)
        #expect(!toggle && hold.press == nil)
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
        // 6360 (#58154): `w-48` meter, `mx-0.5`, `px-0.75`.
        #expect(pill.intrinsicContentSize == NSSize(width: 202, height: 32))
        pill.frame = NSRect(origin: .zero, size: pill.intrinsicContentSize)
        for level in [0.2, 0.9, 0.5] { pill.push(level: level) }
        pill.layoutSubtreeIfNeeded()
        // An odd count of bars, one per 4pt.
        let shown = (pill.layer?.sublayers ?? []).flatMap { $0.sublayers ?? [] }.filter { !$0.isHidden && $0.cornerRadius > 0 }
        #expect(shown.count == 49)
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

    /// Post-processing (ComposerSpeechButton.tsx:356-374): "Cleaning up…" fits, and Skip is the one thing to press.
    @Test func cleaningPillOffersSkip() {
        let button = ComposerDictationButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        button.phase = .cleaning
        #expect(button.label == "Cleaning up…")
        let pill = ComposerDictationPill(frame: .zero)
        var skipped = 0
        pill.onSkip = { skipped += 1 }
        pill.content = .cleaning
        pill.frame = NSRect(origin: .zero, size: pill.intrinsicContentSize)
        pill.layoutSubtreeIfNeeded()
        let label = pill.subviews.compactMap { $0 as? LabelView }.first { $0.text == "Cleaning up…" && !$0.isHidden }
        #expect((label?.frame.width ?? 0) >= ("Cleaning up…" as NSString).size(withAttributes: [.font: DSFont.ui(14)]).width)
        let skip = pill.subviews.compactMap { $0 as? ButtonView }.first { $0.title == "Skip" }
        #expect(skip?.isHidden == false && (skip?.frame.maxX ?? 0) <= pill.bounds.width)
        skip?.action?()
        #expect(skipped == 1)
        pill.content = .level(live: true)
        #expect(skip?.isHidden == true)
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

/// An offline engine handed to a detached task; only that task touches it until it returns.
private final class OfflineRender: @unchecked Sendable {
    let engine: AVAudioEngine
    let output: AVAudioPCMBuffer
    var block: AVAudioNodeTapBlock?
    init(engine: AVAudioEngine, output: AVAudioPCMBuffer) { self.engine = engine; self.output = output }
}
