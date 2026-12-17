import AppKit
import Testing
import T3Protocol
import DesignSystem
@testable import Features

/// The cloud key dialog against a stand-in environment: the key goes only to `cloud/:provider/key`, the device setting
/// records the provider without the key, and the field is empty once the dialog closes.
@MainActor
struct CloudVoiceDialogTests {
    @Test func keyGoesOnlyToTheEnvironmentAndTheFieldClears() async throws {
        var calls: [(method: String, path: String, body: JSONValue?)] = []
        var patches: [[String: JSONValue]] = []
        let context = SettingsPageContext()
        context.voiceRequest = { env, method, path, body in
            #expect(env == "env-1")
            calls.append((method, path, body))
            return path == Speech.cloudKeysPath ? .object(["openai": .bool(false), "xai": .bool(false)]) : .object([:])
        }
        context.writeClient = { patches.append($0) }
        let dialog = CloudVoiceDialog(context: context, environmentId: "env-1", label: "Sandbox", provider: "openai",
                                      active: false, connected: true)
        var closed = false
        dialog.close = { closed = true }
        try await settle { !calls.isEmpty }

        dialog.keyField.text = "  sk-test-123  "
        dialog.primary.action?()
        try await settle { closed }

        #expect(calls.map(\.path) == [Speech.cloudKeysPath, Speech.cloudKeyPath("openai")])
        #expect(calls.last?.method == "POST")
        #expect(calls.last?.body == .object(["key": .string("sk-test-123")]))
        #expect(patches.count == 1)
        #expect(!"\(patches)".contains("sk-test"))
        #expect(Speech.AudioChoice(ClientSettings(decoding: .object(patches[0])))
            == .cloud(environmentId: "env-1", provider: "openai", model: nil))
        #expect(dialog.keyField.text.isEmpty)
    }

    @Test func cancelClearsTheTypedKeyAndSendsNothing() async throws {
        var paths: [String] = []
        let context = SettingsPageContext()
        context.voiceRequest = { _, _, path, _ in paths.append(path); return .object(["openai": .bool(true)]) }
        let dialog = CloudVoiceDialog(context: context, environmentId: "env-1", label: "Sandbox", provider: "openai",
                                      active: true, connected: true)
        try await settle { !paths.isEmpty }
        dialog.keyField.text = "sk-typed-not-saved"
        dialog.dismiss()
        #expect(dialog.keyField.text.isEmpty)
        #expect(paths == [Speech.cloudKeysPath])
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }
}
