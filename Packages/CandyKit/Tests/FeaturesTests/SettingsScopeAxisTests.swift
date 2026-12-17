import Foundation
import Testing
import T3Protocol
@testable import Features

/// The checkout scope and the scope menus' rows against 6316's settingsScope.ts, settingsScopeAxis.ts and
/// SettingsScopeSentence.tsx (settingsScope.test.ts and settingsScopeAxis.test.ts cover the same cases).
@MainActor
struct SettingsScopeAxisTests {
    static func json(_ text: String) -> JSONValue { try! JSONValue(parsing: Data(text.utf8)) }

    static func env(_ id: String, _ settings: String = "{}", url: String? = nil, connected: Bool = true, pinned: Bool = false) -> SettingsScopeEnvironment {
        SettingsScopeEnvironment(id: id, label: id.capitalized, displayURL: url, connected: connected, settings: ServerSettingsValues(json(settings)),
                                 capabilities: ["projectSettingsOverrides"], pinned: pinned, pinnable: id != "spare")
    }

    /// "app" with two checkouts on server (/src/app and /wt/app-2) and one on laptop.
    static let members = [
        SettingsScopeProject.Member(environmentId: "server", projectId: "p1", title: "app", workspaceRoot: "/src/app"),
        SettingsScopeProject.Member(environmentId: "server", projectId: "p2", title: "app", workspaceRoot: "/wt/app-2"),
        SettingsScopeProject.Member(environmentId: "laptop", projectId: "p3", title: "app", workspaceRoot: "/src/app"),
    ]

    static func scope(_ selection: SettingsScopeSelection, envs: [SettingsScopeEnvironment]? = nil) -> SettingsScopeState {
        SettingsScopeState(selection: selection, environments: envs ?? [env("server"), env("laptop")], primaryId: "server",
                           projects: [SettingsScopeProject(key: "app", displayName: "app", members: members)])
    }

    // MARK: Resolution

    @Test func checkoutResolvesToOneMember() {
        let s = Self.scope(.init(machine: "server", project: "app", checkout: "server:/wt/app-2"))
        #expect(s.kind == .checkout("app"))
        #expect(s.isProjectScope)
        #expect(s.members.map(\.projectId) == ["p2"])
        #expect(s.environmentIds == ["server"])
        // The label names the folder only when the environment holds another checkout.
        #expect(s.label == "app / Server · /wt/app-2")
        #expect(Self.scope(.init(project: "app", checkout: "laptop:/src/app")).label == "app / Laptop")
    }

    @Test func unavailableCheckoutsNeverBroaden() {
        #expect(Self.scope(.init(checkout: "server:/src/app")).kind == .unavailable("Select a project to choose one of its checkouts."))
        #expect(Self.scope(.init(machine: "laptop", project: "app", checkout: "server:/src/app")).kind
            == .unavailable("This checkout is no longer available in the selected project and environment."))
        let gone = Self.scope(.init(project: "app", checkout: "server:/gone"))
        #expect(gone.members.isEmpty)
        #expect(gone.plan(["defaultAutoPull": .bool(true)]).writes.isEmpty)
        // A checkout whose environment left the list.
        #expect(Self.scope(.init(project: "app", checkout: "laptop:/src/app"), envs: [Self.env("server")]).kind
            == .unavailable("This checkout's environment is no longer available."))
    }

    @Test func checkoutWritesOnlyItsOwnOverride() {
        let s = Self.scope(.init(machine: "server", project: "app", checkout: "server:/src/app"))
        let plan = s.plan(["defaultAutoPull": .bool(true)])
        #expect(plan.unavailableReason == nil)
        #expect(plan.writes.count == 1)
        #expect(plan.writes[0].environmentId == "server")
        #expect(plan.writes[0].patch["projectSettingsOverrides"]?.objectValue?.keys.sorted() == ["p1"])
        // The project scope on the same machine writes both checkouts.
        let project = Self.scope(.init(machine: "server", project: "app")).plan(["defaultAutoPull": .bool(true)])
        #expect(project.writes[0].patch["projectSettingsOverrides"]?.objectValue?.keys.sorted() == ["p1", "p2"])
        // Environment-wide keys stay refused, and a clear drops only this checkout's entry.
        #expect(s.plan(["fastWorktreeCheckout": .bool(true)]).writes.isEmpty)
        #expect(s.planClear(["defaultAutoPull"]).writes.first?.patch["projectSettingsOverrides"]?.objectValue?.keys.sorted() == ["p1"])
    }

    @Test func checkoutReadsItsOwnOverride() {
        let envs = [Self.env("server", #"{"projectSettingsOverrides": {"p2": {"defaultAutoPull": true}}}"#), Self.env("laptop")]
        let one = Self.scope(.init(machine: "server", project: "app", checkout: "server:/wt/app-2"), envs: envs)
        #expect(one.values.bool("defaultAutoPull"))
        #expect(one.inheritance(["defaultAutoPull"]).state == .overridden)
        #expect(!one.isMixed(["defaultAutoPull"]))
        let both = Self.scope(.init(machine: "server", project: "app"), envs: envs)
        #expect(both.isMixed(["defaultAutoPull"]))
    }

    // MARK: Axes

    @Test func checkoutChoicesNeedSeveralOnOneEnvironment() {
        let group = Self.scope(.init()).projects[0]
        #expect(SettingsScopeAxis.checkoutChoices(group, .init(project: "app")).isEmpty)
        #expect(SettingsScopeAxis.checkoutChoices(group, .init(machine: "server", project: "app")).map(\.projectId) == ["p1", "p2"])
        #expect(SettingsScopeAxis.checkoutChoices(group, .init(machine: "laptop", project: "app")).isEmpty)
        // A picked checkout keeps its siblings listed even without a machine.
        #expect(SettingsScopeAxis.checkoutChoices(group, .init(project: "app", checkout: "server:/src/app")).count == 2)
    }

    @Test func axisSelectionsFollowT3() {
        let picked = SettingsScopeAxis.selectCheckout(.init(project: "app"), Self.members[1])
        #expect(picked == .init(machine: "server", project: "app", checkout: "server:/wt/app-2"))
        #expect(SettingsScopeAxis.selectCheckout(picked, nil) == .init(machine: "server", project: "app"))
        #expect(SettingsScopeAxis.selectEnvironment(picked, "laptop") == .init(machine: "laptop", project: "app"))
        #expect(SettingsScopeAxis.selectProject(picked, nil) == .init(machine: "server"))
    }

    @Test func checkoutLabelsFallBackToPathOnRepeatedNames() {
        let a = SettingsScopeProject.Member(environmentId: "s", projectId: "a", title: "x", workspaceRoot: "/one/app")
        let b = SettingsScopeProject.Member(environmentId: "s", projectId: "b", title: "x", workspaceRoot: "/two/app")
        let c = SettingsScopeProject.Member(environmentId: "s", projectId: "c", title: "x", workspaceRoot: "/two/app-3")
        #expect(SettingsScopeAxis.checkoutLabel(a, [a, b, c]) == "/one/app")
        #expect(SettingsScopeAxis.checkoutLabel(c, [a, b, c]) == "app-3")
        #expect(SettingsScopeAxis.checkoutOptions([c]) == [.init(value: "s:/two/app-3", label: "app-3", secondary: "/two/app-3")])
    }

    @Test func environmentRowsListHoldersPinnedFirstWithAddresses() {
        let envs = [Self.env("server", url: "http://127.0.0.1:47392/"), Self.env("laptop", url: "https://laptop.example", connected: false, pinned: true),
                    Self.env("spare")]
        let all = SettingsScopeAxis.environmentOptions(Self.scope(.init(), envs: envs))
        #expect(all.map(\.value) == ["laptop", "server", "spare"])
        #expect(all.map(\.secondary) == ["laptop.example", "127.0.0.1:47392", "spare"])
        #expect(all.map(\.offline) == [true, false, false])
        // "spare" isn't saved, so it gets no pin button.
        #expect(all.map(\.pinned) == [true, false, nil])
        // A chosen project lists only the environments that hold it.
        #expect(SettingsScopeAxis.environmentOptions(Self.scope(.init(project: "app"), envs: envs)).map(\.value) == ["laptop", "server"])
        // One environment shows no address.
        #expect(SettingsScopeAxis.environmentOptions(Self.scope(.init(), envs: [Self.env("server", url: "http://h:1")])).map(\.secondary) == [""])
    }

    @Test func duplicateEnvironmentLabelsGetAnAddress() {
        var twin = Self.env("server", url: "http://b:2")
        twin.id = "twin"
        let envs = [Self.env("server", url: "http://a:1"), twin]
        #expect(SettingsScopeAxis.environmentLabel(envs[0], envs) == "Server · a:1")
        twin.displayURL = "http://a:1"
        #expect(SettingsScopeAxis.environmentLabels(Self.env("server", url: "http://a:1"), [Self.env("server", url: "http://a:1"), twin]).secondary == "server")
    }

    @Test func projectRowsShowLocationArchivedAndFollowTheEnvironment() {
        let other = SettingsScopeProject(key: "lib", displayName: "lib", members: [.init(environmentId: "laptop", projectId: "l", title: "lib", workspaceRoot: "/src/lib")],
                                         archived: true)
        let twin = SettingsScopeProject(key: "app2", displayName: "app", members: [.init(environmentId: "laptop", projectId: "q", title: "app", workspaceRoot: "/x/app")])
        var s = Self.scope(.init())
        s.projects += [other, twin]
        let rows = SettingsScopeAxis.projectOptions(s)
        #expect(rows.first { $0.value == "lib" }?.secondary == "Archived · /src/lib")
        // Same name, different machines: the machines with addresses.
        #expect(rows.first { $0.value == "app2" }?.secondary == "Laptop · laptop")
        s.selection = .init(machine: "server")
        #expect(SettingsScopeAxis.projectOptions(s).map(\.value) == ["app"])
        // Settings > Projects' rows: "Archived" first.
        #expect(SettingsProjectChoicesView.secondary(other, duplicates: 1, environments: s.environments) == "Archived · /src/lib")
    }

    @Test func rowsKeepTheirOpeningOrder() {
        let a = SettingsScopeAxis.Option(value: "a", label: "A"), b = SettingsScopeAxis.Option(value: "b", label: "B"),
            c = SettingsScopeAxis.Option(value: "c", label: "C")
        #expect(SettingsScopeAxis.keepOrder([b, a, c], ["a", "b"]).map(\.value) == ["a", "b", "c"])
        #expect(SettingsScopeAxis.keepOrder([b, a], nil).map(\.value) == ["b", "a"])
        #expect(SettingsScopeAxis.matches(.init(value: "x", label: "Café", secondary: "/src"), "cafe"))
        #expect(!SettingsScopeAxis.matches(.init(value: "x", label: "Café"), "tea"))
    }
}
