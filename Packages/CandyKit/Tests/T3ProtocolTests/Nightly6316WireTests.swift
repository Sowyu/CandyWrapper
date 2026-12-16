import CoreGraphics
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

    /// A8: small shell and item fields (orchestrationV2.ts:530-545, 1693-1698, 2749-2750, 2770). Absent keys read as
    /// before.
    @Test func smallShellAndItemFields() throws {
        let base = #""createdBy":"user","creationSource":"web","id":"t1","projectId":"p1","title":"T","providerInstanceId":"codex","modelSelection":{"instanceId":"codex","model":"gpt"},"runtimeMode":"full-access","interactionMode":"default","#
            + Self.lineage + #","status":"running","hasActionableProposedPlan":false,"itemCount":0,"visibleItemCount":0,"createdAt":"2026-12-16T10:00:00Z","updatedAt":"2026-12-16T10:00:00Z""#
        let shell = try Self.decode(ThreadShell.self, "{" + base + #","runningSubagentCount":2,"activeOrderAt":"2026-12-16T10:00:00.000Z","opens":{"openedAt":5,"scoredAt":3,"score":1.5,"picks":[]}}"#)
        #expect(shell.runningSubagentCount == 2 && shell.activeOrderAt?.raw == "2026-12-16T10:00:00.000Z")
        #expect(shell.opens.value?.scoredAt == 3 && shell.opens.value?.scoreTime == 3)
        let old = try Self.decode(ThreadShell.self, "{" + base + #","opens":{"openedAt":5,"score":1,"picks":[]}}"#)
        #expect(old.runningSubagentCount == nil && old.activeOrderAt == nil && old.opens.value?.scoreTime == 5)
        // `scoredAt` goes back to the server only when it differs.
        let encoded = try JSONEncoder().encode(ThreadOpens(openedAt: 5, score: 1))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("scoredAt"))

        let message = try Self.decode(TurnItem.self, #"{"id":"m1","threadId":"t1","type":"assistant_message","text":"![a](./a.png)","#
            + #""mediaSizes":{"./a.png":{"width":640,"height":480},"./b.png":{"width":0,"height":3}},"#
            + #""runId":null,"nodeId":null,"providerTurnId":null,"parentItemId":null,"ordinal":0,"status":"completed","updatedAt":"2026-12-16T10:00:00Z"}"#)
        #expect(message.mediaSizes == ["./a.png": CGSize(width: 640, height: 480)])
    }

    static func handoffRequest(_ fields: String) throws -> HandoffRequest {
        let item = try decode(TurnItem.self, #"{"id":"h1","threadId":"t1","type":"handoff_request","#
            + #""runId":null,"nodeId":null,"providerTurnId":null,"parentItemId":null,"ordinal":0,"status":"completed","updatedAt":"2026-12-16T10:00:00Z""#
            + fields + "}")
        return try #require(HandoffRequest(item))
    }

    /// `handoffRequestDisplay` and the card's target (handoffRequest.ts:22-81, HandoffRequestCard.tsx:106-114).
    @Test func handoffRequestDisplayAndTarget() throws {
        let pending = try Self.handoffRequest(#","handoffStatus":"pending","environmentId":"mini","projectId":"p9""#)
        #expect(pending.display(local: true) == .pending)
        #expect(pending.display(local: false) == .pendingElsewhere(label: "Waiting in the original thread"))
        #expect(try Self.handoffRequest(#","handoffStatus":"accepted","acceptedLabel":"Mini""#).display(local: true)
            == .answered(accepted: true, label: "Accepted for Mini"))
        #expect(try Self.handoffRequest(#","handoffStatus":"declined""#).display(local: true) == .answered(accepted: false, label: "Declined"))
        #expect(try Self.handoffRequest(#","handoffStatus":"cancelled""#).display(local: true) == .answered(accepted: false, label: "Closed"))

        let mini = ThreadHandoffOption(environmentId: "mini", label: "Mini", reason: "Pick a project", projectSelectionRequired: true,
                                       projectChoices: [ThreadHandoffProjectChoice(id: ProjectId("p1"), title: "App", workspaceRoot: "/a")])
        let box = ThreadHandoffOption(environmentId: "box", label: "Box")
        let busy = ThreadHandoffOption(environmentId: "busy", label: "Busy", reason: "Offline")
        // The agent's machine with its project needs no pick; another machine that wants one does.
        let suggested = pending.choice([mini, box], picked: nil)
        #expect(suggested.target == mini && suggested.suggestedProject == ProjectId("p9") && !suggested.needsProject)
        let other = try Self.handoffRequest(#","handoffStatus":"pending""#).choice([mini, box], picked: "mini")
        #expect(other.target == mini && other.suggestedProject == nil && other.needsProject)
        #expect(pending.choice([mini, box], picked: "box") == .init(target: box, suggestedProject: nil, needsProject: false))
        // A machine that can't take the thread is never the target.
        #expect(pending.choice([busy], picked: "busy").target == nil)
    }
}
