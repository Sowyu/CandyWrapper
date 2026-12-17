import Foundation
import T3Protocol

/// Thread groups' list rules (6316 packages/client-runtime/src/state/threadGroups.ts). A group is every listed thread
/// with the same `group.id`, across projects and machines.
public enum ThreadGroups {
    /// `threadGroups` (threadGroups.ts:14-23): members by group id, in list order, and the ids in first-seen order.
    public static func members<T>(_ items: [T], group: (T) -> ThreadGroup?) -> (order: [String], byId: [String: [T]]) {
        var order: [String] = []
        var byId: [String: [T]] = [:]
        for item in items {
            guard let id = group(item)?.id else { continue }
            if byId[id] == nil { order.append(id) }
            byId[id, default: []].append(item)
        }
        return (order, byId)
    }

    /// `adjacentGroupMembers` (threadGroups.ts:25-47): each group's members become one block at its highest member's
    /// place. `groupsFirst` lists every block, in that order, before the ungrouped threads.
    public static func adjacent<T>(_ items: [T], groupsFirst: Bool = false, group: (T) -> ThreadGroup?) -> [T] {
        let (order, byId) = members(items, group: group)
        guard !order.isEmpty else { return items }
        if groupsFirst { return order.flatMap { byId[$0] ?? [] } + items.filter { group($0) == nil } }
        var placed = Set<String>()
        var result: [T] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let id = group(item)?.id else { result.append(item); continue }
            if placed.insert(id).inserted { result += byId[id] ?? [] }
        }
        return result
    }

    /// `placePinnedGroups` (threadGroups.ts:49-60): a pinned member keeps its whole group in Pinned, after the pins.
    public static func placePinned<T>(pinned: inout [T], active: inout [T], group: (T) -> ThreadGroup?) {
        let pinnedGroups = Set(pinned.compactMap { group($0)?.id })
        guard !pinnedGroups.isEmpty else { return }
        var stay: [T] = []
        for item in active {
            if let id = group(item)?.id, pinnedGroups.contains(id) { pinned.append(item) } else { stay.append(item) }
        }
        active = stay
    }

    // MARK: Collapse (threadGroups.ts:199-235)

    /// Snoozed and Settled hold threads set aside, so their groups start collapsed.
    public static func startsCollapsed(_ section: SidebarSection) -> Bool { section == .snoozed || section == .settled }

    /// Pinned and Active share the bare id, so a group keeps its state across pin and unpin; parked shelves scope theirs.
    public static func collapseKey(_ section: SidebarSection, _ groupId: String) -> String {
        startsCollapsed(section) ? "\(section.rawValue):\(groupId)" : groupId
    }

    /// A stored key means "toggled away from how the section starts".
    public static func isCollapsed(_ section: SidebarSection, _ groupId: String, toggled: Set<String>) -> Bool {
        toggled.contains(collapseKey(section, groupId)) != startsCollapsed(section)
    }

    public static let maxToggled = 200

    /// `toggleThreadGroupCollapse`: flips the key, newest last, keeping the newest 200.
    public static func toggle(_ toggled: [String], _ section: SidebarSection, _ groupId: String) -> [String] {
        let key = collapseKey(section, groupId)
        if toggled.contains(key) { return toggled.filter { $0 != key } }
        return Array((toggled + [key]).suffix(maxToggled))
    }

    // MARK: Menus

    /// `listedThreadGroups` (threadGroups.ts:175-185): one per id among unarchived threads, skipping groups whose
    /// members all settled, by name. Each takes the copy of a member that carries an icon, else the first.
    public static func listed(_ threads: [ThreadShell]) -> [ThreadGroup] {
        let (order, byId) = members(threads.filter { $0.archivedAt == nil && $0.deletedAt == nil }, group: \.group)
        return order.compactMap { id -> ThreadGroup? in
            guard let members = byId[id], members.contains(where: { $0.settledOverride != .settled }) else { return nil }
            return (members.first { $0.group?.icon != nil } ?? members[0]).group
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The groups a menu offers for `targets`: listed ones minus groups that already hold every target
    /// (threadActionMenu.logic.ts:202-245).
    public static func joinable(_ threads: [ThreadShell], targets: [ThreadShell]) -> [ThreadGroup] {
        listed(threads).filter { group in !targets.allSatisfy { $0.group?.id == group.id } }
    }

    /// `threadGroupEditTargets`: a rename or ungroup covers every unarchived member, including filtered ones.
    public static func editTargets(_ threads: [ThreadShell], groupId: String) -> [ThreadShell] {
        threads.filter { $0.group?.id == groupId && $0.archivedAt == nil && $0.deletedAt == nil }
    }

    /// The offered group whose name matches the typed one, ignoring case, so Add reuses it and never makes a twin
    /// (ThreadGroupDialog.tsx:117-200).
    public static func match(_ name: String, in groups: [ThreadGroup]) -> ThreadGroup? {
        guard let name = ThreadGroup.name(name) else { return nil }
        return groups.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The offered groups whose names contain the typed text (the dialog's list).
    public static func filtered(_ groups: [ThreadGroup], query: String) -> [ThreadGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return groups }
        return groups.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    /// `threadGroupPullRequestCount` (threadGroups.ts:123-135): unique pull requests over the members, so a fork that
    /// keeps its source's links counts once.
    public static func pullRequestCount(_ members: [ThreadShell]) -> Int {
        var keys = Set<String>()
        for thread in members {
            let visible = ThreadPullRequests.visible(thread.pullRequests ?? [])
            for link in visible { keys.insert("\(link.host)/\(link.repository)#\(link.number)") }
            // ponytail: the legacy link keys by repository and number; a host-qualified key needs the URL parser
            if visible.isEmpty, let legacy = thread.linkedPullRequest ?? thread.shownBranchPullRequest {
                keys.insert("legacy/\(legacy.repository)#\(legacy.number)")
            }
        }
        return keys.count
    }

    /// The heading's status rank (SidebarThreadGroup.tsx:64-100): lower wins; offline and a read ready give none.
    public static func headingRank(_ status: SidebarThreadStatus, unread: Bool) -> Int? {
        switch status {
        case .input: 0
        case .approval: 1
        case .request, .limited: 2
        case .failed: 3
        case .working: 4
        case .waiting: 5
        case .ready: unread ? 6 : nil
        }
    }

    /// The thread's group while its environment has groups on, else nil, as the shell reader drops it
    /// (cr/state/threadShell.ts:522).
    public static func effectiveGroup(_ thread: ThreadShell, enabledEnvironments: Set<String>) -> ThreadGroup? {
        guard let group = thread.group else { return nil }
        return enabledEnvironments.contains(thread.id.environmentId ?? "") ? group : nil
    }
}
