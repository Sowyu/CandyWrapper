import AppKit
import AVFoundation
import T3Protocol

/// The words read aloud for a reply's Markdown (`readAloudSpeech`, 6316 packages/shared/src/readAloud.ts:301-443): each
/// line of a paragraph, heading or table row is a sentence, ending in a period when it has no stop of its own. Code blocks
/// are read only when `skipCodeBlocks` is off, and never a Mermaid diagram; images and HTML say nothing.
// ponytail: a line scan, not T3's Markdown tree; file paths, URLs, keys, emoji and math aren't put into words. Port
// `sayAs`/`spokenFile`/`speakTex` if a reply reads badly.
public enum ReadAloudText {
    public static func speech(_ markdown: String, skipCodeBlocks: Bool) -> String {
        var sentences: [String] = []
        var fence: (marker: String, speaks: Bool)?
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if line.hasPrefix(open.marker), line.drop(while: { String($0) == String(open.marker.first!) }).allSatisfy(\.isWhitespace) {
                    fence = nil
                } else if open.speaks {
                    add(line, to: &sentences)
                }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let marker = String(line.prefix(while: { $0 == line.first }))
                let lang = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased()
                fence = (marker, !skipCodeBlocks && lang != "mermaid")
                continue
            }
            if isTableRule(line) { continue }
            if line.hasPrefix("|") || (line.contains(" | ") && line.hasSuffix("|")) {
                let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { inline(String($0)) }.filter { !$0.isEmpty }
                add(cells.joined(separator: ", "), to: &sentences)
                continue
            }
            add(inline(blockMarkers(line)), to: &sentences)
        }
        return sentences.joined(separator: "\n")
    }

    /// `SENTENCE_END` (readAloud.ts:21).
    static func endsSentence(_ s: String) -> Bool {
        let closers = Set("\"'”’)]）」』")
        guard let last = s.reversed().first(where: { !closers.contains($0) }) else { return false }
        return ".!?؟۔।॥…:;。！？：；".contains(last)
    }

    private static func add(_ text: String, to sentences: inout [String]) {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return }
        sentences.append(endsSentence(words) ? words : words + ".")
    }

    private static func isTableRule(_ line: String) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|-: ".contains($0) }
    }

    /// Headings, quotes, list bullets and task boxes say nothing.
    private static func blockMarkers(_ line: String) -> String {
        var s = Substring(line)
        while s.hasPrefix(">") { s = s.dropFirst().drop(while: \.isWhitespace) }
        if s.hasPrefix("#") {
            let hashes = s.prefix(while: { $0 == "#" })
            if hashes.count <= 6, s.dropFirst(hashes.count).first?.isWhitespace ?? true { s = s.dropFirst(hashes.count) }
        }
        if let first = s.first, "-*+".contains(first), s.dropFirst().first == " " { s = s.dropFirst(2) }
        else if let dot = s.firstIndex(where: { $0 == "." || $0 == ")" }), s[..<dot].allSatisfy(\.isNumber), !s[..<dot].isEmpty,
                s[s.index(after: dot)...].first == " " { s = s[s.index(after: dot)...] }
        s = s.drop(while: \.isWhitespace)
        for box in ["[ ] ", "[x] ", "[X] "] where s.hasPrefix(box) { s = s.dropFirst(box.count) }
        if s.allSatisfy({ "-*_ ".contains($0) }) { return "" } // a thematic break
        return String(s)
    }

    private static let image = try! NSRegularExpression(pattern: #"!\[[^\]]*\]\([^)]*\)"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\([^)]*\)"#)
    private static let html = try! NSRegularExpression(pattern: #"</?[A-Za-z][^>]*>"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(\*\*|__|~~|\*|_)(?=\S)(.+?)(?<=\S)\1"#)

    /// Link labels stay and their addresses go; code, emphasis and strike marks say nothing.
    static func inline(_ text: String) -> String {
        var s = text
        func replace(_ regex: NSRegularExpression, _ template: String) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        replace(image, "")
        replace(link, "$1")
        replace(html, "")
        s = s.replacingOccurrences(of: "`", with: "")
        replace(emphasis, "$2")
        replace(emphasis, "$2")
        return s.trimmingCharacters(in: .whitespaces)
    }
}

/// What speaks: the system voices in the app, a fake in tests, so tests never play sound.
@MainActor
public protocol ReadAloudSpeaker: AnyObject {
    /// Speaks `text`, then calls `done` once, also when stopped.
    func speak(_ text: String, voice: String, speed: Double, done: @escaping @MainActor () -> Void)
    func stop()
}

/// `AVSpeechSynthesizer` behind `ReadAloudSpeaker`. Made on the first play, dropped when playback ends.
@MainActor
final class SystemReadAloudSpeaker: NSObject, ReadAloudSpeaker, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var done: (@MainActor () -> Void)?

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

    func speak(_ text: String, voice: String, speed: Double, done: @escaping @MainActor () -> Void) {
        self.done = done
        let utterance = AVSpeechUtterance(string: text)
        if !voice.isEmpty, let v = AVSpeechSynthesisVoice(identifier: voice) { utterance.voice = v }
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(speed))
        synthesizer.speak(utterance)
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    private func finish() {
        let done = self.done
        self.done = nil
        done?()
    }
}

/// A view that shows read aloud's state, told after every change.
@MainActor
public protocol ReadAloudListener: AnyObject {
    func readAloudChanged()
}

/// `readAloudController` for the system voices (6316 packages/client-runtime/src/readAloud.ts): one reply reads at a time,
/// and its footer button stops it. Nothing about speech exists until the first play, and the speaker is released when
/// playback ends; no timer runs.
@MainActor
public final class ReadAloudController {
    public static let shared = ReadAloudController()

    /// The reply being read, by message id; nil while quiet.
    public private(set) var readingId: String?
    /// Builds the speaker on the first play. Tests put a fake here.
    var makeSpeaker: @MainActor () -> ReadAloudSpeaker = { SystemReadAloudSpeaker() }
    private(set) var speaker: ReadAloudSpeaker?
    private var generation = 0
    private let listeners = NSHashTable<AnyObject>.weakObjects()
    private let store: ClientSettingsStore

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

    /// The footer button: reads the reply, or stops it when it is the one being read.
    public func toggle(id: String, markdown: String) {
        if readingId == id { stop(); return }
        read(id: id, text: ReadAloudText.speech(markdown, skipCodeBlocks: settings.skipCodeBlocks))
    }

    /// "Read from here": the reply's words from the first one the selection starts with, else the selection to the end.
    public func read(id: String, markdown: String, from selection: String, tail: String) {
        let speech = ReadAloudText.speech(markdown, skipCodeBlocks: settings.skipCodeBlocks)
        let start = ReadAloudText.inline(selection).split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        if !start.isEmpty, let range = speech.range(of: start) {
            read(id: id, text: String(speech[range.lowerBound...]))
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
        let speaker = makeSpeaker()
        self.speaker = speaker
        readingId = id
        notify()
        speaker.speak(text, voice: settings.voice, speed: settings.speed) { [weak self] in
            guard let self, self.generation == current else { return }
            self.ended()
        }
    }

    public func stop() {
        guard readingId != nil || speaker != nil else { return }
        generation += 1
        speaker?.stop()
        ended()
    }

    private func ended() {
        speaker = nil
        readingId = nil
        notify()
    }

    private func notify() {
        for case let l as ReadAloudListener in listeners.allObjects { l.readAloudChanged() }
    }
}
