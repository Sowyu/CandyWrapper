import Foundation

/// A pull request's review guide: a tour of the change in stops (6360 contracts/pullRequestReviewGuide.ts).
/// `pullRequests.reviewGuide` reads it, `pullRequests.generateReviewGuide` starts a run; both take a `PullRequestRef`.
public struct PullRequestReviewGuide: Codable, Hashable, Sendable {
    public static let readMethod = "pullRequests.reviewGuide"
    public static let generateMethod = "pullRequests.generateReviewGuide"

    public struct Attention: Codable, Hashable, Sendable {
        /// tradeoff, contract, product, risk or accessibility.
        public var kind: String
        public var note: String
    }
    public struct Excerpt: Codable, Hashable, Sendable {
        public var path: String
        /// "new" or "old".
        public var side: String
        public var start: Int
        public var end: Int
        public var caption: String
        public init(path: String, side: String, start: Int, end: Int, caption: String) { self.path = path; self.side = side; self.start = start; self.end = end; self.caption = caption }
    }
    public struct Note: Codable, Hashable, Sendable {
        public var path: String
        public var line: Int
        public var title: String
        public var body: String
        public init(path: String, line: Int, title: String, body: String) { self.path = path; self.line = line; self.title = title; self.body = body }
    }
    public struct File: Codable, Hashable, Sendable {
        public var path: String
        public var note: String?
        public init(path: String, note: String?) { self.path = path; self.note = note }
    }
    public struct Stop: Codable, Hashable, Sendable {
        public var title: String
        public var summary: String
        public var attention: Attention?
        public var excerpts: [Excerpt]
        public var files: [File]
        public var notes: [Note]
        public var questions: [String]
        public init(title: String, summary: String, attention: Attention?, excerpts: [Excerpt], files: [File], notes: [Note], questions: [String]) {
            self.title = title; self.summary = summary; self.attention = attention; self.excerpts = excerpts; self.files = files; self.notes = notes; self.questions = questions
        }
    }
    public var headSha: String
    public var generatedAt: String
    public var stops: [Stop]
    public init(headSha: String, generatedAt: String, stops: [Stop]) { self.headSha = headSha; self.generatedAt = generatedAt; self.stops = stops }
}

/// `PullRequestReviewGuideResult`: the saved guide, the latest run, and the head it should match.
public struct PullRequestReviewGuideResult: Decodable, Hashable, Sendable {
    public enum Run: Hashable, Sendable {
        case running(headSha: String)
        case failed(headSha: String, failedAt: String, detail: String)
    }
    public var guide: PullRequestReviewGuide?
    public var run: Run?
    public var currentHeadSha: String?

    public init(guide: PullRequestReviewGuide?, run: Run?, currentHeadSha: String?) {
        self.guide = guide; self.run = run; self.currentHeadSha = currentHeadSha
    }

    private enum Keys: String, CodingKey { case guide, run, currentHeadSha }
    private enum RunKeys: String, CodingKey { case _tag, headSha, failedAt, detail }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        // A guide from a newer server that this build can't read counts as none, not as a failed read.
        guide = try? c.decodeIfPresent(PullRequestReviewGuide.self, forKey: .guide)
        currentHeadSha = try c.decodeIfPresent(String.self, forKey: .currentHeadSha)
        if let r = try? c.nestedContainer(keyedBy: RunKeys.self, forKey: .run), let tag = try? r.decode(String.self, forKey: ._tag) {
            let head = (try? r.decode(String.self, forKey: .headSha)) ?? ""
            switch tag {
            case "Running": run = .running(headSha: head)
            case "Failed": run = .failed(headSha: head, failedAt: (try? r.decode(String.self, forKey: .failedAt)) ?? "",
                                         detail: String(((try? r.decode(String.self, forKey: .detail)) ?? "").prefix(20_000)))
            default: run = nil
            }
        } else { run = nil }
    }

    /// `reviewGuideState` (client-runtime reviewGuideTour.ts): running, written before the current head, or a
    /// failure for the current head.
    public var running: Bool { if case .running? = run { true } else { false } }
    public var stale: Bool { guard let guide, let currentHeadSha else { return false }; return guide.headSha != currentHeadSha }
    public var failure: String? {
        if case .failed(let head, _, let detail)? = run, head == currentHeadSha { return detail }
        return nil
    }
}
