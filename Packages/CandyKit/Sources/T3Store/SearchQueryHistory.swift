import Foundation

/// The sidebar's recent thread searches (6316 cr/searchQueryHistory.ts, #45130): trimmed, without repeats, newest
/// first, at most 10. T3 keeps them in `t3code:thread-search-history:v1`; this client keeps them in UserDefaults.
public enum SearchQueryHistory {
    public static let limit = 10
    public static let defaultsKey = "sidebar.threadSearchHistory"

    /// `rememberSearchQuery`: a blank query changes nothing.
    public static func remember(_ history: [String], _ value: String) -> [String] {
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history }
        return Array(([query] + history.filter { $0 != query }).prefix(limit))
    }

    /// `readSearchQueryHistory`: strings only, trimmed, blank and repeated ones dropped.
    public static func read(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        var seen = Set<String>()
        return Array(array.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(limit))
    }
}
