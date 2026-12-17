import Foundation
import Testing
@testable import T3Protocol

/// The setup's model pick and the benchmark badges, with shared/src/speech.test.ts's cases at 6347.
struct SpeechModelsTests {
    private static func json(_ id: String, _ errors: [String: Double], wait: Double?, cpu: Double?, detects: Bool = false,
                             recommended: Bool = false) -> Speech.Model {
        let accuracy = errors.mapValues { JSONValue.object(["grade": .string("A"), "errorPercent": .number($0)]) }
        return Speech.Model(.object([
            "id": .string(id), "name": .string(id), "languages": .array(errors.keys.sorted().map(JSONValue.string)),
            "supportsLanguageDetection": .bool(detects), "recommended": .bool(recommended),
            "benchmark": .object(["accuracy": .object(accuracy),
                                  "secondsPer30s": .object(["accelerated": wait.map(JSONValue.number) ?? .null,
                                                            "cpu": cpu.map(JSONValue.number) ?? .null])]),
        ]))
    }

    static let ranked = [
        json("balanced", ["en": 4, "de": 16], wait: 2, cpu: 7),
        json("fast", ["en": 7, "de": 7], wait: 1, cpu: 3),
        json("accurate", ["en": 2, "de": 2], wait: 8, cpu: 20),
        json("incomplete", ["en": 1], wait: 1, cpu: 1),
    ]

    @Test(arguments: [
        (3, ["en"], "accelerated", ["balanced:recommended", "fast:faster", "accurate:accurate"]),
        (4, ["en", "de", "de"], "accelerated", ["fast:recommended", "accurate:accurate"]),
        (3, ["en"], "cpu", ["fast:recommended", "balanced:accurate"]),
        (4, ["en", "de"], "cpu", ["fast:recommended"]),
    ])
    func recommendBalancesLanguagesAndGivesEachModelItsFirstRole(count: Int, languages: [String], tier: String, expected: [String]) {
        let roles = Speech.recommend(Array(Self.ranked.prefix(count)), languages: languages, tier: tier)
        #expect(roles.map { "\($0.id):\($0.role.rawValue)" } == expected)
    }

    static func setupModel(_ id: String, _ languages: [String], detects: Bool, recommended: Bool) -> Speech.Model {
        json(id, Dictionary(uniqueKeysWithValues: languages.map { ($0, recommended ? 4.0 : 10.0) }), wait: 2, cpu: 3,
             detects: detects, recommended: recommended)
    }

    static let catalog = [
        setupModel("unrecommended", ["en", "de", "es"], detects: true, recommended: false),
        setupModel("english", ["en"], detects: false, recommended: true),
        setupModel("fixed", ["en", "de"], detects: false, recommended: true),
        setupModel("detecting", ["en", "de", "fr"], detects: true, recommended: true),
    ]

    @Test(arguments: [
        // Keeps the selected English model for an English speaker.
        ("english", "auto", ["en"], "english/en"),
        // Skips models that would transcribe English instead of German.
        ("english", "auto", ["de", "en"], "detecting/de"),
        // Accepts a model without detection for a chosen language.
        ("english", "de", ["en"], "fixed/de"),
        // Offers nothing when no model transcribes the language.
        ("english", "auto", ["ja"], "none"),
    ])
    func chooseSetupModel(selected: String, intent: String, preferred: [String], expected: String) {
        let choice = Speech.chooseSetupModel(Self.catalog, selectedModelId: selected, intent: intent, preferred: preferred,
                                             benchmarkTier: "accelerated")
        #expect(choice.map { "\($0.model.id)/\($0.language ?? "")" } ?? "none" == expected)
    }

    /// speechModelBrowser.test.ts: text, every chosen language and completed downloads, without keeping the active model.
    @Test func filterCombinesSearchLanguagesAndDownloads() {
        func m(_ id: String, size: Double, state: String = "installed", active: Bool = false, languages: [String] = ["en", "fr"],
               errors: [String: Double] = [:], wait: Double? = nil, cpu: Double? = nil) -> Speech.Model {
            var json: [String: JSONValue] = ["id": .string(id), "name": .string(id.capitalized), "description": .string("Local transcription"),
                                             "size": .number(size), "state": .string(state), "active": .bool(active),
                                             "languages": .array(languages.map(JSONValue.string))]
            if !errors.isEmpty || wait != nil {
                json["benchmark"] = .object(["accuracy": .object(errors.mapValues { .object(["grade": .string("A"), "errorPercent": .number($0)]) }),
                                             "secondsPer30s": .object(["accelerated": wait.map(JSONValue.number) ?? .null, "cpu": cpu.map(JSONValue.number) ?? .null])])
            }
            return Speech.Model(.object(json))
        }
        let models = [
            m("active", size: 300, active: true),
            m("small", size: 100, state: "downloadable", errors: ["en": 3.8, "fr": 7], wait: 2, cpu: 1),
            m("fast", size: 200, errors: ["en": 3.2, "fr": 9], wait: 1, cpu: 3),
            m("pending", size: 400, state: "verifying", languages: ["en"]),
        ]
        func ids(_ search: String) -> [String] {
            Speech.filterModels(models, search: search, languages: ["en", "fr"], downloadedOnly: true, sort: "size", accuracyLanguage: "en",
                                benchmarkTier: "accelerated").map(\.id)
        }
        #expect(ids("  LOCAL  ") == ["fast", "active"])
        #expect(ids("fast") == ["fast"])
        #expect(ids("small") == [])
        #expect(Speech.orderLanguages(["sw", "de", "xx", "en", "aa"], preferred: ["de"], name: { $0 }) == ["de", "en", "sw", "aa", "xx"])
    }

    @Test func downloadOutcomeAndOlderWireShapes() {
        let installed: JSONValue = .object(["models": .array([.object(["id": .string("m"), "state": .string("installed"), "active": .bool(false)])])])
        #expect(Speech.downloadOutcome(installed, modelId: "m") == "needs-selection")
        #expect(Speech.downloadOutcome(.object(["models": .array([]), "cancelled": .bool(true)]), modelId: "m") == "incomplete")
        // The older catalog sends a scalar `secondsPer30s` with `cpuSecondsPer30s` beside it.
        let old = Speech.Model(.object(["id": .string("o"), "benchmark": .object(["accuracy": .object([:]), "secondsPer30s": .number(2),
                                                                                  "cpuSecondsPer30s": .number(5)])]))
        #expect(old.seconds("accelerated") == 2 && old.seconds("cpu") == 5)
        // A status without `benchmarkTier` derives it from the hardware.
        #expect(Speech.Status(.object(["supported": .bool(true), "acceleration": .string("auto")])).benchmarkTier == "cpu")
        #expect(Speech.preferredLanguages(["de-CH", "en_US"]) == ["de", "en"])
    }
}
