import Foundation
import Testing
@testable import T3Protocol

/// `ManagedPolicySummary` and T3's denials (6360 contracts managedPolicy.ts:152-260, client-runtime contractLabels.ts:78-127).
struct ManagedPolicyTests {
    func policy(_ limits: String, extra: String = "") throws -> ManagedPolicy {
        let json = try JSONValue(parsing: Data(#"{"organization":" Example Corp ","lockedSettings":["mcpServers","storageCleanup.logsAfterDays"]\#(extra),"limits":\#(limits)}"#.utf8))
        return try #require(ManagedPolicy(json))
    }

    @Test func aServerWithoutAPolicyAllowsEverything() throws {
        let none: ManagedPolicy? = nil
        for c in ManagedPolicy.Capability.allCases { #expect(none.denial(c) == nil) }
        #expect(none.updatesDenial == nil && none.runtimeModeDenial(.fullAccess) == nil && none.allowsDriver("codex"))
        #expect(ManagedPolicy(.object(["organization": .string("  ")])) == nil)
        #expect(ManagedPolicy(.string("Acme")) == nil)
        let config = try JSONDecoder().decode(ServerProviderConfig.self, from: Data(#"{"providers":[]}"#.utf8))
        #expect(config.policy == nil)
    }

    @Test(arguments: [
        (ManagedPolicy.Capability.connect, #"{"connect":false}"#, "Example Corp's policy does not allow T3 Connect."),
        (.connect, #"{"connect":true}"#, nil),
        (.previewTunnel, #"{"previewTunnel":false}"#, "Example Corp's policy does not allow opening this machine's local servers on other devices."),
        (.linkedEnvironments, #"{"linkedEnvironments":false}"#, "Example Corp's policy does not allow linked environments."),
        (.webhookTasks, #"{"webhookTasks":false}"#, "Example Corp's policy does not allow webhook tasks."),
        (.remoteClients, #"{"clients":["desktop","local-browser"]}"#, "Example Corp's policy does not allow connecting from other devices."),
        (.remoteClients, #"{"clients":["desktop","remote"]}"#, nil),
        (.remoteClients, #"{}"#, nil),
    ] as [(ManagedPolicy.Capability, String, String?)])
    func capabilityDenials(_ capability: ManagedPolicy.Capability, _ limits: String, _ expected: String?) throws {
        #expect(try policy(limits).denial(capability) == expected)
    }

    @Test func updatesAndDrivers() throws {
        #expect(try policy(#"{"updates":{"mode":"off"}}"#).updatesDenial == "Example Corp manages T3 Code updates.")
        #expect(try policy(#"{"updates":{"mode":"auto"}}"#).updatesDenial == nil)
        let drivers = try policy(#"{"providers":{"allowedDrivers":["codex"],"lockedInstanceFields":{"codex":["config.binaryPath"]}}}"#)
        #expect(drivers.allowsDriver("codex") && !drivers.allowsDriver("claudeAgent"))
        #expect(drivers.lockedInstanceFields["codex"] == ["config.binaryPath"])
        #expect(try policy("{}").allowsDriver("claudeAgent"))
    }

    /// `managedRuntimeModeDenial` and `clampManagedRuntimeMode`: modes above the ceiling are refused, and a mode above it
    /// clamps to the broadest one left.
    @Test func runtimeModeCeiling() throws {
        let p = try policy(#"{"maxRuntimeMode":"auto-accept-edits"}"#)
        #expect(p.runtimeModeDenial(.approvalRequired) == nil)
        #expect(p.runtimeModeDenial(.autoAcceptEdits) == nil)
        #expect(p.runtimeModeDenial(.auto) == "Example Corp limits threads to Auto-accept edits.")
        #expect(p.runtimeModeDenial(.fullAccess) == "Example Corp limits threads to Auto-accept edits.")
        #expect(p.clamp(.fullAccess) == .autoAcceptEdits)
        #expect(p.clamp(.approvalRequired) == .approvalRequired)
        #expect(p.clamp(.fullAccess, modes: [.approvalRequired, .fullAccess]) == .approvalRequired)
        #expect(try policy(#"{"maxRuntimeMode":"approval-required"}"#).runtimeModeDenial(.autoAcceptEdits) == "Example Corp limits threads to Supervised.")
        // An unknown ceiling from a newer server is no ceiling.
        #expect(try policy(#"{"maxRuntimeMode":"sandboxed"}"#).maxRuntimeMode == nil)
    }

    @Test func lockedSettingsAndTheNotice() throws {
        let p = try policy("{}", extra: #","supportUrl":"https://help.example.com""#)
        #expect(p.organization == "Example Corp")
        #expect(p.settingLock("mcpServers.github") == "Managed by Example Corp.")
        #expect(p.settingLock("storageCleanup") == "Managed by Example Corp.")
        #expect(p.settingLock("enablePreviewTunnel") == nil)
        #expect(p.managedByLine == "This environment is managed by Example Corp.")
        #expect(p.supportURL?.absoluteString == "https://help.example.com")
        #expect(try policy("{}", extra: #","supportUrl":"javascript:alert(1)""#).supportURL == nil)
    }
}
