import Foundation
import T3Protocol

extension PublishedReleases {
    /// One small request that names both tracks. It sends nothing about the user or their servers.
    public static func fetch(session: URLSession = .shared) async throws -> Self {
        var request = URLRequest(url: URL(string: "https://registry.npmjs.org/-/package/t3/dist-tags")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("CandyWrapper", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try RuntimeStore.checkStatus(response, "checking T3 Code releases")
        let found = try JSONDecoder().decode(Self.self, from: data)
        guard found.latest != nil || found.nightly != nil else { throw URLError(.cannotParseResponse) }
        return found
    }
}

/// When to ask again without being told to: an hour after an answer, as often as T3's app looks for its own update
/// (DesktopUpdates.ts:71), and four minutes after a failure. Only app events ask, so an idle app sends nothing.
public struct ReleaseCheckSchedule: Sendable {
    public private(set) var next: Date
    public init(launchedAt: Date) { next = launchedAt.addingTimeInterval(15) }
    public func isDue(_ now: Date) -> Bool { now >= next }
    public mutating func finished(_ now: Date, succeeded: Bool) { next = now.addingTimeInterval(succeeded ? 3600 : 240) }
}
