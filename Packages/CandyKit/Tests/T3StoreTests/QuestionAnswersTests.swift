import Foundation
import Testing
import T3Protocol
@testable import T3Store

/// P29 of nightly-diff-6316-thread.md: an option answer, a free-text answer and an empty one (userInput.ts at 6316).
struct QuestionAnswersTests {
    @Test func showsLabelsFreeTextAndEmptyAnswers() throws {
        let questions = try JSONValue(parsing: Data("""
        [{"id":"q1","question":"Which db?","options":[{"label":"Postgres 16","value":"pg"},{"label":"SQLite"}]},
         {"id":"q2","question":"Anything else?","options":[]},
         {"id":"q3","question":"Extras?","multiSelect":true,"options":[{"label":"A"}]},
         {"id":"q4","question":"名前は？","options":[]}]
        """.utf8)).arrayValue ?? []
        let answer = try JSONValue(parsing: Data("""
        {"answers":{"q1":"pg","q2":"Use WAL 😀","q3":[],"q4":""},
         "questionTextById":{"q1":"Which db?"},
         "attachmentsByQuestionId":{"q2":[{"name":"plan.md"}]}}
        """.utf8))
        let entries = QuestionAnswers.history(answer, questions: questions)
        #expect(entries.map(\.id) == ["q1", "q2", "q3", "q4"])
        #expect(entries.map(\.text) == ["Postgres 16", "Use WAL 😀", "None selected", ""])
        #expect(entries.map(\.question) == ["Which db?", "Anything else?", "Extras?", "名前は？"])
        #expect(entries[1].attachments == ["plan.md"])
        #expect(QuestionAnswers.answerText(.array([.string("pg"), .string("x")]), question: questions[0]) == "Postgres 16, x")
        #expect(QuestionAnswers.answerText(.object(["answers": .array([.string("SQLite")])]), question: questions[0]) == "SQLite")
    }
}
