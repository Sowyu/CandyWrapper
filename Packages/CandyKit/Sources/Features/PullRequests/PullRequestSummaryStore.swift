import Foundation
import T3Protocol

/// The newest summary of each pull request any read has seen, so a linked row, its tab and the thread details show
/// the latest status instead of the snapshot saved with the link (`useSharedPullRequestSummary`, #46815, #48696 at
/// 6360). Main actor only; views listen for `changed`.
@MainActor
public final class PullRequestSummaryStore {
    public static let shared = PullRequestSummaryStore()
    public static let changed = Notification.Name("PullRequestSummaryStore.changed")
    /// `UNDATED_PULL_REQUEST_UPDATED_AT`: saved links without a date are seeded with the epoch.
    public static let undated = "1970-01-01T00:00:00.000Z"
    // ponytail: never trimmed, one small entry per pull request seen this run; add an LRU cap if lists grow huge
    private var entries: [String: PullRequestListEntry] = [:]
    private static let cap = 5_000

    static func key(host: String, repository: String, number: Int) -> String {
        ThreadPullRequestKey(host: host, repository: repository, number: number).id
    }

    public func summary(host: String, repository: String, number: Int) -> PullRequestListEntry? {
        entries[Self.key(host: host, repository: repository, number: number)]
    }

    public func summary(_ link: ThreadPullRequestLink) -> PullRequestListEntry? {
        summary(host: link.host, repository: link.repository, number: link.number)
    }

    /// Records reads; an older answer never replaces a newer one.
    public func observe(_ list: [PullRequestListEntry]) {
        var moved = false
        for e in list.prefix(Self.cap) {
            let k = Self.key(host: e.host, repository: e.repository, number: e.number)
            if let old = entries[k], old.updatedAt > e.updatedAt { continue }
            if entries[k] != e { entries[k] = e; moved = true }
        }
        if moved { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    /// A detail read. The detail carries no review decision, so the last list read's stays.
    public func observe(_ d: PullRequestDetail, host: String) {
        let old = summary(host: host, repository: d.repository, number: d.number)
        let e = PullRequestListEntry(provider: d.provider, host: host, projectId: d.projectId, projectTitle: d.projectTitle,
                                     repository: d.repository, number: d.number, title: d.title, url: d.url, author: d.author,
                                     headBranch: d.headBranch, baseBranch: d.baseBranch, state: d.state, isDraft: d.isDraft,
                                     mergeability: d.mergeability, additions: d.additions, deletions: d.deletions,
                                     createdAt: d.createdAt, updatedAt: d.updatedAt, labels: d.labels,
                                     reviewDecision: old?.reviewDecision, checksState: PullRequestDetailLogic.checksState(d.checks))
        observe([e])
    }

    /// `linkedPullRequestRowDetails`: the live summary wins over the saved snapshot, and an undated summary keeps
    /// the snapshot's date.
    public static func merged(_ link: ThreadPullRequestLink, summary s: PullRequestListEntry?) -> PullRequestListEntry? {
        let snap = link.snapshot
        guard s != nil || snap != nil else { return nil }
        var e = PullRequestListEntry(provider: s?.provider ?? "github", host: link.host, projectId: s?.projectId ?? "",
                                     repository: link.repository, number: link.number,
                                     title: s?.title ?? snap?.title ?? link.repository, url: link.url, author: nil,
                                     headBranch: s?.headBranch ?? snap?.headBranch ?? "", baseBranch: s?.baseBranch ?? snap?.baseBranch ?? "",
                                     state: s?.state ?? snap?.state.rawValue ?? "open", isDraft: s?.isDraft ?? snap?.isDraft ?? false,
                                     mergeability: s?.mergeability ?? snap?.mergeability ?? "unknown",
                                     additions: s?.additions ?? snap?.additions ?? 0, deletions: s?.deletions ?? snap?.deletions ?? 0,
                                     updatedAt: s.flatMap { $0.updatedAt == undated || $0.updatedAt.isEmpty ? nil : $0.updatedAt }
                                        ?? snap?.updatedAt?.raw ?? "",
                                     reviewDecision: s != nil ? s?.reviewDecision : snap?.reviewDecision,
                                     checksState: s != nil ? s?.checksState : snap?.checksState)
        if let s { e.author = s.author }
        else if case .object(let o)? = snap?.author, let login = o["login"]?.stringValue {
            e.author = PullRequestActor(login: login, name: o["name"]?.stringValue, avatarUrl: o["avatarUrl"]?.stringValue)
        }
        return e
    }
}
