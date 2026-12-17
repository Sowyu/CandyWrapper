import Testing
@testable import Features

/// #41655 at 6360 (tailscaleEndpointProvider.ts:53-110, ConnectionsSettings.logic.ts:138-158).
struct PairingEndpointsTests {
    private let pair = { (origin: String) in origin + "/pair#token=x" }

    @Test func netBirdAddressIsAVPNWithoutTailscale() {
        let a = PairingEndpoints.addresses(direct: ["http://192.168.1.5:3773/", "http://100.92.4.7:3773/", "http://10.0.0.2:3773/"], tailnet: [])
        #expect(a.map(\.kind) == [.lan, .vpn])
        #expect(a.map(\.origin) == ["http://192.168.1.5:3773", "http://100.92.4.7:3773"])
        let o = PairingEndpoints.options(currentURL: "http://127.0.0.1:3773/pair#token=x", addresses: a, pairURL: pair)
        #expect(o.map(\.label) == ["This machine", "Local network", "VPN IP"])
        #expect(o[2].id == "vpn-ip:http://100.92.4.7:3773" && o[2].url == "http://100.92.4.7:3773/pair#token=x")
        #expect(PairingEndpoints.selected(o, id: nil)?.label == "Local network")
        #expect(PairingEndpoints.selected(o, id: o[2].id)?.label == "VPN IP")
        #expect(PairingEndpoints.selected(o, id: "gone")?.label == "Local network")
    }

    @Test func unclaimedCGNATIsDroppedWhileTailscaleRuns() {
        let ts = "http://100.101.1.2:3773/"
        let a = PairingEndpoints.addresses(direct: [ts, "http://100.92.4.7:3773/"], tailnet: [ts])
        #expect(a.map(\.kind) == [.tailscale])
    }

    @Test func cgnatRangeAndBadInput() {
        #expect(PairingEndpoints.isCGNAT("100.64.0.1") && PairingEndpoints.isCGNAT("100.127.255.255"))
        #expect(!PairingEndpoints.isCGNAT("100.128.0.1") && !PairingEndpoints.isCGNAT("100.63.0.1") && !PairingEndpoints.isCGNAT("100.64.1"))
        #expect(PairingEndpoints.addresses(direct: ["file:///etc", "not a url", "http://192.168.1.5:3773/", "http://192.168.1.5:3773"], tailnet: []).count == 1)
        #expect(PairingEndpoints.options(currentURL: "u", addresses: [], pairURL: pair).isEmpty)
    }
}
