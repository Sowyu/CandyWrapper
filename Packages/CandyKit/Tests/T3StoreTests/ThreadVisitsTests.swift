import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// ChatView's visit effect (ChatView.tsx:2938-3000) as `ThreadVisitTracker` ports it.
@Suite struct ThreadVisitsTests {
    let now: Int64 = T3Timestamp("2026-06-20T00:00:30.000Z").epochMs!

    @Test func serversWithoutVisitTrackingKeepALocalWatermark() {
        var shell = thread()
        shell.lastVisitedAt = .absent
        var tracker = ThreadVisitTracker()
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now) == .local(shell.updatedAt))
        #expect(tracker.decide(shell, routeKey: "e:t", local: shell.updatedAt, nowMs: now) == .none)
    }

    @Test func anUnseenCompletionPublishesAtOnceAndDedupes() {
        let shell = thread {
            $0.lastVisitedAt = .value("2026-06-19T23:00:00.000Z")
            $0.latestRunId = "run-1"
            $0.status = .completed
            $0.latestRunCompletedAt = .value("2026-06-20T00:00:00.000Z")
        }
        var tracker = ThreadVisitTracker()
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now) == .dispatch(shell.updatedAt, delayMs: 0))
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now)
        // The echo has not landed yet: the same watermark is not sent twice.
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 50) == .none)
        tracker.reset()
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 50) == .dispatch(shell.updatedAt, delayMs: 0))
    }

    /// #29814 (threadVisits.ts:174-179 at 4928): a thread opened already seen, then marked unread, stays unread.
    @Test func markUnreadSticksOnAThreadOpenedAlreadySeen() {
        let seen = thread {
            $0.lastVisitedAt = .value("2026-06-20T01:00:00.000Z")
            $0.status = .completed
        }
        var tracker = ThreadVisitTracker()
        #expect(tracker.decide(seen, routeKey: "e:t", local: nil, nowMs: now) == .none)
        var unread = seen
        unread.lastVisitedAt = .value("2026-06-19T23:00:00.000Z")
        #expect(tracker.decide(unread, routeKey: "e:t", local: nil, nowMs: now + 50) == .none)
    }

    @Test func switchingRoutesAndRapidReopensStartWithoutThePreviousThrottle() {
        let shell = thread {
            $0.lastVisitedAt = .value("2026-06-19T23:00:00.000Z")
            $0.status = .running
            $0.latestRunCompletedAt = .null
        }
        var tracker = ThreadVisitTracker()
        tracker.didDispatch(shell, routeKey: "a:t", nowMs: now)
        #expect(tracker.decide(shell, routeKey: "b:t", local: nil, nowMs: now + 50) == .dispatch(shell.updatedAt, delayMs: 0))
        tracker.reset()
        #expect(tracker.decide(shell, routeKey: "a:t", local: nil, nowMs: now + 100) == .dispatch(shell.updatedAt, delayMs: 0))
        tracker.didDispatch(shell, routeKey: "a:t", nowMs: now + 100)
        var newer = shell
        newer.updatedAt = "2026-06-20T00:00:31.000Z"
        #expect(tracker.decide(newer, routeKey: "a:t", local: nil, nowMs: now + 200) == .dispatch(newer.updatedAt, delayMs: 59_900))
    }

    @Test func midTurnActivityRidesATrailingThrottle() {
        var shell = thread {
            $0.lastVisitedAt = .value("2026-06-19T23:00:00.000Z")
            $0.latestRunId = "run-1"
            $0.status = .running
            $0.latestRunCompletedAt = .null
        }
        var tracker = ThreadVisitTracker()
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now) == .dispatch(shell.updatedAt, delayMs: 0))
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now)
        shell.updatedAt = "2026-06-20T00:00:31.000Z"
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 4_000) == .dispatch(shell.updatedAt, delayMs: 56_000))
        // A visit at or after the last activity sends nothing.
        shell.lastVisitedAt = .value(shell.updatedAt)
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 4_000) == .none)
    }

    private func streaming() -> ThreadShell {
        thread {
            $0.lastVisitedAt = .value("2026-06-19T23:00:00.000Z")
            $0.latestRunId = "run-1"
            $0.status = .running
            $0.latestRunCompletedAt = .null
        }
    }

    /// 63e3dfc951 #48483: watching a streaming thread for 59 s sends one visit, where the 10 s throttle sent six.
    @Test func aWatchedStreamingThreadSendsOneVisitAMinute() {
        var shell = streaming()
        var tracker = ThreadVisitTracker()
        var sent = 0
        var due: Int64?
        for second in Int64(0)..<59 {
            let at = now + second * 1_000
            shell.updatedAt = T3Timestamp(Date(timeIntervalSince1970: Double(at) / 1_000))
            if let d = due, d <= at { sent += 1; tracker.didDispatch(shell, routeKey: "e:t", nowMs: at); due = nil }
            if case .dispatch(_, let delay) = tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: at) {
                if delay == 0 { sent += 1; tracker.didDispatch(shell, routeKey: "e:t", nowMs: at) } else { due = at + delay }
            }
        }
        #expect(sent == 1)
    }

    @Test func aCompletionStillSendsAtOnce() {
        var shell = streaming()
        var tracker = ThreadVisitTracker()
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now)
        shell.updatedAt = "2026-06-20T00:00:31.000Z"
        shell.status = .completed
        shell.latestRunCompletedAt = .value("2026-06-20T00:00:31.000Z")
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 1_000) == .dispatch(shell.updatedAt, delayMs: 0))
    }

    /// threadVisits.ts:198-201, 284-296: a wake later than `updatedAt` is the watermark and sends at once, and a sent
    /// wake keeps later streaming on the throttle.
    @Test func anUnseenWakeSendsAtOnceAsTheWatermark() {
        var shell = streaming()
        var tracker = ThreadVisitTracker()
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now)
        let wake = T3Timestamp("2026-06-20T00:00:40.000Z")
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 1_000, wokeAt: wake) == .dispatch(wake, delayMs: 0))
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now + 1_000, watermark: wake)
        shell.updatedAt = "2026-06-20T00:00:41.000Z"
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 2_000, wokeAt: wake) == .dispatch(shell.updatedAt, delayMs: 59_000))
    }

    /// threadVisits.ts:233-241: a failed visit retries on the 10 s throttle at the next change, not on a timer of its own.
    @Test func aFailedVisitRetriesAfterTenSeconds() {
        let shell = streaming()
        var tracker = ThreadVisitTracker()
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now)
        tracker.didFail(routeKey: "e:t")
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 4_000) == .dispatch(shell.updatedAt, delayMs: 6_000))
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 12_000) == .dispatch(shell.updatedAt, delayMs: 0))
        tracker.didDispatch(shell, routeKey: "e:t", nowMs: now + 12_000)
        #expect(tracker.decide(shell, routeKey: "e:t", local: nil, nowMs: now + 13_000) == .none)
    }
}
