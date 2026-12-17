import Foundation
import Testing
import T3Protocol
@testable import Features

/// Settings > Secrets at 6360 (SecretProviderDialog.logic.ts, SecretsSettings.logic.ts, shared/definition.ts).
struct SecretProvidersTests {
    private func config(_ extra: [String: JSONValue], settings: JSONValue = .object([:])) -> ServerProviderConfig {
        var json: [String: JSONValue] = ["providers": .array([]), "settings": settings, "keybindings": .array([])]
        json.merge(extra) { $1 }
        return try! JSONDecoder().decode(ServerProviderConfig.self, from: JSONEncoder().encode(JSONValue.object(json)))
    }

    @Test func idsFromNamesAndTheFallback() {
        #expect(SecretProviders.id(fromName: "  Work Vault!! ") == "work-vault")
        #expect(SecretProviders.id(fromName: "Работа") == nil)
        #expect(SecretProviders.fallbackId([]) == "one-password")
        #expect(SecretProviders.fallbackId(["one-password"]) == "one-password-2")
        let first = try? SecretProviders.fromDraft(name: "Работа", account: "my.1password.com", existing: [], editing: nil).get()
        #expect(first?.id == "one-password")
        let second = try? SecretProviders.fromDraft(name: "Личное", account: "team", existing: ["one-password"], editing: nil).get()
        #expect(second?.id == "one-password-2")
    }

    @Test func draftIssues() {
        guard case .failure(let e) = SecretProviders.fromDraft(name: " ", account: "-bad", existing: [], editing: nil) else {
            Issue.record("expected issues"); return
        }
        #expect(e.issues.name == "Enter a name.")
        #expect(e.issues.account?.hasPrefix("1Password account must be") == true)
        guard case .failure(let dup) = SecretProviders.fromDraft(name: "Work", account: "team", existing: ["work"], editing: nil) else {
            Issue.record("expected a duplicate"); return
        }
        #expect(dup.issues.name == "A secret provider with this name exists.")
        let edited = try? SecretProviders.fromDraft(name: "Work", account: "team", existing: ["work"], editing: "work").get()
        #expect(edited?.config["config"]?["account"]?.stringValue == "team")
        #expect(edited?.config["kind"]?.stringValue == "one_password")
    }

    @Test func referencesAndAccounts() {
        #expect(SecretProviders.isOnePasswordReference("op://Private/OpenAI/credential"))
        #expect(SecretProviders.isOnePasswordReference("op://My Vault/item/section/field?attribute=otp"))
        #expect(!SecretProviders.isOnePasswordReference("op://vault/item"))
        #expect(!SecretProviders.isOnePasswordReference("sk-live-123"))
        #expect(SecretProviders.isOnePasswordAccount("my.1password.com"))
        #expect(!SecretProviders.isOnePasswordAccount("-flag"))
        #expect(!SecretProviders.isOnePasswordAccount("has space"))
        #expect(SecretProviders.isSlug("one-password-2") && !SecretProviders.isSlug("-x") && !SecretProviders.isSlug(""))
    }

    @Test func usesListWhatReadsFromAProvider() {
        let ref: JSONValue = .object(["provider": .string("work"), "reference": .string("op://v/i/f")])
        let other: JSONValue = .object(["provider": .string("home"), "reference": .string("op://v/i/f")])
        let settings: JSONValue = .object([
            "providerInstances": .object(["codex": .object([
                "displayName": .string("Codex"), "config": .object(["apiKey": ref]),
                "environment": .array([.object(["name": .string("TOKEN"), "value": ref]), .object(["name": .string("X"), "value": other])]),
            ])]),
            "sourceControlHosts": .object(["github": .object(["tokenOverrides": .object(["github.com": ref])])]),
        ])
        let uses = SecretProviders.uses(settings, providerId: "work").map(\.label)
        #expect(uses == ["Codex · apiKey", "Codex · TOKEN", "GitHub · github.com"])
        #expect(SecretProviders.uses(settings, providerId: "none").isEmpty)
    }

    @Test func sourcesNeedTheFlagAndReferences() {
        let providers: JSONValue = .object(["secretProviders": .object([
            "work": .object(["kind": .string("one_password"), "label": .string("Work"), "config": .object(["account": .string("team")])]),
            "odd": .object(["kind": .string("vault"), "label": .string("Odd")]),
        ])])
        let on = config(["featureFlags": .object(["secretProviders": .bool(true)]), "secretReferences": .bool(true)], settings: providers)
        #expect(on.capabilities.contains("featureFlags.secretProviders"))
        #expect(SecretProviders.sources(on).map(\.label) == ["Work"])
        let noRefs = config(["featureFlags": .object(["secretProviders": .bool(true)])], settings: providers)
        #expect(SecretProviders.sources(noRefs).isEmpty)
        let flagOff = config(["featureFlags": .object(["secretProviders": .bool(false)]), "secretReferences": .bool(true)], settings: providers)
        #expect(!flagOff.capabilities.contains("featureFlags.secretProviders"))
    }
}
