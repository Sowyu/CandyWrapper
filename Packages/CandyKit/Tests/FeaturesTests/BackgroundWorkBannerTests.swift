import Foundation
import Testing
import T3Protocol
@testable import Features

/// `presentPendingBackgroundWork` (threadExecution.ts:281-357), the background work banner's text.
struct BackgroundWorkBannerTests {
    private func task(_ kind: BackgroundTaskKind, _ description: String? = nil, child: String? = nil, awaited: Bool = false) -> PendingBackgroundTask {
        PendingBackgroundTask(taskId: UUID().uuidString, description: description, kind: kind, childThreadId: child.map { ThreadId($0) }, awaited: awaited)
    }

    @Test func titlesOneTask() {
        #expect(BackgroundWorkPresentation.present([]) == nil)
        #expect(BackgroundWorkPresentation.present([task(.command, "npm test")])?.title == "Running · npm test")
        #expect(BackgroundWorkPresentation.present([task(.command, "  ")])?.title == "Running a command")
        #expect(BackgroundWorkPresentation.present([task(.subagent, "Subagent: Fix the bug", child: "c1")])?.title == "Waiting · Fix the bug")
        #expect(BackgroundWorkPresentation.present([task(.subagent)])?.title == "Waiting on a subagent")
        #expect(BackgroundWorkPresentation.present([task(.monitor, "CI", awaited: true)])?.title == "Waiting · CI")
        // 3669: a monitor the agent doesn't wait on reads as running, like a dev server.
        #expect(BackgroundWorkPresentation.present([task(.monitor, "CI")])?.title == "Running · CI")
        // A server before 3655 marks nothing awaited, so its monitors wait as on 3473.
        #expect(BackgroundWorkPresentation.present([task(.monitor, "CI")], awaitedMarked: false)?.title == "Waiting · CI")
        #expect(BackgroundWorkPresentation.present([task(BackgroundTaskKind(rawValue: "future"))])?.title == "Waiting on a background task")
        // Commands don't hold completion, so their dot stays still.
        #expect(BackgroundWorkPresentation.present([task(.command)])?.waiting == false)
    }

    @Test func countsSeveralTasksSubagentsFirst() throws {
        let value = try #require(BackgroundWorkPresentation.present([task(.command, "a"), task(.subagent, "b", child: "c"), task(.command, "d"), task(.monitor, awaited: true)]))
        #expect(value.title == "Waiting on 1 subagent, 2 commands and 1 monitor")
        #expect(value.items.map(\.label) == ["b", "a", "d", "monitor"])
        #expect(value.items.map(\.childThreadId) == [ThreadId("c"), nil, nil, nil])
        #expect(BackgroundWorkPresentation.present([task(.command), task(.command)])?.title == "Running 2 commands")
    }

    @Test func newestActivityWinsAndOneTaskKeepsItsOwnDurationAndChild() throws {
        func item(_ id: String, taskId: String, progress: String, updated: String) throws -> TurnItem {
            try TurnItem(json: .object(["id": .string(id), "type": .string("subagent"), "threadId": .string("t"),
                "ordinal": .number(1), "status": .string("running"), "nativeItemRef": .object(["nativeId": .string(taskId)]),
                "progress": .string(progress), "childThreadId": .string("child"),
                "startedAt": .string("2026-10-28T00:00:00Z"), "updatedAt": .string(updated)]))
        }
        let tasks = [PendingBackgroundTask(taskId: "a", description: "First", kind: .subagent),
                     PendingBackgroundTask(taskId: "b", description: "Second", kind: .subagent)]
        let items = [try item("one", taskId: "a", progress: "Earlier", updated: "2026-10-28T00:00:01Z"),
                     try item("two", taskId: "b", progress: "  Reading\n files  ", updated: "2026-10-28T00:00:02Z")]
        let multiple = BackgroundWorkPresentation.activity(try #require(BackgroundWorkPresentation.present(tasks)), turnItems: items)
        #expect(multiple.detail == "Second: Reading files")
        #expect(multiple.startedAt == nil)
        let one = BackgroundWorkPresentation.activity(try #require(BackgroundWorkPresentation.present([tasks[1]])), turnItems: items)
        #expect(one.title == "Waiting · Second" && one.detail == "Reading files")
        #expect(one.startedAt == "2026-10-28T00:00:00Z")
        #expect(!one.commandsOnly)
    }

    /// Redesign's indicator drops the titles.
    @Test func shortTitles() throws {
        func short(_ tasks: [PendingBackgroundTask]) throws -> String { BackgroundWorkPresentation.shortTitle(try #require(BackgroundWorkPresentation.present(tasks))) }
        #expect(try short([task(.subagent, "Subagent: Fix the bug", child: "c1")]) == "Waiting on subagent")
        #expect(try short([task(.subagent, "a"), task(.subagent, "b")]) == "Waiting on 2 subagents")
        #expect(try short([task(.command, "npm test")]) == "Running a command")
        #expect(try short([task(.subagent, "a"), task(.command, "b")]) == "Waiting")
    }

    /// `isBackgroundWorkStopPending` (threadExecution.ts:612-620): Stop reads "Stopping..." until the server answers,
    /// then while a task it named is listed, for at most 10 s.
    @Test func stopStaysPendingWhileItsTasksAreListed() {
        let id = ThreadId("t1"), now = Date()
        let listed = task(.command, "sleep 60")
        var request = BackgroundWorkPresentation.StopRequest(threadId: id, taskIds: [listed.taskId])
        #expect(BackgroundWorkPresentation.stopPending(request, threadId: id, tasks: [listed], now: now))
        #expect(!BackgroundWorkPresentation.stopPending(request, threadId: ThreadId("t2"), tasks: [listed], now: now))
        request.retryAt = now.addingTimeInterval(BackgroundWorkPresentation.stopRetryAfter)
        #expect(BackgroundWorkPresentation.stopPending(request, threadId: id, tasks: [listed], now: now.addingTimeInterval(9)))
        #expect(!BackgroundWorkPresentation.stopPending(request, threadId: id, tasks: [], now: now))
        #expect(!BackgroundWorkPresentation.stopPending(request, threadId: id, tasks: [task(.command, "other")], now: now))
        #expect(!BackgroundWorkPresentation.stopPending(request, threadId: id, tasks: [listed], now: now.addingTimeInterval(10)))
        #expect(!BackgroundWorkPresentation.stopPending(nil, threadId: id, tasks: [listed], now: now))
    }

    /// `compactBackgroundWorkLabels` (threadExecution.ts:842-872 at 6316).
    @Test func pullRequestWatchesReadAsOneLabel() {
        func item(_ id: String, _ kind: BackgroundTaskKind = .monitor) -> BackgroundWorkPresentation.Item {
            .init(taskId: id, kind: kind, label: id)
        }
        let one = [item("pull-request-watch:a/b#12"), item("npm run dev", .command)]
        #expect(BackgroundWorkPresentation.compacted(one).map(\.label) == ["pull-request-watch:a/b#12", "npm run dev"])
        let three = [item("pull-request-watch:a/b#12"), item("npm run dev", .command), item("pull-request-watch:a/b#13"), item("pull-request-watch:a/b#14")]
        #expect(BackgroundWorkPresentation.compacted(three).map(\.label) == ["Watching pull requests #12, #13 and #14", "npm run dev"])
        let repeated = [item("pull-request-watch:a/b#12"), item("pull-request-watch:c/d#12")]
        #expect(BackgroundWorkPresentation.compacted(repeated).map(\.label) == ["Watching pull requests a/b#12 and c/d#12"])
    }

    /// `splitPendingBackgroundWork` (threadExecution.ts:951-985 at 6316, #55660).
    @Test func workWaitingOnTheUserGetsItsOwnLine() throws {
        let json = #"[{"taskId":"t1","kind":"command","description":"npm run dev"},{"taskId":"t2","kind":"background_task","description":"Unlock your phone","needsUserAction":true,"needsUserActionAt":"2026-12-01T00:00:00Z"}]"#
        let tasks = try JSONDecoder().decode([PendingBackgroundTask].self, from: Data(json.utf8))
        #expect(tasks.map(\.needsUserAction) == [false, true])
        #expect(BackgroundWorkPresentation.present(tasks)?.items.map(\.taskId) == ["t2", "t1"])
        let split = BackgroundWorkPresentation.split(tasks)
        #expect(split.userAction?.title == "Waiting on you")
        #expect(split.userAction?.items.map(\.label) == ["Unlock your phone"])
        #expect(split.background?.title == "Running · npm run dev")
        #expect(BackgroundWorkPresentation.split([tasks[0]]).userAction == nil)
    }
}
