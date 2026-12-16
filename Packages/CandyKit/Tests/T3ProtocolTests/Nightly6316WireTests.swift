import Foundation
import Testing
@testable import T3Protocol

/// Wire changes between nightly 5258 and 6316 (docs/research/nightly-diff-6316-wire.md).
struct Nightly6316WireTests {
    static func decode<T: Decodable>(_ t: T.Type, _ s: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(s.utf8))
    }

    static let lineage = #""lineage":{"parentThreadId":null,"relationshipToParent":null,"rootThreadId":"t1"}"#

    /// B2: `handoff` decodes in all four states (orchestrationV2.ts:195-231); departing and departed close the
    /// composer (peerLinks.ts:272-274), and only no move or a failed one lets a new move start (:267-268).
    @Test func handoffDecodesEveryState() throws {
        let pending = try Self.decode(ThreadHandoff.self, #"{"state":"pending","handoffId":"h1","environmentId":"e2","label":"Mini","projectId":"p2","continuationPrompt":"go on","acceptedAt":"2026-12-16T10:00:00Z"}"#)
        #expect(pending.state == .pending && pending.projectId == "p2" && pending.acceptedAt != nil && !pending.closesComposer)
        let departing = try Self.decode(ThreadHandoff.self, #"{"state":"departing","handoffId":"h1","environmentId":"e2","label":"Mini","confirmingImport":true,"sentBundle":{"attachmentId":"a","branch":null,"tip":"abc","snapshot":"def"}}"#)
        #expect(departing.closesComposer && departing.confirmingImport == true && departing.continuation == nil)
        let departed = try Self.decode(ThreadHandoff.self, #"{"state":"departed","handoffId":"h1","environmentId":"e2","label":"Mini","threadId":"thread:import:x"}"#)
        #expect(departed.closesComposer && departed.continuation?.environmentId == "e2" && departed.continuation?.threadId == "thread:import:x")
        let failed = try Self.decode(ThreadHandoff.self, #"{"state":"failed","handoffId":"h1","environmentId":"e2","label":"Mini","lastError":"Offline"}"#)
        #expect(!failed.closesComposer && failed.lastError == "Offline")
        let future = try Self.decode(ThreadHandoff.self, #"{"state":"rerouting","handoffId":"h1","environmentId":"e2","label":"Mini"}"#)
        #expect(!future.closesComposer)
        #expect(ThreadHandoff.canStart(nil) && ThreadHandoff.canStart(failed))
        #expect(!ThreadHandoff.canStart(pending) && !ThreadHandoff.canStart(departing) && !ThreadHandoff.canStart(departed))
    }

    /// B2: the shell carries `handoff` and `linkOrigin`; a 5258 shell has neither. Moved-in ids and fenced origins
    /// follow `isMovedThreadId` and `linkOriginIsFenced` (orchestrationV2.ts:142-146).
    @Test func shellCarriesHandoffAndLinkOrigin() throws {
        let base = #""createdBy":"user","creationSource":"web","id":"thread:import:x","projectId":"p1","title":"T","providerInstanceId":"codex","modelSelection":{"instanceId":"codex","model":"gpt"},"runtimeMode":"full-access","interactionMode":"default","#
            + Self.lineage + #","status":"idle","hasActionableProposedPlan":false,"itemCount":0,"visibleItemCount":0,"createdAt":"2026-12-16T10:00:00Z","updatedAt":"2026-12-16T10:00:00Z""#
        let old = try Self.decode(ThreadShell.self, "{" + base + "}")
        #expect(old.handoff == nil && old.linkOrigin == nil)
        let moved = try Self.decode(ThreadShell.self, "{" + base + #","linkOrigin":{"sessionId":"s1","label":"Laptop","access":"agent"},"handoff":{"state":"departed","handoffId":"h","environmentId":"e2","label":"Mini","threadId":"t9"}}"#)
        #expect(moved.handoff?.state == .departed && moved.linkOrigin?.label == "Laptop")
        #expect(moved.linkOrigin?.isFenced == true && isMovedThreadId(moved.id.rawValue))
        #expect(ThreadLinkOrigin(sessionId: "s", label: "L", access: "agent", adopted: true).isFenced == false)
        #expect(ThreadLinkOrigin(sessionId: "s", label: "L", access: "full-access").isFenced == false)
    }
}
