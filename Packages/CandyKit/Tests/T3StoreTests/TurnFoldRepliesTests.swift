import Testing
@testable import T3Store

/// Ports `turnFoldReplies.test.ts` (packages/client-runtime/src at 6316), apart from the steer-answer cases,
/// whose helper CandyWrapper has as `inFlightSteerAnswerIds`.
struct TurnFoldRepliesTests {
    typealias E = TurnFoldReplies.Entry

    static func reply(_ id: String, _ text: String, delivery: String? = nil) -> E {
        .assistant(id: id, text: text, phase: nil, delivery: delivery)
    }

    @Test func keepsTheContextBeforeAnAnsweredQuestion() {
        let entries: [E] = [
            Self.reply("early", "Checking the codebase."),
            .work(toolName: nil),
            Self.reply("context", "The pin icon is just the hover button on the highlighted row."),
            .reasoning,
            .work(toolName: "AskUserQuestion"),
            .questionAnswer,
            .work(toolName: nil),
            Self.reply("final", "Sol round 2 is running."),
        ]
        #expect(TurnFoldReplies.retainedIds(entries) == ["context"])
    }

    static let answerText = "Closed #25391, #24213, and #16016 as fixed, plus #16252 since it no longer occurs, each with a reason comment; #25623 was already closed, and #25632 is now updated with main merged in at 0a511f7."
    static let answer = reply("answer", answerText)
    static let watch = E.work(toolName: "mcp__t3-code__watch_pull_request")

    static func retained(_ entries: E...) -> Set<String> {
        TurnFoldReplies.retainedIds(entries + [reply("final", "Watching #25632.")])
    }

    @Test func keepsTheAnswerWhenOnlyHousekeepingFollows() {
        #expect(Self.retained(Self.answer, Self.watch) == ["answer"])
        #expect(Self.retained(Self.answer, .reasoning) == ["answer"])
        #expect(Self.retained(Self.answer, Self.watch, Self.reply("note", "The watch is on.")) == ["answer"])
        #expect(Self.retained(Self.reply("answer", "Let me know if you want changes. \(Self.answerText)"), Self.watch) == ["answer"])
        #expect(Self.retained(Self.reply("answer", "Now I'm confident the fix is right. \(Self.answerText)"), Self.watch) == ["answer"])
        let structured = "I'm reviewing the diff. Findings:\n\n- **Finding 1:** \(Self.answerText)\n- **Finding 2:** \(Self.answerText)"
        #expect(Self.retained(Self.reply("answer", structured), Self.watch) == ["answer"])
    }

    /// #51708 (6360 turnFoldReplies.test.ts): one real tool call between a long answer and the sign-off.
    @Test func keepsALongAnswerWhenOneToolCallSeparatesThem() {
        let longAnswer = Self.reply("answer", "## Findings\n\n- \(Self.answerText)\n- \(Self.answerText)")
        let edit = E.work(toolName: nil)
        #expect(Self.retained(longAnswer, edit) == ["answer"])
        // Server paging sees a long reply as this placeholder and must agree.
        #expect(Self.retained(Self.reply("answer", String(repeating: "x", count: 400)), edit) == ["answer"])
        #expect(Self.retained(longAnswer, edit, edit) == [])
        #expect(Self.retained(Self.answer, edit) == [])
    }

    @Test func asyncRepliesStayAndNeverEndTheTurn() {
        let asyncNote = Self.reply("async-note", "Background job finished.", delivery: "async")
        let trailing: [E] = [Self.answer, Self.watch, Self.reply("final", "Watching #25632."), asyncNote]
        #expect(TurnFoldReplies.terminalIndex(trailing) == 2)
        #expect(TurnFoldReplies.retainedIds(trailing) == ["async-note", "answer"])
        let onlyAsync: [E] = [.work(toolName: nil), asyncNote]
        #expect(TurnFoldReplies.terminalIndex(onlyAsync) == nil)
        #expect(TurnFoldReplies.retainedIds(onlyAsync) == ["async-note"])
    }
}
