import Foundation

/// Prompt links (packages/shared/src/promptLinks.ts, T3 3105 5fe7568e8): a link opens the app with a prompt ready
/// to send, and never sends it. CandyWrapper reads them on its own URL scheme, `<scheme>://new?...` and
/// `<scheme>://threads/<environmentId>/<threadId>?prompt=...`. The messages name CandyWrapper, not T3.
public enum PromptLinks {
    /// `PROMPT_LINK_MAX_PROMPT_LENGTH`, in UTF-16 units like JavaScript's `length`.
    public static let maxPromptLength = 8_000

    /// `PromptLinkRepository` (6347 shared/promptLinks.ts:7-14): a repository on a host CandyWrapper knows.
    public struct Repository: Equatable, Sendable {
        /// Lower case, without the port.
        public var host: String
        /// The path below the host as the link wrote it, like `owner/name`.
        public var path: String
        /// The browser URL, which also clones it.
        public var url: String
        public init(host: String, path: String, url: String) { self.host = host; self.path = path; self.url = url }
        public static func github(_ path: String) -> Repository { Repository(host: "github.com", path: path, url: "https://github.com/\(path)") }
        /// `promptLinkRepositoryName`: the host too, unless GitHub.
        public var displayName: String { host == "github.com" ? path : "\(host)/\(path)" }
    }

    /// `PromptLinkPullRequest`: the URL is the host's own, built below the repository URL.
    public struct PullRequest: Equatable, Sendable {
        public var repository: Repository
        public var number: Int
        public var url: String
        public init(_ repository: Repository, number: Int, url: String) { self.repository = repository; self.number = number; self.url = url }
    }

    /// `LinkedPrompt`: the prompt after hidden characters were removed, and how many there were.
    public struct Prompt: Equatable, Sendable {
        public var text: String
        public var hiddenCharacters: Int
        public init(text: String, hiddenCharacters: Int) { self.text = text; self.hiddenCharacters = hiddenCharacters }
    }

    /// `NewThreadLink`.
    public enum NewThread: Equatable, Sendable {
        case new(prompt: Prompt, repository: Repository?, provider: String?, model: String?)
        case pullRequest(PullRequest, prompt: Prompt?)
    }

    /// A link macOS handed the app (`promptLinkAppPath` for the app scheme), already read.
    public enum Link: Equatable, Sendable {
        case newThread(Result<NewThread, Failure>)
        case thread(environmentId: String, threadId: String, prompt: Result<Prompt?, Failure>)
    }

    public struct Failure: Error, Equatable, Sendable {
        public var message: String
        public init(_ message: String) { self.message = message }
    }

    /// `promptLinkAppPath` for `scheme://new` and `scheme://threads/<env>/<thread>`; nil for any other URL.
    public static func read(_ value: String, scheme: String) -> Link? {
        guard let c = URLComponents(string: value), c.scheme?.lowercased() == scheme.lowercased() else { return nil }
        let query = c.percentEncodedQuery ?? ""
        if c.host == "new", c.path.isEmpty || c.path == "/" { return .newThread(parseNewThread(query)) }
        guard c.host == "threads" else { return nil }
        let parts = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        let segments = parts.last == "" ? Array(parts.dropLast()) : Array(parts)
        guard segments.count == 2, let env = segments[0].removingPercentEncoding, let thread = segments[1].removingPercentEncoding,
              !env.isEmpty, !thread.isEmpty else { return nil }
        return .thread(environmentId: env, threadId: thread, prompt: parseThreadPrompt(query))
    }

    /// `parseNewThreadLink`.
    public static func parseNewThread(_ query: String) -> Result<NewThread, Failure> {
        let params = Self.params(query)
        let prompt: Prompt?
        switch readPrompt(params) {
        case .failure(let failure): return .failure(failure)
        case .success(let value): prompt = value
        }
        if let pr = first(params, "pr") {
            guard let pullRequest = parsePullRequest(pr) else { return .failure(Failure("This link names a pull request CandyWrapper cannot read.")) }
            return .success(.pullRequest(pullRequest, prompt: prompt))
        }
        guard let prompt else { return .failure(Failure("This link has no prompt.")) }
        let repo = first(params, "repo")
        let repository = repo.flatMap(parseRepository)
        if repo != nil, repository == nil { return .failure(Failure("This link names a repository CandyWrapper cannot read.")) }
        return .success(.new(prompt: prompt, repository: repository, provider: optional(params, "provider")?.lowercased(),
                             model: optional(params, "model")))
    }

    /// `parseThreadLinkPrompt`: nil when the link carries no prompt.
    public static func parseThreadPrompt(_ query: String) -> Result<Prompt?, Failure> { readPrompt(params(query)) }

    /// `sanitizeLinkedPrompt`: removes characters a reader cannot see, and counts them.
    public static func sanitize(_ raw: String) -> Prompt {
        var hidden = 0
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
        let visible = Array(normalized.unicodeScalars).filter { s in
            if isHidden(s.value) { hidden += 1; return false }
            return true
        }
        // A zero-width joiner is visible work only inside an emoji sequence, such as a family.
        var kept = String.UnicodeScalarView()
        for (i, s) in visible.enumerated() {
            if s.value == 0x200D {
                let before = i > 0 ? visible[i - 1].value : nil, after = i + 1 < visible.count ? visible[i + 1].value : nil
                guard isEmojiPart(before), isEmojiPart(after) else { hidden += 1; continue }
            }
            kept.append(s)
        }
        // A prompt of several lines keeps its first line's indentation, as a sent message does (promptLinks.ts at 6347, #50019).
        return Prompt(text: trimMessageText(String(kept)), hiddenCharacters: hidden)
    }

    /// `trimMessageText` (6316 packages/shared/src/model.ts:628-638, #49803): blank leading lines and trailing space go,
    /// but a message of several lines keeps its first line's indentation unless it starts with a slash command.
    /// `ComposerLogic.trimMessageText` forwards here.
    public static func trimMessageText(_ text: String) -> String {
        var trimmed = Substring(text)
        // `^\s*\n`: the leading whitespace up to its last line break.
        if let cut = trimmed.prefix(while: \.isWhitespace).lastIndex(where: \.isNewline) {
            trimmed = trimmed[trimmed.index(after: cut)...]
        }
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        let body = trimmed.drop(while: \.isWhitespace)
        // `^\/[^\s/]+(?:\s|$)`
        let command = body.dropFirst().prefix(while: { !$0.isWhitespace })
        let slash = body.first == "/" && !command.isEmpty && !command.contains("/")
        return trimmed.contains(where: \.isNewline) && !slash ? String(trimmed) : String(body)
    }

    /// `readRepository` (shared/promptLinks.ts:104-112): `owner/name` is short for GitHub, else a known host's URL.
    public static func parseRepository(_ value: String) -> Repository? {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let short = t.wholeMatch(of: /([^\/\s]+)\/([^\/\s]+)/) {
            return shortFormRepositoryURL(String(short.1), String(short.2)).flatMap(readRepository)
        }
        return readRepository(t)
    }

    /// `readPullRequest`: `owner/name/123` and `owner/name#123` are short for GitHub, else a known host's URL.
    static func parsePullRequest(_ value: String) -> PullRequest? {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let short = t.wholeMatch(of: /([^\/\s#]+)\/([^\/\s#]+)(?:\/|#)(\d+)/) else { return readPullRequest(t) }
        return shortFormRepositoryURL(String(short.1), String(short.2)).flatMap { readPullRequest("\($0)/pull/\(short.3)") }
    }

    /// `promptLinkSourceControl.repository` (client-runtime promptLinks.ts:75-101 at 6347): the repository a
    /// repository, page, commit or change request URL is in, on a host CandyWrapper knows.
    // ponytail: hosts are the built-in ones below; Bitbucket Data Center reads as unknown, add it when T3's source
    // control definitions get a Swift port.
    public static func readRepository(_ value: String) -> Repository? {
        guard let c = URLComponents(string: value), let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = c.host?.lowercased(), !host.isEmpty else { return nil }
        if host == "www.github.com" { host = "github.com" }
        // Cursor Origin's `repositoryUrlFromPage` (6360 source-control-cursor-origin definition.ts, 90d52b9829): a
        // cursor.com/codebase page is a repository on its git host.
        if host == "cursor.com" || host == "www.cursor.com" {
            guard let m = c.percentEncodedPath.firstMatch(of: /^\/codebase\/([^\/]+\/[^\/]+?)(?:\/(?:tree|blob|commits?|pulls?)(?:\/|$)|\/?$)/),
                  !m.1.split(separator: "/").contains(where: { $0.allSatisfy { $0 == "." } }) else { return nil }
            return Repository(host: "origin.cursor.com", path: String(m.1), url: "https://origin.cursor.com/\(m.1)")
        }
        // An issue's page reduces to its repository on some hosts; a link naming one is a mistake.
        guard let kind = HostKind(host), c.percentEncodedPath.range(of: #"/issues/\d+(?:/|$)"#, options: .regularExpression) == nil,
              var path = kind.repositoryPath(c.percentEncodedPath, host: host) else { return nil }
        // Azure's repository keys keep a `.git` the URL names; the other hosts drop it.
        if kind != .azure { path = path.replacing(/(?i)\.git$/, with: "") }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 2, !segments.contains(where: { $0.allSatisfy { $0 == "." } }) else { return nil }
        let port = c.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : $0 }
        // A link may say http, but the clone it offers always goes over https.
        return Repository(host: host, path: path, url: "https://\(port.map { "\(host):\($0)" } ?? host)/\(path)")
    }

    /// `promptLinkSourceControl.pullRequest`: the change request's repository and the host's own URL for it.
    public static func readPullRequest(_ value: String) -> PullRequest? {
        guard let repository = readRepository(value), let kind = HostKind(repository.host) else { return nil }
        let number = kind == .tanstack
            ? URLComponents(string: value)?.percentEncodedPath.firstMatch(of: HostKind.tanstackPullRequest).flatMap { Int($0.2) }
            : ChangeRequestURL.parse(value)?.number
        guard let number, number > 0 else { return nil }
        return PullRequest(repository, number: number, url: repository.url + kind.changeRequestRoute + String(number))
    }

    // MARK: Private

    /// `shortFormRepositoryUrl`: GitHub's owner and name rules.
    private static func shortFormRepositoryURL(_ owner: String, _ name: String) -> String? {
        let trimmed = name.replacing(/(?i)\.git$/, with: "")
        guard owner.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}/) != nil, trimmed.wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil,
              trimmed.wholeMatch(of: /\.+/) == nil else { return nil }
        return "https://github.com/\(owner)/\(trimmed)"
    }

    /// The built-in hosts `recognizeRemote` knows, with the routes `isRepositoryRoot` accepts below a repository.
    enum HostKind: Equatable {
        case github, gitcafe, gitlab, bitbucket, azure, forgejo, tanstack

        /// TanStack Source's `CHANGE_REQUEST_PATH`: the web spells the owner `@owner`, a clone URL may not.
        nonisolated(unsafe) static let tanstackPullRequest = /^\/(?:@|%40)?([^\/@%]+\/[^\/]+)\/pull\/(\d+)(?:\/|$)/

        init?(_ host: String) {
            let labels = host.split(separator: ".")
            if host == "source.tanstack.com" { self = .tanstack }
            else if host == "git.cafe" || host == "staging.git.cafe" { self = .gitcafe }
            else if host == "github.com" || host.hasSuffix(".ghe.com") || labels.contains("github") { self = .github }
            else if host == "gitlab.com" || labels.contains("gitlab") { self = .gitlab }
            else if host == "bitbucket.org" { self = .bitbucket }
            else if host == "dev.azure.com" || host.hasSuffix(".visualstudio.com") { self = .azure }
            else if host == "codeberg.org" || labels.contains("forgejo") || labels.contains("gitea") { self = .forgejo }
            else { return nil }
        }

        /// `changeRequestUrl`'s route below the repository URL.
        var changeRequestRoute: String {
            switch self {
            case .github, .tanstack: "/pull/"
            case .gitcafe, .forgejo: "/pulls/"
            case .gitlab: "/-/merge_requests/"
            case .bitbucket: "/pull-requests/"
            case .azure: "/pullrequest/"
            }
        }

        /// The repository path a URL path is in, or nil for a page that isn't a repository's.
        func repositoryPath(_ rawPath: String, host: String) -> String? {
            let path = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let segments = path.split(separator: "/").map(String.init)
            func owned(_ routes: [String: (ArraySlice<String>) -> Bool]) -> String? {
                if segments.count == 2 { return path }
                guard segments.count > 2, let accepts = routes[segments[2]], accepts(segments[3...]) else { return nil }
                return segments[0..<2].joined(separator: "/")
            }
            let any: (ArraySlice<String>) -> Bool = { !$0.isEmpty }
            let number: (ArraySlice<String>) -> Bool = { $0.first.flatMap { Int($0) } != nil }
            let sha: (ArraySlice<String>) -> Bool = { $0.first?.wholeMatch(of: /[0-9a-fA-F]{7,40}/) != nil }
            func group(_ regex: Regex<(Substring, Substring)>) -> String? { path.wholeMatch(of: regex).map { String($0.1) } }
            switch self {
            case .github: return owned(["tree": any, "blob": any, "pull": number, "commit": sha])
            case .gitcafe: return owned(["tree": any, "blob": any, "pulls": number])
            case .bitbucket: return owned(["src": any, "pull-requests": number, "commits": sha])
            case .azure: return group(/((?:[^\/]+\/)*_git\/[^\/]+)(?:\/pullrequest\/\d+(?:\/.*)?)?/)
            case .tanstack:
                // 27a4a4c80b: a pull request's repository is `@owner/name`, never the `.private` branch companion.
                if let m = rawPath.firstMatch(of: Self.tanstackPullRequest) {
                    return "@" + String(m.1).replacing(/(?i)\.private$/, with: "")
                }
                if let m = rawPath.firstMatch(of: /^\/(@[^\/@]+\/[^\/]+)\/(?:tree|blob)\/[^\/]/) { return String(m.1) }
                // The root, as `@owner/name`; the companion has no page of its own.
                guard segments.count == 2, segments[0].hasPrefix("@"), segments[1].range(of: #"(?i)\.private$"#, options: .regularExpression) == nil
                else { return nil }
                return path
            case .gitlab:
                guard let dash = path.range(of: "/-/") else { return path }
                let rest = path[dash.upperBound...].split(separator: "/").map(String.init)
                let routes: [String: (ArraySlice<String>) -> Bool] = ["tree": any, "blob": any, "merge_requests": number, "commit": sha]
                guard let first = rest.first, let accepts = routes[first], accepts(rest[1...]) else { return nil }
                return String(path[..<dash.lowerBound])
            case .forgejo:
                if let repository = group(/(.+)\/pulls\/\d+(?:\/.*)?/) ?? group(/(.+)\/commit\/[0-9a-fA-F]{7,40}(?:\/.*)?/) { return repository }
                // A Forgejo mounted below a path may name `src/branch/` itself, so only Codeberg's pages are cut.
                if host == "codeberg.org", let repository = group(/(.+?)\/src\/(?:branch|tag|commit)\/.+/) { return repository }
                return path
            }
        }
    }

    private static func readPrompt(_ params: [(String, String)]) -> Result<Prompt?, Failure> {
        guard let raw = first(params, "prompt") else { return .success(nil) }
        if raw.utf16.count > maxPromptLength {
            return .failure(Failure("This prompt is longer than 8,000 characters, so CandyWrapper did not open it."))
        }
        let prompt = sanitize(raw)
        if prompt.text.isEmpty, prompt.hiddenCharacters > 0 {
            return .failure(Failure("This prompt had only hidden characters, so it may be malicious. CandyWrapper did not open it."))
        }
        return .success(prompt.text.isEmpty ? nil : prompt)
    }

    /// `URLSearchParams`: `+` is a space, then percent decoding.
    private static func params(_ query: String) -> [(String, String)] {
        let q = query.hasPrefix("?") ? String(query.dropFirst()) : query
        return q.split(separator: "&").map { pair in
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            func decode(_ s: Substring) -> String {
                let spaced = s.replacingOccurrences(of: "+", with: " ")
                return spaced.removingPercentEncoding ?? spaced
            }
            return (decode(kv[0]), kv.count > 1 ? decode(kv[1]) : "")
        }
    }

    private static func first(_ params: [(String, String)], _ key: String) -> String? { params.first { $0.0 == key }?.1 }

    private static func optional(_ params: [(String, String)], _ key: String) -> String? {
        guard let v = first(params, key)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }

    /// `HIDDEN_CHARACTERS`: zero-width and bidi controls, tag and variation-selector blocks, and others that render as nothing.
    /// U+FE0E and U+FE0F stay, since emoji use them.
    private static func isHidden(_ v: UInt32) -> Bool {
        switch v {
        case 0x0000...0x0008, 0x000B, 0x000C, 0x000E...0x001F, 0x007F...0x009F, 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160,
             0x17B4, 0x17B5, 0x180B...0x180F, 0x200B, 0x200C, 0x200E, 0x200F, 0x202A...0x202E, 0x2060...0x206F, 0x3164,
             0xFE00...0xFE0D, 0xFEFF, 0xFFA0, 0xFFF0...0xFFFB, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE0FFF:
            true
        default: false
        }
    }

    /// `isEmojiPart`: pictographs, symbols, skin tones and the emoji presentation selector.
    private static func isEmojiPart(_ v: UInt32?) -> Bool {
        guard let v else { return false }
        return (0x1F000...0x1FAFF).contains(v) || (0x2190...0x2BFF).contains(v) || v == 0xFE0F
    }
}

// MARK: Resolution against what this client knows (packages/client-runtime/src/promptLinks.ts)

extension PromptLinks {
    /// `DEFAULT_HOSTED_APP_URL` (shared connectAuth.ts): copied links open on T3's hosted app, so anyone's T3 reads them.
    public static let hostedAppURL = "https://app.t3.codes"

    /// `promptLinkFor` after the caller trimmed the prompt (copyPromptLink.ts at 6316): nil when the prompt is over
    /// 8,000 UTF-16 units or has nothing visible.
    public static func newThreadLink(prompt: String, repository: String? = nil, provider: String? = nil, model: String? = nil) -> String? {
        guard prompt.utf16.count <= maxPromptLength, !sanitize(prompt).text.isEmpty else { return nil }
        var params = [("prompt", prompt)]
        if let repository { params.append(("repo", repository)) }
        if let provider, !provider.isEmpty {
            params.append(("provider", provider))
            if let model, !model.isEmpty { params.append(("model", model)) }
        }
        return hostedAppURL + "/new?" + params.map { formEncode($0.0) + "=" + formEncode($0.1) }.joined(separator: "&")
    }

    /// The `repo` value for a project's repository grouping key (`promptLinkRepositoryOf`, `buildNewThreadLink`):
    /// `owner/name` on GitHub, the repository's web URL on other hosts.
    public static func repositoryParameter(groupingKey: String) -> String? {
        let parts = groupingKey.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return parts[0].lowercased() == "github.com" ? parts[1] : "https://\(parts[0])/\(parts[1])"
    }

    /// `URLSearchParams` serialization: letters, digits and `*-._` stay, a space is `+`, the rest is UTF-8 percent escapes.
    static func formEncode(_ s: String) -> String {
        var out = ""
        for byte in s.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.unicodeScalars.append(Unicode.Scalar(byte))
            case UInt8(ascii: " "): out += "+"
            default: out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// `PROMPT_LINK_REPOSITORY_MIRRORS`: GitCafe syncs a repository two-way with GitHub under the same path, so a
    /// checkout cloned from git.cafe counts as the linked GitHub repository.
    static let repositoryMirrors = ["github.com": ["git.cafe", "staging.git.cafe"]]

    /// `findPromptLinkProjects`: `projects` come most recently active first. A fork matches only its own owner.
    public static func project(in projects: [ProjectShell], for repository: Repository) -> ProjectShell? {
        let hosts = [repository.host] + (repositoryMirrors[repository.host] ?? [])
        let keys = Set(hosts.map { ChangeRequestURL.canonicalRepositoryKey("\($0)/\(repository.path)".lowercased()) })
        // An archived checkout is never the link's project (#54944).
        return projects.first { p in
            p.archivedAt == nil && (p.repositoryIdentity.map { keys.contains(ChangeRequestURL.canonicalRepositoryKey($0.groupingKey.lowercased())) } ?? false)
        }
    }

    /// `findPromptLinkPullRequestThread`: the most recently updated thread linked to the pull request. A Forgejo or
    /// Azure DevOps Server port is part of the key, so a link on :3000 never opens a thread linked on :3001 (#53150).
    public static func thread(in threads: [ThreadShell], for pullRequest: PullRequest) -> ThreadShell? {
        func id(_ key: ThreadPullRequestKey, url: String) -> String { key.id + "@" + (ChangeRequestURL.parse(url)?.authority ?? "") }
        let key = id(ThreadPullRequestKey(host: pullRequest.repository.host, repository: pullRequest.repository.path, number: pullRequest.number),
                     url: pullRequest.url)
        var latest: ThreadShell?
        for thread in threads {
            if let latest, (thread.updatedAt.epochMs ?? 0) <= (latest.updatedAt.epochMs ?? 0) { continue }
            // Side chats inherit their parent's links but stay hidden.
            if thread.lineage.sideChat == true { continue }
            let keys: [String] = if let links = thread.pullRequests {
                ThreadPullRequests.visible(links).map { id($0.key, url: $0.url) }
            } else if let legacy = thread.linkedPullRequest {
                // `legacyThreadPullRequestKey`, short of its Azure DevOps authority rules.
                [id(ChangeRequestURL.parse(legacy.url)?.key ?? ThreadPullRequestKey(host: "github.com", repository: legacy.repository, number: legacy.number),
                    url: legacy.url)]
            } else { [] }
            if keys.contains(key) { latest = thread }
        }
        return latest
    }
}
