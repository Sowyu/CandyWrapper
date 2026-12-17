import Foundation
import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// Device sources (DeviceSourcesSettings.tsx and deviceHostsSettings.logic.ts at 4928). Device state is decoded from
/// fixed JSON; no server is called.
@MainActor
struct DeviceSourcesTests {
    typealias L = DeviceSourcesLogic
    static func json(_ text: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    static func state(_ text: String) -> DevicePanelState { try! JSONValueDecoder().decode(DevicePanelState.self, from: json(text)) }
    static let ready = state("""
    {"hosts":[{"id":"local","label":"This Mac","kind":"local","platforms":[{"platform":"ios","available":true},{"platform":"android","available":false,"reason":"Install Android Studio."}]},
              {"id":"h1","label":"Studio","kind":"ssh","platforms":[{"platform":"ios","available":true}]}],
     "hostStatus":"ready","hostStatuses":{"local":{"status":"ready"},"h1":{"status":"failed","detail":"ssh: connect refused"}},
     "supportsHostRetry":true,"devices":[],"sessions":[],"onboardingCompleted":true,"agentAccessEnabled":false,"hubBasePath":"/","revision":1}
    """)
    static let studio = json(#"{"id":"h1","kind":"ssh","label":"Studio","target":"me@studio.local"}"#)
    static func settings(hosts: [JSONValue] = [studio], devices: Bool = true) -> ServerSettingsValues {
        ServerSettingsValues(.object(["enableDeviceSupport": .bool(devices), "deviceHosts": .array(hosts)]))
    }

    @Test func hostStatusReadsTheServer() {
        #expect(L.hostStatus(nil, hostId: "x") == .init(tone: .pending, label: "Loading"))
        #expect(L.hostStatus(Self.ready, hostId: "local") == nil)
        #expect(L.hostStatus(Self.ready, hostId: "h1")?.tone == .error)
        let partial = Self.state(#"{"hosts":[],"hostStatus":"ready","hostStatuses":{"a":{"status":"ready","incompletePlatforms":["ios"]},"b":{"status":"ready","androidDiscoveryIncomplete":true,"incompletePlatforms":["ios"]},"c":{"status":"starting"}},"devices":[],"sessions":[],"onboardingCompleted":true,"agentAccessEnabled":false,"hubBasePath":"/","revision":1}"#)
        #expect(L.hostStatus(partial, hostId: "a")?.label == "iOS list may be incomplete")
        #expect(L.hostStatus(partial, hostId: "b")?.label == "Device list may be incomplete")
        #expect(L.hostStatus(partial, hostId: "c") == .init(tone: .pending, label: "Starting"))
    }

    @Test func hostsGroupOnlyWhenTheyMatch() {
        let other = Self.json(#"{"id":"h1","kind":"ssh","label":"Studio 2","target":"me@studio.local"}"#)
        let same = L.group([("a", "A", [Self.studio]), ("b", "B", [Self.studio])])
        #expect(same?.count == 1 && same?.first?.members.map(\.environmentId) == ["a", "b"])
        #expect(L.group([("a", "A", [Self.studio]), ("b", "B", [other])]) == nil)
        #expect(L.group([("a", "A", [Self.studio, Self.studio])]) == nil)
    }

    // 6347 deviceHostsSettings.logic.test.ts (#51537): grouped by full SSH destination, not by target alone.
    @Test func hostsGroupByFullDestination() {
        let tunnel = Self.json(#"{"id":"tunnel","kind":"ssh","label":"Mac mini (tunnel)","target":"me@studio.local","port":2222}"#)
        let groups = L.group([("a", "A", [Self.studio, tunnel]), ("b", "B", [Self.studio, tunnel])])
        #expect(groups?.map { [$0.host["id"]?.stringValue ?? "", "\($0.members.count)"] } == [["h1", "2"], ["tunnel", "2"]])
        let renamed = Self.json(#"{"id":"renamed","kind":"ssh","label":"Studio B","target":"me@studio.local"}"#)
        #expect(L.group([("a", "A", [Self.studio]), ("b", "B", [renamed])]) == nil)
    }

    // 6347 deviceHostsSettings.logic.test.ts (#52417, #52916): an edit never brings back or overwrites a removed host.
    @Test func editingARemovedHostIsRefused() throws {
        let replacement = Self.json(#"{"id":"h2","kind":"ssh","label":"Other","target":"me@studio.local"}"#)
        let sameName = Self.json(#"{"id":"h9","kind":"ssh","label":"Studio","target":"me@studio.local"}"#)
        #expect(DeviceHostEditing.removed([[]], original: Self.studio))
        #expect(!DeviceHostEditing.removed([], original: Self.studio))
        #expect(DeviceHostEditing.removed([[replacement]], original: Self.studio))
        #expect(!DeviceHostEditing.removed([[sameName]], original: Self.studio))
        #expect(throws: DeviceHostEditing.DeviceHostEditError.self) {
            try DeviceHostEditing.update([replacement], host: Self.studio, original: Self.studio, remove: false, edited: true)
        }
        let renamed = try DeviceHostEditing.update([sameName], host: Self.studio, original: Self.studio, remove: false, edited: true)
        #expect(renamed.map { $0["id"]?.stringValue } == ["h9"])
    }

    @Test func rowsCarryStatusRetryAndPlatforms() {
        let rows = L.rows([.init(environmentId: "a", label: "Mac", settings: Self.settings(), state: Self.ready)], supportsEas: false)
        #expect(rows.map(\.title) == ["Local simulators", "Studio"])
        #expect(rows[0].description == "Simulators and emulators installed on this environment's machine.")
        let ssh = rows[1]
        #expect(ssh.badge == "SSH" && ssh.description == "me@studio.local")
        #expect(ssh.environments[0].status?.label == "Can't connect" && ssh.environments[0].status?.action?.retryHostId == "h1")
        let local = L.platforms(rows[0])
        #expect(local.map(\.platform) == ["ios", "android"] && local.map(\.available) == [true, false])
        #expect(local[1].detail == "Android not available\nInstall Android Studio.")
        // Devices off: the row stays and lists no environment.
        let off = L.rows([.init(environmentId: "a", label: "Mac", settings: Self.settings(devices: false), state: Self.ready)], supportsEas: false)
        #expect(off[0].environments.isEmpty)
    }

    @Test func expoRowsOnlyWhereSupported() {
        let s = ServerSettingsValues(.object(["enableDeviceSupport": .bool(true),
                                              "easDeviceHosts": .array([Self.json(#"{"id":"e1","label":"Expo","maxConcurrentSessions":2}"#)])]))
        let m = L.Member(environmentId: "a", label: "Mac", settings: s, state: Self.ready)
        #expect(L.rows([m], supportsEas: false).count == 1)
        let rows = L.rows([m], supportsEas: true)
        #expect(rows.last?.badge == "Expo" && rows.last?.description == "Up to 2 sessions at once, each stopped after 30 min or 10 idle min")
    }

    @Test func rowViewShowsProblemsAndRetry() {
        let rows = L.rows([.init(environmentId: "a", label: "Mac", settings: Self.settings(), state: Self.ready)], supportsEas: false)
        let view = DeviceSourceRowView(row: rows[1], testing: [])
        var retried: (String, String?)?
        view.onAction = { retried = ($0, $1) }
        view.frame = NSRect(x: 0, y: 0, width: 700, height: view.height(forWidth: 700))
        view.layoutSubtreeIfNeeded()
        #expect(view.height(forWidth: 700) > 60)
        let retry = UseInAnotherAppTests.find(McpTextButton.self, in: view)
        retry?.performAction()
        #expect(retried?.0 == "a" && retried?.1 == "h1")
    }
}

/// 6316 DevicePanel.tsx:117 and :415: only a running simulator or emulator can be stopped, and a real phone says so.
@MainActor struct DevicePanelStopTests {
    @Test func onlyRunningVirtualDevicesStop() throws {
        func device(_ id: String, booted: Bool, physical: Bool) throws -> DevicePanelDevice {
            try JSONDecoder().decode(DevicePanelDevice.self, from: Data(#"{"hostId":"h","id":"\#(id)","platform":"android","name":"\#(id)","version":"15","booted":\#(booted),"physical":\#(physical)}"#.utf8))
        }
        let running = try device("pixel", booted: true, physical: false), off = try device("tablet", booted: false, physical: false)
        let phone = try device("phone", booted: true, physical: true)
        #expect(DevicePanelView.stoppable([running, off, phone]).map(\.id) == ["pixel"])
        #expect(DevicePanelView.rowTitle(phone) == "phone · 15 · Physical · Open")
        #expect(DevicePanelView.rowTitle(off) == "tablet · 15 · Start")
    }

    @MainActor @Test func stopAllShowsBesideRefreshWhileSomethingRuns() throws {
        let json = #"{"devices":[{"hostId":"h","id":"pixel","platform":"android","name":"Pixel","version":"15","booted":true,"physical":false}],"sessions":[],"hosts":[],"onboardingCompleted":true,"agentAccessEnabled":false,"hubBasePath":"/hub","revision":1,"hostStatus":"ready"}"#
        let state = try JSONDecoder().decode(DevicePanelState.self, from: Data(json.utf8))
        let view = DevicePanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        view.apply(state, thread: "t", selected: nil)
        var stopped: [String] = []
        view.onStop = { stopped += $0.map(\.id) }
        let stopAll = view.subviews.compactMap { $0 as? ButtonView }.first { $0.title == "Stop all devices" }
        #expect(stopAll?.isHidden == false)
        stopAll?.action?()
        #expect(stopped == ["pixel"])
        view.stopping = ["h:pixel"]
        #expect(stopAll?.isEnabled == false)
    }
}
