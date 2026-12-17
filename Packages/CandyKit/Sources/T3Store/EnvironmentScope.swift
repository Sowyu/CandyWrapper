import Foundation
import T3Protocol

/// Scoped refs (client-runtime environment/scoped.ts:11-47): above the wire every project and thread
/// id carries its environment as `"<environmentId>:<localId>"`. Environment ids contain no colon, so
/// the first colon splits them; local ids may contain colons. The app scopes each environment's
/// shell before merging, so the sidebar, drafts and per-thread stores key by scoped ids, and it
/// strips the scope again for anything sent to a server.
public enum EnvironmentScope {
    public static func key(_ environmentId: String, _ localId: String) -> String { environmentId + ":" + localId }

    /// The environment and local id of a scoped key, or nil for an unscoped one.
    public static func split(_ key: String) -> (environmentId: String, localId: String)? {
        guard let colon = key.firstIndex(of: ":"), colon != key.startIndex else { return nil }
        return (String(key[..<colon]), String(key[key.index(after: colon)...]))
    }

    public static func environmentId(of key: String) -> String? { split(key)?.environmentId }

    /// The id the server knows. An unscoped key comes back unchanged.
    public static func localId(of key: String) -> String { split(key)?.localId ?? key }

    // MARK: Snapshots

    /// Rewrites every project and thread reference the client joins on.
    public static func scope(_ snapshot: ShellSnapshot, environmentId env: String) -> ShellSnapshot {
        var out = snapshot
        out.projects = snapshot.projects.map { scope($0, env) }
        out.threads = snapshot.threads.map { scope($0, env) }
        out.archivedThreads = snapshot.archivedThreads.map { scope($0, env) }
        if snapshot.omissions?.isPartial == true { out.partialEnvironmentIds.insert(env) }
        if var cut = snapshot.olderSettled {
            cut.counts = cut.counts.map { .init(projectId: ProjectId(key(env, $0.projectId.rawValue)), count: $0.count) }
            out.olderSettled = cut
            out.olderSettledByEnvironment = [env: cut]
        }
        return out
    }

    public static func scope(_ project: ProjectShell, _ env: String) -> ProjectShell {
        var p = project
        p.id = ProjectId(key(env, project.id.rawValue))
        return p
    }

    public static func scope(_ thread: ThreadShell, _ env: String) -> ThreadShell {
        func t(_ id: ThreadId) -> ThreadId { ThreadId(key(env, id.rawValue)) }
        var s = thread
        s.id = t(thread.id)
        s.projectId = ProjectId(key(env, thread.projectId.rawValue))
        s.lineage.parentThreadId = thread.lineage.parentThreadId.map(t)
        s.lineage.rootThreadId = t(thread.lineage.rootThreadId)
        s.forkedFrom?.threadId = thread.forkedFrom?.threadId.map(t)
        // Names a thread in its own environment, so it takes that scope.
        if let d = thread.delegatedFrom { s.delegatedFrom?.threadId = ThreadId(key(d.environmentId, d.threadId.rawValue)) }
        // A departed copy names the thread it continues as in the destination environment.
        if let h = thread.handoff, let id = h.threadId, !h.environmentId.isEmpty {
            s.handoff?.threadId = ThreadId(key(h.environmentId, id.rawValue))
        }
        s.pendingBackgroundTasks = thread.pendingBackgroundTasks?.map { task in
            var task = task
            task.childThreadId = task.childThreadId.map(t)
            return task
        }
        return s
    }

    /// `delegatedUnderParentAtom` (4928 client-runtime state/threadShell.ts:731-753): a task delegated from a thread
    /// of an environment in the merge, while that thread is unarchived, shows under its parent instead of in lists.
    public static func markDelegatedUnderParent(_ snapshot: inout ShellSnapshot) {
        guard snapshot.threads.contains(where: { $0.delegatedFrom != nil }) else { return }
        let listedParents = Set(snapshot.threads.lazy.filter { $0.archivedAt == nil }.map(\.id))
        for i in snapshot.threads.indices {
            guard let parent = snapshot.threads[i].delegatedFrom?.threadId else { continue }
            snapshot.threads[i].lineage.delegatedUnderParent = listedParents.contains(parent)
        }
    }

    /// `movedThreadCopyKeys` (6316 client-runtime state/threadShell.ts:86-119, #44774): the copy a move left
    /// behind hides from lists while the client also lists the unarchived thread it continues as; the two are
    /// one conversation. A copy whose continuation the shell holds archived hides too, so archiving the conversation
    /// where it continues doesn't bring the copy back (`continuationGoneAtom`, 4ce65c3f72 at 6360). A copy whose
    /// continuation isn't in the shell at all stays.
    // ponytail: T3 also reads the continuation's thread family to hide a copy whose continuation was deleted before
    // this session, a fetch per copy; add it when such copies pile up in real use.
    public static func markMovedCopies(_ snapshot: inout ShellSnapshot) {
        guard snapshot.threads.indices.contains(where: { snapshot.threads[$0].handoff?.state == .departed }) else { return }
        let held = Set(snapshot.threads.lazy.map(\.id))
        for i in snapshot.threads.indices {
            guard let next = snapshot.threads[i].handoff?.continuation else { continue }
            snapshot.threads[i].lineage.movedCopyOfListed = held.contains(next.threadId)
        }
    }

    public static func scope(_ match: ThreadSearchMatch, _ env: String) -> ThreadSearchMatch {
        var m = match
        m.threadId = ThreadId(key(env, match.threadId.rawValue))
        m.projectId = ProjectId(key(env, match.projectId.rawValue))
        return m
    }

}

/// One shell over every environment, each scoped. A change rescopes only its own environment.
/// `snapshotSequence` means nothing in the merge; each environment's store keeps its own cursor.
/// Thread order needs nothing extra: T3 sorts threads across environments by timestamp only
/// (threadSort.ts:98-139), which the sidebar already does.
///
/// Each environment keeps its last unscoped shell next to the scoped one, so an update rescopes only
/// the projects and threads whose value changed and reuses the rest.
public struct MergedShell: Sendable {
    private var raw: [String: ShellSnapshot] = [:]
    private var scoped: [String: ShellSnapshot] = [:]
    /// Projects and threads the last `set` scoped anew (the rest were reused). For tests.
    public private(set) var lastRescoped = 0
    /// The scoped ids of the threads the last `set` scoped anew: the only threads of the merge that can differ
    /// from the merge before it. Nil after a first `set` or a `remove`, when that isn't known.
    public private(set) var lastChangedThreadIds: Set<ThreadId>?
    /// The last `set` moved only activity fields of threads that were already there (`ShellTick`), or nothing at
    /// all: the projects, the thread and archive lists, their order and the counts stayed. Consumers that read
    /// structure can skip such a tick; `lastChangedThreadIds` names the rows that moved.
    public private(set) var lastActivityOnly = false

    public init() {}

    /// `activityOnly` names unscoped threads known to have moved only activity fields since the last `set` (from 6316
    /// patch keys, `ShellChangeSet.threadsActivityOnly`): those skip the row comparison.
    public mutating func set(_ snapshot: ShellSnapshot, environmentId env: String, activityOnly: Set<ThreadId> = []) {
        guard let oldRaw = raw[env], let oldScoped = scoped[env] else {
            raw[env] = snapshot
            scoped[env] = EnvironmentScope.scope(snapshot, environmentId: env)
            lastRescoped = snapshot.projects.count + snapshot.threads.count + snapshot.archivedThreads.count
            lastChangedThreadIds = nil
            lastActivityOnly = false
            return
        }
        var count = 0
        var out = snapshot
        out.projects = Self.rescope(snapshot.projects, oldRaw.projects, oldScoped.projects, &count) { item, _ in EnvironmentScope.scope(item, env) }
        let projectsRescoped = count
        var changed = Set<ThreadId>()
        var structural = projectsRescoped > 0 || !Self.sameIds(snapshot.projects, oldRaw.projects)
            || !Self.sameIds(snapshot.threads, oldRaw.threads)
            || snapshot.olderSettled != oldRaw.olderSettled || snapshot.olderSettledByEnvironment != oldRaw.olderSettledByEnvironment
            || snapshot.partialEnvironmentIds != oldRaw.partialEnvironmentIds || snapshot.omissions != oldRaw.omissions
        out.threads = Self.rescope(snapshot.threads, oldRaw.threads, oldScoped.threads, &count) { item, old in
            let scoped = EnvironmentScope.scope(item, env)
            changed.insert(scoped.id)
            if !structural, old.map({ activityOnly.contains(item.id) || ShellTick.classify(before: $0, after: item) == .activity }) != true {
                structural = true
            }
            return scoped
        }
        let threadsRescoped = count
        out.archivedThreads = Self.rescope(snapshot.archivedThreads, oldRaw.archivedThreads, oldScoped.archivedThreads, &count) { item, _ in
            EnvironmentScope.scope(item, env)
        }
        if count > threadsRescoped || !Self.sameIds(snapshot.archivedThreads, oldRaw.archivedThreads) { structural = true }
        raw[env] = snapshot
        scoped[env] = out
        lastRescoped = count
        lastChangedThreadIds = changed
        lastActivityOnly = !structural
    }

    /// Same ids in the same order. Reads the ids in place: an iterator copies each 1.8 KB shell.
    private static func sameIds<T: Identifiable>(_ a: [T], _ b: [T]) -> Bool where T.ID: Equatable {
        guard a.count == b.count else { return false }
        return a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                if a.baseAddress == b.baseAddress { return true }
                for i in a.indices where a[i].id != b[i].id { return false }
                return true
            }
        }
    }

    /// `new` scoped, reusing the scoped copy of every item equal to its previous value. Items usually
    /// keep their place, so that is checked first; the id index is built only when one moved.
    /// `scope` gets the item and its previous raw value when the item kept its place.
    private static func rescope<T: Identifiable & Equatable>(_ new: [T], _ oldRaw: [T], _ oldScoped: [T], _ count: inout Int,
                                                             scope: (T, T?) -> T) -> [T] where T.ID: Hashable {
        // Unchanged keeps the same array, so later equality checks (the composer's projects) stay cheap.
        if new == oldRaw { return oldScoped }
        var index: [T.ID: Int]?
        return new.enumerated().map { i, item in
            if i < oldRaw.count, oldRaw[i] == item { return oldScoped[i] }
            if index == nil { index = Dictionary(oldRaw.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }
            if let j = index?[item.id], oldRaw[j] == item { return oldScoped[j] }
            count += 1
            return scope(item, i < oldRaw.count && oldRaw[i].id == item.id ? oldRaw[i] : nil)
        }
    }

    public mutating func remove(_ environmentId: String) {
        raw[environmentId] = nil
        scoped[environmentId] = nil
        lastChangedThreadIds = nil
        lastActivityOnly = false
    }

    /// The environments in `order` that have a shell, concatenated. Nil when none has one.
    public func merged(order: [String]) -> ShellSnapshot? {
        let parts = order.compactMap { scoped[$0] }
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 {
            var only = parts[0]
            only.snapshotSequence = 0
            EnvironmentScope.markDelegatedUnderParent(&only)
            EnvironmentScope.markMovedCopies(&only)
            return only
        }
        var merged = ShellSnapshot(schemaVersion: parts.map(\.schemaVersion).max() ?? 1, snapshotSequence: 0)
        for part in parts {
            merged.projects += part.projects
            merged.threads += part.threads
            merged.archivedThreads += part.archivedThreads
            merged.olderSettledByEnvironment.merge(part.olderSettledByEnvironment) { _, new in new }
            merged.partialEnvironmentIds.formUnion(part.partialEnvironmentIds)
        }
        EnvironmentScope.markDelegatedUnderParent(&merged)
        EnvironmentScope.markMovedCopies(&merged)
        return merged
    }
}

extension TaggedID {
    /// The environment of a scoped id (`EnvironmentScope`).
    public var environmentId: String? { EnvironmentScope.environmentId(of: rawValue) }
    /// The id the environment's server knows.
    public var localId: Self { Self(EnvironmentScope.localId(of: rawValue)) }
    public func scoped(to environmentId: String) -> Self { Self(EnvironmentScope.key(environmentId, rawValue)) }
}
