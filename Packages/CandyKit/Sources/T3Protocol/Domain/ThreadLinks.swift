import Foundation

/// Thread-link ids stay as written, including percent escapes (shared/src/threadLinks.ts:16-42, 3814).
public struct ThreadLink: Sendable, Equatable {
    public var environmentId: String?
    public var threadId: String
    /// A hosted link's ids were already decoded once, so they never decode again (threadLinks.ts at 6347, #44661).
    public var hosted = false

    /// `DEFAULT_HOSTED_APP_URL` (4928 packages/shared/src/connectAuth.ts:10) plus `/threads/`.
    public static let hostedPrefix = "https://app.t3.codes/threads/"

    /// `parseThreadLinkHref(href, appOrigins)` (6360 shared/src/threadLinks.ts:218-256, e67464b51d): on an origin
    /// that serves T3 Code, like the message's own server, `/threads/<env>/<thread>` and `/<env>/<thread>` name
    /// threads too. Anything with a query or fragment, or under a route the app serves as something else, stays a web link.
    public init?(href: String, appOrigins: [String]) {
        let lower = href.prefix(6).lowercased()
        guard !href.hasPrefix(Self.hostedPrefix), !appOrigins.isEmpty, lower.hasPrefix("http:") || lower.hasPrefix("https:") else {
            self.init(href: href)
            return
        }
        guard let url = URLComponents(string: href), let origin = Self.origin(url),
              url.percentEncodedQuery?.isEmpty ?? true, url.percentEncodedFragment?.isEmpty ?? true,
              appOrigins.contains(where: { URLComponents(string: $0).flatMap(Self.origin) == origin }) else { return nil }
        var path = Substring(url.percentEncodedPath)
        if path.hasPrefix("/threads/") {
            path = path.dropFirst("/threads/".count)
        } else {
            path = path.dropFirst()
            if let slash = path.firstIndex(of: "/"), Self.nonThreadSegments.contains(String(path[..<slash])) { return nil }
        }
        self.init(hostedPath: path)
    }

    /// `NON_THREAD_SEGMENTS` (threadLinks.ts:218-227): first segments the web app or its server serve as something else.
    static let nonThreadSegments: Set<String> = ["api", "assets", "attachments", "draft", "mcp", "oauth", "projects", "settings"]

    /// `URL.origin` for http(s): scheme, lowercased host and a port only when it isn't the default.
    private static func origin(_ c: URLComponents) -> String? {
        guard let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host?.lowercased(), !host.isEmpty else { return nil }
        let port = c.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : $0 }
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    /// `parseHostedThreadLinkPath` (threadLinks.ts:203-216): `<env>/<thread>`, each escaped by the link itself,
    /// so these ids are percent-decoded.
    private init?(hostedPath: Substring) {
        let segments = hostedPath.split(separator: "/", omittingEmptySubsequences: false)
        // `HOSTED_SEGMENT` (threadLinks.ts at 6347, #44858): dots may sit inside an id, never at either end.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_%-.")
        guard segments.count == 2, segments.allSatisfy({ $0.first != "." && $0.last != "." && !$0.isEmpty
                                                          && $0.unicodeScalars.allSatisfy(allowed.contains) }),
              let env = segments[0].removingPercentEncoding, let thread = segments[1].removingPercentEncoding,
              !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !thread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        environmentId = env
        threadId = thread
        hosted = true
    }

    public init?(href: String) {
        if href.hasPrefix(Self.hostedPrefix) {
            guard let link = Self(hostedPath: href.dropFirst(Self.hostedPrefix.count)) else { return nil }
            self = link
            return
        } else if href.hasPrefix("t3-thread://v1/") {
            environmentId = nil
            threadId = String(href.dropFirst("t3-thread://v1/".count))
        } else if href.hasPrefix("t3-thread://v2/") {
            let path = href.dropFirst("t3-thread://v2/".count)
            guard let slash = path.firstIndex(of: "/") else { return nil }
            environmentId = String(path[..<slash])
            threadId = String(path[path.index(after: slash)...])
            guard environmentId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
        } else { return nil }
        guard !threadId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    }

    public var href: String {
        if let environmentId { return "t3-thread://v2/\(environmentId)/\(threadId)" }
        return "t3-thread://v1/\(threadId)"
    }
    public var lookupKey: String { environmentId == nil ? threadId : href }
    public var percentDecoded: Self? {
        guard !hosted, let decoded = threadId.removingPercentEncoding, decoded != threadId,
              !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var result = self
        result.threadId = decoded
        return result
    }
}

/// `orchestration.getThreadLinkMetadata` (4928 packages/contracts/src/rpc.ts:2019, orchestrationV2.ts:4010-4021, 4551-4554):
/// titles and projects of threads a chip names but the client hasn't loaded. Servers that serve it set the
/// `threadLinkMetadata` config flag (server.ts:725). Deleted and unknown ids are absent from the answer.
public struct ThreadLinkMetadata: Decodable, Hashable, Sendable {
    public static let method = "orchestration.getThreadLinkMetadata"
    public static let configFlag = "threadLinkMetadata"

    public var title: String
    public var projectId: ProjectId?

    public static func input(threadIds: [ThreadId]) -> JSONValue {
        .object(["threadIds": .array(threadIds.map { .string($0.rawValue) })])
    }

    /// The answer by thread id; entries that don't decode are skipped.
    public static func decode(_ value: JSONValue?) -> [ThreadId: ThreadLinkMetadata] {
        var out: [ThreadId: ThreadLinkMetadata] = [:]
        for (id, entry) in value?.objectValue ?? [:] {
            if let meta = try? entry.decode(as: ThreadLinkMetadata.self) { out[ThreadId(id)] = meta }
        }
        return out
    }
}

