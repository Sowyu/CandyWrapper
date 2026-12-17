import Foundation

/// The newest T3 release on each track: npm's `latest` and `nightly` tags for the `t3` package, which T3's own
/// servers install from. A value that isn't a plain release of its track is dropped, because it ends up in an
/// update request and in a command the user copies.
public struct PublishedReleases: Decodable, Equatable, Sendable {
    public var latest: String?
    public var nightly: String?

    public init(latest: String? = nil, nightly: String? = nil) {
        self.latest = latest.flatMap { $0.wholeMatch(of: /\d+\.\d+\.\d+/) == nil ? nil : $0 }
        self.nightly = nightly.flatMap { $0.wholeMatch(of: /\d+\.\d+\.\d+-nightly\.\d{8}\.\d+/) == nil ? nil : $0 }
    }

    private enum CodingKeys: String, CodingKey { case latest, nightly }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(latest: try c.decodeIfPresent(String.self, forKey: .latest), nightly: try c.decodeIfPresent(String.self, forKey: .nightly))
    }
}
