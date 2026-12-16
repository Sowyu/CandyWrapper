import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// The "Background work" dialog's sections (6316 BackgroundWorkDetails.tsx:88-205).
struct BackgroundWorkDetailsTests {
    static let command = turnItem(#"{"id":"cmd-1","type":"command_execution","status":"running","input":"npm run dev","startedAt":"2026-12-17T00:00:00Z"}"#)

    @Test func sectionsSplitSubagentsCommandsAndWatches() {
        let tasks = [
            PendingBackgroundTask(taskId: "cmd-1", kind: .command),
            PendingBackgroundTask(taskId: "agent-1", description: "Audit the queue", kind: .subagent, childThreadId: "child"),
            PendingBackgroundTask(taskId: "pull-request-watch:github.com/o/r#4", description: "o/r#4", kind: .monitor),
        ]
        let s = BackgroundWorkDetails.make(tasks: tasks, turnItems: [Self.command], threadId: "parent", lineLabel: nil, streamsOutput: true)
        #expect(s.agents.map(\.task.taskId) == ["agent-1"] && s.agents[0].childThreadId == "child")
        #expect(s.other.map(\.task.taskId) == ["cmd-1"] && s.otherLabel == "Commands")
        #expect(s.watches.count == 1)
        let cmd = s.other[0]
        // The command is the title, its item streams output, and a command doesn't hold completion.
        #expect(cmd.command == "npm run dev" && cmd.commandAsTitle && cmd.title == "Command")
        #expect(cmd.outputItemId == "cmd-1" && cmd.outputThreadId == "thread-1" && !cmd.waiting)
        #expect(!s.repeatsLine)
    }

    /// `addsToLine` (:145-155): a lone task whose dialog would say what the line says offers no Details.
    @Test func aLoneTaskThatRepeatsTheLineOffersNoDetails() {
        let task = PendingBackgroundTask(taskId: "t", description: "Waiting for CI", kind: .backgroundTask)
        let same = BackgroundWorkDetails.make(tasks: [task], turnItems: [], threadId: "p", lineLabel: "Waiting for CI", streamsOutput: true)
        #expect(same.repeatsLine && same.other[0].waiting && same.otherLabel == "Tasks")
        let other = BackgroundWorkDetails.make(tasks: [task], turnItems: [], threadId: "p", lineLabel: "background task", streamsOutput: true)
        #expect(!other.repeatsLine)
        // A running command with output to show adds to the line; without the capability it does not stream.
        let cmd = PendingBackgroundTask(taskId: "cmd-1", kind: .command, command: "npm run dev")
        #expect(!BackgroundWorkDetails.make(tasks: [cmd], turnItems: [Self.command], threadId: "p", lineLabel: "npm run dev", streamsOutput: true).repeatsLine)
        #expect(BackgroundWorkDetails.make(tasks: [cmd], turnItems: [Self.command], threadId: "p", lineLabel: "npm run dev", streamsOutput: false).repeatsLine)
    }

    @Test func newTaskFieldsRoundTrip() throws {
        let json = #"{"taskId":"t","kind":"command","command":"ls","itemId":"i","sourceThreadId":"s","nativeItemId":"n"}"#
        let task = try JSONDecoder().decode(PendingBackgroundTask.self, from: Data(json.utf8))
        #expect(task.command == "ls" && task.itemId == "i" && task.sourceThreadId == "s" && task.nativeItemId == "n")
        let again = try JSONDecoder().decode(PendingBackgroundTask.self, from: JSONEncoder().encode(task))
        #expect(again == task)
    }
}
