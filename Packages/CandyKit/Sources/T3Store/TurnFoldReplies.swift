import Foundation
import T3Protocol

/// `turnFoldReplies` (packages/shared/src/turnFoldReplies.ts at 6316, #47146 c89933c0f5, #53067 b11e8c475a, #48352
/// 21920009e0): which replies a collapsed turn keeps visible besides its last one, so a long answer followed by a short
/// "Done, I opened the PR." stays in view.
public enum TurnFoldReplies {
    /// One settled turn in order, reduced to what decides which replies stay.
    public enum Entry: Equatable, Sendable {
        case assistant(id: String, text: String, phase: String?, delivery: String?)
        case steer
        case questionAnswer
        case interactivePause
        case reasoning
        case work(toolName: String?)
    }

    // `RICH_STRUCTURE_RE`, `LIST_ITEM_RE` (turnFoldReplies.ts:31-32).
    nonisolated(unsafe) static let richStructure = try! NSRegularExpression(pattern: #"(?:^#{1,6}\s+\S|^```|^\|.+\|\s*$)"#, options: .anchorsMatchLines)
    nonisolated(unsafe) static let listItem = try! NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d+\.)\s+\S"#, options: .anchorsMatchLines)
    nonisolated(unsafe) static let questionTool = try! NSRegularExpression(pattern: #"(?:^|[\s._:/-])(?:askuserquestion|ask_question)$"#, options: .caseInsensitive)
    nonisolated(unsafe) static let interactivePauseTool = try! NSRegularExpression(
        pattern: #"(?:^|[\s._:/-])(?:askuserquestion|ask_question|request_secret)$"#, options: .caseInsensitive)
    /// Tools an agent calls to wait or tidy up after it has already answered.
    nonisolated(unsafe) static let housekeepingTool = try! NSRegularExpression(
        pattern: #"(?:^|[._:/-])(?:watch_pull_request|unwatch_pull_request|link_pull_requests?|link_issue|t3_background_wait|taskstop|manage_task|t3_preview_close|preview_close|device_close|t3_thread_organize)$"#,
        options: .caseInsensitive)
    // `INTERIM_NARRATION_START_RE`, `ANSWER_OPENER_RE` (orchestrationV2Timeline.ts:145-149).
    nonisolated(unsafe) static let interimNarrationStart = try! NSRegularExpression(
        pattern: #"^(?:now )?(?:let me|i(?:['’]ll| will| am|['’]m) (?:now |going to )?(?:check|read|look|inspect|run|search|edit|update|fix|test|verify|start|open|create|write|build|investigate|fetch|pull|push|commit|wait|watch|review|compare|trace|find|grep|scan|query|continue|proceed|try|clean|kill|stop)|i(?:['’]m| am) (?:now |still |currently )?(?:checking|reading|looking|inspecting|running|searching|editing|updating|fixing|testing|verifying|starting|opening|creating|writing|building|investigating|fetching|pulling|pushing|committing|waiting|watching|reviewing|comparing|tracing|finding|grepping|scanning|querying|continuing|proceeding|trying|cleaning|killing|stopping))\b"#,
        options: .caseInsensitive)
    nonisolated(unsafe) static let answerOpener = try! NSRegularExpression(
        pattern: #"^(?:now )?let me\s+(?:just |briefly )?(?:take a (?:moment|second) to )?(?:know|be (?:clear|honest|direct|upfront|explicit)|summari[sz]e|explain|clarify|recap|answer|restate|reiterate)\b"#,
        options: .caseInsensitive)
    static let maxHousekeepingTools = 4
    static let minAnswerLength = 180
    /// A long answer stays visible across one real tool call before the sign-off, like a notes edit (#51708 at 6360).
    static let maxWorkAfterLongAnswer = 1
    /// `TURN_FOLD_CLASSIFICATION_TEXT_MAX_CHARS`: the long-answer bar, which server paging also cuts replies to.
    static let longAnswerLength = 400

    static func matches(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func count(_ re: NSRegularExpression, _ text: String) -> Int {
        re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// `looksLikeInterimNarration`: first-person progress notes such as "Let me check" or "I'm running". English only.
    public static func looksLikeInterimNarration(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return matches(interimNarrationStart, trimmed) && !matches(answerOpener, trimmed)
    }

    static func isShortInterimNarration(_ text: String) -> Bool {
        text.utf16.count < 320 && !text.contains("\n\n") && !matches(richStructure, text) && count(listItem, text) == 0
            && looksLikeInterimNarration(text)
    }

    /// A short sign-off with no headings, code, tables or real list.
    static func isThinReply(_ text: String) -> Bool {
        text.utf16.count <= 260 && !matches(richStructure, text) && count(listItem, text) < 2
    }

    static let interactiveRequestTypes: Set<String> = [
        "user_input_request", "approval_request", "secret_request", "link_request", "feedback_request", "handoff_request",
    ]

    /// `turnItemFoldReplyEntry`: how a non-reply turn item counts between two replies. Anything unlisted is work.
    public static func entry(_ item: TurnItem?) -> Entry {
        if item?.type == .reasoning { return .reasoning }
        if let item, interactiveRequestTypes.contains(item.type.rawValue) { return .interactivePause }
        return .work(toolName: item?.type == .dynamicTool ? item?.toolName : nil)
    }

    static func isAsync(_ entry: Entry) -> Bool {
        if case .assistant(_, _, _, "async") = entry { return true }
        return false
    }

    /// `findTerminalTurnFoldAssistantIndex`: the last reply that is not a mid-turn async notification.
    public static func terminalIndex(_ entries: [Entry]) -> Int? {
        entries.lastIndex { if case .assistant = $0 { return !isAsync($0) }; return false }
    }

    static func toolMatches(_ entry: Entry, _ re: NSRegularExpression) -> Bool {
        if case .work(let name?) = entry { return matches(re, name) }
        return false
    }

    /// The reply reached by walking back from `index` past reasoning and whatever `skip` accepts.
    static func replyBefore(_ entries: [Entry], _ index: Int, skip: (Entry) -> Bool) -> (id: String, text: String, phase: String?)? {
        var cursor = index - 1
        while cursor >= 0 {
            let entry = entries[cursor]
            cursor -= 1
            if entry == .reasoning || skip(entry) { continue }
            if case .assistant(let id, let text, let phase, _) = entry { return (id, text, phase) }
            return nil
        }
        return nil
    }

    /// `selectRetainedTurnFoldAssistantIds`: mid-turn async notifications, the reply before an answered question, the
    /// reply a steer responded to, and the answer a short sign-off followed.
    public static func retainedIds(_ entries: [Entry]) -> Set<String> {
        var retained = Set<String>()
        for (index, entry) in entries.enumerated() {
            if isAsync(entry), case .assistant(let id, _, _, _) = entry {
                retained.insert(id)
                continue
            }
            if entry == .questionAnswer {
                let reply = replyBefore(entries, index) { isAsync($0) || toolMatches($0, questionTool) }
                if let reply, reply.phase != "commentary" { retained.insert(reply.id) }
            }
            if entry == .steer {
                var crossedPause = false
                let reply = replyBefore(entries, index) { skipped in
                    if isAsync(skipped) { return true }
                    let pause = skipped == .interactivePause || skipped == .questionAnswer || toolMatches(skipped, interactivePauseTool)
                    if pause { crossedPause = true }
                    return pause
                }
                guard let reply, reply.phase != "commentary" else { continue }
                let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if crossedPause || (text.utf16.count >= 120 && !isShortInterimNarration(text)) { retained.insert(reply.id) }
            }
        }
        guard let terminalIndex = terminalIndex(entries), case .assistant(_, let terminal, _, _) = entries[terminalIndex] else { return retained }
        let terminalText = terminal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isThinReply(terminalText) else { return retained }
        var housekeeping = 0, workItems = 0
        let reply = replyBefore(entries, terminalIndex) { skipped in
            if case .assistant(_, let text, _, _) = skipped {
                return isAsync(skipped) || text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count < minAnswerLength
            }
            if toolMatches(skipped, housekeepingTool) {
                housekeeping += 1
                return housekeeping <= maxHousekeepingTools
            }
            guard case .work = skipped else { return false }
            workItems += 1
            return workItems <= maxWorkAfterLongAnswer
        }
        guard let reply, reply.phase == nil else { return retained }
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if workItems > 0 && text.utf16.count < longAnswerLength { return retained }
        if Double(text.utf16.count) >= Double(terminalText.utf16.count) * 1.5 && !isShortInterimNarration(text) {
            retained.insert(reply.id)
        }
        return retained
    }
}
