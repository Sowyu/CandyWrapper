import AppKit
import DesignSystem
import Testing
import T3Protocol
import T3Store
@testable import Features

@MainActor
struct SidebarFoldersTests {
    let now = TimestampFormat.nowMs(SidebarPreview.referenceNow)

    @Test func foldersKeepTheOpenRowWhenClosed() throws {
        let snapshot = SidebarPreview.snapshot(projects: [SidebarPreview.project("p", "Demo"), SidebarPreview.project("empty", "Empty")], threads: [
            SidebarPreview.thread("pin", "Pinned", project: "p", kind: .read, minutesAgo: 1, extra: ["pinnedAt": "2026-10-01T12:00:00Z"]),
            SidebarPreview.thread("open", "Open", project: "p", kind: .read, minutesAgo: 2),
            SidebarPreview.thread("run", "Working", project: "p", kind: .working, minutesAgo: 3),
        ])
        var state = SidebarListState(activeThreadId: ThreadId(rawValue: "open"))
        state.boringSidebarEnabled = true
        state.workingShelfEnabled = true
        let groups = SidebarModel.buildProjectGroups(snapshot.projects)
        state.collapsedProjects = Set(groups.map(\.key))
        let cache = SidebarListCache()
        let items = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: cache)
        let headers = items.compactMap { if case .projectHeader(let h) = $0 { h } else { nil } }
        // A project with no active threads gets no folder (T3 3824 #26387).
        #expect(headers.map(\.label) == ["Demo"])
        let demo = try #require(headers.first(where: { $0.label == "Demo" }))
        #expect(demo.count == 1 && demo.dot == .working && demo.folder)
        #expect(items.first?.key == "thread:pin")
        let open = try #require(items.compactMap { if case .row(let r) = $0, r.id.rawValue == "open" { r } else { nil } }.first)
        #expect(open.variant == .slim && open.inProjectSection)
        #expect(!items.contains { if case .shelfHeader(.working, _, _, _) = $0 { true } else { false } })
        // A hidden status change must rebuild the folder's dot, even though it has no visible row.
        #expect(cache.patch(snapshot: snapshot, state: state, nowMs: now) == nil)
    }

    /// Screen pass 3, item 9: Labs' Two-line folder rows turned on with the sidebar already drawn puts folder rows
    /// with an environment on two lines (#26463; the environment line is T3 5258 SidebarThreadRow.tsx:1276-1283).
    @Test func twoLineFolderRowsApplyToADrawnSidebar() throws {
        var shells = MergedShell()
        shells.set(SidebarPreview.snapshot(projects: [SidebarPreview.project("p", "Demo")], threads: [
            SidebarPreview.thread("blue", "Blue", project: "p", kind: .read, minutesAgo: 2, extra: ["branch": "main"]),
        ]), environmentId: "local")
        let snapshot = try #require(shells.merged(order: ["local"]))
        var state = SidebarListState()
        state.environments = SidebarEnvironments(primaryId: "local", labels: ["local": "This Mac"])
        state.boringSidebarEnabled = true
        let cache = SidebarListCache()
        func blue() throws -> SidebarItem {
            try #require(SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: cache).first {
                if case .row(let r) = $0 { r.id.localId.rawValue == "blue" } else { false }
            })
        }
        #expect(try blue().height == 36)
        state.boringSidebarMultilineRows = true
        #expect(try blue().height == 54)
        // The cause on screen: the sidebar's settings observer ignored the key, so the switch waited for a relaunch.
        #expect(SidebarContentView.listSettingKeys.contains("boringSidebarMultilineRows"))
    }

    /// T3 3824 #26387 (Sidebar.logic.ts:920-948, Sidebar.tsx:1283): an empty project keeps its folder only while
    /// you filter to it, so it can start a thread.
    @Test func anEmptyProjectKeepsItsFolderOnlyWhileFiltered() {
        let snapshot = SidebarPreview.snapshot(projects: [SidebarPreview.project("p", "Demo"), SidebarPreview.project("empty", "Empty")], threads: [
            SidebarPreview.thread("open", "Open", project: "p", kind: .read, minutesAgo: 2),
        ])
        var state = SidebarListState()
        state.boringSidebarEnabled = true
        func labels() -> [String] {
            SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: SidebarListCache())
                .compactMap { if case .projectHeader(let h) = $0 { h.label } else { nil } }
        }
        #expect(labels() == ["Demo"])
        state.projectScopeKeys = SidebarModel.buildProjectGroups(snapshot.projects).map(\.key)
        #expect(Set(labels()) == ["Demo", "Empty"])
    }

    /// 6316 #55602 (SidebarProjectFolderHeader.tsx:165): a pinned project's folder shows a pin after its name.
    @Test func pinnedFoldersShowAPin() {
        var pinned = SidebarPreview.project("p", "Demo")
        pinned["pinnedAt"] = "2026-10-01T12:00:00.000Z"
        let snapshot = SidebarPreview.snapshot(projects: [pinned, SidebarPreview.project("q", "Other")], threads: [
            SidebarPreview.thread("a", "A", project: "p", kind: .read, minutesAgo: 2),
            SidebarPreview.thread("b", "B", project: "q", kind: .read, minutesAgo: 3),
        ])
        var state = SidebarListState()
        state.boringSidebarEnabled = true
        let headers = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: SidebarListCache())
            .compactMap { if case .projectHeader(let h) = $0 { (h.label, h.folderPinned) } else { nil } }
        #expect(headers.map(\.0) == ["Demo", "Other"] && headers.map(\.1) == [true, false])
    }

    /// T3 3824 #26391 (Sidebar.tsx:463, :657-661): folders list threads by your latest message, not their order keys.
    @Test func foldersListThreadsByYourLatestMessage() {
        let snapshot = SidebarPreview.snapshot(projects: [SidebarPreview.project("p", "Demo")], threads: [
            SidebarPreview.thread("first", "First", project: "p", kind: .read, minutesAgo: 10,
                                  extra: ["activeOrderKey": "a0", "latestUserAuthoredMessageAt": "2026-10-09T11:55:00Z"]),
            SidebarPreview.thread("second", "Second", project: "p", kind: .read, minutesAgo: 10,
                                  extra: ["activeOrderKey": "a1", "latestUserAuthoredMessageAt": "2026-10-09T11:58:00Z"]),
        ])
        var state = SidebarListState()
        let cache = SidebarListCache()
        func rows(_ snapshot: ShellSnapshot) -> [String] {
            SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: cache)
                .compactMap { if case .row(let r) = $0 { r.id.rawValue } else { nil } }
        }
        #expect(rows(snapshot) == ["first", "second"])
        state.boringSidebarEnabled = true
        #expect(rows(snapshot) == ["second", "first"])
        // A new message moves its thread up through the cache's in-place pass too.
        let sent = SidebarPreview.snapshot(projects: [SidebarPreview.project("p", "Demo")], threads: [
            SidebarPreview.thread("first", "First", project: "p", kind: .read, minutesAgo: 10,
                                  extra: ["activeOrderKey": "a0", "latestUserAuthoredMessageAt": "2026-10-09T11:59:00Z"]),
            SidebarPreview.thread("second", "Second", project: "p", kind: .read, minutesAgo: 10,
                                  extra: ["activeOrderKey": "a1", "latestUserAuthoredMessageAt": "2026-10-09T11:58:00Z"]),
        ])
        #expect(rows(sent) == ["first", "second"])
    }

    /// #42884: the folder rows are saved on this device, so a project scope shows them read-only.
    @Test func boringSidebarRowsAreReadOnlyForAProject() {
        let context = SettingsPageContext()
        context.client.apply(["boringSidebarEnabled": .bool(true)])
        context.scope = SettingsProjectTests.scope([SettingsProjectTests.env("server"), SettingsProjectTests.env("laptop")])
        let page = BetaSettingsView(context: context)
        for id in ["boring-sidebar", "boring-sidebar-multiline"] {
            #expect((page.anchors[id] as? SettingsRowView)?.inertReason == "Saved on this device. Select All projects to change it.")
        }
    }

    /// #33131: the Beta switch follows `boringSidebarEnabled` alone; the legacy sidebar opt-in is gone.
    @Test func boringSidebarSwitchWritesOnlyItsOwnSetting() {
        let context = SettingsPageContext()
        context.client.apply(["boringSidebarEnabled": .bool(true)])
        let page = BetaSettingsView(context: context)
        let row = page.anchors["boring-sidebar"] as? SettingsRowView
        let toggle = row?.control as? SwitchView
        #expect(toggle?.isOn == true)
        var patch: [String: JSONValue] = [:]
        context.writeClient = { patch = $0 }
        toggle?.onChange?(false)
        #expect(patch == ["boringSidebarEnabled": .bool(false)])
    }

    @Test func cursorKeychainSwitchOnlyForServersThatStillHaveIt() {
        let old = ServerSettingsValues(.object(["cursorKeychainUsageEnabled": .bool(false)]))
        let new = ServerSettingsValues(.object([:]))
        #expect(ProvidersSettingsView.showsCursorKeychainToggle(platformOS: "darwin", settings: old))
        #expect(!ProvidersSettingsView.showsCursorKeychainToggle(platformOS: "darwin", settings: new))
        #expect(!ProvidersSettingsView.showsCursorKeychainToggle(platformOS: "linux", settings: old))
    }
}
