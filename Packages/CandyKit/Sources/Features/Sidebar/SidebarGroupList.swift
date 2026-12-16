import Foundation
import T3Protocol
import T3Store

extension SidebarListBuilder {
    /// `layoutThreadGroupSection` (6316 cr/state/threadListLayout.ts:646-708): a heading before each group's first
    /// member, then its rows unless collapsed. A collapsed group still lists the open thread (#52187). `loaded` is the
    /// whole shelf when `threads` is one page of it, so a group with members past the page counts as "N+".
    static func groupedRows(_ threads: [SidebarThread], section: SidebarSection, loaded: [SidebarThread]? = nil,
                            ctx: Context, state: SidebarListState, nowMs: Int64,
                            row: (SidebarThread, SidebarSection) -> SidebarItem) -> [SidebarItem] {
        let (order, byId) = ThreadGroups.members(threads, group: ctx.group)
        guard !order.isEmpty else { return threads.map { row($0, section) } }
        let loadedCounts = loaded.map { ThreadGroups.members($0, group: ctx.group).byId.mapValues(\.count) }
        var items: [SidebarItem] = []
        items.reserveCapacity(threads.count + order.count)
        var placed: [String: (collapsed: Bool, last: ThreadId?, active: Bool, tint: String?, sharedWake: Bool)] = [:]
        for t in threads {
            guard let group = ctx.group(t), let members = byId[group.id] else { items.append(row(t, section)); continue }
            if placed[group.id] == nil {
                let header = groupHeader(group.id, members: members, section: section, partial: (loadedCounts?[group.id] ?? 0) > members.count,
                                         ctx: ctx, state: state, nowMs: nowMs)
                let selected = members.first { $0.id == state.activeThreadId }
                placed[group.id] = (header.collapsed, header.collapsed ? selected?.id : members.last?.id, selected != nil,
                                    header.tint, header.sharedWakeLabel != nil)
                items.append(.groupHeader(header))
            }
            guard let place = placed[group.id], !place.collapsed || t.id == state.activeThreadId,
                  case .row(var model) = row(t, section) else { continue }
            model.groupOutline = SidebarGroupOutline(groupId: group.id, last: t.id == place.last, active: place.active, tint: place.tint)
            // The heading shows the wake every member shares, so the rows drop theirs.
            if place.sharedWake { model.snoozeLabel = nil }
            if state.dither { model.inProjectSection = true; model.folderMultiline = state.boringSidebarMultilineRows }
            items.append(.row(model))
        }
        return items
    }

    /// The heading's values (threadListLayout.ts:685-702, SidebarThreadGroup.tsx:266-300).
    static func groupHeader(_ groupId: String, members: [SidebarThread], section: SidebarSection, partial: Bool,
                            ctx: Context, state: SidebarListState, nowMs: Int64) -> SidebarGroupHeaderModel {
        // The name from the first member; the icon from the first member that has one (SidebarThreadGroup.tsx:105-110).
        var group = ctx.group(members[0]) ?? ThreadGroup(id: groupId, name: "")
        if group.icon == nil, let icon = members.lazy.compactMap({ ctx.group($0)?.icon }).first { group.icon = icon }
        let collapsed = ThreadGroups.isCollapsed(section, groupId, toggled: state.toggledGroupKeys)
        var header = SidebarGroupHeaderModel(groupId: groupId, section: section, group: group, memberIds: members.map(\.id),
                                             partial: partial, collapsed: collapsed,
                                             active: members.contains { $0.id == state.activeThreadId })
        header.dither = state.dither
        header.pullRequestCount = ThreadGroups.pullRequestCount(members.map(\.shell))
        if section == .snoozed, let wake = members[0].shell.snoozedUntil,
           members.allSatisfy({ $0.shell.snoozedUntil == wake }), let ms = wake.epochMs {
            header.sharedWakeLabel = snoozeWakeLabel(wakeMs: ms, nowMs: nowMs)
        }
        if state.groupTint { header.tint = groupTintColor(group.icon) }
        if collapsed { header.status = headingStatus(members, state: state) }
        return header
    }

    /// `groupIconColor` (6316 web/projectIconColors.ts:155-160): a lucide or monogram icon's color; an emoji or no
    /// icon has none.
    static func groupTintColor(_ icon: JSONValue?) -> String? {
        switch ProjectIconSource.override(icon) {
        case .lucide(_, let color)?, .monogram(_, let color)?: color
        case .emoji?, nil: nil
        }
    }

    /// `resolveHeadingStatus` (SidebarThreadGroup.tsx:64-100): the most urgent member's status. Working and waiting
    /// stay blue (#55414); a read ready member and offline give none.
    static func headingStatus(_ members: [SidebarThread], state: SidebarListState) -> SidebarTopStatus? {
        var best: (status: SidebarTopStatus, rank: Int)?
        for t in members {
            let visited = SidebarModel.resolveThreadLastVisitedAt(server: t.shell.lastVisitedAt, local: state.localVisits[t.id])
            let status = SidebarModel.resolveSidebarRowStatus(t, lastVisitedAt: visited)
            let unread = status == .ready && SidebarModel.hasUnseenCompletion(latestRun: t.latestRun, lastVisitedAt: visited)
            guard let rank = ThreadGroups.headingRank(status, unread: unread), best == nil || rank < best!.rank else { continue }
            let top = SidebarModel.resolveSidebarV2TopStatus(status: status, isUnread: unread, isWoke: false,
                                                             waitsOnlyOnUserAction: t.waitsOnlyOnUserAction) ?? .done
            best = (top, rank)
        }
        return best?.status
    }

    /// Redesign: each Active group is a section of its own, above the project sections, as Pinned is. Its heading takes
    /// the project sections' look and its rows sit under it like a project's.
    static func ditherGroupSections(_ active: [SidebarThread], ctx: Context, state: SidebarListState, nowMs: Int64,
                                    row: (SidebarThread, SidebarSection) -> SidebarItem) -> (items: [SidebarItem], rest: [SidebarThread]) {
        let grouped = active.filter { ctx.group($0) != nil }
        guard !grouped.isEmpty else { return ([], active) }
        return (groupedRows(grouped, section: .active, ctx: ctx, state: state, nowMs: nowMs, row: row),
                active.filter { ctx.group($0) == nil })
    }
}
