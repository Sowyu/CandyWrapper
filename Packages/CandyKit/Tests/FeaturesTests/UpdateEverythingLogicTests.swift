import Testing
import T3Protocol
@testable import Features

/// Ported from T3 3105 sidebar/updateEverything.logic.test.ts.
struct UpdateEverythingLogicTests {
    typealias L = UpdateEverythingLogic

    static func machine(_ id: String, _ version: String?, _ path: ServerSelfUpdateCapability?, connected: Bool = true,
                        canMaintain: Bool = true, updating: Bool = false, own: Bool = false) -> L.Machine {
        L.Machine(environmentId: id, label: id, serverVersion: version, connected: connected, canMaintain: canMaintain, updating: updating,
                  capabilities: ServerUpdateCapabilities(selfUpdate: path, desktopAppUpdate: path == .desktopManaged), ownServer: own)
    }

    /// #37490: a Stable desktop app is not offered a Nightly server; a Nightly desktop host still takes Stable.
    @Test func desktopTrackSkips() {
        let target = "0.0.51-nightly.20261101.4"
        let (targets, skipped) = L.serverTargets([Self.machine("stable-desktop", "0.0.40", .desktopManaged),
                                                  Self.machine("nightly-desktop", "0.0.49-nightly.20261001.3", .desktopManaged)], target: target)
        #expect(targets.map(\.label) == ["nightly-desktop"])
        #expect(skipped.map(\.reason) == ["on the stable channel"])
    }

    @Test func targetsAndSkips() {
        let (targets, skipped) = L.serverTargets([
            Self.machine("service", "0.0.40", .bootService),
            Self.machine("nightly-service", "0.0.49-nightly.20261001.3", .bootService),
            Self.machine("other-desktop", "0.0.49-nightly.20261001.3", .desktopManaged),
            Self.machine("offline", "0.0.40", .bootService, connected: false),
            Self.machine("never-connected", nil, .bootService),
            Self.machine("no-scope", "0.0.40", .bootService, canMaintain: false),
            Self.machine("busy", "0.0.40", .bootService, updating: true),
            Self.machine("current", "0.0.50", .bootService),
            Self.machine("current-offline", "0.0.50", .bootService, connected: false),
            Self.machine("manual", "0.0.40", nil),
            Self.machine("own", "0.0.40", nil, own: true),
        ], target: "0.0.50")
        #expect(targets.map(\.label) == ["service", "other-desktop", "own"])
        #expect(skipped.map { [$0.label, $0.reason] } == [
            ["nightly-service", "on the nightly channel"], ["offline", "not connected"], ["never-connected", "still loading"],
            ["no-scope", "no permission"], ["busy", "already updating"], ["manual", "needs a manual update"],
        ])
    }

    /// updateEverything.logic.ts:152-173 at 5258 (#41672) and :54-56 (#33030).
    @Test func skipsSayWhy() {
        var off = Self.machine("off", "0.0.40", .bootService, connected: false)
        off.turnedOff = true
        var down = Self.machine("down", "0.0.40", .bootService, connected: false)
        down.connectionError = "Connection refused"
        var desk = Self.machine("desk", "0.0.40", .desktopManaged)
        desk.capabilities.desktopAppUpdate = false
        let (_, skipped) = L.serverTargets([off, down, desk], target: "0.0.50")
        #expect(skipped.map(\.reason) == ["turned off", "Connection refused", "update T3 Code on that machine"])
    }

    @Test func describesThePass() {
        let alvin = Self.machine("alvin", "0.0.40", .bootService), studio = Self.machine("studio", "0.0.40", .desktopManaged)
        let d = L.describe(localVersion: "0.0.50", servers: [alvin, studio], target: "0.0.50",
                           providerMachines: [("alvin", "alvin", ["Codex", "Claude"]), ("box", "box", ["Cursor"])])
        #expect(d.summary == "Update this app, 2 servers, and 3 providers")
        #expect(d.lines == ["This app: 0.0.50, restarts last", "alvin: server to 0.0.50, Codex, Claude", "studio: desktop app update", "box: Cursor"])
        #expect(L.describe(localVersion: nil, servers: [], target: "x", providerMachines: [("a", "alvin", ["Codex"])]).summary == "Update 1 provider")
    }

    @Test func runStatusAndToast() {
        let m = L.RunMachine(environmentId: "a", label: "alvin", updatesProviders: true, updatesServer: true)
        #expect(L.status(m, phase: .providers, server: .idle) == .providers)
        #expect(L.status(m, phase: .servers, server: .idle) == .waiting)
        #expect(L.status(m, phase: .servers, server: .running(stage: .resuming, fromVersion: "1", targetVersion: "2")) == .restarting)
        #expect(L.status(m, phase: .servers, server: .running(stage: .installing, fromVersion: "1", targetVersion: "2")) == .downloading)
        var done = m; done.failed = true
        #expect(L.status(done, phase: .servers, server: .idle) == .failed)
        let r = L.Result(localVersion: "0.0.50", updatedServers: 1, updatedProviders: 2, failures: ["alvin: offline"])
        #expect(L.toast(r, appVersion: "0.0.50")?.title == "Updated this app, 1 server, and 2 providers")
        #expect(L.toast(L.Result(localVersion: nil, updatedServers: 0, updatedProviders: 0, failures: ["alvin: offline"]), appVersion: "1")?.title == "Update failed")
        #expect(L.toast(L.Result(localVersion: nil, updatedServers: 0, updatedProviders: 0, failures: []), appVersion: "1") == nil)
        #expect(L.threadsLine(stopped: 1, continuing: 2) == "3 running threads will be interrupted. 2 can resume after the restart.")
        #expect(L.channel("0.0.46-nightly.20261014.3105") == "nightly" && L.channel("0.0.46") == "stable")
    }

    /// A server is behind when its own track has something newer, whatever T3 version this build was made for.
    @Test func eachServerFollowsItsOwnTrack() {
        #expect(L.Pending(app: true, runtime: true, servers: 2, providers: 3).count == 7)
        let client = "0.1.13-nightly.20261125.5258"
        let npm = PublishedReleases(latest: "0.1.16", nightly: "0.1.17-nightly.20261217.6360")
        func target(_ server: String, _ published: PublishedReleases?) -> String { L.newestTarget(for: server, published: published, client: client) }
        // The report: a server already on this build's T3 version never had an update.
        #expect(target(client, npm) == npm.nightly)
        #expect(target("0.1.15", npm) == "0.1.16" && target("0.1.16", npm) == "0.1.16")
        // Nobody asked npm yet: this build's version is the floor on its track, and another track offers nothing.
        #expect(target("0.1.12-nightly.20261120.5000", nil) == client)
        #expect(target("0.1.15", nil) == "0.1.15" && target("0.1.15", PublishedReleases(nightly: npm.nightly)) == "0.1.15")
        // npm can trail this build for a while.
        #expect(target(client, PublishedReleases(nightly: "0.1.12-nightly.20261120.5000")) == client)

        func machine(_ id: String, _ version: String) -> L.Machine {
            var m = L.Machine(environmentId: id, label: id, serverVersion: version, connected: true, canMaintain: true, updating: false,
                              capabilities: ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service")]))
            m.target = target(version, npm)
            return m
        }
        let all = [machine("stable", "0.1.15"), machine("nightly", client), machine("current", "0.1.16"), machine("newest", npm.nightly!)]
        let (targets, skipped) = L.serverTargets(all, target: client)
        #expect(targets.map(\.environmentId) == ["stable", "nightly"] && skipped.isEmpty)
        let d = L.describe(localVersion: nil, servers: targets, target: client, providerMachines: [])
        #expect(d.version == "0.1.16 and 0.1.17-nightly.20261217.6360")
        #expect(d.lines == ["stable: server to 0.1.16", "nightly: server to 0.1.17-nightly.20261217.6360"])
        #expect(L.serverUpdateNotice(all, target: client) == "2 server updates available: stable runs 0.1.15 and 1 more, the newest is 0.1.16")
    }
}

extension UpdateEverythingLogicTests {
    /// updateEverything.logic.test.ts:142-178 (3814).
    @Test func oneRowPerMachineMergesAppServerProvidersAndSkippedReasons() {
        let server = Self.machine("npm", "1.0.0", .bootService)
        let d = L.describe(localVersion: "1.1.0", servers: [server], target: "1.1.0",
            providerMachines: [("npm", "Remote", ["Codex", "Claude"]), ("local", "Mainbook", ["Codex"]), ("manual", "Manual", ["Claude"])],
            localMachines: [("local", "Mainbook"), ("wsl", "Mainbook WSL")],
            skipped: [.init(environmentId: "manual", label: "Manual", reason: "needs a manual update"),
                      .init(environmentId: "offline", label: "Offline", reason: "not connected")])
        #expect(d.rows.map(\.environmentId) == ["local", "wsl", "npm", "manual", "offline"])
        #expect(d.rows.map(\.app) == [.thisApp, .thisApp, .server, nil, nil])
        #expect(d.rows.map(\.providers) == [["Codex"], [], ["Codex", "Claude"], ["Claude"], []])
        #expect(d.rows.map(\.skipped) == [nil, nil, nil, "needs a manual update", "not connected"])
        #expect(d.updatingRows.count == 4 && d.providerCount == 4 && d.version == "1.1.0")
        #expect(L.describe(localVersion: "2", servers: [], target: "x", providerMachines: []).rows.first?.environmentId == nil)
        #expect(L.describe(localVersion: nil, servers: [Self.machine("desktop", "1", .desktopManaged)], target: "2", providerMachines: []).version == nil)
    }

    /// The capsule's words and actions (5258 updateEverything.logic.ts:603-678, SidebarUpdateCapsule.tsx:62-78).
    @Test func capsuleView() {
        let a = L.RunMachine(environmentId: "a", label: "alvin", updatesProviders: false, updatesServer: true, startedAt: 0)
        let b = L.RunMachine(environmentId: "b", label: "bea", updatesProviders: true, updatesServer: false, startedAt: 0)
        var run = L.Run(localVersion: nil, phase: .servers, machines: [a, b])
        #expect(L.describeCapsule(run, statuses: [.downloading, .done], local: nil, now: 60).label == "1 of 2 updated")
        let slow = L.describeCapsule(run, statuses: [.downloading, .done], local: nil, now: 3 * 60 + 5)
        #expect(slow.tone == .slow && slow.label == "alvin" && slow.slow?.status == "downloading" && slow.slow?.elapsed == "3m")
        // A waiting machine never counts as slow.
        #expect(L.describeCapsule(run, statuses: [.waiting, .done], local: nil, now: 3600).tone == .default)
        let failed = L.describeCapsule(run, statuses: [.failed, .done], local: nil, now: 0)
        #expect(failed.tone == .failed && failed.label == "alvin failed" && failed.action == .retry)
        #expect(L.describeCapsule(run, statuses: [.failed, .failed], local: nil, now: 0).label == "2 failed")
        // A provider-only machine has no server to retry.
        #expect(L.describeCapsule(run, statuses: [.done, .failed], local: nil, now: 0).action == .dismiss)
        #expect(L.describeCapsule(run, statuses: [.done, .done], local: .downloading(percent: 41.7), now: 0).label == "Downloading 41%")
        run.phase = .countdown; run.restartAt = 10; run.localVersion = "2"
        #expect(L.describeCapsule(run, statuses: [.done, .done], local: .waiting, now: 5.2) == L.CapsuleView(tone: .default, label: "Restart in 5s", action: .later))
        #expect(L.localStatus(run, local: .waiting, now: 5.2) == "restarts in 5s")
        #expect(L.tickInterval(run, statuses: [.done, .done]) == 1)
        run.phase = .installing
        #expect(L.describeCapsule(run, statuses: [.done, .done], local: nil, now: 0).label == "Restarting…")
        run.phase = .servers
        #expect(L.localStatus(run, local: .waiting, now: 0) == "restarts after the servers")
        #expect(L.tickInterval(run, statuses: [.waiting, .done]) == nil && L.tickInterval(run, statuses: [.restarting]) == 30)
        #expect(L.elapsed(30) == "<1m" && L.elapsed(61 * 60) == "1h 1m")
    }

    @Test func capsuleCloseAndWidth() {
        let done = L.RunMachine(environmentId: "a", label: "a", updatesProviders: false, updatesServer: false, failed: false)
        #expect(L.closeFinished(L.Run(localVersion: nil, phase: .servers, machines: [done])) == nil)
        var failed = done; failed.failed = true
        #expect(L.closeFinished(L.Run(localVersion: nil, phase: .servers, machines: [failed])) != nil)
        #expect(L.closeFinished(L.Run(localVersion: "2", phase: .servers, machines: [done])) != nil)
        #expect(!L.capsuleExpands(available: 79) && L.capsuleExpands(available: 80))
    }
}
