import Foundation
import T3Protocol
import Testing
@testable import T3Store

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

private func object(_ json: JSONValue) -> [String: JSONValue] {
    if case .object(let o) = json { return o }
    Issue.record("not an object: \(json)")
    return [:]
}

private let id = ThreadId("thread-1")
private let now: T3Timestamp = "2026-10-10T12:00:00.000Z"

@Suite("Thread command payloads")
struct ThreadCommandPayloadTests {
    @Test func copyThreadNeedsNoOperateGrant() {
        #expect(!ThreadActionMenu.requiresOperate("copy-thread"))
    }

    @Test func simpleCommandsCarryTypeCommandIdAndThread() {
        let cases: [(JSONValue, String)] = [
            (ThreadCommands.settle(id, commandId: "c"), "thread.settle"),
            (ThreadCommands.unpin(id, commandId: "c"), "thread.unpin"),
            (ThreadCommands.markUnread(id, commandId: "c"), "thread.mark-unread"),
            (ThreadCommands.archive(id, commandId: "c"), "thread.archive"),
            (ThreadCommands.unarchive(id, commandId: "c"), "thread.unarchive"),
        ]
        for (payload, type) in cases {
            #expect(object(payload) == ["type": .string(type), "commandId": .string("c"), "threadId": .string("thread-1")])
        }
    }

    @Test func unsettleAndUnsnoozeSayTheUserAsked() {
        #expect(object(ThreadCommands.unsettle(id, commandId: "c")) ==
                ["type": "thread.unsettle", "commandId": "c", "threadId": "thread-1", "reason": "user"])
        #expect(object(ThreadCommands.unsnooze(id, commandId: "c")) ==
                ["type": "thread.unsnooze", "commandId": "c", "threadId": "thread-1", "reason": "user"])
    }

    @Test func snoozeSendsTheWakeTime() {
        #expect(object(ThreadCommands.snooze(id, until: "2026-10-10T18:00:00.000Z", commandId: "c")) ==
                ["type": "thread.snooze", "commandId": "c", "threadId": "thread-1", "snoozedUntil": "2026-10-10T18:00:00.000Z"])
    }

    @Test func pinSendsAnOrderKeyOnlyWhenThereIsOne() {
        #expect(object(ThreadCommands.pin(id, orderKey: "n", commandId: "c")) ==
                ["type": "thread.pin", "commandId": "c", "threadId": "thread-1", "orderKey": "n"])
        #expect(object(ThreadCommands.pin(id, orderKey: nil, commandId: "c")) ==
                ["type": "thread.pin", "commandId": "c", "threadId": "thread-1"])
    }

    @Test func autoSettleAndTitleRegeneration() {
        #expect(object(ThreadCommands.setAutoSettle(id, enabled: false, commandId: "c")) ==
                ["type": "thread.auto-settle.set", "commandId": "c", "threadId": "thread-1", "enabled": .bool(false)])
        #expect(object(ThreadCommands.regenerateTitle(id, commandId: "c")) ==
                ["type": "thread.metadata.update", "commandId": "c", "threadId": "thread-1", "regenerateTitle": .bool(true)])
    }

    @Test func commandIdsAreFreshLowercaseUUIDs() {
        guard case .string(let a)? = ThreadCommands.settle(id)["commandId"], case .string(let b)? = ThreadCommands.settle(id)["commandId"] else {
            Issue.record("no command id"); return
        }
        #expect(a != b)
        #expect(a == a.lowercased() && UUID(uuidString: a) != nil)
    }

    @Test func sequenceComesFromTheDispatchResult() {
        #expect(ThreadCommands.sequence(.object(["sequence": .number(42)])) == 42)
        #expect(ThreadCommands.sequence(.object([:])) == nil)
    }

    @Test func projectCreateMatchesTheAddProjectFlow() {
        let payload = object(ProjectCommands.create(projectId: ProjectId("p-1"), workspaceRoot: "/Users/me/code/demo-repo/", commandId: "c"))
        #expect(payload == [
            "type": "project.create", "commandId": "c", "projectId": "p-1", "title": "demo-repo",
            "workspaceRoot": "/Users/me/code/demo-repo/", "createWorkspaceRootIfMissing": .bool(true), "defaultModelSelection": .null,
        ])
        #expect(ProjectCommands.inferTitle(fromPath: "/") == "/")
    }

    @Test func existingProjectMatchesIgnoringTrailingSlash() {
        let p = project("p") { $0.workspaceRoot = "/workspace/demo" }
        #expect(ProjectCommands.existing([p], workspaceRoot: "/workspace/demo/")?.id == p.id)
        #expect(ProjectCommands.existing([p], workspaceRoot: "/workspace/other") == nil)
    }
}

@Suite("Optimistic thread updates")
struct OptimisticThreadUpdateTests {
    @Test func settleClearsPinSnoozeAndOrder() {
        let t = thread { $0.pinnedAt = "2026-10-01T00:00:00.000Z"; $0.pinOrderKey = "n"; $0.activeOrderKey = "m"
            $0.snoozedUntil = "2026-10-11T00:00:00.000Z"; $0.snoozedAt = "2026-10-09T00:00:00.000Z" }
        let out = OptimisticThreadUpdate.settle.apply(t, now: now, accepted: false)
        #expect(out.settledOverride == .settled && out.settledAt == now && out.unsettledAt == nil)
        #expect(out.pinnedAt == nil && out.pinOrderKey == nil && out.activeOrderKey == nil)
        #expect(out.snoozedUntil == nil && out.snoozedAt == nil)
    }

    @Test func settleWaitsForTheServerOnBusyThreads() {
        let running = thread { $0.status = .running }
        #expect(OptimisticThreadUpdate.settle.apply(running, now: now, accepted: false) == running)
        #expect(OptimisticThreadUpdate.settle.apply(running, now: now, accepted: true).settledOverride == .settled)
    }

    @Test func settleKeepsAnEarlierSettledTime() {
        let t = thread { $0.settledOverride = .settled; $0.settledAt = "2026-10-01T00:00:00.000Z" }
        #expect(OptimisticThreadUpdate.settle.apply(t, now: now, accepted: false).settledAt == "2026-10-01T00:00:00.000Z")
    }

    @Test func unsettleMarksTheThreadActive() {
        let t = thread { $0.settledOverride = .settled; $0.settledAt = "2026-10-01T00:00:00.000Z" }
        let out = OptimisticThreadUpdate.unsettle.apply(t, now: now, accepted: false)
        #expect(out.settledOverride == .active && out.settledAt == nil && out.unsettledAt == now)
    }

    @Test func snoozeOnlyIntoTheFuture() {
        let t = thread()
        let later: T3Timestamp = "2026-10-10T18:00:00.000Z"
        let out = OptimisticThreadUpdate.snooze(until: later).apply(t, now: now, accepted: false)
        #expect(out.snoozedUntil == later && out.snoozedAt == now)
        #expect(OptimisticThreadUpdate.snooze(until: "2026-10-10T11:00:00.000Z").apply(t, now: now, accepted: true) == t)
        let starting = thread { $0.status = .starting }
        #expect(OptimisticThreadUpdate.snooze(until: later).apply(starting, now: now, accepted: false) == starting)
        // T3 699c1c5d4c: the same wake time still restamps snoozedAt.
        let woke = thread { $0.snoozedUntil = later; $0.snoozedAt = "2026-10-09T00:00:00.000Z" }
        #expect(OptimisticThreadUpdate.snooze(until: later).apply(woke, now: now, accepted: false).snoozedAt == now)
    }

    @Test func pinUnsettlesAndWakes() {
        let t = thread { $0.settledOverride = .settled; $0.snoozedUntil = "2026-10-11T00:00:00.000Z" }
        let out = OptimisticThreadUpdate.pin(orderKey: "h").apply(t, now: now, accepted: false)
        #expect(out.pinnedAt == now && out.pinOrderKey == "h")
        #expect(out.settledOverride == .active && out.unsettledAt == now && out.snoozedUntil == nil)
        let pinned = thread { $0.pinnedAt = "2026-10-01T00:00:00.000Z"; $0.pinOrderKey = "c" }
        #expect(OptimisticThreadUpdate.pin(orderKey: "h").apply(pinned, now: now, accepted: false).pinOrderKey == "c")
    }

    @Test func unpinUnsnoozeAndAutoSettle() {
        let t = thread { $0.pinnedAt = now; $0.pinOrderKey = "n"; $0.snoozedUntil = now; $0.snoozedAt = now }
        let unpinned = OptimisticThreadUpdate.unpin.apply(t, now: now, accepted: false)
        #expect(unpinned.pinnedAt == nil && unpinned.pinOrderKey == nil)
        let woke = OptimisticThreadUpdate.unsnooze.apply(t, now: now, accepted: false)
        #expect(woke.snoozedUntil == nil && woke.snoozedAt == nil)
        #expect(OptimisticThreadUpdate.setAutoSettle(false).apply(t, now: now, accepted: false).autoSettleDisabledAt == now)
    }

    @Test func overlayShowsAtOnceAndLeavesOnFailure() {
        var overlay = OptimisticThreadOverlay()
        let snapshot = ShellSnapshot(schemaVersion: 2, snapshotSequence: 10, threads: [thread("t")])
        let token = overlay.begin(.settle, threadId: ThreadId("t"), environmentId: "env")
        #expect(overlay.apply(snapshot, environmentId: "env").threads[0].settledOverride == .settled)
        #expect(overlay.apply(snapshot, environmentId: "other").threads[0].settledOverride == nil)
        overlay.cancel(token)
        #expect(overlay.apply(snapshot, environmentId: "env").threads[0].settledOverride == nil)
        #expect(overlay.isEmpty)
    }

    @Test func confirmedUpdateStaysUntilTheShellCatchesUp() {
        var overlay = OptimisticThreadOverlay()
        let token = overlay.begin(.unpin, threadId: ThreadId("t"), environmentId: "env")
        overlay.confirm(token, sequence: 12)
        let pinned = thread("t") { $0.pinnedAt = now }
        overlay.reconcile(environmentId: "env", snapshotSequence: 11)
        #expect(overlay.apply(ShellSnapshot(schemaVersion: 2, snapshotSequence: 11, threads: [pinned]), environmentId: "env").threads[0].pinnedAt == nil)
        overlay.reconcile(environmentId: "env", snapshotSequence: 12)
        #expect(overlay.isEmpty)
    }

    /// Archive hides the row at once (the sidebar lists only `archivedAt == nil`); a refusal brings back only the
    /// threads it hit, and an accepted one stays hidden until the shell moves it to `archivedThreads`.
    @Test func optimisticArchiveHidesAtOnceAndRollsBackOnlyFailures() {
        var overlay = OptimisticThreadOverlay()
        let snapshot = ShellSnapshot(schemaVersion: 2, snapshotSequence: 10, threads: [thread("a"), thread("b"), thread("c")])
        let listed = { (o: OptimisticThreadOverlay) in o.apply(snapshot, environmentId: "env").threads.filter { $0.archivedAt == nil }.map(\.id.rawValue) }
        let tokens = ["a", "b", "c"].map { overlay.begin(.archive, threadId: ThreadId($0), environmentId: "env") }
        #expect(listed(overlay) == [])
        // The server takes a and c and refuses b.
        overlay.confirm(tokens[0], sequence: 11)
        overlay.cancel(tokens[1])
        overlay.confirm(tokens[2], sequence: 12)
        #expect(listed(overlay) == ["b"])
        overlay.reconcile(environmentId: "env", snapshotSequence: 12)
        #expect(overlay.isEmpty)
    }

    @Test func removingAnEnvironmentDropsOnlyItsUpdates() {
        var overlay = OptimisticThreadOverlay()
        _ = overlay.begin(.settle, threadId: ThreadId("t"), environmentId: "gone")
        _ = overlay.begin(.settle, threadId: ThreadId("t"), environmentId: "kept")
        overlay.remove(environmentId: "gone")
        let snapshot = ShellSnapshot(schemaVersion: 2, snapshotSequence: 10, threads: [thread("t")])
        #expect(overlay.apply(snapshot, environmentId: "gone").threads[0].settledOverride == nil)
        #expect(overlay.apply(snapshot, environmentId: "kept").threads[0].settledOverride == .settled)
    }
}

@Suite("Pin order keys")
struct PinOrderKeyTests {
    @Test func midpoints() {
        #expect(PinOrderKey.between(nil, nil) == "n")
        #expect(PinOrderKey.between("f", "t") == "m")
        #expect(PinOrderKey.between(nil, "n") == "h")
        #expect(PinOrderKey.between("n", nil) == "u")
        #expect(PinOrderKey.between("b", "c") == "bn")
        #expect(PinOrderKey.between(nil, "b") == "an")
        #expect(PinOrderKey.between("m", "mb") == "man")
    }

    @Test func rejectsCorruptOrOutOfOrderKeys() {
        #expect(PinOrderKey.between("t", "f") == nil)
        #expect(PinOrderKey.between("A", nil) == nil)
        #expect(PinOrderKey.between(nil, "ba") == nil)
    }

    @Test func alwaysStrictlyBetween() {
        let keys = ["b", "bn", "c", "h", "hz", "n", "na", "nb", "y", "yz", "z"].filter { PinOrderKey.isValid($0) }
        for (i, a) in keys.enumerated() {
            for b in keys[(i + 1)...] {
                let k = PinOrderKey.between(a, b)
                #expect(k.map { $0 > a && $0 < b && PinOrderKey.isValid($0) } == true, "\(a) \(b) -> \(k ?? "nil")")
            }
        }
    }

    @Test func topOfPinnedRunGoesBeforeEveryKeyedPin() {
        let threads = [thread("a") { $0.pinnedAt = now; $0.pinOrderKey = "n" },
                       thread("b") { $0.pinnedAt = now; $0.pinOrderKey = "h" },
                       thread("c") { $0.pinOrderKey = "b" }] // not pinned: ignored
        #expect(PinOrderKey.topOfPinnedRun(threads) == "e")
        #expect(PinOrderKey.topOfPinnedRun([]) == "n")
    }
}

@Suite("Snooze")
struct SnoozeTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private let locale = Locale(identifier: "en_US_POSIX")

    @Test func weekdayMorningOffersEveryPreset() {
        // Wednesday 10:00.
        let presets = SnoozePresets.resolve(now: Date(timeIntervalSince1970: 1_791_367_200), calendar: calendar, locale: locale)
        // 6316 threadSettled.ts:392-397 (#39122): Indefinitely always ends the list, with no time.
        #expect(presets.map(\.id) == ["after:60", "after:180", "at:today:18:00", "at:tomorrow:09:00", "at:monday:09:00", "indefinite"])
        #expect(presets.map(\.label) == ["In 1 hour", "In 3 hours", "This evening", "Tomorrow", "Next week", "Indefinitely"])
        #expect(presets.map(\.iso) == ["2026-10-07T11:00:00.000Z", "2026-10-07T13:00:00.000Z", "2026-10-07T18:00:00.000Z",
                                       "2026-10-08T09:00:00.000Z", "2026-10-12T09:00:00.000Z", "9999-12-31T23:59:59.000Z"])
        // ICU puts a narrow no-break space before AM and PM, as Chromium's Intl does.
        #expect(presets.map(\.whenLabel) == ["11:00 AM", "1:00 PM", "6:00 PM", "9:00 AM", "Mon 9:00 AM", ""])
    }

    /// #58011 (threadSettled.ts:358-368 at 6360): a wake a week or more out names its date, with the year only
    /// when it differs.
    @Test func snoozesAWeekOutNameTheirDate() {
        let wednesday = Date(timeIntervalSince1970: 1_791_367_200) // 2026-10-07 10:00 UTC
        let lateDecember = Date(timeIntervalSince1970: 1_798_538_400) // 2026-12-29 10:00 UTC, a Tuesday
        let monday = wednesday.addingTimeInterval(5 * 86_400)
        // Labels that name the day ("Next Wednesday") show the time alone, as before.
        let cases: [(SnoozePresetSetting, Date, String)] = [
            (.after(minutes: 7 * 1440), wednesday, "Oct 14 10:00 AM"),
            (.after(minutes: 6 * 1440), wednesday, "Tue 10:00 AM"),
            (.at(day: "monday", time: "09:00"), monday, "Oct 19 9:00 AM"),
            (.at(day: "monday", time: "09:00"), wednesday, "Mon 9:00 AM"),
            (.after(minutes: 7 * 1440), lateDecember, "Jan 5, 2027 10:00 AM"),
        ]
        for (setting, now, expected) in cases {
            #expect(SnoozePresets.resolve(setting, now: now, calendar: calendar, locale: locale)?.whenLabel == expected, "\(setting)")
        }
    }

    /// An indefinite snooze reads "∞" and sets no wake deadline (6316 threadSettled.ts:216-218, 432).
    @Test func indefiniteSnoozeHasNoWake() {
        let ms = SnoozePresets.indefiniteMs
        #expect(SnoozePresets.indefiniteUntil.epochMs == ms)
        #expect(SnoozePresets.isIndefinite(ms) && !SnoozePresets.isIndefinite(ms - 1))
    }

    @Test func lateAfternoonKeepsThisEveningUntilItPasses() {
        // Wednesday 17:30: the configured 18:00 choice is still ahead.
        let presets = SnoozePresets.resolve(now: Date(timeIntervalSince1970: 1_791_394_200), calendar: calendar, locale: locale)
        #expect(presets.contains { $0.id == "at:today:18:00" })
    }

    @Test func sundayHasNoSeparateNextWeek() {
        // Sunday 10:00: tomorrow and next week are both Monday 9:00.
        let presets = SnoozePresets.resolve(now: Date(timeIntervalSince1970: 1_791_712_800), calendar: calendar, locale: locale)
        #expect(presets.map(\.id) == ["after:60", "after:180", "at:today:18:00", "at:tomorrow:09:00", "indefinite"])
    }

    @Test func blockedOrQueuedThreadsCannotSnooze() {
        let nowMs = ms("2026-10-10T12:00:00.000Z")
        #expect(SidebarModel.canSnooze(sidebarThread(), nowMs: nowMs))
        let approval = sidebarThread {
            $0.pendingRuntimeRequest = PendingRuntimeRequestSummary(id: RuntimeRequestId("r"), kind: .command, createdAt: "2026-10-10T11:59:00.000Z")
        }
        #expect(approval.hasPendingApprovals)
        #expect(!SidebarModel.canSnooze(approval, nowMs: nowMs))
        // A user message no run picked up within two minutes is a queued turn.
        let queued = sidebarThread { $0.latestUserMessageAt = "2026-10-10T11:59:30.000Z" }
        #expect(!SidebarModel.canSnooze(queued, nowMs: nowMs))
        let stale = sidebarThread { $0.latestUserMessageAt = "2026-10-10T11:50:00.000Z" }
        #expect(SidebarModel.canSnooze(stale, nowMs: nowMs))
    }

    @Test func archiveRefusesARunningProvider() {
        #expect(SidebarModel.runtimeCanArchive(nil))
        #expect(!SidebarModel.runtimeCanArchive(ThreadRuntimeSummary(status: .running)))
        #expect(SidebarModel.runtimeCanArchive(ThreadRuntimeSummary(status: .queued)))
        #expect(!SidebarModel.runtimeCanArchive(ThreadRuntimeSummary(status: .queued, activeRunId: RunId("r"))))
    }
}

@Suite("Thread menu")
struct ThreadActionMenuTests {
    @Test func defaultOrderMatchesT3() {
        var s = ThreadActionMenu.State()
        s.branch = "main"
        s.projectFilter = (label: "demo", isActive: false)
        s.canRewriteTitle = true
        let items = ThreadActionMenu.items(s)
        #expect(items.map(\.id) == ["new-thread-on-branch", "pin", "settle", "snooze", "rename", "rewrite-title", "mark-unread",
                                    "filter-by-project", "auto-settle", "copy-thread", "copy", "project-settings", "archive", "delete"])
        #expect(items.first { $0.id == "filter-by-project" }?.label == "Filter by demo")
        // 6316 threadActionMenu.logic.ts:676-688: Copy link, then Thread ID, Branch and Path under Copy other.
        #expect(items.first { $0.id == "copy" }?.label == "Copy other")
        #expect(items.first { $0.id == "copy" }?.children.map(\.id) == ["copy-thread-id", "copy-branch", "copy-path"])
        #expect(items.filter(\.separatorBefore).map(\.id) == ["rename", "copy-thread", "archive"])
    }

    /// 6316 `buildSidebarThreadMenuItems` (threadActionMenu.logic.ts:360-524): four blocks, short labels, and no
    /// New thread on branch, Filter, Auto-settle or Project settings.
    @Test func sidebarRowMenuIsTheTrimmedOne() {
        var s = ThreadActionMenu.State()
        s.branch = "main"
        s.projectFilter = (label: "demo", isActive: false)
        s.canRewriteTitle = true
        let items = ThreadActionMenu.sidebarItems(s)
        #expect(items.map(\.id) == ["pin", "snooze", "settle", "mark-unread", "rename", "rewrite-title", "copy-thread", "copy", "archive", "delete"])
        #expect(items.map(\.label) == ["Pin", "Snooze", "Settle", "Mark unread", "Rename…", "Rewrite title", "Copy link", "Copy other",
                                       "Archive", "Delete…"])
        #expect(items.filter(\.separatorBefore).map(\.id) == ["rename", "copy-thread", "archive"])
        s.confirmsDelete = false
        #expect(ThreadActionMenu.sidebarItems(s).last?.label == "Delete")
    }

    /// 6316 threadActionMenu.logic.ts:534-556 and 249-268: the header menu's Find in thread sits after the way back and
    /// before Pop out, and its key labels land on Pin, Settle and the title action only.
    @Test func headerMenuFindsAndShowsKeys() {
        var s = ThreadActionMenu.State()
        s.supportsPinning = true
        s.supportsSettlement = true
        s.canFind = true
        s.canPopout = true
        s.shortcutLabels = ["thread.pin": "⇧⌘P", "thread.settle": "⇧⌘S"]
        let items = ThreadActionMenu.items(s)
        #expect(Array(items.map(\.id).prefix(4)) == ["find", "popout", "pin", "settle"])
        #expect(items.filter { $0.detail != nil }.map(\.id) == ["pin", "settle"])
        s.isPoppedOut = true
        #expect(Array(ThreadActionMenu.items(s).map(\.id).prefix(2)) == ["popout", "find"])
        #expect(ThreadActionMenu.items(ThreadActionMenu.State()).allSatisfy { $0.id != "find" && $0.detail == nil })
    }

    /// Pop out opens the row menu's hand off block and the header menu; the way back leads, and read-only clients keep it
    /// (6316 threadActionMenu.logic.ts:169, 486-496, 534-556).
    @Test func popoutMenuItems() {
        var s = ThreadActionMenu.State()
        #expect(!ThreadActionMenu.sidebarItems(s).contains { $0.id == "popout" })
        s.canPopout = true
        let row = ThreadActionMenu.sidebarItems(s)
        let at = row.firstIndex { $0.id == "popout" }
        #expect(at != nil && row[at!].label == "Pop out into window" && row[at!].separatorBefore && row[at! + 1].id == "copy-thread")
        s.isPoppedOut = true
        s.branch = "main"
        #expect(ThreadActionMenu.items(s).first?.label == "Return to main window")
        s.canOperate = false
        #expect(ThreadActionMenu.sidebarItems(s).first { $0.id == "popout" }?.disabled == false)
    }

    /// One Organize entry shows alone; two make the submenu. Groups appear only with `grouped` set.
    @Test func sidebarRowMenuOrganizesGroups() {
        var s = ThreadActionMenu.State()
        s.grouped = false
        #expect(ThreadActionMenu.sidebarItems(s).contains { $0.id == "group" && $0.label == "Add to group…" })
        s.grouped = true
        let organize = ThreadActionMenu.sidebarItems(s).first { $0.id == "organize" }
        #expect(organize?.children.map(\.label) == ["Move to group…", "Remove from group"])
        #expect(organize?.disabled == false)
        s.canShareWithGuest = true
        #expect(ThreadActionMenu.sidebarItems(s).contains { $0.id == "share-guest" && $0.label == "Share with guest…" })
        // Two of them fold under Hand off (6316 threadActionMenu.logic.ts:443-460).
        var moving = s
        moving.canContinueElsewhere = true
        #expect(ThreadActionMenu.sidebarItems(moving).first { $0.id == "hand-off" }?.children.map(\.id) == ["continue-elsewhere", "share-guest"])
        s.canOperate = false
        let locked = ThreadActionMenu.sidebarItems(s).first { $0.id == "organize" }
        #expect(locked?.disabled == true && locked?.children.allSatisfy(\.disabled) == true)
    }

    /// The header menu lists the groups to join, then New group…; with none it offers the dialog alone.
    @Test func headerMenuGroupItems() {
        let docs = ThreadGroup(id: "g1", name: "Docs", icon: nil)
        #expect(ThreadActionMenu.groupItems(grouped: false, groups: []).map(\.label) == ["Add to group…"])
        let items = ThreadActionMenu.groupItems(grouped: true, groups: [docs])
        #expect(items.map(\.id) == ["groups", "ungroup"])
        #expect(items[0].label == "Move to group" && items[0].children.map(\.id) == ["group:g1", "group"])
        #expect(items[0].children.last?.separatorBefore == true)
        var s = ThreadActionMenu.State()
        #expect(!ThreadActionMenu.items(s).contains { $0.id.hasPrefix("group") })
        s.grouped = false
        #expect(ThreadActionMenu.items(s).map(\.id).firstIndex(of: "group") == ThreadActionMenu.items(s).map(\.id).firstIndex(of: "snooze").map { $0 + 1 })
    }

    /// 6316 `canMarkLatestRunUnread` (#44026): a completed run that was not stopped.
    @Test func markUnreadSkipsStoppedRuns() {
        var t = thread("t") {
            $0.latestRunId = RunId("r"); $0.status = .idle
            $0.latestRunCompletedAt = .value("2026-12-01T00:00:00.000Z")
        }
        #expect(ThreadActionMenu.canMarkLatestRunUnread(t))
        t.status = .interrupted
        #expect(!ThreadActionMenu.canMarkLatestRunUnread(t))
        t.status = .idle
        // #58216: a scheduled check that said nothing.
        t.latestRunQuiet = true
        #expect(!ThreadActionMenu.canMarkLatestRunUnread(t))
        t.latestRunQuiet = nil
        t.latestRunCompletedAt = .null
        #expect(!ThreadActionMenu.canMarkLatestRunUnread(t))
    }

    @Test func stateFlipsLabels() {
        var s = ThreadActionMenu.State()
        s.isPinned = true; s.isSettled = true; s.isSnoozed = true; s.isRegeneratingTitle = true; s.autoSettleEnabled = false
        s.projectFilter = (label: "demo", isActive: true)
        s.canRewriteTitle = true
        let items = ThreadActionMenu.items(s)
        let labels = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.label) })
        #expect(labels["unpin"] == "Unpin thread" && labels["unsettle"] == "Un-settle thread" && labels["unsnooze"] == "Wake thread")
        #expect(labels["rewrite-title"] == "Rewriting title…" && labels["filter-by-project"] == "Show all projects")
        #expect(items.first { $0.id == "auto-settle" }?.children.map(\.checked) == [false, true])
        #expect(items.first { $0.id == "auto-settle" }?.children.map(\.label) == ["Follow settings", "Never"])
    }

    @Test func snoozeSubmenuListsPresetsThenCustom() {
        var s = ThreadActionMenu.State()
        s.canSnoozeNow = false
        s.snoozePresets = [SnoozePreset(id: "hour", label: "In 1 hour", whenLabel: "1:00 PM", snoozedUntil: Date())]
        let snooze = ThreadActionMenu.items(s).first { $0.id == "snooze" }
        #expect(snooze?.disabled == true)
        // 5258 threadActionMenu.logic.ts:202-206: the time is the row's detail, not part of its label.
        #expect(snooze?.children.map(\.label) == ["In 1 hour", "Custom…"])
        #expect(snooze?.children.map(\.detail) == ["1:00 PM", nil])
    }

    @Test func readOnlyConnectionsKeepLocalActions() {
        var s = ThreadActionMenu.State()
        s.canOperate = false
        let items = ThreadActionMenu.items(s)
        #expect(items.first { $0.id == "mark-unread" }?.disabled == false)
        #expect(items.first { $0.id == "settle" }?.disabled == true)
        #expect(items.first { $0.id == "copy" }?.children.allSatisfy { !$0.disabled } == true)
        #expect(items.first { $0.id == "copy-thread" }?.disabled == false)
    }

    /// 5258 threadActionMenu.logic.ts:224-226 (#41365): no Mark unread before a run completes or while one runs.
    @Test func markUnreadNeedsACompletedIdleRun() {
        var s = ThreadActionMenu.State()
        s.hasCompletedRun = false
        #expect(!ThreadActionMenu.items(s).contains { $0.id == "mark-unread" })
        s.hasCompletedRun = true
        s.isRunning = true
        #expect(!ThreadActionMenu.items(s).contains { $0.id == "mark-unread" })
        s.isRunning = false
        #expect(ThreadActionMenu.items(s).contains { $0.id == "mark-unread" })
    }

    /// 5258 threadActionMenu.logic.test.ts "disables only rename where no inline title editor exists" (#31545).
    @Test func searchResultsDisableOnlyRename() {
        var s = ThreadActionMenu.State()
        s.canRename = false
        let disabled = ThreadActionMenu.items(s).filter(\.disabled).map(\.id)
        #expect(disabled == ["rename"])
    }

    @Test func removingDropsItemsAtAnyDepth() {
        let items = ThreadActionMenu.removing(["snooze:custom", "delete"], from: ThreadActionMenu.items(ThreadActionMenu.State()))
        #expect(!items.contains { $0.id == "delete" })
        #expect(items.first { $0.id == "snooze" }?.children.contains { $0.id == "snooze:custom" } == false)
    }
}

@Suite("Undo notice")
@MainActor
struct ThreadUndoLedgerTests {
    @Test func consecutiveActionsOfOneKindGroup() {
        let ledger = ThreadUndoLedger()
        ledger.show(.settled, claim: ledger.begin("settle", "a")) {}
        ledger.show(.settled, claim: ledger.begin("settle", "b")) {}
        #expect(ledger.notice?.action == .settled && ledger.notice?.count == 2)
        #expect(ThreadUndoLedger.text(.settled, count: 2) == "Settled 2,")
        ledger.show(.snoozed, claim: ledger.begin("snooze", "c")) {}
        #expect(ledger.notice?.action == .snoozed && ledger.notice?.count == 1)
        #expect(ThreadUndoLedger.text(.snoozed, count: 1) == "Snoozed,")
    }

    @Test func aLaterClaimExpiresTheUndo() {
        let ledger = ThreadUndoLedger()
        ledger.show(.unpinned, claim: ledger.begin("pin", "a")) {}
        ledger.invalidate("pin", "a")
        #expect(ledger.notice == nil)
        let stale = ledger.begin("settle", "b")
        _ = ledger.begin("settle", "b")
        ledger.show(.settled, claim: stale) {}
        #expect(ledger.notice == nil)
    }

    /// T3 4928 #25444: archiving a thread ends its settle Undo; deleting it ends its archive Undo too.
    @Test func archivingOrDeletingExpiresTheThreadsEarlierUndos() {
        let ledger = ThreadUndoLedger()
        ledger.show(.settled, claim: ledger.begin("settle", "a")) {}
        ledger.show(.archived, claim: ledger.begin("archive", "b")) {}
        ledger.expireListPlacement("a")
        #expect(ledger.notice?.action == .archived)
        ledger.expireListPlacement("b")
        #expect(ledger.notice?.action == .archived)
        ledger.expireListPlacement("b", archive: true)
        #expect(ledger.notice == nil)
    }

    @Test func undoRunsTheGroupOnce() async {
        let ledger = ThreadUndoLedger()
        var runs: [String] = []
        ledger.show(.settled, claim: ledger.begin("settle", "a")) { runs.append("a") }
        ledger.show(.settled, claim: ledger.begin("settle", "b")) { runs.append("b") }
        #expect(ledger.undoLatest())
        #expect(!ledger.undoLatest())
        #expect(ledger.notice == nil)
        for _ in 0..<10 where runs.count < 2 { await Task.yield() }
        #expect(runs.sorted() == ["a", "b"])
    }

    @Test func expiryEndsEverything() {
        let ledger = ThreadUndoLedger()
        ledger.show(.archived, claim: ledger.begin("archive", "a")) {}
        ledger.expireAll()
        #expect(ledger.notice == nil)
        #expect(!ledger.undoLatest())
    }

    /// showThreadUndoNotice.test.ts in 3473 (21da3061aa).
    @Test func aNewNoticeClaimsModZFromTextFieldsUntilReleased() {
        let ledger = ThreadUndoLedger()
        #expect(!ledger.claimsShortcut)
        ledger.show(.settled, claim: ledger.begin("settle", "a")) {}
        #expect(ledger.claimsShortcut)
        ledger.releaseShortcut()
        #expect(!ledger.claimsShortcut)
        ledger.show(.unpinned, claim: ledger.begin("pin", "b")) {}
        #expect(ledger.claimsShortcut)
        ledger.undoLatest()
        ledger.undoLatest()
        #expect(!ledger.claimsShortcut)
        ledger.show(.settled, claim: ledger.begin("settle", "c")) {}
        ledger.expireAll()
        #expect(!ledger.claimsShortcut)
    }
}
