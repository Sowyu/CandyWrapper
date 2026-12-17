import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// P16 and S8 of the 6316 docs: read aloud with the system voices. A fake speaker stands in, so nothing plays.
@MainActor
struct ReadAloudTests {
    final class FakeSpeaker: ReadAloudSpeaker {
        var spoken: [(text: String, voice: String, speed: Double)] = []
        var events: [@MainActor (ReadAloudEvent) -> Void] = []
        var done: [@MainActor () -> Void] { events.map { e in { e(.ended) } } }
        var stops = 0, pauses = 0, resumes = 0
        var reportsWords = false
        func speak(_ text: String, settings: ReadAloudSettings, events: @escaping @MainActor (ReadAloudEvent) -> Void) {
            spoken.append((text, settings.voice, settings.speed))
            self.events.append(events)
        }
        func stop() { stops += 1 }
        func pause() { pauses += 1 }
        func resume() { resumes += 1 }
        func setSpeed(_ speed: Double) {}
    }

    final class Listener: ReadAloudListener {
        var calls = 0
        func readAloudChanged() { calls += 1 }
    }

    static func controller(_ settings: JSONValue) -> (ReadAloudController, ClientSettingsStore, () -> FakeSpeaker?) {
        let store = ClientSettingsStore(ephemeral: true)
        store.update(["readAloud": settings])
        let controller = ReadAloudController(store: store)
        var made: FakeSpeaker?
        controller.makeSpeaker = { _ in let s = FakeSpeaker(); made = s; return s }
        return (controller, store, { made })
    }

    static let system: JSONValue = ReadAloudSettings(decoding: .object(["provider": .string("system"), "speed": .number(1.25)])).encoded

    @Test func speechTextReadsProseAndSkipsCode() {
        let md = "# Title\n\nSome **bold** and `code` with a [link](https://x.y).\n\n```swift\nlet a = 1\n```\n\n- item one\n- item two!\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```mermaid\ngraph TD\n```"
        #expect(ReadAloudText.speech(md, skipCodeBlocks: true) == "Title.\nSome bold and code with a link.\nitem one.\nitem two!\nA, B.\n1, 2.")
        #expect(ReadAloudText.speech(md, skipCodeBlocks: false).contains("let a = 1."))
        #expect(!ReadAloudText.speech(md, skipCodeBlocks: false).contains("graph"))
        #expect(ReadAloudText.speech("Is it “done?”", skipCodeBlocks: true) == "Is it “done?”")
        #expect(ReadAloudText.speech("![pic](a.png)\n<br>\n---", skipCodeBlocks: true) == "")
    }

    @Test func settingsDecodeLikeT3() {
        #expect(ReadAloudSettings(decoding: nil) == ReadAloudSettings())
        let old = ReadAloudSettings(decoding: .object(["provider": .string("openai"), "speed": .number(3), "voice": .string("v")]))
        #expect(old.provider == "off" && old.speed == 1 && old.voice == "v" && !old.speaks)
        #expect(ReadAloudSettings(decoding: old.encoded) == old)
        #expect(ReadAloudSettings(decoding: Self.system).speaks)
        #expect(SettingsPageBase.speedLabel(1) == "1×" && SettingsPageBase.speedLabel(1.25) == "1.25×")
    }

    @Test func nothingSpeaksUntilPlayedAndAllIsReleasedAfter() {
        let (controller, _, speaker) = Self.controller(Self.system)
        let listener = Listener()
        controller.add(listener)
        #expect(controller.speaker == nil && speaker() == nil)
        controller.toggle(id: "m1", markdown: "Hello **there**")
        let fake = speaker()
        #expect(fake?.spoken.first?.text == "Hello there." && fake?.spoken.first?.speed == 1.25)
        #expect(controller.readingId == "m1" && listener.calls == 1)
        fake?.done.first?()
        #expect(controller.readingId == nil && controller.speaker == nil && listener.calls == 2)
    }

    @Test func toggleStopsAndAStaleEndIsIgnored() {
        let (controller, _, speaker) = Self.controller(Self.system)
        controller.toggle(id: "a", markdown: "First")
        let first = speaker()
        controller.toggle(id: "b", markdown: "Second")
        #expect(first?.stops == 1 && controller.readingId == "b")
        // The system speaker reports a cancel to whatever it speaks next, so the second reply gets its own.
        #expect(speaker() !== first)
        first?.done.first?() // the first reply's cancel lands late
        #expect(controller.readingId == "b")
        controller.toggle(id: "b", markdown: "Second")
        #expect(controller.readingId == nil && controller.speaker == nil)
    }

    @Test func offSpeaksNothingAndTurningOffStops() {
        let (off, _, none) = Self.controller(ReadAloudSettings().encoded)
        off.toggle(id: "m", markdown: "Hi")
        #expect(none() == nil && off.readingId == nil)
        let (controller, store, _) = Self.controller(Self.system)
        controller.toggle(id: "m", markdown: "Hi")
        store.update(["readAloud": ReadAloudSettings().encoded])
        #expect(controller.readingId == nil && controller.speaker == nil)
    }

    @Test func readFromHereStartsAtTheSelection() {
        let (controller, _, speaker) = Self.controller(Self.system)
        controller.read(id: "m", markdown: "One two.\n\nThree **four** five.", from: "four five", tail: "four five.")
        #expect(speaker()?.spoken.first?.text == "four five.")
        controller.stop()
        controller.read(id: "m", markdown: "Alpha.", from: "not there", tail: "shown tail")
        #expect(speaker()?.spoken.first?.text == "shown tail.")
    }

    /// The play button beside Copy shows only with read aloud on, and marks the reply being read.
    @Test func footerButtonFollowsTheController() {
        let (controller, store, _) = Self.controller(Self.system)
        let footer = AssistantMetaContent(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        footer.readAloud = controller
        let reply = ChatMessage(id: "r", role: .assistant, text: "Hello", createdAt: "2026-10-28T11:00:00Z")
        footer.configure(reply, projected: nil, showCopy: true, streaming: false, now: Date())
        #expect(!footer.readButton.isHidden && footer.readButton.variant == .ghostMuted)
        footer.readButton.action?()
        #expect(controller.readingId == "r" && footer.readButton.variant == .ghost)
        footer.readButton.action?()
        #expect(controller.readingId == nil && footer.readButton.variant == .ghostMuted)
        store.update(["readAloud": ReadAloudSettings().encoded])
        #expect(footer.readButton.isHidden)
    }

    @Test func toolbarOffersReadFromHereOnlyWhenOn() {
        let on = AssistantSelectionToolbar(tooLong: true, sideChat: false, readFromHere: true)
        #expect(on.readFromHere?.title == "Read from here" && on.readFromHere?.isEnabled == true)
        #expect(AssistantSelectionToolbar(tooLong: false, sideChat: false).readFromHere == nil)
    }
}
