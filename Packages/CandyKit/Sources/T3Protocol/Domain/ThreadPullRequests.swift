import Foundation

// A thread's linked pull requests: link identity, URL parsing and the one-slot views (badge,
// current link, stack chains). Ports packages/shared/src/threadPullRequests.ts,
// changeRequestUrl.ts and apps/web/src/pullRequestReference.ts.

/// `ThreadPullRequestKey` (threadPullRequest.ts:89-94): host, repository path and number.
public struct ThreadPullRequestKey: Hashable, Sendable {
    public var host: String
    public var repository: String
    public var number: Int
    public init(host: String, repository: String, number: Int) { self.host = host; self.repository = repository; self.number = number }

    /// `normalizeThreadPullRequestKey` without Forgejo ports: lower case, Azure paths canonical.
    public var normalized: ThreadPullRequestKey {
        let canonical = ChangeRequestURL.canonicalRepositoryKey("\(host.trimmingCharacters(in: .whitespaces).lowercased())/\(repository.trimmingCharacters(in: .whitespaces).lowercased())")
        guard let slash = canonical.firstIndex(of: "/") else { return self }
        return ThreadPullRequestKey(host: String(canonical[..<slash]), repository: String(canonical[canonical.index(after: slash)...]), number: number)
    }

    /// `threadPullRequestKeyOf`.
    public var id: String { let n = normalized; return "\(n.host)/\(n.repository)#\(n.number)" }
}

extension ThreadPullRequestLink {
    public var key: ThreadPullRequestKey { ThreadPullRequestKey(host: host, repository: repository, number: number) }
}

extension ThreadShell {
    /// `branchPullRequest` unless the user unlinked it: unlinking leaves a tombstone, so it no longer stands in
    /// (6347 models.ts:385-391 and `isThreadPullRequestDismissed`, threadPullRequests.ts:423, #46662).
    public var shownBranchPullRequest: ThreadLinkedPullRequest? {
        guard let branch = branchPullRequest, let links = pullRequests else { return branchPullRequest }
        let tombstones = links.filter { $0.source == .stackDismissed }
        guard !tombstones.isEmpty else { return branch }
        let target = branch.url.lowercased(), parsed = ChangeRequestURL.parse(branch.url)?.key.id
        return tombstones.contains { $0.url.lowercased() == target || $0.key.id == parsed } ? nil : branch
    }
}

extension ThreadShell {
    /// `threadPullRequestsOf` as (number, key id, source) rows: the links, else the legacy link.
    fileprivate var linkKeys: [(number: Int, id: String, source: PullRequestLinkSource)] {
        if let links = pullRequests { return links.map { ($0.number, $0.key.id, $0.source) } }
        guard let linked = linkedPullRequest else { return [] }
        return [(linked.number, ChangeRequestURL.parse(linked.url)?.key.id ?? "\(linked.repository)#\(linked.number)", .manual)]
    }

    /// `withoutBranchPullRequestsLinkedElsewhere` (6360 client-runtime state/threadLifecycle.ts:30-46 and
    /// threadPullRequests.ts:37-75, #57983): threads in a project's own checkout all find the branch's pull request.
    /// Once one of them links it (stack layers don't count), the others drop it.
    public static func releasingBranchPullRequestsLinkedElsewhere(_ threads: [ThreadShell]) -> [ThreadShell] {
        guard threads.contains(where: { $0.worktreePath == nil && $0.branchPullRequest != nil }) else { return threads }
        var numbers: Set<String> = [], keys: Set<String> = []
        for thread in threads {
            for link in thread.linkKeys where link.source != .stack && link.source != .stackDismissed {
                numbers.insert("\(thread.projectId.rawValue)#\(link.number)")
                keys.insert("\(thread.projectId.rawValue) \(link.id)")
            }
        }
        guard !numbers.isEmpty else { return threads }
        var result = threads
        for i in result.indices {
            let thread = result[i]
            // The number alone rules out most branch pull requests without parsing their URLs.
            guard thread.worktreePath == nil, let pr = thread.branchPullRequest,
                  numbers.contains("\(thread.projectId.rawValue)#\(pr.number)"),
                  let key = ChangeRequestURL.parse(pr.url)?.key.id, keys.contains("\(thread.projectId.rawValue) \(key)"),
                  !thread.linkKeys.contains(where: { $0.id == key }) else { continue }
            result[i].branchPullRequest = nil
        }
        return result
    }
}

/// A change request named by its URL (`ChangeRequestLink`, changeRequestUrl.ts).
public enum ChangeRequestURL {
    public struct Link: Hashable, Sendable {
        public var host: String
        public var repository: String
        public var number: Int
        /// The host and port for Forgejo, and for Azure DevOps Server on a port.
        public var authority: String?
        public var key: ThreadPullRequestKey { ThreadPullRequestKey(host: host, repository: repository, number: number) }
    }

    /// `parseChangeRequestUrl`: the repository and number behind a change request URL on a host
    /// this can read, or nil for anything else.
    public static func parse(_ target: String) -> Link? {
        guard let url = URL(string: target), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let rawHost = url.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased()
        let path = url.path
        func claim(_ pattern: String) -> Link? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
                  let r1 = Range(m.range(at: 1), in: path), let r2 = Range(m.range(at: 2), in: path),
                  let number = Int(path[r2]), number > 0 else { return nil }
            return Link(host: host, repository: path[r1].lowercased(), number: number)
        }
        func isHost(_ apex: String, label: String? = nil) -> Bool {
            host == apex || host.hasSuffix("." + apex) || (label.map { host.split(separator: ".").contains(Substring($0)) } ?? false)
        }
        func matches(_ pattern: String) -> Bool { path.range(of: pattern, options: .regularExpression) != nil }
        // `url.host`: the port only when it isn't the scheme's default, as URL leaves it out then.
        let port = url.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : $0 }
        let authority = port.map { "\(host):\($0)" } ?? host
        if host == "git.cafe" || host == "staging.git.cafe" {
            if let link = claim(#"^/([^/]+/[^/]+)/pulls/(\d+)(?:/|$)"#) { return link }
        } else {
            if isHost("github.com", label: "github"), let link = claim(#"^/([^/]+/[^/]+)/pull/(\d+)(?:/|$)"#) { return link }
            let forgejo = #"^/([^/]+(?:/[^/]+)+)/pulls/(\d+)(?:/|$)"#
            if matches(forgejo) {
                guard var link = claim(forgejo) else { return nil }
                link.authority = authority
                return link
            }
            let gitlab = #"^/([^/]+(?:/[^/]+)+)/-/merge_requests/(\d+)(?:/|$)"#
            if matches(gitlab) { return claim(gitlab) }
            if isHost("bitbucket.org", label: "bitbucket"), let link = claim(#"^/([^/]+/[^/]+)/pull-requests/(\d+)(?:/|$)"#) { return link }
        }
        // Azure DevOps Server runs on any host; the `_git` pull request route names it.
        guard var link = claim(#"^/((?:[^/]+/)*_git/[^/]+)/pullrequest/(\d+)(?:/|$)"#) else { return nil }
        if port != nil { link.authority = authority }
        return link
    }

    /// `changeRequestUrlFor`: the web URL a host writes for a change request.
    public static func url(kind: String?, host: String, repository: String, number: Int) -> String? {
        switch kind {
        case "github": "https://\(host)/\(repository)/pull/\(number)"
        case "forgejo", "gitcafe": "https://\(host)/\(repository)/pulls/\(number)"
        case "gitlab": "https://\(host)/\(repository)/-/merge_requests/\(number)"
        case "bitbucket": "https://\(host)/\(repository)/pull-requests/\(number)"
        case "azure-devops": "https://\(canonicalRepositoryKey("\(host)/\(repository)".lowercased()))/pullrequest/\(number)"
        default: nil
        }
    }

    /// `canonicalRepositoryKey` (shared/sourceControl.ts:302-312): Azure's older URL shapes.
    public static func canonicalRepositoryKey(_ key: String) -> String {
        var out = key
        for (pattern, template) in [(#"^(?:ssh\.dev\.azure\.com|vs-ssh\.visualstudio\.com)/v3/([^/]+)/([^/]+)/([^/]+)$"#, "dev.azure.com/$1/$2/_git/$3"),
                                    (#"^([^.]+)\.visualstudio\.com/(?:defaultcollection/)?([^/]+)/_git/([^/]+)$"#, "dev.azure.com/$1/$2/_git/$3")] {
            out = out.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return out
    }

    /// `parsePullRequestReference` (pullRequestReference.ts:41-79): a URL, `#123`, `123` or a
    /// checkout command, normalized to the URL or the bare number.
    public static func reference(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        func first(_ pattern: String, _ s: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: s) else { return nil }
            return String(s[r])
        }
        var normalized = trimmed
        // Each host's `CHECKOUT_COMMAND` at 6347: gh co (#57675), fj pr (#50518) and cafe pr (#50453).
        let commands = [#"^(?:(?:fj|gt)\s+pr|tea\s+(?:pr|pulls?))\s+(?:checkout|co)\s+(.+)$"#, #"^gh\s+(?:pr\s+(?:checkout|co)|co)\s+(.+)$"#,
                        #"^glab\s+mr\s+checkout\s+(.+)$"#, #"^cafe\s+pr\s+checkout\s+(\S.*)$"#, #"^origin\s+pr\s+checkout\s+(.+)$"#,
                        #"^src\s+pr\s+checkout\s+(.+)$"#]
        if let arg = commands.lazy.compactMap({ first($0, trimmed) }).first {
            normalized = arg.trimmingCharacters(in: .whitespaces)
        } else if let args = first(#"^az\s+repos\s+pr\s+checkout\s+(.+)$"#, trimmed) {
            let parts = args.split(whereSeparator: \.isWhitespace).map(String.init)
            var id: String?
            for (i, part) in parts.enumerated() {
                if part == "--id" || part == "-i" { id = i + 1 < parts.count ? parts[i + 1] : nil; break }
                if part.hasPrefix("--id=") { id = String(part.dropFirst(5)); break }
            }
            normalized = id ?? parts.first { !$0.hasPrefix("-") } ?? ""
        }
        guard !normalized.isEmpty else { return nil }
        let urlPatterns = [#"^https?://[^/\s]+/(?:[^/\s]+/)+[^/\s]+/pulls/(\d+)(?:[/?#].*)?$"#,
                           #"^https://github\.com/[^/\s]+/[^/\s]+/pull/(\d+)(?:[/?#].*)?$"#,
                           #"^https://[^/\s]*gitlab[^/\s]*/.+/-/merge_requests/(\d+)(?:[/?#].*)?$"#,
                           #"^https://(?:dev\.azure\.com/[^/\s]+/[^/\s]+|[^/\s]+\.visualstudio\.com/[^/\s]+)/_git/[^/\s]+/pullrequest/(\d+)(?:[/?#].*)?$"#]
        if urlPatterns.contains(where: { first($0, normalized) != nil }) || parse(normalized) != nil { return normalized }
        return first(#"^#?(\d+)$"#, normalized)
    }
}

/// The one-slot views of a thread's links (threadPullRequests.ts).
public enum ThreadPullRequests {
    /// `visibleThreadPullRequests`: tombstoned stack members stay hidden.
    public static func visible(_ links: [ThreadPullRequestLink]) -> [ThreadPullRequestLink] {
        links.filter { $0.source != .stackDismissed }
    }

    /// `threadPullRequestSearchTerms` (6347 threadPullRequests.ts:57-120): `#n`, `repo#n` and the URL of
    /// the branch's pull request and each visible link, else of the legacy link. Only the newest three
    /// links add their titles. A link to the branch's own pull request, found by host, repository and
    /// number since it can be a comment or files-tab URL, stands in for it and keeps its title
    /// (#44495, #46814, #47471).
    public static func searchTerms(_ thread: ThreadShell) -> [String] {
        searchPullRequests(thread).flatMap { ["#\($0.number)"] + $0.references + ($0.title.map { [$0] } ?? []) }
    }

    /// `ThreadSearchPullRequest`: `references` are `owner/repo#123` and URLs, matched only by a whole query.
    public struct SearchPullRequest: Sendable, Equatable {
        public var number: Int
        public var title: String?
        public var references: [String]
    }

    /// `threadSearchPullRequests` (6347 threadPullRequests.ts:57-108).
    public static func searchPullRequests(_ thread: ThreadShell) -> [SearchPullRequest] {
        func entry(_ number: Int, _ repository: String, _ url: String, _ title: String?) -> SearchPullRequest {
            SearchPullRequest(number: number, title: title, references: ["\(repository)#\(number)", url])
        }
        let branchPR = thread.shownBranchPullRequest
        let branch = branchPR.map { [entry($0.number, $0.repository, $0.url, nil)] } ?? []
        guard let links = thread.pullRequests, !links.isEmpty else {
            return branch + (thread.linkedPullRequest.map { [entry($0.number, $0.repository, $0.url, nil)] } ?? [])
        }
        let indexed = Array(visible(links).enumerated())
        let newestFirst: [ThreadPullRequestLink] = indexed.sorted { a, b in
            let l = activity(a.element), r = activity(b.element)
            return l != r ? l > r : a.offset < b.offset
        }.map(\.element)
        func host(_ url: String) -> String? { PreviewURL.host(of: url)?.lowercased() }
        var branchLink: ThreadPullRequestLink?
        if let b = branchPR, let h = host(b.url) {
            // Tombstones count too, so an unlinked branch PR stays out of search.
            branchLink = links.first { $0.number == b.number && $0.repository.lowercased() == b.repository.lowercased() && host($0.url) == h }
        }
        var out = branchLink == nil ? branch : []
        for (index, link) in newestFirst.enumerated() {
            var result = entry(link.number, link.repository, link.url, index < 3 ? link.snapshot?.title : nil)
            if let branchPR, let branchLink, link.key.id == branchLink.key.id, link.url != branchPR.url { result.references.append(branchPR.url) }
            out.append(result)
        }
        return out
    }

    private static func isOpen(_ link: ThreadPullRequestLink) -> Bool { link.snapshot == nil || link.snapshot?.state == .open }

    private static func ms(_ t: T3Timestamp?) -> Double { t?.epochMs.map(Double.init) ?? 0 }
    /// The latest of a link's updates (`activityAt`, `latestUpdatedAt`).
    private static func activity(_ l: ThreadPullRequestLink) -> Double { ms(l.snapshot?.updatedAt ?? l.linkedAt) }
    private static func linkedMs(_ l: ThreadPullRequestLink) -> Double { ms(l.linkedAt) }

    public struct Chain: Sendable, Equatable {
        public var native: Bool
        /// Bottom to top.
        public var layers: [ThreadPullRequestLink]
        public var depths: [Int]
        var fromTop: [ThreadPullRequestLink] {
            layers.indices.sorted { depths[$0] != depths[$1] ? depths[$0] > depths[$1] : $0 > $1 }.map { layers[$0] }
        }
    }

    /// `resolveThreadPullRequestChains`: native stacks first, then links chained base to head
    /// within one repository; a link that chains to nothing is its own chain.
    public static func chains(_ links: [ThreadPullRequestLink]) -> [Chain] {
        let shown = visible(links)
        var chains: [Chain] = []
        var placed = Set<String>()
        var nativeOrder: [String] = []
        var native: [String: [ThreadPullRequestLink]] = [:]
        for link in shown {
            guard let stack = link.stack else { continue }
            let n = link.key.normalized
            let k = "\(n.host)/\(n.repository)#stack:\(stack.id)"
            if native[k] == nil { nativeOrder.append(k) }
            native[k, default: []].append(link)
        }
        for k in nativeOrder {
            var members = native[k]!
            let order = Dictionary(members[0].stack!.layers.enumerated().map { ($0.element.number, $0.offset) }, uniquingKeysWith: { a, _ in a })
            members.sort { (order[$0.number] ?? 0) < (order[$1.number] ?? 0) }
            members.forEach { placed.insert($0.key.id) }
            chains.append(Chain(native: true, layers: members, depths: Array(members.indices)))
        }
        let remaining = shown.filter { !placed.contains($0.key.id) }
        func branchKey(_ link: ThreadPullRequestLink, _ branch: String) -> String {
            let n = link.key.normalized
            return "\(n.host)/\(n.repository):\(branch)"
        }
        // nil: a reused head name, which cannot name a parent.
        var byHead: [String: ThreadPullRequestLink?] = [:]
        for link in remaining {
            guard let snap = link.snapshot else { continue }
            let k = branchKey(link, snap.headBranch)
            byHead[k] = byHead[k] != nil ? .some(nil) : .some(link)
        }
        func parent(_ link: ThreadPullRequestLink) -> ThreadPullRequestLink? {
            guard let snap = link.snapshot, let entry = byHead[branchKey(link, snap.baseBranch)], let p = entry else { return nil }
            return p
        }
        var children: [String: [ThreadPullRequestLink]] = [:]
        for link in remaining {
            if let p = parent(link), p.key.id != link.key.id { children[p.key.id, default: []].append(link) }
        }
        for base in remaining where parent(base) == nil || parent(base)?.key.id == base.key.id {
            var layers: [ThreadPullRequestLink] = [], depths: [Int] = []
            var pending: [(ThreadPullRequestLink, Int)] = [(base, 0)]
            while let (link, depth) = pending.popLast() {
                guard placed.insert(link.key.id).inserted else { continue }
                layers.append(link); depths.append(depth)
                for child in (children[link.key.id] ?? []).reversed() { pending.append((child, depth + 1)) }
            }
            if !layers.isEmpty { chains.append(Chain(native: false, layers: layers, depths: depths)) }
        }
        for link in remaining where !placed.contains(link.key.id) {
            if placed.insert(link.key.id).inserted { chains.append(Chain(native: false, layers: [link], depths: [0])) }
        }
        return chains
    }

    /// `resolveThreadCurrentPullRequestLink`: open work first, the top open layer of a chain;
    /// a finished chain points at its top, unrelated finished links at the latest updated.
    public static func current(_ links: [ThreadPullRequestLink]) -> ThreadPullRequestLink? {
        let shown = visible(links)
        guard !shown.isEmpty else { return nil }
        let open = shown.filter(isOpen)
        if open.count == 1 { return open[0] }
        let all = chains(shown)
        if open.count > 1 {
            let openChains: [[ThreadPullRequestLink]] = all.map { $0.fromTop.filter(isOpen) }.filter { !$0.isEmpty }
            let newest = openChains.max { a, b in (a.map(linkedMs).max() ?? 0) < (b.map(linkedMs).max() ?? 0) }
            return newest?.first
        }
        if all.count == 1 { return all[0].fromTop.first }
        return shown.max { activity($0) < activity($1) }
    }

    /// `ThreadPullRequestBadge` (threadPullRequests.ts:281-309).
    public struct Badge: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case stack(layers: Int), pullRequest(others: Int) }
        public var kind: Kind
        /// open, closed, merged or draft.
        public var state: String
    }

    public static func badge(_ links: [ThreadPullRequestLink]?) -> Badge? {
        let shown = visible(links ?? [])
        guard !shown.isEmpty else { return nil }
        let states = shown.map { $0.snapshot?.state.rawValue ?? "open" }
        let state = shown.allSatisfy({ $0.snapshot?.state == .open && $0.snapshot?.isDraft == true }) ? "draft"
            : states.contains("open") ? "open" : states.allSatisfy({ $0 == "merged" }) ? "merged" : "closed"
        if shown.count > 1 && chains(shown).count == 1 { return Badge(kind: .stack(layers: shown.count), state: state) }
        return Badge(kind: .pullRequest(others: shown.count - 1), state: state)
    }

    /// One line of a thread's pull request list (`pullRequestListLines`): newest chain first, each
    /// read bottom to top with its depth.
    public struct Line: Equatable, Sendable {
        public var link: ThreadPullRequestLink
        public var depth: Int
        public var stackSize: Int?
        /// A host's native stack ("stack") rather than a base-branch chain ("chain").
        public var native = false
        /// Which chain the line is part of (`chainKey`), so a sort moves a stack as one.
        public var chain = 0
    }

    public static func lines(_ links: [ThreadPullRequestLink]) -> [Line] {
        let ordered = chains(links).enumerated().sorted { a, b in
            let l = a.element.layers.map(activity).max() ?? 0, r = b.element.layers.map(activity).max() ?? 0
            return l != r ? l > r : a.offset < b.offset
        }.map(\.element)
        return ordered.enumerated().flatMap { index, chain in
            chain.layers.enumerated().map { Line(link: $0.element, depth: chain.depths[$0.offset], stackSize: $0.offset == 0 && chain.layers.count > 1 ? chain.layers.count : nil,
                                                 native: chain.native, chain: index) }
        }
    }

    /// `openFirstPullRequestListLines` (6360 client-runtime threadPullRequests.ts:161-169): chains with an open
    /// layer (or one the host hasn't answered for) first, each group in `lines` order.
    public static func openFirstLines(_ links: [ThreadPullRequestLink]) -> [Line] {
        let all = lines(links)
        let open = Set(all.filter { $0.link.snapshot == nil || $0.link.snapshot?.state == .open }.map(\.chain))
        return all.filter { open.contains($0.chain) } + all.filter { !open.contains($0.chain) }
    }

    /// `LINKED_PULL_REQUEST_SORTS` (6316 client-runtime threadPullRequests.ts:61, #56038).
    public enum Sort: String, CaseIterable, Sendable {
        case ready, blocked, updated, number
        /// `LINKED_SORT_OPTIONS` (ThreadPullRequestsPanel.tsx:103-113, pullRequestListOptions.ts:55-58).
        public var label: String {
            switch self { case .ready: "Merge readiness"; case .blocked: "Blocked on me"; case .updated: "Recently updated"; case .number: "Number" }
        }
    }

    /// `pullRequestAuthorPriority` (threadPullRequests.ts:42-50): what needs its author first.
    public static func authorPriority(_ s: PullRequestSnapshot?) -> Int {
        guard let s else { return 4 }
        if s.state != .open { return 6 }
        if s.mergeability == "conflicting" { return 0 }
        if s.reviewDecision == "changes-requested" { return 1 }
        if s.checksState == "failing" { return 2 }
        if s.isDraft { return 3 }
        if s.checksState == "passing" && s.reviewDecision == "approved" { return 5 }
        return 4
    }

    /// `pullRequestMergeReadinessTier` (:52-59): what can merge first.
    static func readinessTier(_ s: PullRequestSnapshot?) -> Int {
        guard let s else { return 2 }
        if s.mergeability == "conflicting" { return 4 }
        if s.state != .open { return 3 }
        if s.isDraft { return 2 }
        if s.checksState == "passing" && s.reviewDecision == "approved" { return 0 }
        if s.checksState == "passing" { return 1 }
        return 2
    }

    /// `sortPullRequestListLines` (:66-98): stacks move whole, by their best line; Number groups by repository.
    // ponytail: ranks from the link's synced snapshot. T3 6316 overlays live statuses for Ready and Blocked
    // (ThreadPullRequestsPanel.tsx:511-539, 575-600), read from `sharedPullRequestSummaries`
    // (apps/web/src/state/pullRequests.ts:770-801): in-session list, detail and checks answers, summaries
    // saved in localStorage, the restored detail cache and pending edits, matched by fork-aware references.
    // Port that cache, saved across launches, when a stale snapshot sorts a pull request wrong.
    public static func sorted(_ lines: [Line], by sort: Sort) -> [Line] {
        guard sort != .updated else { return lines }
        func rank(_ line: Line) -> Int {
            switch sort {
            case .number: line.link.number
            case .blocked: authorPriority(line.link.snapshot)
            default: readinessTier(line.link.snapshot)
            }
        }
        var stacks: [[Line]] = []
        for line in lines {
            if let last = stacks.last?.first, last.chain == line.chain { stacks[stacks.count - 1].append(line) } else { stacks.append([line]) }
        }
        return stacks.enumerated().map { index, stack in
            (stack: stack, index: index, rank: stack.map(rank).min() ?? 0,
             repository: sort == .number ? "\(stack[0].link.host)/\(stack[0].link.repository)" : "")
        }.sorted { l, r in
            if l.repository != r.repository { return l.repository < r.repository }
            if l.rank != r.rank { return l.rank < r.rank }
            return l.index < r.index
        }.flatMap(\.stack)
    }

    /// `threadPullRequestLinkMode`: `multiple` with `threadPullRequests`, `single` with
    /// `threadPullRequestLinking`, else nil.
    public static func linkMode(multiple: Bool, single: Bool) -> String? { multiple ? "multiple" : single ? "single" : nil }
}

public extension ChangeRequestURL {
    /// A commit on a host (`CommitLink`, source-control-core definition.ts:419-432).
    struct Commit: Hashable, Sendable {
        public var host: String
        public var repository: String
        public var sha: String
        public var authority: String?
        /// The repository side as a change request link, for `RepositoryIdentity.owns`.
        public var repositoryLink: Link { Link(host: host, repository: repository, number: 1, authority: authority) }
    }

    /// `COMMIT_PATH` of each provider at 6360: the repository, then a full commit SHA.
    private static let commitPaths: [(provider: String, pattern: NSRegularExpression)] = [
        ("github", #"^/([^/]+/[^/]+)/(?:commit|pull/\d+/commits)/([0-9a-f]+)/?$"#),
        ("gitlab", #"^/([^/]+(?:/[^/]+)+)/-/commit/([0-9a-f]+)/?$"#),
        ("forgejo", #"^/([^/]+(?:/[^/]+)+)/commit/([0-9a-f]+)/?$"#),
        ("azure-devops", #"^/((?:[^/]+/)*_git/[^/]+)/commit/([0-9a-f]+)/?$"#),
        ("bitbucket", #"^/([^/]+/[^/]+)/commits/([0-9a-f]+)/?$"#),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: .caseInsensitive)) }

    /// `sourceControlClients.parseCommitUrl(url, provider)`: only the project's provider reads the link, as T3 does
    /// when it knows the repository's identity. Nil for anything but a full 40 or 64 digit SHA.
    static func parseCommit(_ target: String, provider: String) -> Commit? {
        guard let url = URL(string: target), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty,
              let pattern = commitPaths.first(where: { $0.provider == provider })?.pattern else { return nil }
        let path = url.path
        guard let m = pattern.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
              let r1 = Range(m.range(at: 1), in: path), let r2 = Range(m.range(at: 2), in: path) else { return nil }
        let sha = path[r2].lowercased()
        guard sha.count == 40 || sha.count == 64 else { return nil }
        let port = url.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : $0 }
        return Commit(host: host, repository: path[r1].lowercased(), sha: sha, authority: port.map { "\(host):\($0)" })
    }
}
