import Testing
@testable import Features

/// `shouldPreserveAssistantLineBreaks` at T3 6347 (assistantInsights.ts, #57856).
@Suite @MainActor struct InsightLineBreaksTests {
    @Test(arguments: [
        ("★ Insight ─────\nA\nB", true),
        ("Intro\n`★ Insight ─────────`\nA", true),
        ("```text\n★ Insight ─────\n```\nA\nB", false),
        ("~~~~\n★ Insight\n~~~~", false),
        ("> ```\n> ★ Insight ───\n> ```", false),
        ("```\ncode\n```\n★ Insight ───", true),
        ("Plain reply", false),
    ])
    func lineBreaks(_ text: String, _ expected: Bool) {
        #expect(TL.preservesAssistantLineBreaks(text) == expected)
    }
}
