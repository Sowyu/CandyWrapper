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
        // A running command adds to the line once its output has printed (:187-204): until then its output is
        // probed. Without the capability it does not stream, so there is nothing to probe.
        let cmd = PendingBackgroundTask(taskId: "cmd-1", kind: .command, command: "npm run dev")
        let silent = BackgroundWorkDetails.make(tasks: [cmd], turnItems: [Self.command], threadId: "p", lineLabel: "npm run dev", streamsOutput: true)
        #expect(silent.repeatsLine && silent.probe == .init(threadId: "thread-1", itemId: "cmd-1"))
        let printed = BackgroundWorkDetails.make(tasks: [cmd], turnItems: [Self.command], threadId: "p", lineLabel: "npm run dev",
                                                 streamsOutput: true, outputSeenFor: "cmd-1")
        #expect(!printed.repeatsLine && printed.probe == nil)
        let off = BackgroundWorkDetails.make(tasks: [cmd], turnItems: [Self.command], threadId: "p", lineLabel: "npm run dev", streamsOutput: false)
        #expect(off.repeatsLine && off.probe == nil)
    }

    @Test func newTaskFieldsRoundTrip() throws {
        let json = #"{"taskId":"t","kind":"command","command":"ls","itemId":"i","sourceThreadId":"s","nativeItemId":"n"}"#
        let task = try JSONDecoder().decode(PendingBackgroundTask.self, from: Data(json.utf8))
        #expect(task.command == "ls" && task.itemId == "i" && task.sourceThreadId == "s" && task.nativeItemId == "n")
        let again = try JSONDecoder().decode(PendingBackgroundTask.self, from: JSONEncoder().encode(task))
        #expect(again == task)
    }
}

/// 6316 WatchedPullRequests.tsx: watches show their pull request, what needs the author first on top.
struct WatchedPullRequestTests {
    static func link(_ number: Int, review: String? = nil, mergeability: String? = nil, state: String = "open") throws -> ThreadPullRequestLink {
        let snapshot = #"{"state":"\#(state)","title":"PR \#(number)","headBranch":"b\#(number)","baseBranch":"main","isDraft":false,"syncedAt":"2026-09-01T00:00:00Z","reviewDecision":\#(review.map { "\"\($0)\"" } ?? "null"),"mergeability":\#(mergeability.map { "\"\($0)\"" } ?? "null"),"author":{"login":"octo"},"additions":3,"deletions":1}"#
        let json = #"{"host":"github.com","repository":"o/r","number":\#(number),"url":"https://github.com/o/r/pull/\#(number)","source":"manual","linkedAt":"2026-09-01T00:00:00Z","snapshot":\#(snapshot)}"#
        return try JSONDecoder().decode(ThreadPullRequestLink.self, from: Data(json.utf8))
    }

    @Test func watchesRankByWhatNeedsTheAuthor() throws {
        let links = [try Self.link(1), try Self.link(2, review: "changes-requested"), try Self.link(3, mergeability: "conflicting"), try Self.link(4, state: "merged")]
        let tasks = links.map { PendingBackgroundTask(taskId: BackgroundWorkDetails.watchTaskId($0), kind: .monitor) }
            + [PendingBackgroundTask(taskId: "pull-request-watch:github.com/o/r#9", description: "Watching pull request #9", kind: .monitor)]
        let watches = BackgroundWorkDetails.watches(tasks, links: links)
        #expect(watches.map(\.link?.number) == [3, 2, 1, 4, nil])
        #expect(watches[0].status == "Conflicts with main" && watches[0].conflicts)
        #expect(watches[1].status == "Changes requested")
        #expect(watches[3].status == nil)
        #expect(watches[4].title == "Watching pull request #9")
        #expect(watches[0].author == "octo")
    }
}
