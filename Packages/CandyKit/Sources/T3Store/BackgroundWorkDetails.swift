import Foundation
import T3Protocol

/// The "Background work" dialog's sections (6316 BackgroundWorkDetails.tsx:88-205): the thread's subagents, its
/// commands or other tasks with their command text and live output, and the pull requests it watches.
public enum BackgroundWorkDetails {
    public struct Row: Equatable, Sendable {
        public var task: PendingBackgroundTask
        public var title: String
        public var command: String?
        /// The command stands for the title: no description apart from it.
        public var commandAsTitle: Bool
        /// The running command's item, whose output streams (`outputItemId`), and the thread it runs in.
        public var outputItemId: String?
        public var outputThreadId: String
        public var childThreadId: ThreadId?
        /// The subagent's turn item, when the thread has one.
        public var agentTitle: String?
        /// "Waiting" rather than "Running".
        public var waiting: Bool
        public var startedAt: T3Timestamp?
        public var itemStatus: String?
        /// The dialog says more than the line does (`addsToLine`).
        public var addsToLine: Bool

        public init(task: PendingBackgroundTask, title: String, command: String?, commandAsTitle: Bool, outputItemId: String?,
                    outputThreadId: String, childThreadId: ThreadId?, agentTitle: String?, waiting: Bool, startedAt: T3Timestamp?,
                    itemStatus: String?, addsToLine: Bool) {
            self.task = task; self.title = title; self.command = command; self.commandAsTitle = commandAsTitle
            self.outputItemId = outputItemId; self.outputThreadId = outputThreadId; self.childThreadId = childThreadId
            self.agentTitle = agentTitle; self.waiting = waiting; self.startedAt = startedAt; self.itemStatus = itemStatus
            self.addsToLine = addsToLine
        }
    }

    public struct Sections: Equatable, Sendable {
        public var agents: [Row] = []
        public var other: [Row] = []
        public var watches: [PendingBackgroundTask] = []
        /// The dialog would only repeat the line, so the line offers no Details.
        public var repeatsLine = false
        /// The other section reads "Commands" when every row is a command, else "Tasks".
        public var otherLabel: String { other.allSatisfy { $0.task.kind == .command } ? "Commands" : "Tasks" }
        public init() {}
    }

    /// `PULL_REQUEST_WATCH_TASK_ID` (shared orchestrationV2PendingBackgroundWork.ts:130-133).
    public static func isPullRequestWatch(_ task: PendingBackgroundTask) -> Bool { task.taskId.hasPrefix("pull-request-watch:") }

    static func kindLabel(_ kind: BackgroundTaskKind) -> String {
        switch kind {
        case .subagent: "subagent"
        case .command: "command"
        case .monitor: "monitor"
        case .backgroundTask: "background task"
        default: kind.rawValue.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// `lineLabel` is the single task's text as the line shows it; nil offers Details always. `streamsOutput` is the
    /// server's command output capability (`useCommandOutputStreaming`).
    // ponytail: T3 probes a lone running command's output and offers Details once it prints; here a lone running
    // command always offers it, add the probe if silent commands make the link feel empty
    public static func make(tasks: [PendingBackgroundTask], turnItems: [TurnItem], threadId: ThreadId, lineLabel: String?,
                            streamsOutput: Bool) -> Sections {
        var sections = Sections()
        sections.watches = tasks.filter(isPullRequestWatch)
        let rows = tasks.filter { !isPullRequestWatch($0) }.map { task -> Row in
            let key = task.nativeItemId ?? task.taskId
            let item = turnItems.last { candidate in
                if let itemId = task.itemId { return candidate.id.rawValue == itemId }
                return candidate.id.rawValue == key || candidate["nativeItemRef"]?["nativeId"]?.stringValue == key
                    || (task.kind == .subagent && candidate.type == .subagent && candidate.subagentId == task.taskId)
            }
            let command = task.command ?? (item?.type == .commandExecution ? item?.input?.stringValue : nil)
            let description = task.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            let describedApart = description.map { !$0.isEmpty && $0 != command?.trimmingCharacters(in: .whitespacesAndNewlines) } ?? false
            let title = describedApart ? description! : command != nil ? "Command" : kindLabel(task.kind)
            let outputItemId = streamsOutput && item?.type == .commandExecution && item?.status == .running ? item?.id.rawValue : nil
            let agent = task.kind == .subagent && item?.type == .subagent ? item : nil
            let child = task.kind == .subagent ? task.childThreadId ?? agent?.string("childThreadId").map { ThreadId($0) } : nil
            let adds = (describedApart && description != lineLabel)
                || (command.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) != lineLabel } ?? false)
                || child != nil || agent != nil
            // `backgroundWorkHoldsCompletion` (shared orchestrationV2PendingBackgroundWork.ts:102-128).
            let waiting = item.map { $0.status.rawValue == "waiting" } ?? (task.awaited || ![.command, .monitor].contains(task.kind))
            return Row(task: task, title: title, command: command, commandAsTitle: command != nil && !describedApart,
                       outputItemId: outputItemId,
                       outputThreadId: task.sourceThreadId?.rawValue ?? item?.string("threadId") ?? threadId.rawValue,
                       childThreadId: child, agentTitle: agent?.string("title"), waiting: waiting,
                       startedAt: item?.string("startedAt").map { T3Timestamp($0) }, itemStatus: item?.status.rawValue, addsToLine: adds)
        }
        sections.agents = rows.filter { $0.task.kind == .subagent }
        sections.other = rows.filter { $0.task.kind != .subagent }
        if tasks.count == 1, let only = rows.first {
            sections.repeatsLine = !only.addsToLine && only.outputItemId == nil
        }
        return sections
    }
}
