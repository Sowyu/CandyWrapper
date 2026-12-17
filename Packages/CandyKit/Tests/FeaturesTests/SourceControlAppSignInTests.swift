import AppKit
import DesignSystem
import Foundation
import T3Protocol
import Testing
@testable import Features

/// GitHub app sign-in with a device code (SourceControlAppSignInSettings.tsx at 6360, #44306) against a fake server.
@MainActor
struct SourceControlAppSignInTests {
    private static func json(_ text: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

    @Test func promptParsesOnlyAWellFormedCode() {
        let ok = SourceControlAppSignIn.Prompt(Self.json(#"{"userCode":"ABCD-1234","verificationUri":"https://github.com/login/device","expiresAt":1765000000000}"#))
        #expect(ok?.userCode == "ABCD-1234")
        #expect(SourceControlAppSignIn.Prompt(Self.json(#"{"userCode":" ","verificationUri":"x","expiresAt":1}"#)) == nil)
        #expect(SourceControlAppSignIn.Prompt(Self.json(#"{"userCode":"A","verificationUri":"x"}"#)) == nil)
    }

    @Test func expiryFollowsTheTimeFormatSetting() {
        let at = 1_765_000_000_000.0
        #expect(!SourceControlAppSignIn.expiryTime(at, format: "24-hour").contains("M"))
        #expect(SourceControlAppSignIn.expiryTime(at, format: "12-hour").hasSuffix("AM") || SourceControlAppSignIn.expiryTime(at, format: "12-hour").hasSuffix("PM"))
    }

    @Test(arguments: [
        (#"{"signIns":{"github.com":"<redacted>"}}"#, true, false),
        (#"{"signIns":{"github.com":""}}"#, false, false),
        (#"{"signIns":{"github.com":"<redacted>"},"tokens":{"github.com":"<redacted>"}}"#, true, true),
        (#"{"signIns":{"github.com":"<redacted>"},"tokens":{"github.com":{"provider":"op","reference":"op://v/i/f"}}}"#, true, true),
        (#"{"tokens":{"github.com":""}}"#, false, false),
    ])
    func savedSessionAndTokenOverride(_ settings: String, _ signedIn: Bool, _ overrides: Bool) {
        let c = SourceControlAppSignIn.credentials(Self.json(settings), host: "github.com")
        #expect(c.signedIn == signedIn)
        #expect(c.tokenOverrides == overrides)
    }

    @Test func failureShowsTheServersDetail() {
        let e = RPCTypedError(tag: "SourceControlSignInError", fields: ["reason": .string("expired"), "detail": .string("The code expired.")])
        #expect(SourceControlAppSignIn.failureMessage(e) == "The code expired.")
    }

    /// The fake: `signInStart` answers with a code, `signInWait` holds until the test releases it.
    final class FakeServer {
        var calls: [String] = []
        var wait: CheckedContinuation<JSONValue, Error>?
        var startError: Error?
    }

    private func view(_ server: FakeServer, settings: String = "{}") -> SourceControlAppSignInView {
        let context = SettingsPageContext()
        context.scope = SettingsScopeState(environments: [SettingsScopeEnvironment(id: "sandbox", label: "Sandbox", connected: true)], primaryId: "sandbox")
        var config = ServerProviderConfig(providers: [])
        config.settings.raw = Self.json(#"{"sourceControlHosts":{"github":\#(settings)}}"#)
        context.configs["sandbox"] = config
        context.request = { _, method, _ in
            server.calls.append(method)
            switch method {
            case "sourceControl.signInStart":
                if let e = server.startError { throw e }
                return Self.json(#"{"userCode":"ABCD-1234","verificationUri":"https://github.com/login/device","expiresAt":1765000000000}"#)
            case "sourceControl.signInWait":
                return try await withCheckedThrowingContinuation { server.wait = $0 }
            default: return .object([:])
            }
        }
        let v = SourceControlAppSignInView(context: context, environmentId: "sandbox", account: "octocat", onChanged: {})
        v.frame = NSRect(x: 0, y: 0, width: 640, height: 200)
        return v
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    @Test func signInShowsTheCodeThenFinishes() async throws {
        let server = FakeServer()
        let v = view(server)
        #expect(v.action.title == "Sign in with GitHub")
        let idle = v.height(forWidth: 640)
        v.signIn()
        await settle()
        guard case .waiting(let prompt) = v.state else { Issue.record("not waiting: \(v.state)"); return }
        #expect(prompt.userCode == "ABCD-1234")
        #expect(server.calls == ["sourceControl.signInStart", "sourceControl.signInWait"])
        #expect(v.action.title == "Cancel")
        #expect(v.height(forWidth: 640) == idle + 89)
        server.wait?.resume(returning: Self.json(#"{"account":"octocat"}"#))
        await settle()
        #expect(v.state == .idle)
    }

    @Test func cancelSendsCancelAndIgnoresTheLateReply() async {
        let server = FakeServer()
        let v = view(server)
        v.signIn()
        await settle()
        v.action.performAction()
        await settle()
        #expect(server.calls.last == "sourceControl.signInCancel")
        #expect(v.state == .idle)
        server.wait?.resume(throwing: RPCTypedError(tag: "SourceControlSignInError", fields: ["detail": .string("Cancelled")]))
        await settle()
        #expect(v.state == .idle)
    }

    @Test func aFailedStartOffersTryAgain() async {
        let server = FakeServer()
        server.startError = RPCTypedError(tag: "SourceControlSignInError", fields: ["detail": .string("GitHub is unreachable.")])
        let v = view(server)
        v.signIn()
        await settle()
        #expect(v.state == .failed("GitHub is unreachable."))
        #expect(v.action.title == "Try again")
    }

    @Test func signedInOffersSignOut() {
        let v = view(FakeServer(), settings: #"{"signIns":{"github.com":"<redacted>"}}"#)
        #expect(v.action.title == "Sign out")
    }

    @Test func discoveryOffersSignInOnlyWhenTheServerSaysSo() {
        let old = SourceControlDiscoveryItem(Self.json(#"{"kind":"github","label":"GitHub","status":"available","version":null,"installHint":"x","auth":{"status":"authenticated"}}"#), provider: true)
        let new = SourceControlDiscoveryItem(Self.json(#"{"kind":"github","label":"GitHub","status":"available","version":null,"installHint":"x","auth":{"status":"authenticated"},"appSignIn":true}"#), provider: true)
        #expect(!old.appSignIn)
        #expect(new.appSignIn)
    }

    /// The server picks the verification page, so a `file:` or custom-scheme link never reaches NSWorkspace.
    @Test func onlyWebVerificationLinksOpen() {
        #expect(SourceControlAppSignInView.openable("https://github.com/login/device") != nil)
        #expect(SourceControlAppSignInView.openable("file:///Applications/Calculator.app") == nil)
        #expect(SourceControlAppSignInView.openable("x-apple.systempreferences:com.apple.preference") == nil)
    }
}
