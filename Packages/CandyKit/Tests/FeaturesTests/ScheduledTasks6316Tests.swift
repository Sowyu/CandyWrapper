import AppKit
import DesignSystem
import Testing
import T3Protocol
@testable import Features

/// Scheduled tasks at Nightly 6316: the gate script (#50365), the empty page's examples (#53221) and a run that
/// reads running until its turn ends (#56811).
@MainActor
struct ScheduledTasks6316Tests {
    private static func task(_ extra: [String: JSONValue] = [:]) -> ScheduledTask {
        var o: [String: JSONValue] = ["id": .string("t1"), "title": .string("Nightly"), "prompt": .string("Check"), "enabled": .bool(true),
                                      "schedule": .object(["type": .string("interval"), "everyMs": .number(900_000)]), "projectId": .string("p1"),
                                      "lastRunStatus": .string("succeeded"), "runCount": .number(1)]
        o.merge(extra) { $1 }
        return ScheduledTask(json: .object(o))!
    }

    @Test func gateScriptRoundTrips() throws {
        var d = ScheduledTaskLogic.draft(Self.task(["gateScript": .string("test -f go")]))
        #expect(d.gateScript == "test -f go")
        func send(_ d: ScheduledTaskDraft, gate: Bool) throws -> JSONValue {
            try ScheduledTaskLogic.upsertInput(d, projectId: "p1", projectExists: true, selection: ("c", "m"), storedSecret: false, gateScripts: gate).get()
        }
        // A server without the capability gets no key, so the stored script stays (ScheduledTaskService.ts:2165).
        #expect(try send(d, gate: false)["gateScript"] == nil)
        #expect(try send(d, gate: true)["gateScript"] == .string("test -f go"))
        d.gateScript = "   "
        #expect(try send(d, gate: true)["gateScript"] == .null)
    }

    /// `reportedScheduledRunStatus` (scheduledTask.ts:303-312).
    @Test func runReadsRunningUntilItsTurnEnds() {
        #expect(Self.task().reportedRunStatus == "succeeded")
        #expect(Self.task(["lastRunInProgress": .bool(true)]).reportedRunStatus == "running")
        #expect(Self.task(["lastRunQueued": .bool(true), "lastRunInProgress": .bool(true)]).reportedRunStatus == "queued")
        #expect(Self.task(["lastRunStatus": .string("failed"), "lastRunInProgress": .bool(true)]).reportedRunStatus == "failed")
    }

    @Test func templatesFillTheDraft() {
        let t = ScheduledTaskTemplate.all
        #expect(t.map(\.title) == ["Nightly dependency check", "Triage new issues", "Watch flaky tests"])
        var d = ScheduledTaskDraft()
        t[0].apply(&d)
        #expect(d.title == "Nightly dependency check" && d.prompt == "Update outdated dependencies and open a PR if tests pass.")
        #expect(d.timeOfDay == "02:00" && d.weekdays == Set(0...6) && d.scheduleMode == .fixed)
        d = ScheduledTaskDraft()
        t[1].apply(&d)
        #expect(d.timeOfDay == "09:30" && d.weekdays == [1, 2, 3, 4, 5])
        d = ScheduledTaskDraft()
        t[2].apply(&d)
        #expect(d.scheduleMode == .interval && d.intervalMinutes == "360")
    }

    /// Tiles with a badge and a button grow by the badge line and the foot button, and stack top down.
    @Test func tileWithBadgeAndButtonLaysOutTopDown() {
        var used = false
        let tiles = PageEmptyTilesView(title: "Start from an example", tiles: [
            .init(icon: .package, title: "A", detail: "One line.", badge: "Daily at 02:00", action: ("Use template", { used = true })),
            .init(icon: .inbox, title: "B", detail: "One line."),
        ])
        let h = tiles.height(forWidth: 600)
        tiles.frame = NSRect(x: 0, y: 0, width: 600, height: h)
        tiles.layoutSubtreeIfNeeded()
        let first = tiles.tiles[0]
        #expect(first.frame.minY == 36)
        #expect(first.frame.height == tiles.tiles[1].frame.height)
        let button = first.button!
        // `border p-3`: 13pt inside the tile's edge in the default themes.
        #expect(button.frame.maxY == first.bounds.height - 13)
        button.action?()
        #expect(used)
    }
}
