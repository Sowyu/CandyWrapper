import Foundation

/// `OrchestrationV2ShellSnapshot` (orchestrationV2.ts:1931-1942). The archived shell snapshot
/// has no `archivedThreads` key, so it decodes to `[]`.
public struct ShellSnapshot: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var snapshotSequence: Int
    public var threads: [ThreadShell]
    public var archivedThreads: [ThreadShell]
    public var projects: [ProjectShell]
    public var olderSettled: OlderSettledThreads?
    /// Client cache metadata. A new connection always replaces this cached shell before resuming.
    public var omissions: ShellOmissions?
    /// Per-environment cuts on a merged display shell. Never written to the environment cache.
    public var olderSettledByEnvironment: [String: OlderSettledThreads] = [:]
    public var partialEnvironmentIds: Set<String> = []

    public init(
        schemaVersion: Int, snapshotSequence: Int, threads: [ThreadShell] = [],
        archivedThreads: [ThreadShell] = [], projects: [ProjectShell] = [],
        olderSettled: OlderSettledThreads? = nil, omissions: ShellOmissions? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.snapshotSequence = snapshotSequence
        self.threads = threads
        self.archivedThreads = archivedThreads
        self.projects = projects
        self.olderSettled = olderSettled
        self.omissions = omissions
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, snapshotSequence, threads, archivedThreads, projects, olderSettled, omissions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        snapshotSequence = try c.decode(Int.self, forKey: .snapshotSequence)
        threads = try c.decode([ThreadShell].self, forKey: .threads)
        archivedThreads = try c.decodeIfPresent([ThreadShell].self, forKey: .archivedThreads) ?? []
        projects = try c.decodeIfPresent([ProjectShell].self, forKey: .projects) ?? []
        olderSettled = try c.decodeIfPresent(OlderSettledThreads.self, forKey: .olderSettled)
        omissions = try c.decodeIfPresent(ShellOmissions.self, forKey: .omissions)
    }
}

/// The HTTP shell (`OrchestrationV2ShellHttpSnapshot`, orchestrationV2.ts:2370-2374). A 4928 server adds
/// `projectIdentities`, a digest of its repository identities: a resume that names it back as `knownProjectIdentities`
/// isn't sent those identities again (state/shell.ts:703-707, server ShellStream.ts:126-141). Older servers omit it.
public struct ShellHttpSnapshot: Decodable, Sendable {
    public var snapshot: ShellSnapshot
    public var projectIdentities: String?

    private enum CodingKeys: String, CodingKey { case projectIdentities }

    /// 6316 sends it compact when asked (`OrchestrationV2ShellHttpSnapshot`, orchestrationV2.ts:2962-2974).
    public init(from decoder: Decoder) throws {
        let decoder = ShellWire.isCompact(decoder)
            ? try ShellWire.expanded(decoder) { _ in .snapshot(key: nil, emptyArrays: ["projects", "threads", "archivedThreads"]) }
            : decoder
        snapshot = try ShellSnapshot(from: decoder)
        projectIdentities = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .projectIdentities)
    }
}

/// T3 e57c093cdd, orchestrationV2.ts:2027-2031,3464-3492.
public struct OlderSettledThreads: Codable, Hashable, Sendable {
    public struct Count: Codable, Hashable, Sendable {
        public var projectId: ProjectId
        public var count: Int
        public init(projectId: ProjectId, count: Int) { self.projectId = projectId; self.count = count }
    }
    public var before: String
    public var asOfSequence: Int
    public var counts: [Count]
    public init(before: String, asOfSequence: Int, counts: [Count]) {
        self.before = before; self.asOfSequence = asOfSequence; self.counts = counts
    }
}

public struct OlderSettledCursor: Codable, Hashable, Sendable {
    public var settledAt: String
    public var threadId: ThreadId?
    public init(settledAt: String, threadId: ThreadId? = nil) { self.settledAt = settledAt; self.threadId = threadId }
}

/// `orchestration.getThreadFamily` (`OrchestrationV2ThreadFamily`, 6316 orchestrationV2.ts:4604-4615).
public struct ShellThreadRead: Codable, Hashable, Sendable {
    public var snapshotSequence: Int
    public var threads: [ThreadShell]
    public init(snapshotSequence: Int, threads: [ThreadShell]) { self.snapshotSequence = snapshotSequence; self.threads = threads }

    private enum CodingKeys: String, CodingKey { case snapshotSequence, threads }

    public init(from decoder: Decoder) throws {
        let decoder = ShellWire.isCompact(decoder) ? try ShellWire.expanded(decoder) { _ in .snapshot(key: nil, emptyArrays: ["threads"]) } : decoder
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshotSequence = try c.decode(Int.self, forKey: .snapshotSequence)
        threads = try c.decode([ThreadShell].self, forKey: .threads)
    }
}

/// `orchestration.getOlderSettledThreads` (`OrchestrationV2OlderSettledThreadsPage`, 6316 orchestrationV2.ts:4686-4698).
public struct OlderSettledPage: Codable, Hashable, Sendable {
    public var snapshotSequence: Int
    public var threads: [ThreadShell]
    public var counts: [OlderSettledThreads.Count]
    public init(snapshotSequence: Int, threads: [ThreadShell], counts: [OlderSettledThreads.Count] = []) {
        self.snapshotSequence = snapshotSequence; self.threads = threads; self.counts = counts
    }

    private enum CodingKeys: String, CodingKey { case snapshotSequence, threads, counts }

    public init(from decoder: Decoder) throws {
        let decoder = ShellWire.isCompact(decoder)
            ? try ShellWire.expanded(decoder) { _ in .snapshot(key: nil, emptyArrays: ["threads", "counts"]) } : decoder
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshotSequence = try c.decode(Int.self, forKey: .snapshotSequence)
        threads = try c.decode([ThreadShell].self, forKey: .threads)
        counts = try c.decode([OlderSettledThreads.Count].self, forKey: .counts)
    }
}

/// The flags every shell read sends (6316 client-runtime shell.ts:1177-1179, threadFamilies.ts:115-116,
/// olderSettledThreads.ts:267-268, orchestration.ts:246-264). A 5258 server ignores them and sends full rows.
public enum ShellWireFlags {
    public static let payload: [String: JSONValue] = ["compactShell": .bool(true), "compactIds": .bool(true)]
    /// `subscribeShell` also takes `cursor` heartbeats and `thread.patched` deltas.
    public static let subscription: [String: JSONValue] = payload.merging(["acceptShellDeltas": .bool(true)]) { $1 }

    /// `orchestration.getArchivedShellSnapshot` read as raw JSON, expanded to full rows
    /// (`OrchestrationV2ArchivedShellSnapshot`, 6316 orchestrationV2.ts:4466-4478).
    public static func expandedArchive(_ json: JSONValue) -> JSONValue {
        guard json["ids"] != nil || json["compactShell"] != nil else { return json }
        var json = json
        ShellWire.expand(&json, .snapshot(key: nil, emptyArrays: ["projects", "threads"]))
        return json
    }
}

/// Config flags are top-level, not environment capabilities (T3 server.ts:596-611).
public struct ShellOmissions: Codable, Hashable, Sendable {
    public var omitIdleSubagents: Bool
    public var omitOlderSettled: Bool
    public init(omitIdleSubagents: Bool = false, omitOlderSettled: Bool = false) {
        self.omitIdleSubagents = omitIdleSubagents
        self.omitOlderSettled = omitOlderSettled && omitIdleSubagents
    }
    public init(config: JSONValue) {
        self.init(omitIdleSubagents: config["shellThreadFamilies"]?.boolValue == true,
                  omitOlderSettled: config["shellOlderSettled"]?.boolValue == true)
    }
    public var isPartial: Bool { omitIdleSubagents || omitOlderSettled }
    public var payload: [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        if omitIdleSubagents { result["omitIdleSubagents"] = .bool(true) }
        if omitOlderSettled { result["omitOlderSettled"] = .bool(true) }
        return result
    }
    /// Always asks for the compact wire (6316 environmentHttp.ts:775-785, shellSnapshotHttp.ts:61-62); 5258 ignores it.
    public var snapshotPath: String {
        var url = URLComponents()
        url.path = "/api/orchestration/shell"
        url.queryItems = payload.merging(ShellWireFlags.payload) { $1 }.keys.sorted().map { URLQueryItem(name: $0, value: "1") }
        return url.string ?? url.path
    }
}

/// Where a `thread.updated` or `thread.removed` delta applies.
public struct ShellLocation: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let active: Self = "active"
    public static let archive: Self = "archive"
}

/// `OrchestrationV2ShellStreamItem` (orchestrationV2.ts:1945-1981), discriminated by `kind`.
/// A kind this build doesn't know decodes to `.unknown`, carrying its `sequence` when it has
/// one so the reducer can still advance the resume cursor.
public enum ShellStreamItem: Codable, Hashable, Sendable {
    /// `resolvedRepositoryIdentityRoots` is nil on an authoritative snapshot. When present the
    /// snapshot is an enrichment patch for project repository identity only.
    case snapshot(ShellSnapshot, resolvedRepositoryIdentityRoots: [String]?)
    /// `throughSequence` (orchestrationV2.ts at 6347, #49735): the replay high-water mark the server caught up
    /// through, past items it filtered out, so the resume cursor can move there.
    case synchronized(throughSequence: Int?)
    case projectUpdated(sequence: Int, project: ProjectShell)
    case projectRemoved(sequence: Int, projectId: ProjectId)
    case threadUpdated(sequence: Int, location: ShellLocation?, thread: ThreadShell)
    case threadRemoved(sequence: Int, location: ShellLocation?, threadId: ThreadId)
    /// 6316 `thread.patched` (orchestrationV2.ts:2999-3005), sent with `acceptShellDeltas`: each key replaces that field of
    /// the row, `null` included. The values stay raw until the reducer applies them to the row it holds.
    case threadPatched(sequence: Int, location: ShellLocation?, threadId: ThreadId, patch: [String: JSONValue])
    /// Also 6316's `cursor` heartbeat (orchestrationV2.ts:2991-2994), which only moves the resume cursor.
    case unknown(kind: String, sequence: Int?)

    public var sequence: Int? {
        switch self {
        case .snapshot, .synchronized: nil
        case .projectUpdated(let s, _), .projectRemoved(let s, _): s
        case .threadUpdated(let s, _, _), .threadRemoved(let s, _, _), .threadPatched(let s, _, _, _): s
        case .unknown(_, let s): s
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, snapshot, resolvedRepositoryIdentityRoots, sequence, project, projectId
        case location, thread, threadId, patch, throughSequence
    }

    /// `withCompactShellStreamItemWire` (orchestrationV2.ts:3043-3058): a compact snapshot's `ids` sit on the item.
    public init(from decoder: Decoder) throws {
        guard ShellWire.isCompact(decoder) else { try self.init(fields: decoder); return }
        try self.init(fields: ShellWire.expanded(decoder) { raw in
            switch raw["kind"]?.stringValue {
            case "snapshot": .snapshot(key: "snapshot", emptyArrays: ["projects", "threads", "archivedThreads"])
            case "thread.updated": .thread(key: "thread")
            case "project.updated": .project(key: "project")
            default: nil
            }
        })
    }

    private init(fields decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "snapshot":
            self = .snapshot(
                try c.decode(ShellSnapshot.self, forKey: .snapshot),
                resolvedRepositoryIdentityRoots: try c.decodeIfPresent([String].self, forKey: .resolvedRepositoryIdentityRoots))
        case "synchronized":
            self = .synchronized(throughSequence: try c.decodeIfPresent(Int.self, forKey: .throughSequence))
        case "project.updated":
            self = .projectUpdated(
                sequence: try c.decode(Int.self, forKey: .sequence),
                project: try c.decode(ProjectShell.self, forKey: .project))
        case "project.removed":
            self = .projectRemoved(
                sequence: try c.decode(Int.self, forKey: .sequence),
                projectId: try c.decode(ProjectId.self, forKey: .projectId))
        case "thread.updated":
            self = .threadUpdated(
                sequence: try c.decode(Int.self, forKey: .sequence),
                location: try c.decodeIfPresent(ShellLocation.self, forKey: .location),
                thread: try c.decode(ThreadShell.self, forKey: .thread))
        case "thread.removed":
            self = .threadRemoved(
                sequence: try c.decode(Int.self, forKey: .sequence),
                location: try c.decodeIfPresent(ShellLocation.self, forKey: .location),
                threadId: try c.decode(ThreadId.self, forKey: .threadId))
        case "thread.patched":
            self = .threadPatched(
                sequence: try c.decode(Int.self, forKey: .sequence),
                location: try c.decodeIfPresent(ShellLocation.self, forKey: .location),
                threadId: try c.decode(ThreadId.self, forKey: .threadId),
                patch: try c.decode([String: JSONValue].self, forKey: .patch))
        default:
            self = .unknown(kind: kind, sequence: try? c.decodeIfPresent(Int.self, forKey: .sequence))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .snapshot(let snapshot, let roots):
            try c.encode("snapshot", forKey: .kind)
            try c.encode(snapshot, forKey: .snapshot)
            try c.encodeIfPresent(roots, forKey: .resolvedRepositoryIdentityRoots)
        case .synchronized(let through):
            try c.encode("synchronized", forKey: .kind)
            try c.encodeIfPresent(through, forKey: .throughSequence)
        case .projectUpdated(let sequence, let project):
            try c.encode("project.updated", forKey: .kind)
            try c.encode(sequence, forKey: .sequence)
            try c.encode(project, forKey: .project)
        case .projectRemoved(let sequence, let projectId):
            try c.encode("project.removed", forKey: .kind)
            try c.encode(sequence, forKey: .sequence)
            try c.encode(projectId, forKey: .projectId)
        case .threadUpdated(let sequence, let location, let thread):
            try c.encode("thread.updated", forKey: .kind)
            try c.encode(sequence, forKey: .sequence)
            try c.encodeIfPresent(location, forKey: .location)
            try c.encode(thread, forKey: .thread)
        case .threadRemoved(let sequence, let location, let threadId):
            try c.encode("thread.removed", forKey: .kind)
            try c.encode(sequence, forKey: .sequence)
            try c.encodeIfPresent(location, forKey: .location)
            try c.encode(threadId, forKey: .threadId)
        case .threadPatched(let sequence, let location, let threadId, let patch):
            try c.encode("thread.patched", forKey: .kind)
            try c.encode(sequence, forKey: .sequence)
            try c.encodeIfPresent(location, forKey: .location)
            try c.encode(threadId, forKey: .threadId)
            try c.encode(patch, forKey: .patch)
        case .unknown(let kind, let sequence):
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(sequence, forKey: .sequence)
        }
    }
}
