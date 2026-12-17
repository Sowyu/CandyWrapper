import AppKit
import DesignSystem
import Testing
import T3Protocol
@testable import Features

/// Usage access at Nightly 6316 (#43948): the summary's requests, the limits flag, the saved answer and the question.
@MainActor
struct UsageAccessTests {
    @Test func summaryDecodesAccessRequests() throws {
        let json = try JSONValue(parsing: Data("""
        {"contractVersion":1,"readAt":"","timeZone":"UTC","sinceDay":"2026-12-01","untilDay":"2026-12-16","buckets":[],"sources":[],
         "pricing":{},"scanDurationMs":0,"accessRequests":[{"instanceId":"claudeAgent","driver":"claudeAgent","provider":"claude","paths":["/Users/a/.claude"]}]}
        """.utf8))
        let s = try #require(UsageSummary(json: json))
        #expect(s.accessRequests == [UsageAccessRequest(instanceId: "claudeAgent", driver: "claudeAgent", provider: "claude", paths: ["/Users/a/.claude"])])
        // A 5258 server sends none.
        let old = try #require(UsageSummary(json: .object(["contractVersion": .number(1)])))
        #expect(old.accessRequests.isEmpty)
    }

    @Test func limitsReadTheFlag() {
        let flagged = ProviderUsageLimits(json: .object(["checkedAt": .string("2026-12-16T00:00:00Z"), "windows": .array([]), "needsUsageAccess": .bool(true)]))
        #expect(flagged?.needsUsageAccess == true)
        let plain = ProviderUsageLimits(json: .object(["checkedAt": .string("2026-12-16T00:00:00Z"), "windows": .array([])]))
        #expect(plain?.needsUsageAccess == false)
    }

    /// `withProviderUsageAccess` and the dialog's `upsert` (providerInstance.ts:91-95, UsageAccessDialog.tsx:82-100).
    @Test func payloadRewritesTheSavedInstance() {
        let saved: JSONValue = .object(["claudeAgent": .object(["driver": .string("claudeAgent"), "displayName": .string("Work")])])
        let allow = UsageAccess.payload(providerInstances: saved, instanceId: "claudeAgent", driver: "claudeAgent", allowed: true)
        #expect(allow == .object(["patch": .object([:]), "providerInstanceMutation": .object([
            "operation": .string("upsert"), "instanceId": .string("claudeAgent"),
            "instance": .object(["driver": .string("claudeAgent"), "displayName": .string("Work"), "usageAccess": .string("allowed")]),
        ])]))
        let deny = UsageAccess.payload(providerInstances: nil, instanceId: "codex", driver: "codex", allowed: false)
        #expect(deny["providerInstanceMutation"]?["instance"] == .object(["driver": .string("codex"), "usageAccess": .string("denied")]))
        #expect(UsageAccess.answer(providerInstances: .object(["codex": .object(["usageAccess": .string("denied")])]), instanceId: "codex") == false)
        #expect(UsageAccess.answer(providerInstances: saved, instanceId: "claudeAgent") == nil)
    }

    @Test func readsTextFollowsT3() {
        #expect(UsageAccess.reads(driver: "claudeAgent") == "Reads its session history, and its sign-in to match limits to your account and ask Anthropic for your reset credits.")
        #expect(UsageAccess.reads(driver: "codex") == "Reads its session history.")
        #expect(ProvidersLogic.readsUsage("claudeAgent"))
        #expect(!ProvidersLogic.readsUsage("acpRegistry"))
        #expect(ProvidersLogic.asksUsageAccess(capabilities: ["hostPressure"], instance: .object([:])))
        #expect(!ProvidersLogic.asksUsageAccess(capabilities: [], instance: .object([:])))
    }

    @Test func promptsNameTheAgentAndKeepOrder() {
        let p = ServerProvider(instanceId: "claudeAgent", driver: "claudeAgent", displayName: "Claude at work")
        let fromSummary = UsageAccessPrompts.fromSummaries([("env-a", "Mac", [UsageAccessRequest(instanceId: "claudeAgent", driver: "claudeAgent", provider: "claude"),
                                                                              UsageAccessRequest(instanceId: "codex", driver: "codex", provider: "codex")], [p])])
        #expect(fromSummary.map(\.label) == ["Claude at work", "Codex"])
    }

    /// unansweredUsageAccessRequests (usageAccess.ts:55-71): answered, disabled or removed agents drop out, and nothing
    /// is asked without providers:manage or before settings load.
    @Test func onlyUnansweredEnabledAgentsAreAsked() {
        let requests = ["claudeAgent", "codex", "opencode", "gone"].map { UsageAccessRequest(instanceId: $0, driver: $0, provider: $0) }
        let instances: JSONValue = .object(["codex": .object(["driver": .string("codex"), "usageAccess": .string("denied")])])
        let enabled: Set<String> = ["claudeAgent", "codex"]
        #expect(UsageAccess.unanswered(requests, canAnswer: true, providerInstances: instances, enabledInstances: enabled).map(\.instanceId) == ["claudeAgent"])
        #expect(UsageAccess.unanswered(requests, canAnswer: false, providerInstances: instances, enabledInstances: enabled).isEmpty)
        #expect(UsageAccess.unanswered(requests, canAnswer: true, providerInstances: instances, enabledInstances: nil).isEmpty)
        #expect(UsageAccess.readsLabel(driver: "claudeAgent") == "Session history and sign-in")
        #expect(UsageAccess.readsLabel(driver: "codex") == "Session history")
    }

    /// Every switch starts on; turning one off leaves it out of Allow, and Allow disables once none is left.
    @Test func questionAnswersWithTheSwitchesLeftOn() {
        let prompts = [UsageAccessPrompt(environmentId: "e", environmentLabel: "Mac", instanceId: "a", driver: "claudeAgent", label: "Claude"),
                       UsageAccessPrompt(environmentId: "e", environmentLabel: "Mac", instanceId: "b", driver: "codex", label: "Codex")]
        let q = UsageAccessQuestionView(prompts: prompts)
        var answered: Set<String>?
        q.onAnswer = { _, allowed in answered = allowed }
        #expect(q.allowedKeys == Set(prompts.map(\.key)))
        let rows = q.subviews.compactMap { $0 as? SettingsGroupView }.flatMap(\.rows).compactMap { $0 as? UsageAccessAgentRow }
        rows[1].toggle.onChange?(false)
        q.allow.action?()
        #expect(answered == [prompts[0].key])
        rows[0].toggle.onChange?(false)
        #expect(!q.allow.isEnabled)
        q.deny.action?()
        #expect(answered == [])
    }
}
