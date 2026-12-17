import AppKit
import AVFoundation
import CoreAudio
import T3Protocol

/// Where dictation's samples come from. The microphone in the app; a sound file in tests and on-screen checks, so
/// nothing ever records this Mac's microphone or answers its permission prompt.
@MainActor
public protocol DictationAudioSource: AnyObject {
    /// Starts delivering 16 kHz mono Float32 chunks on the main actor. `onEnd` runs if the source stops by itself.
    func start(onSamples: @escaping @MainActor ([Float]) -> Void, onEnd: @escaping @MainActor (Error?) -> Void) async throws
    func stop()
}

public enum DictationAudioError: Error, Equatable {
    /// "Microphone access is required for voice input." (`microphone-blocked`)
    case microphoneBlocked
    /// "No microphone found." (`microphone-missing`)
    case microphoneMissing
    /// "Could not start voice recording." (`start-failed`)
    case startFailed
}

/// 16 kHz mono Float32, what speech models read (`SPEECH_SAMPLE_RATE`, contracts speech.ts:394).
nonisolated let dictationFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

/// Resamples any PCM buffer to `dictationFormat`. One per input format; it keeps its filter state between chunks.
nonisolated final class DictationResampler {
    private let converter: AVAudioConverter
    private let ratio: Double

    init?(from input: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: input, to: dictationFormat) else { return nil }
        self.converter = converter
        ratio = dictationFormat.sampleRate / input.sampleRate
    }

    func convert(_ buffer: AVAudioPCMBuffer, last: Bool = false) -> [Float] {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: dictationFormat, frameCapacity: capacity) else { return [] }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given {
                status.pointee = last ? .endOfStream : .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}

/// The tap block for an input node. Core Audio calls it on its own render thread, so it must not inherit the main
/// actor: a closure written inside a `@MainActor` method would, and Swift 6 traps when it runs off the main thread.
/// Built here, outside any actor, it hands each resampled chunk to the main actor.
nonisolated func dictationTap(_ resampler: DictationResampler,
                              _ onSamples: @escaping @MainActor ([Float]) -> Void) -> AVAudioNodeTapBlock {
    { buffer, _ in
        let samples = resampler.convert(buffer)
        guard !samples.isEmpty else { return }
        Task { @MainActor in onSamples(samples) }
    }
}

/// Connected audio inputs from the Core Audio device list. Reading the list opens no input stream, so it neither
/// turns on the microphone indicator nor asks for permission (T3's `enumerateDevices`, browserMicrophones.ts:15-21).
public enum DictationMicrophoneList {
    public nonisolated static func connected() -> [SpeechMicrophones.Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return SpeechMicrophones.Device(id: uid, label: name)
        }
    }

    /// The device a saved UID names, if it is connected.
    nonisolated static func deviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private nonisolated static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private nonisolated static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// The default input device through AVAudioEngine. Nothing is created before `start`, and `stop` releases the
/// engine, so the microphone is open only while the user records.
@MainActor
public final class MicrophoneDictationSource: DictationAudioSource {
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private let deviceUID: String?

    /// `deviceUID` is the Core Audio UID of the microphone to record from, nil for the system default.
    public init(deviceUID: String? = nil) { self.deviceUID = deviceUID }

    public func start(onSamples: @escaping @MainActor ([Float]) -> Void, onEnd: @escaping @MainActor (Error?) -> Void) async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            // Asked on the first press only, never earlier (requestMicrophone.ts).
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw DictationAudioError.microphoneBlocked }
        default: throw DictationAudioError.microphoneBlocked
        }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw DictationAudioError.microphoneMissing }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // The chosen microphone, set before the format is read; a device that went away records from the default.
        if let deviceUID, var device = DictationMicrophoneList.deviceID(uid: deviceUID), let unit = input.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let resampler = DictationResampler(from: format) else {
            throw DictationAudioError.microphoneMissing
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: dictationTap(resampler, onSamples))
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw DictationAudioError.startFailed
        }
        self.engine = engine
        // A device that goes away mid-recording ends it ("Voice recording was interrupted.").
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.engine != nil else { return }
                self.stop()
                onEnd(DictationAudioError.startFailed)
            }
        }
    }

    public func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// A sound file played as if spoken, at real time in 100 ms chunks, for tests (`paced: false`) and on-screen checks.
@MainActor
public final class FileDictationSource: DictationAudioSource {
    private let url: URL
    private let paced: Bool
    private var timer: Timer?

    public init(url: URL, paced: Bool = true) {
        self.url = url
        self.paced = paced
    }

    /// The whole file as 16 kHz mono samples.
    public nonisolated static func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buffer)
        guard let resampler = DictationResampler(from: file.processingFormat) else { throw DictationAudioError.startFailed }
        return resampler.convert(buffer, last: true)
    }

    public func start(onSamples: @escaping @MainActor ([Float]) -> Void, onEnd: @escaping @MainActor (Error?) -> Void) async throws {
        let all = try Self.samples(of: url)
        guard paced else { onSamples(all); return }
        var offset = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let end = min(all.count, offset + 1600)
                if offset < end { onSamples(Array(all[offset..<end])) }
                offset = end
                // The file ran out: the recording holds silence until the user stops it.
                if offset >= all.count { self?.timer?.invalidate(); self?.timer = nil }
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// The dictation shortcut's press (useDictationShortcut.ts:18-22, 143-180). Toggle starts on one press and stops on the
/// next; Hold stops when the chord is let go; Auto stops on release only after a press of 300 ms or more, so a tap
/// toggles and a hold talks. Letting go of a chord modifier counts as a release, since macOS can drop the letter's key-up
/// while Command is down, and so does the window losing focus.
public struct DictationHold: Equatable {
    public static let threshold: TimeInterval = 0.3

    public struct Press: Equatable {
        public var keyCode: UInt16
        public var modifiers: NSEvent.ModifierFlags
        public var startedAt: TimeInterval
        public var mode: String
    }

    public private(set) var press: Press?

    public init() {}

    public mutating func begin(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, at time: TimeInterval, mode: String) {
        press = Press(keyCode: keyCode, modifiers: modifiers.intersection([.command, .control, .option, .shift]), startedAt: time, mode: mode)
    }

    /// A key-up (`keyCode`), a modifier change (`modifiers`, what is still down) or focus loss (both nil). True when that
    /// ends the press and the recording should stop.
    public mutating func release(keyCode: UInt16? = nil, modifiers: NSEvent.ModifierFlags? = nil, at time: TimeInterval) -> Bool {
        guard let held = press else { return false }
        if let keyCode, keyCode != held.keyCode { return false }
        if let modifiers, keyCode == nil, held.modifiers.isSubset(of: modifiers) { return false }
        press = nil
        return held.mode == "hold" || (held.mode == "auto" && time - held.startedAt >= Self.threshold)
    }

    /// Escape or a new press: the press is forgotten without stopping anything.
    public mutating func cancel() { press = nil }
}

extension Array where Element == Float {
    /// The chunk's loudness for the level meter, 0 to 1 (`lift` of an RMS level, VoiceLevelLine.tsx).
    public var dictationLevel: Double {
        guard !isEmpty else { return 0 }
        let rms = (reduce(0) { $0 + Double($1 * $1) } / Double(count)).squareRoot()
        return Swift.min(1, rms * 6).squareRoot()
    }
}
