import Foundation

/// Picking speech models: the benchmark badges and the model first-run setup offers (shared/src/speech.ts:28-169 at 6347).
extension Speech {
    /// `speechRecommendationPolicy.json`.
    enum Policy {
        static let freeWaitSeconds = 3.0, waitWeight = 0.5, overallMaxWaitSeconds = 5.0
        static let maxLanguageErrorPercent = 20.0, accurateMaxWaitSeconds = 10.0, fastMaxWaitSeconds = 4.0
    }

    /// "recommended", "faster" or "accurate".
    public enum Role: String, Sendable { case recommended, faster, accurate }

    /// `recommendSpeechModels`: reference accuracy and speed picks. No language, no tier or no complete measurement
    /// means no badge. Returns roles by model id.
    public static func recommend(_ models: [Model], languages: [String], tier: String?) -> [(id: String, role: Role)] {
        var wanted: [String] = []
        for l in languages where !wanted.contains(l) { wanted.append(l) }
        guard !wanted.isEmpty, let tier else { return [] }
        struct Scored { var id: String, error: Double, worst: Double, wait: Double, cost: Double }
        let scored: [Scored] = models.compactMap { model in
            guard wanted.allSatisfy(model.languages.contains) else { return nil }
            let errors = wanted.map { model.errorPercent[$0] }
            guard let wait = model.seconds(tier), wait.isFinite, wait >= 0,
                  errors.allSatisfy({ $0 != nil && $0!.isFinite && $0! >= 0 }) else { return nil }
            let measured = errors.map { $0! }
            let error = exp(measured.reduce(0) { $0 + log($1) } / Double(measured.count))
            return Scored(id: model.id, error: error, worst: measured.max()!, wait: wait,
                          cost: error + Policy.waitWeight * max(0, wait - Policy.freeWaitSeconds))
        }
        guard !scored.isEmpty else { return [] }
        let useful = scored.filter { $0.worst < Policy.maxLanguageErrorPercent }
        let pool = useful.isEmpty ? scored : useful
        func lowest(_ items: [Scored], _ score: (Scored) -> Double) -> Scored? {
            items.reduce(nil) { best, item in best == nil || score(item) < score(best!) ? item : best }
        }
        let withinBudget = pool.filter { $0.wait <= Policy.overallMaxWaitSeconds }
        let best = useful.isEmpty
            ? lowest(pool) { $0.worst + $0.error / 1000 }!
            : lowest(withinBudget.isEmpty ? pool : withinBudget) { $0.cost }!
        let quicker = pool.filter { $0.wait < best.wait }
        let fast = useful.isEmpty ? nil
            : lowest(quicker.filter { $0.wait <= Policy.fastMaxWaitSeconds }) { $0.error } ?? lowest(quicker) { $0.wait + $0.error / 1000 }
        let accurate = useful.isEmpty ? nil
            : lowest(pool.filter { $0.error < best.error && $0.wait <= Policy.accurateMaxWaitSeconds }) { $0.error }
        var roles: [(id: String, role: Role)] = []
        for (model, role) in [(best, Role.recommended), (fast, .faster), (accurate, .accurate)] {
            if let model, !roles.contains(where: { $0.id == model.id }) { roles.append((model.id, role)) }
        }
        return roles
    }

    /// `chooseSetupSpeechModel`: the selected model, else the benchmark pick, else any model the server would really
    /// transcribe the person's language with. With Auto and no preferred language, only the selected model.
    public static func chooseSetupModel(_ models: [Model], selectedModelId: String, intent: String, preferred: [String],
                                        benchmarkTier: String?) -> (model: Model, language: String?, recommended: Bool)? {
        if intent == "auto", preferred.isEmpty {
            return models.first { $0.id == selectedModelId }.map { ($0, nil, false) }
        }
        for language in intent == "auto" ? preferred : [intent] {
            let capable = models.filter { model in
                let effective = effectiveLanguage(languages: model.languages, detects: model.supportsLanguageDetection, intent: intent)
                return effective == language || (effective == "auto" && model.languages.contains(language))
            }
            let recommendedId = recommend(capable, languages: [language], tier: benchmarkTier).first?.id
            if let model = capable.first(where: { $0.id == selectedModelId }) ?? capable.first(where: { $0.id == recommendedId }) ?? capable.first {
                return (model, language, model.id == recommendedId)
            }
        }
        return nil
    }

    /// `getSpeechModelDownloadOutcome` (client-runtime voice-input/environment.ts:292-300): "incomplete",
    /// "already-selected" or "needs-selection".
    public static func downloadOutcome(_ reply: JSONValue?, modelId: String) -> String {
        guard let reply, reply["cancelled"]?.boolValue != true,
              let model = Model.list(reply).first(where: { $0.id == modelId }), model.state == "installed" else { return "incomplete" }
        return model.active ? "already-selected" : "needs-selection"
    }

    /// `modelSortOrder` (speechModelBrowser.ts:6-11): the active model, installed, downloading, then the rest.
    static func sortOrder(_ model: Model) -> Int {
        if model.active { return 0 }
        if model.state == "installed" { return 1 }
        if model.state == "downloading" || model.state == "verifying" { return 2 }
        return 3
    }

    /// `filterSpeechModels`: models that speak every chosen language, match the search in name or description and,
    /// with `downloadedOnly`, are installed; sorted by "recommended", "size", "accuracy" or "speed".
    public static func filterModels(_ models: [Model], search: String, languages: [String], downloadedOnly: Bool, sort: String,
                                    accuracyLanguage: String, benchmarkTier: String?,
                                    recommendations: [(id: String, role: Role)]? = nil) -> [Model] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let roles = recommendations ?? recommend(models, languages: languages, tier: benchmarkTier)
        func score(_ m: Model) -> Double {
            switch sort {
            case "size": m.size
            case "accuracy": m.errorPercent[accuracyLanguage] ?? .infinity
            case "speed": benchmarkTier.flatMap { m.seconds($0) } ?? .infinity
            default: Double(sortOrder(m) * 4 + (roles.firstIndex { $0.id == m.id } ?? 3))
            }
        }
        let kept = models.filter { m in
            languages.allSatisfy(m.languages.contains) && (!downloadedOnly || m.state == "installed")
                && (query.isEmpty || (m.name + " " + m.description).lowercased().contains(query))
        }
        // A stable sort, like `toSorted`.
        return kept.enumerated().sorted { a, b in
            let (l, r) = (score(a.element), score(b.element))
            if l != r { return l < r }
            let (lo, ro) = (sortOrder(a.element), sortOrder(b.element))
            return lo != ro ? lo < ro : a.offset < b.offset
        }.map(\.element)
    }

    /// `commonLanguages` (SpeechModelComparison.tsx:7-36).
    static let commonLanguages = ["en", "zh", "hi", "es", "fr", "bn", "pt", "id", "ur", "ru", "de", "ja", "mr", "vi", "te", "sw",
                                  "ha", "tr", "tl", "ta", "jw", "ko", "am", "th", "it", "gu", "kn", "yo"]

    /// `orderSpeechLanguages`: the preferred languages, then the most spoken, then the rest by name.
    public static func orderLanguages(_ languages: [String], preferred: [String], name: (String) -> String) -> [String] {
        var order: [String] = []
        for code in preferred + commonLanguages where !order.contains(code) { order.append(code) }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return languages.sorted { l, r in
            let (a, b) = (rank[l] ?? order.count, rank[r] ?? order.count)
            return a != b ? a < b : name(l).localizedCompare(name(r)) == .orderedAscending
        }
    }

    /// `preferredSpeechLanguages`: the system's languages as bare codes, like ["en", "de"].
    public static func preferredLanguages(_ tags: [String] = Locale.preferredLanguages) -> [String] {
        tags.map { String($0.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "") }.filter { !$0.isEmpty }
    }
}
