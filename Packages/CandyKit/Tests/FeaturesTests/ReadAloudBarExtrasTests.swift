import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// The read-aloud bar's waveform and `Jump to current` at 6360 (ReadAloudBar.tsx, readAloudHighlight.ts:56-103,
/// client-runtime readAloud.ts:124-236, shared readAloud.ts:808-824).
@MainActor
struct ReadAloudBarExtrasTests {
    final class MeteredSpeaker: ReadAloudSpeaker {
        var events: (@MainActor (ReadAloudEvent) -> Void)?
        var reportsWords = false
        var level: (@MainActor (Double) -> Void)?
        var stopped = 0
        func speak(_ text: String, settings: ReadAloudSettings, events: @escaping @MainActor (ReadAloudEvent) -> Void) { self.events = events }
        func stop() {}
        func pause() {}
        func resume() {}
        func setSpeed(_ speed: Double) {}
        func followLevels(_ listener: @escaping @MainActor (Double) -> Void) -> (() -> Void)? {
            level = listener
            return { [weak self] in self?.stopped += 1; self?.level = nil; listener(0) }
        }
    }

    final class Revealer: ReadAloudRevealer {
        var asked: [String] = []
        var answers = true
        func revealReadAloud(_ id: String) -> Bool { asked.append(id); return answers }
    }

    private func controller() -> (ReadAloudController, () -> MeteredSpeaker?) {
        let store = ClientSettingsStore(ephemeral: true)
        store.update(["readAloud": ReadAloudSettings(decoding: .object(["provider": .string("system")])).encoded])
        let c = ReadAloudController(store: store)
        var made: MeteredSpeaker?
        c.makeSpeaker = { _ in let s = MeteredSpeaker(); made = s; return s }
        return (c, { made })
    }

    @Test func levelsParseClampAndPickTheNearest() {
        let json: JSONValue = .object(["levels": .array([
            .object(["seconds": .number(0), "level": .number(0.2)]),
            .object(["seconds": .number(0.1), "level": .number(4)]),
            .object(["seconds": .number(0.2), "level": .number(-1)]),
            .object(["seconds": .string("x"), "level": .number(0.5)]),
        ])])
        let levels = ReadAloudSynthesis.levels(json)
        #expect(levels.map(\.level) == [0.2, 1, 0])
        #expect(ReadAloudSynthesis.level(levels, at: 0.04) == 0.2)
        #expect(ReadAloudSynthesis.level(levels, at: 0.07) == 1)
        // Within one spacing past the last level it holds; further on the audio isn't measured yet.
        #expect(ReadAloudSynthesis.level(levels, at: 0.25) == 0)
        #expect(ReadAloudSynthesis.level([.init(seconds: 0, level: 0.3), .init(seconds: 0.1, level: 0.6)], at: 0.19) == 0.6)
        #expect(ReadAloudSynthesis.level([.init(seconds: 0, level: 0.3), .init(seconds: 0.1, level: 0.6)], at: 0.3) == 0)
        #expect(ReadAloudSynthesis.level([], at: 1) == 0)
        // Quick to rise, slower to fall.
        let up = ReadAloudSynthesis.smoothLevel(0, 1), down = 1 - ReadAloudSynthesis.smoothLevel(1, 0)
        #expect(up > down && abs(up - (1 - exp(-50.0 / 75))) < 1e-9)
    }

    @Test func barFollowsLevelsOnlyWhilePlaying() {
        let (c, speaker) = controller()
        let bar = ReadAloudBarView()
        bar.controller = c
        c.add(bar)
        c.read(id: "m1", text: "Hello there.")
        #expect(speaker()?.level == nil)
        speaker()?.events?(.playing)
        #expect(speaker()?.level != nil)
        speaker()?.level?(0.8)
        #expect(bar.waveform.levels.last == 0.8)
        c.pause()
        #expect(speaker()?.stopped == 1 && bar.waveform.levels.last == 0)
        c.resume()
        #expect(speaker()?.level != nil)
        c.stop()
        #expect(speaker() == nil || speaker()?.level == nil)
        #expect(bar.waveform.levels.allSatisfy { $0 == 0 })
    }

    @Test func jumpToCurrentShowsWhileAwayAndAsksTheTimeline() {
        let (c, speaker) = controller()
        let bar = ReadAloudBarView()
        bar.controller = c
        c.add(bar)
        let revealer = Revealer()
        c.addRevealer(revealer)
        c.reportAway(.above)
        #expect(c.away == nil)
        c.read(id: "m1", text: "Hello there.")
        speaker()?.events?(.playing)
        #expect(bar.jump.isHidden)
        c.reportAway(.above)
        #expect(!bar.jump.isHidden && bar.jump.badge.icon == .arrowUp)
        c.reportAway(.below)
        #expect(bar.jump.badge.icon == .arrowDown)
        bar.jump.performAction()
        #expect(revealer.asked == ["m1"])
        c.reportAway(nil)
        #expect(bar.jump.isHidden)
        c.reportAway(.below)
        c.stop()
        #expect(c.away == nil && bar.jump.isHidden)
    }

    @Test func waveformKeepsTheNewestAtTheRight() {
        let w = ReadAloudWaveformView(frame: NSRect(x: 0, y: 0, width: 48, height: 16))
        for l in [0.1, 0.5, 2.0] { w.push(l) }
        #expect(w.levels.count == ReadAloudWaveformView.barCount)
        #expect(Array(w.levels.suffix(3)) == [0.1, 0.5, 1])
        w.reset()
        #expect(w.levels.allSatisfy { $0 == 0 })
    }

    /// Idle cost stays zero: a paused reply's level timer stops once the meter settles, and resume starts it again.
    @Test func pausedSpeakerStopsItsLevelTimer() {
        let access = ReadAloudEnvironmentAccess(request: { _, _, _, _, _ in nil }, url: { _, _ in nil })
        let speaker = EnvironmentReadAloudSpeaker(access: access)
        var reported: [Double] = []
        let stop = speaker.followLevels { reported.append($0) }
        #expect(speaker.followsLevels)
        speaker.setMeterForTesting(1)
        speaker.pause()
        for _ in 0..<200 where speaker.followsLevels { speaker.stepLevel() }
        #expect(!speaker.followsLevels)
        #expect(reported.last == 0)
        #expect(reported.filter { $0 == 0 }.count == 1)
        speaker.resume()
        #expect(speaker.followsLevels)
        stop?()
        #expect(!speaker.followsLevels)
    }
}
