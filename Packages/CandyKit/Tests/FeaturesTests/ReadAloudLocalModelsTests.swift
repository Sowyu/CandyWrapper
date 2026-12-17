import Testing
import T3Protocol
@testable import Features

/// The local read-aloud model browser and word timing at 6360 (ReadAloudSettingsSection.tsx:77-372, contracts readAloud.ts:140-190).
struct ReadAloudLocalModelsTests {
    static let catalog: JSONValue = .object([
        "defaultModel": .string("kokoro"),
        "supportsModelSelection": .bool(true), "supportsVoiceSelection": .bool(true), "speedAppliedByProvider": .bool(true),
        "apiKeyProvider": .null,
        "wordTimingModel": .object(["state": .string("downloading"), "size": .number(104_857_600), "downloaded": .number(26_214_400)]),
        "models": .array([
            .object(["id": .string("kokoro"), "name": .string("Kokoro"), "voices": .array([.string("af")]),
                     "languages": .array([.string("en"), .string("ja")]), "recommended": .bool(true),
                     "install": .object(["state": .string("installed"), "size": .number(340_000_000), "linkedFrom": .string("/m/kokoro.onnx")])]),
            .object(["id": .string("piper"), "name": .string("Piper"), "voices": .array([]), "description": .string("Small"),
                     "install": .object(["state": .string("downloadable"), "size": .number(.infinity)])]),
            .object(["id": .string("cloud"), "name": .string("Cloud only"), "voices": .array([])]),
        ]),
    ])

    @Test func catalogKeepsInstallAndWordTiming() {
        let c = ReadAloudSynthesis.Catalog(Self.catalog)
        #expect(c.models[0].languages == ["en", "ja"] && c.models[0].recommended && c.models[1].description == "Small")
        #expect(c.wordTimingModel?["state"]?.stringValue == "downloading")
        #expect(ReadAloudSynthesis.Catalog(.object(["models": .array([])])).wordTimingModel == nil)
    }

    @Test func modelsBecomeBrowserCards() {
        let c = ReadAloudSynthesis.Catalog(Self.catalog)
        let cards = ReadAloudLocalModels.models(c, selected: "kokoro")
        #expect(cards.map(\.id) == ["kokoro", "piper"])
        #expect(cards[0].active && cards[0].state == "installed" && cards[0].linkedFrom == "/m/kokoro.onnx" && cards[0].recommended)
        #expect(!cards[1].active && cards[1].state == "downloadable" && cards[1].size == 0)
        #expect(ReadAloudLocalModels.downloading(c))
    }

    @Test func wordTimingRowReadsProgress() {
        let c = ReadAloudSynthesis.Catalog(Self.catalog)
        #expect(ReadAloudLocalModels.wordTimingDetail(c.wordTimingModel!) == "25% downloaded")
        #expect(ReadAloudLocalModels.wordTimingDetail(.object(["state": .string("verifying"), "size": .number(1)])) == "Verifying download…")
        #expect(ReadAloudLocalModels.wordTimingDetail(.object(["state": .string("installed"), "size": .number(1)])).hasPrefix("Follows each spoken word"))
        #expect(ReadAloudLocalModels.size(104_857_600) == "100 MB")
        #expect(ReadAloudLocalModels.size(.nan) == "0 MB")
        // Huge or negative server numbers clamp instead of trapping the Int conversion.
        #expect(ReadAloudLocalModels.size(1e300) == "953674316 MB")
        #expect(ReadAloudLocalModels.size(-1e300) == "0 MB")
        #expect(ReadAloudLocalModels.wordTimingDetail(.object(["state": .string("downloading"), "size": .number(1), "downloaded": .number(-1e300)])) == "0% downloaded")
    }

    @Test func busyErrorsSayWhy() {
        struct E: Error, CustomStringConvertible { var description: String }
        #expect(ReadAloudLocalModels.failure(E(description: "invalid: speech_busy"), download: true).hasPrefix("Only one model"))
        #expect(ReadAloudLocalModels.failure(E(description: "offline"), download: true).hasPrefix("Could not download"))
        #expect(ReadAloudLocalModels.failure(E(description: "offline"), download: false) == "Could not change the model. Try again.")
    }
}
