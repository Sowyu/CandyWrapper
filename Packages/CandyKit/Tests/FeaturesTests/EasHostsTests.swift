@testable import Features
import T3Protocol
import Testing

/// 6360 easDeviceHostsSettings.logic.test.ts and EasDeviceHostEditor.tsx's checks.
struct EasHostsTests {
    @Test func savingKeepsEachEnvironmentsOwnToken() {
        let host = EasHosts.new(id: "eas")
        var withToken = host.objectValue!
        withToken["accessToken"] = .string("env-a-token")
        var edited = host.objectValue!
        edited["label"] = .string("Edited")
        edited["accessToken"] = .string("••••••")
        #expect(EasHosts.update([.object(withToken)], .object(edited), remove: false, keepToken: true)[0]["accessToken"] == .string("env-a-token"))
        // An environment new to the host gets no token from another one.
        #expect(EasHosts.update([], .object(edited), remove: false, keepToken: true)[0]["accessToken"] == .string(""))
        #expect(EasHosts.update([.object(withToken)], host, remove: true).isEmpty)
    }

    /// 6cd4f631cc: removed only when every loaded environment dropped it.
    @Test func removedOnlyWhenEveryEnvironmentDroppedIt() {
        let host = EasHosts.new(id: "eas")
        #expect(!EasHosts.removed([[], [host]], id: "eas"))
        #expect(EasHosts.removed([[], []], id: "eas"))
        #expect(!EasHosts.removed([], id: "eas"))
    }

    @Test func problems() {
        func host(_ label: String, _ n: Double, _ session: Double, _ idle: Double) -> JSONValue {
            .object(["label": .string(label), "maxConcurrentSessions": .number(n), "maxSessionMinutes": .number(session), "idleMinutes": .number(idle)])
        }
        #expect(EasHosts.problem(EasHosts.new(id: "a")) == nil)
        #expect(EasHosts.problem(host("x", 2, 30, 30)) == "Idle minutes must be smaller than session minutes.")
        #expect(EasHosts.problem(host("x", 21, 30, 10)) == "Give the host a label and limits within the ranges shown.")
        #expect(EasHosts.problem(host(" ", 2, 30, 10)) == "Give the host a label and limits within the ranges shown.")
        #expect(EasHosts.problem(host("x", 2, 116, 10)) != nil)
        #expect(EasHosts.problem(host("x", .infinity, 30, 10)) != nil)
    }

    @Test func limitsAndAccountMessages() {
        #expect(EasHosts.limits(EasHosts.new(id: "a")) == "Up to 2 sessions at once, each stopped after 30 min or 10 idle min")
        let account = EasHosts.Account(.object(["signedInAs": .string("candy"), "credentialSource": .string("env"),
                                                "apps": .array([.object(["id": .string("p1"), "fullName": .string("@candy/app")])])]))
        #expect(account?.message == "Signed in as candy with EXPO_TOKEN on the server.")
        #expect(account?.apps.first?.fullName == "@candy/app")
        #expect(EasHosts.Account(.object([:])) == nil)
    }

    @Test func checkInputs() {
        #expect(EasHosts.checkInput(token: .saved, hostId: "h", isNew: false) == .object(["hostId": .string("h")]))
        #expect(EasHosts.checkInput(token: .saved, hostId: "h", isNew: true) == .object([:]))
        #expect(EasHosts.checkInput(token: .cleared, hostId: "h", isNew: false) == .object(["accessToken": .string("")]))
        #expect(EasHosts.checkInput(token: .new("t"), hostId: "h", isNew: false) == .object(["accessToken": .string("t")]))
    }
}
