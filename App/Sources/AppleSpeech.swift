import AVFoundation
import Foundation
import Speech

/// Apple Speech, on-device transcription with the Speech framework on macOS 26 and later (6347
/// native/apple-speech/AppleSpeechEngine.swift, apps/desktop/src/speech/AppleSpeech.ts). T3 desktop runs it in a helper;
/// CandyWrapper calls it in process. Nothing runs until a recording stops.
///
/// Info.plist needs `NSSpeechRecognitionUsageDescription` beside `NSMicrophoneUsageDescription` (project.yml). macOS asks
/// for speech recognition permission the first time a recording is transcribed, never before, so tests never call
/// `transcribe`.
enum AppleSpeech {
    enum Failure: Error {
        case unavailable, unsupportedLocale

        /// browserVoiceInput.ts:203-209 at 6347.
        var message: String {
            switch self {
            case .unavailable: "Apple Speech is not available on this Mac."
            case .unsupportedLocale: "Apple Speech does not support this language."
            }
        }
    }

    static var isAvailable: Bool {
        if #available(macOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    /// BCP 47 identifiers, such as `en-US`.
    static func supportedLocales() async -> [String] {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
    }

    /// The locale to transcribe `language` in: the chosen one, or for "auto" the Mac's first preferred language.
    static func locale(for language: String) -> Locale {
        Locale(identifier: language == "auto" ? Locale.preferredLanguages.first ?? Locale.current.identifier : language)
    }

    /// `AppleSpeechEngine.prepare`: finds the supported locale and downloads its model the first time it is used.
    @available(macOS 26, *)
    static func prepare(_ language: String) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else { throw Failure.unavailable }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale(for: language)) else {
            throw Failure.unsupportedLocale
        }
        let transcriber = makeTranscriber(locale)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed: break
        case .supported, .downloading:
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        case .unsupported: throw Failure.unsupportedLocale
        @unknown default: throw Failure.unavailable
        }
        return locale
    }

    @available(macOS 26, *)
    private static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        let preset = SpeechTranscriber.Preset.timeIndexedTranscriptionWithAlternatives
        return SpeechTranscriber(locale: locale, transcriptionOptions: preset.transcriptionOptions,
                                 reportingOptions: preset.reportingOptions.subtracting([.alternativeTranscriptions]),
                                 attributeOptions: preset.attributeOptions)
    }

    /// `AppleSpeechEngine.transcribe`: the recording goes through a temporary WAV, deleted after.
    @available(macOS 26, *)
    static func transcribe(wav: Data, locale: Locale) async throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cw-apple-speech-\(UUID().uuidString).wav")
        try wav.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let audio = try AVAudioFile(forReading: file)
        let transcriber = makeTranscriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { () throws -> [String] in
            var texts: [String] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { texts.append(text) }
            }
            return texts
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: audio) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await collector.value.joined(separator: " ")
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
