import AppKit
import AVFoundation
import T3Protocol

/// What a speaker reports while it reads.
public enum ReadAloudEvent: Sendable {
    /// Audio started; until then the reading is loading.
    case playing
    /// The word being said, as UTF-16 offsets into the spoken text; nil between words.
    case word(NSRange?)
    case ended
    case failed(String)
}

/// What speaks: the system voices or an environment's audio in the app, a fake in tests, so tests never play sound.
@MainActor
public protocol ReadAloudSpeaker: AnyObject {
    /// Speaks `text`, reporting through `events`; `.ended` or `.failed` comes once, also after `stop`.
    func speak(_ text: String, settings: ReadAloudSettings, events: @escaping @MainActor (ReadAloudEvent) -> Void)
    func stop()
    func pause()
    func resume()
    func setSpeed(_ speed: Double)
    /// Word events are sent only while a reply on screen shows them, so a hidden thread costs nothing.
    var reportsWords: Bool { get set }
    /// `SpeechPlayback.levels`: reports the loudness every 50 ms until the returned stop, nil when this speaker can't.
    func followLevels(_ listener: @escaping @MainActor (Double) -> Void) -> (() -> Void)?
}

public extension ReadAloudSpeaker {
    /// System voices report no loudness (T3's `speechSynthesis` playback has no `levels` either).
    func followLevels(_ listener: @escaping @MainActor (Double) -> Void) -> (() -> Void)? { nil }
}

/// Which way the word being read is scrolled out of view (`readAloudAway`, readAloudHighlight.ts at 6360).
public enum ReadAloudAway: Sendable, Equatable { case above, below }

/// The reply view showing the word being read: brings it back into view.
@MainActor
public protocol ReadAloudFollowing: AnyObject {
    func revealReadAloudWord() -> Bool
}

/// A timeline that can scroll a reply back in after its row left (`setReadAloudRevealer`).
@MainActor
public protocol ReadAloudRevealer: AnyObject {
    func revealReadAloud(_ id: String) -> Bool
}

/// An environment request failed with this `reason` (an HTTP error's tagged body) or message.
public struct ReadAloudRequestError: Error {
    public let reason: String?
    public init(reason: String?) { self.reason = reason }
}

/// The app's way to an environment, set at launch. Features never sees the connection itself.
@MainActor
public struct ReadAloudEnvironmentAccess {
    public var request: (_ environmentId: String, _ method: String, _ path: String, _ body: JSONValue?, _ timeout: TimeInterval) async throws -> JSONValue?
    /// The absolute URL for `path` on the environment, nil while it isn't connected.
    public var url: (_ environmentId: String, _ path: String) -> URL?
    public init(request: @escaping (String, String, String, JSONValue?, TimeInterval) async throws -> JSONValue?,
                url: @escaping (String, String) -> URL?) {
        self.request = request
        self.url = url
    }
}

/// `AVSpeechSynthesizer`: its word callbacks are the highlight (`wordTimings: "boundary"`).
@MainActor
final class SystemReadAloudSpeaker: NSObject, ReadAloudSpeaker, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var events: (@MainActor (ReadAloudEvent) -> Void)?
    var reportsWords = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// The installed voices for the settings menu, by name. Reading the list starts no synthesizer.
    static func voices() -> [(id: String, name: String)] {
        AVSpeechSynthesisVoice.speechVoices()
            .map { (id: $0.identifier, name: "\($0.name) (\(Locale.current.localizedString(forIdentifier: $0.language) ?? $0.language))") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func speak(_ text: String, settings: ReadAloudSettings, events: @escaping @MainActor (ReadAloudEvent) -> Void) {
        self.events = events
        let utterance = AVSpeechUtterance(string: text)
        if !settings.voice.isEmpty, let v = AVSpeechSynthesisVoice(identifier: settings.voice) { utterance.voice = v }
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(settings.speed))
        synthesizer.speak(utterance)
        events(.playing)
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }
    func pause() { synthesizer.pauseSpeaking(at: .immediate) }
    func resume() { synthesizer.continueSpeaking() }
    // ponytail: a new speed applies from the next reading; restart at the current word if someone asks for it live
    func setSpeed(_ speed: Double) {}

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.reportsWords { self.events?(.word(range)) } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    private func finish() {
        let events = self.events
        self.events = nil
        events?(.ended)
    }
}

/// Speech an environment makes (`createEnvironmentReadAloud`, client-runtime/src/readAloud.ts:268-347 at 6347): the
/// catalog names the model, `stream` starts it, the MP3 plays from its token URL, and the word timings arrive beside it.
/// The highlight moves on a one-shot timer set for the next word, only while audio plays and a reply shows it.
@MainActor
final class EnvironmentReadAloudSpeaker: ReadAloudSpeaker {
    private let access: ReadAloudEnvironmentAccess
    private var events: (@MainActor (ReadAloudEvent) -> Void)?
    private var work: Task<Void, Never>?
    private var timings: Task<Void, Never>?
    private var player: AVPlayer?
    private var observers: [NSObjectProtocol] = []
    private var failed: NSKeyValueObservation?
    private var words: [ReadAloudSynthesis.Word] = []
    /// The loudness the environment measured, asked for beside the timings: AVPlayer's stream has no tap to measure.
    private var levels: [ReadAloudSynthesis.Level] = []
    private var meter = 0.0
    private var levelTimer: Timer?
    private var levelListener: (@MainActor (Double) -> Void)?
    private var current = -1
    private var next: DispatchWorkItem?
    private var paused = false
    private var settings = ReadAloudSettings()
    private var synthesizedSpeed: Double = 1
    var reportsWords = false { didSet { if reportsWords != oldValue { refresh() } } }
    /// Tests play their stand-in audio silently.
    var muted = false

    init(access: ReadAloudEnvironmentAccess) { self.access = access }

    func speak(_ text: String, settings: ReadAloudSettings, events: @escaping @MainActor (ReadAloudEvent) -> Void) {
        self.events = events
        self.settings = settings
        guard let env = settings.environmentId else { return finish(.failed("Enable read aloud in Settings → Voice.")) }
        let provider = settings.provider
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let catalog = ReadAloudSynthesis.Catalog(try await self.access.request(env, "GET", ReadAloudSynthesis.modelsPath(provider), nil, 30) ?? .null)
                if let error = catalog.error { return self.finish(.failed(error)) }
                let model = settings.model.isEmpty ? catalog.defaultModel : settings.model
                let reply = try await self.access.request(env, "POST", ReadAloudSynthesis.streamPath(provider),
                                                          ReadAloudSynthesis.request(text: text, settings: settings, model: model), 130)
                guard !Task.isCancelled else { return }
                guard let token = reply?["token"]?.stringValue,
                      let q = token.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))),
                      let url = self.access.url(env, ReadAloudSynthesis.audioPath + "?token=" + q) else {
                    return self.finish(.failed("Connect to the read-aloud environment selected in Settings → Voice."))
                }
                self.synthesizedSpeed = catalog.speedApplied(model) ? settings.speed : 1
                self.play(url, text: text, token: token, env: env)
            } catch let error as ReadAloudRequestError {
                guard !Task.isCancelled else { return }
                self.finish(.failed(ReadAloudSynthesis.failureMessage(provider: provider, reason: error.reason)))
            } catch {
                guard !Task.isCancelled else { return }
                self.finish(.failed(ReadAloudSynthesis.failureMessage(provider: provider, reason: nil)))
            }
        }
    }

    private func play(_ url: URL, text: String, token: String, env: String) {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = muted
        self.player = player
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.ended) }
        })
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.failed("Could not play speech.")) }
        })
        // Audio that never loads posts neither notification above.
        failed = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async { self?.finish(.failed("Could not play speech.")) }
        }
        if paused { player.pause() } else { player.playImmediately(atRate: Float(settings.speed / synthesizedSpeed)) }
        events?(.playing)
        loadTimings(text: text, token: token, env: env)
    }

    /// `createTimedWords.load`: the environment holds each request until it has more words. Best effort.
    private func loadTimings(text: String, token: String, env: String) {
        timings = Task { [weak self] in
            var received: [ReadAloudSynthesis.Word] = []
            while let self, !Task.isCancelled {
                let body: JSONValue = .object(["token": .string(token), "after": .number(Double(received.count)),
                                               "levelsAfter": .number(Double(self.levels.count))])
                guard let json = try? await self.access.request(env, "POST", ReadAloudSynthesis.timingsPath, body, 130),
                      !Task.isCancelled else { return }
                let t = ReadAloudSynthesis.timings(json)
                received += t.words
                if self.levels.count < 200_000 { self.levels += ReadAloudSynthesis.levels(json) }
                self.words = received
                if t.done, received.isEmpty, let duration = t.duration { self.words = ReadAloudSynthesis.estimate(text, duration: duration) }
                self.refresh()
                if t.done { return }
            }
        }
    }

    /// `createTimedWords.refresh`: reports the word at the audio's position, then waits for the next one to start.
    private func refresh() {
        next?.cancel()
        next = nil
        guard reportsWords, let player else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let index = ReadAloudSynthesis.wordIndex(words, at: seconds)
        if index != current {
            current = index
            events?(.word(index >= 0 ? NSRange(location: words[index].start, length: words[index].end - words[index].start) : nil))
        }
        guard !paused, player.rate > 0, index + 1 < words.count else { return }
        let wait = (words[index + 1].startSeconds - ReadAloudSynthesis.startTolerance - seconds) / Double(max(player.rate, 0.1))
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        next = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, wait), execute: item)
    }

    func pause() {
        paused = true
        player?.pause()
        next?.cancel()
        next = nil
    }

    func resume() {
        paused = false
        player?.playImmediately(atRate: Float(settings.speed / synthesizedSpeed))
        refresh()
        startLevelTimer()
    }

    func setSpeed(_ speed: Double) {
        settings.speed = speed
        if !paused, let player, player.rate > 0 { player.rate = Float(speed / synthesizedSpeed); refresh() }
    }

    func stop() { finish(.ended) }

    /// `followLevels` (client-runtime readAloud.ts:223-236): the measured level at the playing position, smoothed.
    /// The timer stops once a pause has settled the meter to 0, and `resume` starts it again, so a paused reply costs nothing.
    func followLevels(_ listener: @escaping @MainActor (Double) -> Void) -> (() -> Void)? {
        meter = 0
        levelListener = listener
        startLevelTimer()
        return { [weak self] in
            self?.levelTimer?.invalidate()
            self?.levelTimer = nil
            self?.levelListener = nil
            listener(0)
        }
    }

    /// Whether the level timer runs, for tests.
    var followsLevels: Bool { levelTimer != nil }

    private func startLevelTimer() {
        guard levelListener != nil, levelTimer == nil else { return }
        let timer = Timer(timeInterval: ReadAloudSynthesis.levelInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepLevel() }
        }
        RunLoop.main.add(timer, forMode: .common)
        levelTimer = timer
    }

    func stepLevel() {
        let seconds = player?.currentTime().seconds ?? .nan
        let playing = !paused && (player?.rate ?? 0) > 0 && seconds.isFinite
        var next = ReadAloudSynthesis.smoothLevel(meter, playing ? ReadAloudSynthesis.level(levels, at: seconds) : 0)
        // The decay only approaches 0, so a paused meter this low counts as settled.
        if paused, next < 0.001 { next = 0 }
        if next != meter {
            meter = next
            levelListener?(next)
        }
        if paused, meter == 0 { levelTimer?.invalidate(); levelTimer = nil }
    }

    /// Sets the meter as if playback had just been loud, for tests.
    func setMeterForTesting(_ level: Double) { meter = level }

    private func finish(_ event: ReadAloudEvent) {
        work?.cancel()
        timings?.cancel()
        work = nil
        timings = nil
        next?.cancel()
        next = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        failed = nil
        let events = self.events
        self.events = nil
        events?(event)
    }
}

/// A view that shows read aloud's state, told after every change.
@MainActor
public protocol ReadAloudListener: AnyObject {
    func readAloudChanged()
    /// Whether this view shows reply `id` on screen now; the word highlight runs only then.
    func readAloudShows(_ id: String) -> Bool
    func readAloudWordChanged()
}

public extension ReadAloudListener {
    func readAloudShows(_ id: String) -> Bool { false }
    func readAloudWordChanged() {}
}

/// `readAloudController` (client-runtime/src/readAloud.ts:367-660 at 6347): one reply reads at a time; it loads, plays,
/// pauses and resumes, and its footer button reads, cancels, stops or resumes it. Nothing about speech exists until the
/// first play, and the speaker is released when playback ends.
@MainActor
public final class ReadAloudController {
    public static let shared = ReadAloudController()

    public enum Status: Equatable, Sendable { case idle, loading, playing, paused }
    /// The reply being read, by message id; nil while quiet.
    public private(set) var readingId: String?
    public private(set) var status: Status = .idle
    /// The last failure, for the reply it belongs to; cleared by the next reading.
    public private(set) var failure: (id: String, message: String)?
    /// What is being said and the word being said in it.
    public private(set) var spokenText = ""
    public private(set) var word: NSRange?
    /// The app sets this so environments can make speech.
    public var environment: ReadAloudEnvironmentAccess?
    public var onFailure: ((String) -> Void)?
    /// Builds the speaker on the first play. Tests put a fake here.
    var makeSpeaker: (@MainActor (ReadAloudSettings) -> ReadAloudSpeaker)?
    private(set) var speaker: ReadAloudSpeaker?
    private var generation = 0
    private let listeners = NSHashTable<AnyObject>.weakObjects()
    private let store: ClientSettingsStore
    /// Where the word being read sits while it is scrolled out of view; nil while it shows or nothing reads.
    public private(set) var away: ReadAloudAway?
    /// The reply view showing the word being read, set by that view.
    public weak var following: ReadAloudFollowing?
    private let revealers = NSHashTable<AnyObject>.weakObjects()
    private var levelListeners: [UUID: @MainActor (Double) -> Void] = [:]
    private var unlevel: (() -> Void)?

    private func newSpeaker(_ settings: ReadAloudSettings) -> ReadAloudSpeaker {
        if let makeSpeaker { return makeSpeaker(settings) }
        if settings.remote, let environment { return EnvironmentReadAloudSpeaker(access: environment) }
        return SystemReadAloudSpeaker()
    }

    init(store: ClientSettingsStore = .shared) {
        self.store = store
        store.observe { [weak self] keys in
            guard let self, keys.contains("readAloud") || keys.contains("hydration") else { return }
            if !self.settings.speaks { self.stop() }
            self.notify()
        }
    }

    public var settings: ReadAloudSettings { ReadAloudSettings(decoding: store.current["readAloud"]) }

    public func add(_ listener: ReadAloudListener) { listeners.add(listener) }
    public func addRevealer(_ revealer: ReadAloudRevealer) { revealers.add(revealer) }

    /// `subscribeLevel`: the player measures loudness only while something shows it.
    public func subscribeLevel(_ listener: @escaping @MainActor (Double) -> Void) -> () -> Void {
        let id = UUID()
        levelListeners[id] = listener
        if levelListeners.count == 1 { followLevels() }
        return { [weak self] in
            guard let self, self.levelListeners.removeValue(forKey: id) != nil else { return }
            if self.levelListeners.isEmpty { self.unlevel?(); self.unlevel = nil }
        }
    }

    private func followLevels() {
        unlevel?()
        unlevel = speaker?.followLevels { [weak self] level in
            guard let self else { return }
            for l in self.levelListeners.values { l(level) }
        }
    }

    /// The reading view's measurement after a word or a scroll.
    public func reportAway(_ next: ReadAloudAway?) {
        guard readingId != nil, next != away else { return }
        away = next
        notify()
    }

    /// `returnToReadAloud`: the word back into view, or its reply scrolled back in by the timeline that holds it.
    public func returnToCurrent() {
        guard let id = readingId else { return }
        if following?.revealReadAloudWord() == true { return }
        for case let r as ReadAloudRevealer in revealers.allObjects where r.revealReadAloud(id) { return }
    }

    /// `readAloudButtonAction`.
    public enum Action: Equatable, Sendable { case read, cancel, stop, resume }
    public func action(for id: String) -> Action {
        guard readingId == id else { return .read }
        return switch status {
        case .loading: .cancel
        case .playing: .stop
        case .paused: .resume
        case .idle: .read
        }
    }

    /// The footer button.
    public func toggle(id: String, markdown: String) {
        switch action(for: id) {
        case .cancel, .stop: stop()
        case .resume: resume()
        case .read: read(id: id, text: ReadAloudText.speech(markdown, skipCodeBlocks: settings.skipCodeBlocks))
        }
    }

    /// "Read from here": the reply's words from the first one the selection starts with, else the selection to the end.
    public func read(id: String, markdown: String, from selection: String, tail: String) {
        let speech = ReadAloudText.speech(markdown, skipCodeBlocks: settings.skipCodeBlocks)
        let start = ReadAloudText.inline(selection).split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        if !start.isEmpty, let range = speech.range(of: start) {
            // Environments start at the sentence that holds the word, for context; system voices start at the word
            // (client-runtime readAloud.ts:505-510 at 6360).
            let from = settings.provider == "system" ? range.lowerBound : ReadAloudText.sentenceStart(speech, at: range.lowerBound)
            read(id: id, text: String(speech[from...]))
        } else {
            read(id: id, text: ReadAloudText.speech(tail, skipCodeBlocks: false))
        }
    }

    public func read(id: String, text: String) {
        let settings = self.settings
        guard settings.speaks, !text.isEmpty else { return }
        speaker?.stop()
        generation += 1
        let current = generation
        // A new speaker each time: the old one reports its cancelled words later, and would end these.
        let speaker = newSpeaker(settings)
        self.speaker = speaker
        readingId = id
        status = .loading
        failure = nil
        spokenText = text
        word = nil
        speaker.reportsWords = watched
        away = nil
        if !levelListeners.isEmpty { followLevels() }
        notify()
        speaker.speak(text, settings: settings) { [weak self] event in
            guard let self, self.generation == current else { return }
            switch event {
            case .playing:
                if self.status == .loading { self.status = .playing; self.notify() }
            case .word(let range):
                self.word = range
                self.notifyWord()
            case .ended:
                self.ended()
            case .failed(let message):
                self.failure = (id, message)
                self.ended()
                self.onFailure?(message)
            }
        }
    }

    /// `pauseForMedia` (ReadAloudBar.tsx at 6360, #57292): a video or audio that starts in any window pauses reading.
    /// The read-aloud player itself is never watched. Keep the observation while the player lives.
    static func pausesReading(_ player: AVPlayer) -> NSKeyValueObservation {
        player.observe(\.timeControlStatus, options: [.new]) { player, _ in
            guard player.timeControlStatus == .playing else { return }
            Task { @MainActor in ReadAloudController.shared.pause() }
        }
    }

    public func pause() {
        guard status == .playing || status == .loading, let speaker else { return }
        speaker.pause()
        status = .paused
        notify()
    }

    public func resume() {
        guard status == .paused, let speaker else { return }
        speaker.resume()
        status = .playing
        notify()
    }

    /// The bar's speed menu: saved, and applied to what plays now.
    public func setSpeed(_ speed: Double) {
        var next = settings
        next.speed = speed
        store.update(["readAloud": next.encoded])
        speaker?.setSpeed(speed)
    }

    public func stop() {
        guard readingId != nil || speaker != nil else { return }
        generation += 1
        speaker?.stop()
        ended()
    }

    /// A reply came on screen or left it: the highlight runs only while one shows the reading.
    public func visibilityChanged() {
        speaker?.reportsWords = watched
    }

    private var watched: Bool {
        guard let id = readingId else { return false }
        return listeners.allObjects.contains { ($0 as? ReadAloudListener)?.readAloudShows(id) == true }
    }

    private func ended() {
        unlevel?()
        unlevel = nil
        speaker = nil
        away = nil
        following = nil
        readingId = nil
        status = .idle
        word = nil
        notifyWord()
        notify()
    }

    private func notify() {
        for case let l as ReadAloudListener in listeners.allObjects { l.readAloudChanged() }
    }

    /// Only replies on screen hear about words; once reading ends every one clears its highlight.
    private func notifyWord() {
        let id = readingId
        for case let l as ReadAloudListener in listeners.allObjects where id.map(l.readAloudShows) ?? true { l.readAloudWordChanged() }
    }
}
