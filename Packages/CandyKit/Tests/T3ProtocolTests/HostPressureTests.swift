import Foundation
import Testing
@testable import T3Protocol

/// Machine load warnings (nightly-diff-6316-wire.md A6): T3's hostPressureDismissals.test.ts cases and
/// `hostPressureWarningKinds` (resourceTelemetry.ts:103-107).
struct HostPressureTests {
    static let hour = 3_600_000.0
    static func machine(_ pressure: HostPressure) -> (environmentId: String, pressure: HostPressure, kinds: [HostPressure.Kind]) {
        ("studio", pressure, pressure.warningKinds)
    }

    @Test func hidesUntilTheProblemClearsThenShowsItsReturn() {
        let overloaded = Self.machine(HostPressure(cpu: .severe, severeSince: ["cpu": 1_000]))
        let hidden = HostPressureDismissal.hide([], shown: [overloaded], .untilClear, now: 5_000)
        #expect(HostPressureDismissal.shown(hidden, environmentId: "studio", pressure: overloaded.pressure, now: 5_000 + 48 * Self.hour) == [])
        let returned = HostPressure(cpu: .severe, severeSince: ["cpu": 90_000])
        #expect(HostPressureDismissal.shown(hidden, environmentId: "studio", pressure: returned, now: 100_000) == [.cpu])
    }

    @Test func showsATimedHideAgainOnceItsTimePasses() {
        let overloaded = Self.machine(HostPressure(cpu: .severe, severeSince: ["cpu": 1_000]))
        let hidden = HostPressureDismissal.hide([], shown: [overloaded], .hour, now: 5_000)
        #expect(HostPressureDismissal.shown(hidden, environmentId: "studio", pressure: overloaded.pressure, now: 5_000 + Self.hour - 1) == [])
        #expect(HostPressureDismissal.shown(hidden, environmentId: "studio", pressure: overloaded.pressure, now: 5_000 + Self.hour) == [.cpu])
        #expect(HostPressureDismissal.nextExpiry(hidden, now: 5_000) == 5_000 + Self.hour)
    }

    @Test func keepsShowingADifferentProblemOnTheSameMachine() {
        let overloaded = Self.machine(HostPressure(cpu: .severe, severeSince: ["cpu": 1_000]))
        let hidden = HostPressureDismissal.hide([], shown: [overloaded], .untilClear, now: 5_000)
        let alsoFull = HostPressure(cpu: .severe, disk: .severe, severeSince: ["cpu": 1_000, "disk": 6_000])
        #expect(HostPressureDismissal.shown(hidden, environmentId: "studio", pressure: alsoFull, now: 7_000) == [.disk])
    }

    /// A server without episode times gets only timed hides; "until it clears" falls back to an hour.
    @Test func withoutEpisodesOnlyTimedHides() {
        let old = HostPressure(memory: .severe)
        #expect(!HostPressureDismissal.canHideUntilClear([old]))
        let hidden = HostPressureDismissal.hide([], shown: [Self.machine(old)], .untilClear, now: 0)
        #expect(hidden.first?.until == Self.hour)
    }

    @Test func warningKindsFollowMacOSMemory() throws {
        #expect(HostPressure(memory: .severe, disk: .severe).warningKinds == [.memory, .disk])
        #expect(HostPressure(memory: .severe, macOSMemory: .some(nil)).warningKinds == [])
        #expect(HostPressure(memory: .elevated, cpu: .severe, macOSMemory: .some(.init(since: 1, agentBytes: 2))).warningKinds == [.memory, .cpu])
        #expect(HostPressure(cpu: .severe).rankedByMemory == false)
        // The recorded 6316 event and a null macOS reading decode.
        let calm = try JSONDecoder().decode(HostPressure.self, from: Data(#"{"cpu":"none","disk":"none","diskFreeBytes":null,"heaviestAgents":[],"io":"none","memory":"none","severeSince":{}}"#.utf8))
        #expect(calm.warningKinds == [] && calm.severeSince == [:] && calm.macOSMemory == .none)
        let silenced = try JSONDecoder().decode(HostPressure.self, from: Data(#"{"cpu":"none","disk":"none","diskFreeBytes":5,"heaviestAgents":[{"threadId":null,"agent":"codex","memoryBytes":9,"cpuCores":null}],"io":"none","memory":"severe","macOSMemory":null}"#.utf8))
        #expect(silenced.warningKinds == [] && silenced.heaviestAgents.first?.agent == "codex")
        let event = try JSONDecoder().decode(ServerConfigEvent.self, from: Data(#"{"version":1,"type":"hostPressureUpdated","payload":{"cpu":"severe","disk":"none","diskFreeBytes":null,"heaviestAgents":[],"io":"none","memory":"none"}}"#.utf8))
        guard case .hostPressureUpdated(let pressure) = event else { Issue.record("not decoded"); return }
        #expect(pressure.cpu == .severe)
    }
}
