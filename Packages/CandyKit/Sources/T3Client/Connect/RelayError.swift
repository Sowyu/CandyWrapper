import Foundation
import T3Protocol

/// T3's network hint for relay and T3 Connect failures (client-runtime/src/errors/network.ts:3-4).
public let t3ConnectNetworkHint = "Your DNS or firewall may be blocking T3 Connect. Try another network, such as a different Wi-Fi or mobile data."

/// DPoP hints (client-runtime/src/relay/errorPresentation.ts:4-22).
public enum DPoPHint {
    public static let clock = "Hint: Check that automatic date and time is enabled on both devices, then try again."
    public static let unknown = "Hint: Try again. If it still fails, clock skew may be the cause; check that automatic date and time is enabled on both devices."
    public static let retry = "Hint: Try again. If the problem continues, copy the trace ID."

    public static func message(_ message: String, reason: String?) -> String {
        switch reason {
        case "time_window": "\(message) \(clock)"
        case nil: "\(message) \(unknown)"
        default: "\(message) \(retry)"
        }
    }
}

/// One failed relay request, shaped like T3's `ManagedRelayClientError` (relay/managedRelay.ts:117-200).
public struct RelayError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// Non-2xx. `body` is set only when it decodes as a `RelayProtectedError`.
        case relay(status: Int, body: RelayErrorBody?)
        case transport(String)
        case timedOut
        case invalidResponse(String)
        /// The granted `scope` is not the requested set (managedRelay.ts:517-522).
        case scopesUnexpected(granted: String)
    }

    /// T3's action names, used in messages (managedRelay.ts `ManagedRelayRequestAction`).
    public enum Action: String, Sendable {
        case exchangeToken = "exchange relay DPoP access token"
        case listEnvironments = "list relay-managed environments"
        case unlink = "unlink relay environment"
        case status = "get relay environment status"
        case connect = "connect relay environment"
        case t3ChatLink = "get the linked T3 Chat account"
        case t3ChatLinkRequest = "start linking T3 Chat"
        case listDevices = "list relay client devices"
        case unlinkT3Chat = "unlink T3 Chat account"

        /// `ManagedRelayRequestActivity`, used for timeouts (managedRelay.ts:102-115).
        var activity: String {
            switch self {
            case .exchangeToken: "Relay DPoP access token exchange"
            case .listEnvironments: "Relay environment listing"
            case .unlink: "Relay environment unlinking"
            case .status: "Relay environment status request"
            case .connect: "Relay environment connection"
            case .t3ChatLink: "Relay T3 Chat link request"
            case .t3ChatLinkRequest: "Relay T3 Chat link start"
            case .listDevices: "Relay client device listing"
            case .unlinkT3Chat: "Relay T3 Chat unlinking"
            }
        }
    }

    public var kind: Kind
    public var action: Action

    public init(_ kind: Kind, action: Action) {
        self.kind = kind
        self.action = action
    }

    public var body: RelayErrorBody? {
        if case .relay(_, let body) = kind { return body }
        return nil
    }

    /// The account's tunnel cap when the relay refused a tunnel for being at it
    /// (`RelayEnvironmentLinkLimitExceededError`, relay.ts:554-566; useCloudLinkController.ts:47-54).
    public var tunnelLimit: Int? {
        guard body?.tag == "RelayEnvironmentLinkLimitExceededError", let max = body?.maxTunnels else { return nil }
        return Int(exactly: max.rounded())
    }

    /// The cached relay access token was refused: drop it and exchange once more
    /// (managedRelay.ts:321-327, 655-692).
    var isRejectedAccessToken: Bool {
        body?.tag == "RelayAuthInvalidError" && body?.reason == "invalid_bearer"
    }

    /// User-facing text (relay/errorPresentation.ts:24-66, managedRelay.ts:117-170).
    public var description: String {
        if let body { return Self.message(for: body) }
        switch kind {
        case .relay: return "Could not \(action.rawValue)."
        case .transport: return "Could not \(action.rawValue). \(t3ConnectNetworkHint)"
        case .timedOut: return "\(action.activity) timed out. \(t3ConnectNetworkHint)"
        case .invalidResponse: return "Could not \(action.rawValue)."
        case .scopesUnexpected: return "Relay granted unexpected DPoP access token scopes."
        }
    }

    /// Transient or blocked, as client-runtime/src/connection/errors.ts:37-113 decides.
    public var failure: ConnectionFailure {
        if let body {
            switch body.tag {
            case "RelayAuthInvalidError", "RelayEnvironmentLinkProofExpiredError",
                 "RelayAgentActivityPublishProofExpiredError", "RelayAgentActivityPublishProofInvalidError":
                return .blocked(.authentication, description)
            // A host swapping in a new tunnel leaves its allocation unready until the tunnel is up, and
            // nothing on this side changes when it is, so retry (connection/errors.ts:48-56).
            case "RelayEnvironmentConnectNotAuthorizedError" where body.reason == "managed_endpoint_allocation_not_ready":
                return .transient(description)
            case "RelayEnvironmentConnectNotAuthorizedError", "RelayEnvironmentLinkProofInvalidError",
                 "RelayEnvironmentLinkLimitExceededError":
                return .blocked(.permission, description)
            default:
                // Endpoint unavailable or timed out, link failed or unavailable, internal error.
                return .transient(description)
            }
        }
        switch kind {
        case .scopesUnexpected: return .blocked(.permission, description)
        default: return .transient(description)
        }
    }

    /// Where the failure happened, as `relayProtectedError` and `mapManagedRelayError` say (connection/errors.ts:39-180).
    public var located: ConnectionFailureInfo {
        let failure = self.failure
        func info(_ reason: String, _ hop: ConnectionFailureInfo.Hop, cause: String? = nil, via: ConnectionFailureInfo.Via? = nil,
                  httpStatus: Int? = nil) -> ConnectionFailureInfo {
            var blocked = false
            if case .blocked = failure { blocked = true }
            return ConnectionFailureInfo(reason: reason, blocked: blocked, detail: failure.detail, hop: hop, via: via, cause: cause,
                                         httpStatus: httpStatus, traceId: body?.traceId)
        }
        if let body {
            switch body.tag {
            case "RelayAuthInvalidError":
                // A refused proof other than the clock names itself (relayProtectedError, errors.ts at 6347, #49759).
                let dpop = body.dpopFailureReason
                return info("authentication", .relay, cause: dpop == "time_window" ? "clock_skew" : dpop == nil ? nil : "dpop_proof_rejected")
            case "RelayEnvironmentLinkProofExpiredError", "RelayAgentActivityPublishProofExpiredError", "RelayAgentActivityPublishProofInvalidError":
                return info("authentication", .relay)
            case "RelayEnvironmentConnectNotAuthorizedError":
                switch body.reason {
                case "managed_endpoint_allocation_not_ready": return info("endpoint-unavailable", .tunnel, cause: "tunnel_pending")
                case "endpoint_provider_not_managed": return info("permission", .tunnel, cause: "tunnel_not_enabled")
                case "environment_link_not_found": return info("permission", .relay, cause: "not_linked")
                default: return info("permission", .relay)
                }
            case "RelayEnvironmentLinkProofInvalidError", "RelayEnvironmentLinkLimitExceededError":
                return info("permission", .relay)
            case "RelayEnvironmentEndpointTimedOutError":
                return info("timeout", .tunnel, cause: "timeout")
            case "RelayEnvironmentEndpointUnavailableError":
                let endpointFailure = body.endpointFailure ?? (body.reason == "endpoint_response_invalid" ? "invalid_response" : nil)
                // The tunnel carried the request when T3 Code is what failed to answer.
                let server = endpointFailure == "origin_unreachable" || endpointFailure == "invalid_response"
                return info("endpoint-unavailable", server ? .server : .tunnel, cause: endpointFailure, via: .relay,
                            httpStatus: body.endpointStatus.flatMap { Int(exactly: $0) })
            case "RelayEnvironmentLinkUnavailableError":
                return info("endpoint-unavailable", .tunnel)
            default:
                // Link failed, internal error.
                return info("relay-unavailable", .relay, cause: "relay_error")
            }
        }
        switch kind {
        // A status means the relay answered, so this device did reach it.
        case .relay(let status, _): return info("relay-unavailable", .relay, cause: "relay_error", httpStatus: status)
        case .transport, .invalidResponse: return info("relay-unavailable", .relay)
        case .timedOut: return info("timeout", .relay)
        case .scopesUnexpected: return info("permission", .relay)
        }
    }

    static func message(for body: RelayErrorBody) -> String {
        let reason = body.reason ?? ""
        switch body.tag {
        case "RelayAuthInvalidError":
            switch reason {
            case "invalid_dpop": return DPoPHint.message("Relay rejected the DPoP proof.", reason: body.dpopFailureReason)
            case "not_authorized": return "Relay rejected the authenticated request."
            default: return "Relay rejected the cloud session token."
            }
        case "RelayEnvironmentLinkProofExpiredError": return "Relay rejected an expired environment link proof."
        case "RelayEnvironmentLinkProofInvalidError": return "Relay rejected the environment link proof (\(reason))."
        case "RelayEnvironmentConnectNotAuthorizedError":
            if reason == "environment_link_not_found" {
                return "Relay has no active link for this environment. The environment server may not have re-established its link yet."
            }
            if reason == "managed_endpoint_allocation_not_ready" { return "The environment's T3 Connect tunnel is still being set up." }
            return body.reason.map { "Relay rejected the environment connection request (\($0))." }
                ?? "Relay rejected the environment connection request."
        case "RelayEnvironmentEndpointUnavailableError": return "Relay could not reach the environment endpoint (\(reason))."
        case "RelayEnvironmentEndpointTimedOutError": return "Relay timed out while contacting the environment endpoint."
        case "RelayEnvironmentLinkFailedError": return "Relay could not link the environment (\(reason))."
        case "RelayEnvironmentLinkUnavailableError":
            // relay/errorPresentation.ts:61-64
            let stage = body.provisioningStage.map { " Failed stage: \($0)." } ?? ""
            return "Relay cannot provision the managed endpoint (\(reason)).\(stage)"
        case "RelayEnvironmentLinkLimitExceededError":
            let max = body.maxTunnels.flatMap { Int(exactly: $0) }.map(String.init) ?? "?"
            return "Relay refused the link: this account already has its maximum of \(max) managed tunnels. Unlink an environment to free one up."
        case "RelayAgentActivityPublishProofExpiredError": return "Relay rejected an expired agent activity publish proof."
        case "RelayAgentActivityPublishProofInvalidError": return "Relay rejected the agent activity publish proof (\(reason))."
        default: return "Relay encountered an internal error (\(reason))."
        }
    }
}
