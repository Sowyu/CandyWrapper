import Testing
import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// The cache's patched and in-place lists equal fresh builds.
@MainActor
struct SidebarCachePatchTests {
    /// A patch under Dither keeps the row in its project section, as a fresh build draws it.
    @Test func ditherPatchKeepsProjectSection() throws {
        var input = ThemeRuntimeInput()
        input.ditherDark = true
        input.ditherLight = true
        ThemeRuntime.apply(input)
        defer { ThemeRuntime.apply(ThemeRuntimeInput()) }
        let projects = [SidebarPreview.project("p0", "project-0")]
        var snap = SidebarPreview.snapshot(projects: projects, threads: [
            SidebarPreview.thread("b1", "with a branch", project: "p0", kind: .read, minutesAgo: 5, extra: ["branch": "fix/x"]),
            SidebarPreview.thread("b2", "no branch", project: "p0", kind: .read, minutesAgo: 9),
        ])
        var state = SidebarListState()
        state.dither = true
        let nowMs = TimestampFormat.nowMs(SidebarPreview.referenceNow)
        let cache = SidebarListCache()
        var items = SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs, cache: cache)
        snap.threads[0].title = "renamed with a branch"
        snap.threads[1].title = "renamed without one"
        let patch = try #require(cache.patch(snapshot: snap, state: state, nowMs: nowMs))
        #expect(patch.count == 2)
        for (at, item) in patch { items[at] = item }
        let fresh = SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs)
        #expect(items == fresh)
        for (_, item) in patch {
            guard case .row(let model) = item else { Issue.record("not a row"); continue }
            #expect(model.inProjectSection)
        }
    }

    /// With the Working shelf on (T3's default) a change in place still patches, and the list equals a fresh build as
    /// threads start, stop, wait out the grace and join a group.
    @Test func workingShelfListsMatchFreshBuilds() throws {
        var state = SidebarListState()
        state.workingShelfEnabled = true
        state.workingExpanded = true
        let tracker = SidebarInboxReturnTracker()
        state.inboxReturns = tracker
        var nowMs = TimestampFormat.nowMs(SidebarPreview.referenceNow)
        let kinds: [SidebarPreview.Kind] = [.read, .working, .done, .read, .working]
        var snap = SidebarPreview.snapshot(projects: [SidebarPreview.project("p0", "project-0")], threads: (0..<20).map {
            SidebarPreview.thread("t\($0)", "thread \($0)", project: "p0", kind: kinds[$0 % kinds.count], minutesAgo: Double($0 * 3 + 1))
        })
        let idle = SidebarPreview.snapshot(projects: [], threads: [
            SidebarPreview.thread("idle", "idle", project: "p0", kind: .done, minutesAgo: 2),
        ]).threads[0]
        let cache = SidebarListCache()
        func observe() { tracker.observe(snap.threads.map { SidebarThread($0) }, nowMs: nowMs) }
        func check(_ what: String) {
            observe()
            let cached = SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs, cache: cache)
            #expect(cached == SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs), "\(what)")
        }
        check("first")
        #expect(cache.context(snapshot: snap, state: state, nowMs: nowMs).shelves.working.count == 8)
        check("recorded")
        snap.threads[1].title = "renamed while working"
        snap.threads[3].title = "renamed in the inbox"
        observe()
        let patch = try #require(cache.patch(snapshot: snap, state: state, nowMs: nowMs))
        #expect(patch.count == 2)
        // Thread 1 stops: it keeps its Working place for the grace, then goes to the top of the inbox by itself.
        let id = snap.threads[1].id
        snap.threads[1] = idle
        snap.threads[1].id = id
        check("stopped")
        nowMs += SidebarInboxReturnTracker.workingExitGraceMs + 1
        check("grace over")
        #expect(cache.context(snapshot: snap, state: state, nowMs: nowMs).shelves.working.count == 7)
        snap.threads[0] = snap.threads[4]
        snap.threads[0].id = ThreadId("t0")
        check("started")
        snap.threads[6].pinnedAt = T3Timestamp(epochMs: nowMs)
        check("pinned while working")
        state.workingShelfEnabled = false
        check("shelf off")
    }

    /// Every thread changes in place at once: the shelves still equal a fresh build.
    @Test func everyThreadChangedInPlaceMatchesFreshBuild() {
        var state = SidebarListState()
        state.settledExpanded = true
        state.settledVisibleCount = 2_000
        let nowMs = TimestampFormat.nowMs(SidebarPreview.referenceNow)
        let cache = SidebarListCache()
        var snap = SidebarLoadTests.loadSnapshot()
        _ = SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs, cache: cache)
        for i in snap.threads.indices { snap.threads[i].title += " (edited)" }
        let cached = SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs, cache: cache)
        #expect(cached == SidebarListBuilder.items(snapshot: snap, state: state, nowMs: nowMs))
    }
}
