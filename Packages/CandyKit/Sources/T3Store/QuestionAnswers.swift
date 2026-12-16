import Foundation
import T3Protocol

/// Answered questions as the work inspector lists them (client-runtime work-log/userInput.ts:21-70 at 6316, #46704,
/// #55209): each question, then its answer, with a picked option shown by its label rather than its value.
public enum QuestionAnswers {
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var question: String?
        public var text: String
        public var attachments: [String]
    }

    /// `getQuestionAnswerText`.
    /// ponytail: context chips in an answer stay in provider form; port `composerContextProviderTextForDisplay` if they show.
    public static func answerText(_ value: JSONValue?, question: JSONValue?) -> String {
        switch value {
        case .string(let s):
            let option = question?["options"]?.arrayValue?.first { $0["value"]?.stringValue == s }
            return option?["label"]?.stringValue ?? s
        case .array(let items):
            return items.map { answerText($0, question: question) }.filter { !$0.isEmpty }.joined(separator: ", ")
        case .object:
            return answerText(value?["answers"], question: question)
        default:
            return ""
        }
    }

    /// `getQuestionAnswerHistory`: every question that has a text, an answer or files, empty answers included.
    public static func history(_ answer: JSONValue, questions: [JSONValue]) -> [Entry] {
        // T3 keeps the payload's key order; a decoded object has none, so the request's question order stands in.
        var known = Set<String>()
        for key in ["questionTextById", "answers", "attachmentsByQuestionId"] { known.formUnion(answer[key]?.objectValue.map { Array($0.keys) } ?? []) }
        let order = questions.compactMap { $0["id"]?.stringValue }
        let ids = order.filter(known.contains) + known.subtracting(order).sorted()
        return ids.map { id in
            let question = questions.first { $0["id"]?.stringValue == id }
            let value = answer["answers"]?[id]
            let noneSelected = question?["multiSelect"]?.boolValue == true && question?["required"]?.boolValue != true
                && value?.arrayValue?.isEmpty == true
            let text = (answer["questionTextById"]?[id]?.stringValue).flatMap { $0.isEmpty ? nil : $0 } ?? question?["question"]?.stringValue
            return Entry(id: id, question: text, text: noneSelected ? "None selected" : answerText(value, question: question),
                         attachments: (answer["attachmentsByQuestionId"]?[id]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue })
        }
    }
}
