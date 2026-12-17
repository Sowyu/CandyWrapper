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

    /// `preferredSpeechLanguages`: the system's languages as bare codes, like ["en", "de"].
    public static func preferredLanguages(_ tags: [String] = Locale.preferredLanguages) -> [String] {
        tags.map { String($0.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "") }.filter { !$0.isEmpty }
    }
}
