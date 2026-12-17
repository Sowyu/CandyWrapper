import Foundation

/// The addresses a pairing link offers for this machine (6360 AuthorizedClientsSettings.tsx:189-213 with the desktop's
/// DesktopServerExposure.ts:167-192 and tailscaleEndpointProvider.ts:53-110). CandyWrapper reads them from the
/// server's `directEndpoints` instead of the Electron bridge, so they change only when the config does.
public enum PairingEndpoints {
    public struct Option: Equatable, Sendable {
        public var id: String
        public var label: String
        public var detail: String
        /// The pairing URL through this address.
        public var url: String
        public var qrShareable: Bool
        public init(id: String, label: String, detail: String, url: String, qrShareable: Bool) {
            self.id = id; self.label = label; self.detail = detail; self.url = url; self.qrShareable = qrShareable
        }
    }

    /// An address on the server's list: `Local network` for the first LAN one, `Tailscale IP` for the tailnet ones, and
    /// `VPN IP` (#41655) for a CGNAT address on another interface while the host shows no Tailscale, as NetBird uses.
    public struct Address: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case lan, tailscale, vpn }
        public var kind: Kind
        public var origin: String
    }

    public static func addresses(direct: [String], tailnet: Set<String>) -> [Address] {
        let hostRunsTailscale = direct.contains(where: tailnet.contains)
        var out: [Address] = [], seen = Set<String>(), lan = false
        for raw in direct.prefix(32) {
            guard let comps = URLComponents(string: raw), let host = comps.host, let scheme = comps.scheme,
                  scheme == "http" || scheme == "https" else { continue }
            let origin = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)\(comps.port.map { ":\($0)" } ?? "")"
            guard seen.insert(origin).inserted else { continue }
            if tailnet.contains(raw) {
                out.append(Address(kind: .tailscale, origin: origin))
            } else if isCGNAT(host) {
                if !hostRunsTailscale { out.append(Address(kind: .vpn, origin: origin)) }
            } else if !lan {
                lan = true
                out.append(Address(kind: .lan, origin: origin))
            }
        }
        return out
    }

    /// The options for a link whose current URL is on loopback: `This machine`, then each address. Remote routes
    /// offer none, as T3's desktop endpoints describe only its own backend.
    public static func options(currentURL: String, addresses: [Address], pairURL: (String) -> String) -> [Option] {
        guard !addresses.isEmpty else { return [] }
        var out = [Option(id: "desktop-loopback", label: "This machine", detail: "Clients on this machine", url: currentURL, qrShareable: false)]
        for a in addresses {
            switch a.kind {
            case .lan: out.append(Option(id: "desktop-lan:\(a.origin)", label: "Local network", detail: "Devices on the same network", url: pairURL(a.origin), qrShareable: true))
            case .tailscale: out.append(Option(id: "tailscale-ip:\(a.origin)", label: "Tailscale IP", detail: "Devices on your private network", url: pairURL(a.origin), qrShareable: true))
            case .vpn: out.append(Option(id: "vpn-ip:\(a.origin)", label: "VPN IP", detail: "Devices on your private network", url: pairURL(a.origin), qrShareable: true))
            }
        }
        return out
    }

    /// `selectQrEndpointOption` without the saved default: the chosen one, else the first a QR code can carry.
    public static func selected(_ options: [Option], id: String?) -> Option? {
        options.first { $0.id == id } ?? options.first(where: \.qrShareable) ?? options.first
    }

    /// `isTailscaleIpv4Address`: 100.64.0.0/10, the CGNAT range Tailscale, NetBird and other VPNs hand out.
    static func isCGNAT(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, let a = UInt8(parts[0]), let b = UInt8(parts[1]),
              UInt8(parts[2]) != nil, UInt8(parts[3]) != nil else { return false }
        return a == 100 && (64...127).contains(b)
    }
}
