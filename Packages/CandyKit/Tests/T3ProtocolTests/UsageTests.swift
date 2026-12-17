import Foundation
import Testing
@testable import T3Protocol

/// Ports of usageMerge.test.ts, usageFormat.test.ts and usageLimits.test.ts cases.
struct UsageTests {
    static func json(_ text: String) -> JSONValue { try! JSONValue(parsing: Data(text.utf8)) }

    static func bucket(_ day: String, _ provider: UsageProviderKind, _ model: String, input: Double = 100, cached: Double = 0, output: Double = 50,
                       cost: Double = 1, source: String = "modelPriced", records: Double = 2, unpriced: Double = 0, path: String? = nil,
                       hour: String? = nil) -> UsageBucket {
        UsageBucket(day: day, hourStart: hour, provider: provider, model: model, sourcePath: path,
                    totals: UsageTokenTotals(uncached: input, cached: cached, cacheCreation: 0, output: output, reasoning: 10),
                    costUsd: cost, cacheSavingsUsd: 0.5, costSource: source, records: records, unpricedRecords: unpriced)
    }

    static func summary(readAt: String, home: String = "/Users/a/.claude", host: String = "mac", buckets: [UsageBucket], sessions: Double = 3,
                        status: String = "ok", provider: UsageProviderKind = .claude, version: Int = 6) -> UsageSummary {
        UsageSummary(contractVersion: version, readAt: readAt, buckets: buckets,
                     sources: [UsageSource(fingerprint: UsageSourceFingerprint(hostId: host, provider: provider, resolvedHomePath: home, volumeId: "1:2"),
                                           status: status, distinctSessions: sessions)])
    }

    @Test func decodesSummaryAndSkipsUnknownProviders() {
        let s = UsageSummary(json: Self.json(#"""
        {"contractVersion": 6, "readAt": "2026-10-10T10:00:00.000Z", "timeZone": "Europe/Berlin", "sinceDay": "2026-10-01", "untilDay": "2026-10-10",
         "buckets": [{"day": "2026-10-10", "provider": "claude", "model": "claude-haiku-5-5", "costUsd": 0.25, "cacheSavingsUsd": 0.1,
                      "totals": {"uncachedInputTokens": 10, "cachedInputTokens": 20, "cacheCreationTokens": 0, "outputTokens": 5, "reasoningTokens": 2},
                      "costSource": "modelPriced", "records": 1, "unpricedRecords": 0, "sessions": 1},
                     {"day": "2026-10-10", "provider": "future", "model": "x", "costUsd": 1, "cacheSavingsUsd": 0,
                      "totals": {"uncachedInputTokens": 1, "cachedInputTokens": 0, "cacheCreationTokens": 0, "outputTokens": 1, "reasoningTokens": 0},
                      "costSource": "unpriced", "records": 1, "unpricedRecords": 1, "sessions": 1}],
         "sources": [{"fingerprint": {"hostId": "h", "provider": "claude", "resolvedHomePath": "/h", "volumeId": ""}, "status": "ok", "scannedFiles": 1,
                      "skippedFiles": 0, "malformedRecords": 0, "distinctSessions": 1, "message": null, "refreshing": true}],
         "pricing": {"status": "fresh", "source": "litellm", "fetchedAt": null, "knownModels": 1}, "scanDurationMs": 3}
        """#))
        #expect(s?.buckets.count == 1)
        #expect(s?.buckets[0].tokens == 35)
        #expect(s?.hasRefreshingSource == true)
    }

    @Test func mergeSumsTokensCostsAndShares() {
        let s = Self.summary(readAt: "2026-10-10T10:00:00Z", buckets: [
            Self.bucket("2026-10-09", .claude, "opus", cost: 3), Self.bucket("2026-10-10", .claude, "opus", cost: 1),
            Self.bucket("2026-10-10", .claude, "haiku", cost: 0, records: 2, unpriced: 2),
        ])
        let m = UsageMerge.merge([EnvironmentUsage(environmentId: "a", label: "A", summary: s)])
        #expect(m.costUsd == 4)
        // Reasoning sits inside output and is not added again.
        #expect(m.totalTokens == 3 * 150)
        #expect(m.reasoningTokens == 30)
        #expect(m.sessions == 3)
        #expect(m.models.map(\.model) == ["opus", "haiku"])
        #expect(m.models[1].isCostUnknown)
        #expect(m.daily.map(\.day) == ["2026-10-09", "2026-10-10"])
        #expect(m.daily[1].byProvider[.claude]?.costUsd == 1)
        #expect(m.unpricedShare == 2.0 / 6)
        #expect(m.providers.first?.costShare == 1)
        #expect(m.categoryCost.unsplit == 4)
        #expect(m.speedCost.standard == 4)
    }

    @Test func sharedTranscriptDirectoryCountsOnce() {
        let older = Self.summary(readAt: "2026-10-10T09:00:00Z", buckets: [Self.bucket("2026-10-10", .claude, "opus", cost: 2)])
        let newer = Self.summary(readAt: "2026-10-10T10:00:00Z", buckets: [Self.bucket("2026-10-10", .claude, "opus", cost: 2)])
        let m = UsageMerge.merge([EnvironmentUsage(environmentId: "a", label: "A", summary: older), EnvironmentUsage(environmentId: "b", label: "B", summary: newer)])
        #expect(m.costUsd == 2)
        #expect(m.contributingEnvironments == ["b"])
        #expect(m.duplicateSources == ["A: /Users/a/.claude"])
    }

    @Test func newerPartialScanAddsOnlyMissingCells() {
        let complete = Self.summary(readAt: "2026-10-10T09:00:00Z", buckets: [Self.bucket("2026-10-09", .claude, "opus", cost: 2)])
        let partial = Self.summary(readAt: "2026-10-10T10:00:00Z", buckets: [Self.bucket("2026-10-09", .claude, "opus", cost: 2),
                                                                              Self.bucket("2026-10-10", .claude, "opus", cost: 5)], status: "partial")
        let m = UsageMerge.merge([EnvironmentUsage(environmentId: "a", label: "A", summary: complete), EnvironmentUsage(environmentId: "b", label: "B", summary: partial)])
        #expect(m.costUsd == 7)
    }

    @Test func incompatibleContractIsExcluded() {
        let old = Self.summary(readAt: "2026-10-10T09:00:00Z", buckets: [Self.bucket("2026-10-10", .claude, "opus")], version: 3)
        let m = UsageMerge.merge([EnvironmentUsage(environmentId: "a", label: "A", summary: old)])
        #expect(m.costUsd == 0)
        #expect(m.contractMismatches.first?.direction == "serverBehind")
        #expect(UsageFormat.contractMismatch("A", direction: "serverBehind") == "A runs an older server version and is excluded from totals.")
    }

    @Test func hiddenProvidersLeaveBeforeTheMerge() {
        let s = Self.summary(readAt: "2026-10-10T09:00:00Z", buckets: [Self.bucket("2026-10-10", .claude, "opus")])
        let m = UsageMerge.merge([EnvironmentUsage(environmentId: "a", label: "A", summary: UsageMerge.withoutProviders(s, [.claude]))])
        #expect(m.totalTokens == 0 && m.sessions == 0)
        #expect(UsageMerge.providersWithUsage([]) == [])
    }

    @Test func hourlyBucketsGroupByHourStart() {
        let s = Self.summary(readAt: "2026-10-10T09:00:00Z", buckets: [
            Self.bucket("2026-10-10", .codex, "gpt", cost: 1, hour: "2026-10-10T08:00:00.000Z"),
            Self.bucket("2026-10-10", .claude, "opus", cost: 2, hour: "2026-10-10T08:00:00.000Z"),
        ])
        let m = UsageMerge.merge([EnvironmentUsage(environmentId: "a", label: "A", summary: s)])
        #expect(m.hourly.count == 1)
        // Only the claude source is scanned, so the codex cell has no owner.
        #expect(m.hourly[0].costUsd == 2)
    }

    @Test func formats() {
        #expect(UsageFormat.usd(1234.5) == "$1,234.50")
        #expect(UsageFormat.tokens(19_912_000_000) == "19.9B")
        #expect(UsageFormat.tokens(76_700_000) == "76.7M")
        #expect(UsageFormat.tokens(804_000) == "804K")
        #expect(UsageFormat.tokens(1_500_000) == "1.50M")
        #expect(UsageFormat.tokens(2_000_000) == "2M")
        #expect(UsageFormat.tokens(999) == "999")
        #expect(UsageFormat.percent(0.1234) == "12.3%")
        #expect(UsageFormat.percent(0.00001) == "<0.1%")
        #expect(UsageFormat.dayShort("2026-08-07") == "Aug 7")
        #expect(UsageFormat.count(1234.5) == "1,235")
    }

    @Test func periodBucketing() {
        #expect(UsageFormat.enumerateDays("2026-02-27", "2026-03-02") == ["2026-02-27", "2026-02-28", "2026-03-01", "2026-03-02"])
        #expect(UsageFormat.enumerateDays("2026-03-02", "2026-03-01") == [])
        let hours = UsageFormat.enumerateHourStarts("2026-10-10T00:30:00.000Z", "2026-10-10T03:00:00.000Z")
        #expect(hours == ["2026-10-10T00:30:00.000Z", "2026-10-10T01:30:00.000Z", "2026-10-10T02:30:00.000Z"])
        let utc = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_791_000_000 + 37)
        let w = UsageFormat.makeWindow(days: 30, now: now, timeZone: utc)
        #expect(UsageFormat.enumerateDays(w.sinceDay, w.untilDay).count == 30)
        let h = UsageFormat.makeWindow(days: 1, now: now, resolution: "hour", timeZone: utc)
        #expect(h.untilTime.flatMap(T3Timestamp.parseEpochMs).map { $0 % 60_000 } == 0)
        #expect(UsageFormat.enumerateHourStarts(h.sinceTime!, h.untilTime!).count == 24)
        // DST: Berlin's fall-back hour is named twice.
        #expect(UsageFormat.hourShort("2026-10-25T00:00:00.000Z", timeZone: "Europe/Berlin").contains("GMT") ||
                UsageFormat.hourShort("2026-10-25T00:00:00.000Z", timeZone: "Europe/Berlin").contains("CEST"))
        #expect(UsageFormat.hourShort("2026-10-10T12:00:00.000Z", timeZone: "UTC") == "12 PM")
        #expect(UsageFormat.relativeHourShort("2026-10-10T12:00:00.000Z", relativeTo: "2026-10-10T20:00:00.000Z", timeZone: "UTC") == "12 PM today")
        #expect(UsageFormat.relativeHourShort("2026-10-09T12:00:00.000Z", relativeTo: "2026-10-10T20:00:00.000Z", timeZone: "UTC") == "12 PM yesterday")
        // 24-hour time names the hour (usageFormat.ts:117-128).
        #expect(UsageFormat.hourShort("2026-10-10T14:00:00.000Z", timeZone: "UTC", hour12: false) == "14:00")
        #expect(UsageFormat.dateTimeShort("2026-08-11T14:00:00.000Z", timeZone: "UTC", hour12: false) == "Aug 11, 14:00")
        #expect(UsageFormat.relativeHourShort("2026-10-10T09:00:00.000Z", relativeTo: "2026-10-10T20:00:00.000Z", timeZone: "UTC", hour12: false) == "09:00 today")
    }

    // MARK: Limits

    static func provider(_ id: String, driver: String = "codex", email: String?, windows: [UsageLimitWindow], checkedAt: String = "2026-10-10T10:00:00.000Z",
                         credits: UsageResetCredits? = nil) -> ServerProvider {
        var p = ServerProvider(instanceId: ProviderInstanceId(rawValue: id), driver: driver, displayName: id == driver ? nil : id)
        p.auth = .object(["status": .string("authenticated")].merging(email.map { ["email": .string($0)] } ?? [:]) { a, _ in a })
        p.usageLimits = ProviderUsageLimits(checkedAt: checkedAt, windows: windows, resetCredits: credits)
        return p
    }

    static let now = T3Timestamp.parseEpochMs("2026-10-10T12:00:00.000Z")!

    /// #34421: a Cursor Overall that only repeats Cursor Models shows one untitled card.
    @Test func cursorDuplicateOverall() {
        func pool(_ auto: Double) -> UsageLimitPool {
            let p = Self.provider("cursor", driver: "cursor", email: "a@x.com", windows: [
                UsageLimitWindow(id: "totalPercentUsed", kind: "monthly", label: "Overall", usedPercent: 30, resetsAt: "2026-11-01T00:00:00.000Z"),
                UsageLimitWindow(id: "autoPercentUsed", kind: "monthly", label: "Auto", usedPercent: auto, resetsAt: "2026-11-01T00:00:00.000Z")])
            let accounts = UsageLimitsLogic.accounts([UsageLimitsEnvironment(environmentId: "e", label: "E", providers: [p], sources: [])])
            return UsageLimitsLogic.pools(accounts, nowMs: Self.now)[0]
        }
        let same = pool(30)
        #expect(UsageLimitsLogic.displayWindows(same).map(\.id) == ["autoPercentUsed"])
        #expect(UsageLimitsLogic.cursorWindowDetails("autoPercentUsed", pool: same).map { $0.label == nil && $0.description == nil } == true)
        let different = pool(10)
        #expect(UsageLimitsLogic.displayWindows(different).map(\.id) == ["totalPercentUsed", "autoPercentUsed"])
        #expect(UsageLimitsLogic.cursorWindowDetails("autoPercentUsed", pool: different)?.label == "Cursor Models")
    }

    @Test func windowMath() {
        // A five hour window resetting in 2h 30m: 50% elapsed.
        let w = UsageLimitWindow(id: "five_hour", kind: "session", label: "5h", usedPercent: 70, resetsAt: "2026-10-10T14:30:00.000Z", windowDurationMins: 300)
        #expect(UsageLimitsLogic.remainingPercent(w) == 30)
        #expect(UsageLimitsLogic.elapsedShare(w, nowMs: Self.now) == 0.5)
        #expect(UsageLimitsLogic.pace(w, nowMs: Self.now) == .ahead)
        #expect(UsageLimitsLogic.resetsIn(w, nowMs: Self.now) == "resets in 2h 30m")
        var on = w; on.usedPercent = 53
        #expect(UsageLimitsLogic.pace(on, nowMs: Self.now) == .on)
        var under = w; under.usedPercent = 10
        #expect(UsageLimitsLogic.pace(under, nowMs: Self.now) == .under)
        var past = w; past.resetsAt = "2026-10-10T11:00:00.000Z"
        #expect(UsageLimitsLogic.resetsIn(past, nowMs: Self.now) == "resets now")
        #expect(UsageLimitsLogic.duration(3 * 86_400_000 + 4 * 3_600_000) == "3d 4h")
        #expect(UsageLimitsLogic.duration(12 * 60_000) == "12m")
        #expect(UsageLimitsLogic.remainingPercent(UsageLimitWindow(id: "x", kind: "other", label: "x", usedPercent: 140)) == 0)
    }

    /// #34421 (4928 packages/shared/src/usageLimits.test.ts "preserves Cursor totals and scope").
    @Test(arguments: [
        ([[14, 14], [14, 14]] as [[Double?]], ["autoPercentUsed"], [86], nil as String?),
        ([[14, 14], [80, 70]], ["totalPercentUsed", "autoPercentUsed"], [53, 58], "Cursor Models"),
        ([[nil, 14]], ["autoPercentUsed"], [86], "Cursor Models"),
        ([[14, nil]], ["totalPercentUsed"], [86], nil),
    ])
    func cursorDuplicateTotals(_ reports: [[Double?]], _ ids: [String], _ remaining: [Int], _ label: String?) {
        let reset = "2026-10-14T00:00:00.000Z"
        let providers = reports.enumerated().map { i, r in
            Self.provider("cursor\(i)", driver: "cursor", email: "u\(i)@x.com", windows:
                (r[0].map { [UsageLimitWindow(id: "totalPercentUsed", kind: "weekly", label: "Weekly", usedPercent: $0, resetsAt: reset, windowDurationMins: 10080)] } ?? [])
                + (r[1].map { [UsageLimitWindow(id: "autoPercentUsed", kind: "weekly", label: "Weekly", usedPercent: $0, resetsAt: reset, windowDurationMins: 10080)] } ?? []))
        }
        let accounts = UsageLimitsLogic.accounts([UsageLimitsEnvironment(environmentId: "e1", label: "One", providers: providers, sources: [])])
        let pool = UsageLimitsLogic.pools(accounts, nowMs: Self.now)[0]
        let visible = UsageLimitsLogic.displayWindows(pool)
        #expect(visible.map(\.id) == ids)
        #expect(visible.map(\.remainingPercent) == remaining)
        #expect(UsageLimitsLogic.cursorWindowDetails(ids.last!, pool: pool)?.label == label)
    }

    @Test func poolsMergeAccountsAndOrderBySessionReset() {
        let a = Self.provider("codex", email: "A@x.com", windows: [
            UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 40, resetsAt: "2026-10-10T15:00:00.000Z", windowDurationMins: 300),
            UsageLimitWindow(id: "secondary", kind: "weekly", label: "Weekly", usedPercent: 20, resetsAt: "2026-10-14T00:00:00.000Z", windowDurationMins: 10080)])
        let b = Self.provider("work", email: "b@y.com", windows: [
            UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 80, resetsAt: "2026-10-10T13:00:00.000Z", windowDurationMins: 300)])
        // The same account on a second environment counts once; the fresher read (the first) keeps its windows.
        let aAgain = Self.provider("codex", email: "a@x.com", windows: [
            UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 50, resetsAt: "2026-10-10T15:00:00.000Z", windowDurationMins: 300)],
            checkedAt: "2026-10-10T09:00:00.000Z")
        let envs = [UsageLimitsEnvironment(environmentId: "e1", label: "One", providers: [a, b], sources: []),
                    UsageLimitsEnvironment(environmentId: "e2", label: "Two", providers: [aAgain], sources: [])]
        let accounts = UsageLimitsLogic.accounts(envs)
        #expect(accounts.count == 2)
        #expect(accounts.first { $0.email?.lowercased() == "a@x.com" }?.environments.count == 2)
        let pools = UsageLimitsLogic.pools(accounts, nowMs: Self.now)
        #expect(pools.count == 1)
        let session = pools[0].windows[0]
        #expect(session.kind == "session")
        // b resets first, so it takes the first column.
        #expect(session.columns.map { $0.account.email } == ["b@y.com", "A@x.com"])
        #expect(session.usedPercent == 60 && session.remainingPercent == 40)
        #expect(session.resets.first?.restoresPercent == 40)
        #expect(pools[0].windows.count == 2)
        #expect(pools[0].windows.last?.columns.first?.window == nil)
    }

    /// `poolMember` (usageLimits.test.ts, T3 5b72385065): an account out of weekly quota shows its session spent and
    /// refills only as both resets allow.
    @Test func weeklyExhaustedSessionsRefillAsTheResetsAllow() {
        func pooled(sessionUsed: Double, sessionReset: String, weeklyReset: String) -> (UsageLimitWindow, Double, Int?) {
            let p = Self.provider("codex", email: "a@x.com", windows: [
                UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: sessionUsed, resetsAt: sessionReset, windowDurationMins: 300),
                UsageLimitWindow(id: "secondary", kind: "weekly", label: "Weekly", usedPercent: 100, resetsAt: weeklyReset, windowDurationMins: 10080)])
            let accounts = UsageLimitsLogic.accounts([UsageLimitsEnvironment(environmentId: "e1", label: "One", providers: [p], sources: [])])
            let session = UsageLimitsLogic.pools(accounts, nowMs: Self.now)[0].windows[0]
            return (session.columns[0].window!, session.columns[0].refillPercent, session.resets.first?.restoresPercent)
        }
        // The session resets first but stays blocked until the week does, then comes back whole.
        let early = pooled(sessionUsed: 40, sessionReset: "2026-10-10T13:00:00.000Z", weeklyReset: "2026-10-11T00:00:00.000Z")
        #expect(early.0.usedPercent == 100 && early.0.resetsAt == "2026-10-11T00:00:00.000Z" && early.0.windowDurationMins == nil)
        #expect(early.1 == 100 && early.2 == 100)
        // The week resets first: a spent session waits for its own reset.
        let spent = pooled(sessionUsed: 100, sessionReset: "2026-10-12T00:00:00.000Z", weeklyReset: "2026-10-11T00:00:00.000Z")
        #expect(spent.0.resetsAt == "2026-10-12T00:00:00.000Z" && spent.1 == 100)
        // A partly spent session only gets its unused part back when the week resets.
        let partial = pooled(sessionUsed: 30, sessionReset: "2026-10-12T00:00:00.000Z", weeklyReset: "2026-10-11T00:00:00.000Z")
        #expect(partial.0.resetsAt == "2026-10-11T00:00:00.000Z" && partial.1 == 70)
        // A stale reset gives no estimate.
        let stale = pooled(sessionUsed: 30, sessionReset: "2026-10-10T11:00:00.000Z", weeklyReset: "2026-10-11T00:00:00.000Z")
        #expect(stale.0.usedPercent == 100 && stale.0.resetsAt == nil && stale.1 == 0 && stale.2 == nil)
    }

    /// `collectProviderUsageLimits` (usageLimits.test.ts, T3 780b62dd26): one account on two instances shows once, with
    /// the fresher usable reading and the freshest reset credits.
    @Test func reportShowsAnAccountOnTwoInstancesOnce() {
        let older = Self.provider("codex", email: "a@x.com", windows: [UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 10)],
                                  checkedAt: "2026-10-10T09:00:00.000Z", credits: UsageResetCredits(availableCount: 2))
        let newer = Self.provider("work", email: "a@x.com", windows: [UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 60)],
                                  checkedAt: "2026-10-10T11:00:00.000Z")
        let report = UsageLimitsLogic.report(instanceId: "codex", providers: [older, newer], sources: [], nowMs: Self.now)
        #expect(report?.accounts.count == 1)
        #expect(report?.accounts[0].instanceId == "work" && report?.accounts[0].limits.windows[0].usedPercent == 60)
        #expect(report?.accounts[0].limits.resetCredits?.availableCount == 2)
        #expect(report?.accounts[0].resetCreditTarget == .instance("codex"))
    }

    @Test func noticesAndReport() {
        var failing = Self.provider("claudeAgent", driver: "claudeAgent", email: nil, windows: [])
        failing.usageLimits?.unavailableReason = "probeFailed"
        let hub = UsageLimitSourceSnapshot(id: "cliproxy-hub", label: "Hub", accounts: [], error: "Unauthorized")
        let envs = [UsageLimitsEnvironment(environmentId: "e1", label: "One", providers: [failing], sources: [hub])]
        #expect(UsageLimitsLogic.notices(envs) == ["claudeAgent: Could not read limits.", "Hub: Unauthorized"])
        let codex = Self.provider("codex", email: "a@x.com", windows: [UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 10)],
                                  credits: UsageResetCredits(availableCount: 2))
        let report = UsageLimitsLogic.report(instanceId: "codex", providers: [codex], sources: [], nowMs: Self.now)
        #expect(report?.accounts.count == 1)
        #expect(report?.accounts[0].resetCreditTarget == .instance("codex"))
        #expect(report?.createdAt == "2026-10-10T12:00:00.000Z")
        #expect(UsageLimitsLogic.report(instanceId: "nope", providers: [codex], sources: [], nowMs: Self.now) == nil)
        #expect(UsageLimitsLogic.isUsageLimitsCommand("  /Usage-Limits "))
        #expect(!UsageLimitsLogic.isUsageLimitsCommand("/usage-limits now"))
        #expect(UsageLimitsLogic.resetCreditsSummary(UsageResetCredits(availableCount: 2, nextExpiresAt: "2026-10-12T13:00:00.000Z"), nowMs: Self.now)
                == "2 reset credits banked · next expires in 2d 1h")
        #expect(UsageLimitsLogic.accountInitials("someone@example.com") == "SE")
    }

    @Test func decodesProviderUsageLimitsAndSourceEvents() throws {
        let event = try Self.json(#"""
        {"version": 1, "type": "usageLimitSourcesUpdated", "payload": {"sources": [{"id": "cliproxy-h", "kind": "cliproxy", "label": "H",
          "checkedAt": "2026-10-10T10:00:00.000Z", "accounts": [{"id": "a.json", "driver": "codex",
          "usageLimits": {"checkedAt": "2026-10-10T10:00:00.000Z", "windows": [{"id": "primary", "kind": "session", "label": "5h", "usedPercent": 12}]}}]}]}}
        """#).decode(as: ServerConfigEvent.self)
        guard case .usageLimitSourcesUpdated(let sources) = event else { Issue.record("wrong event"); return }
        #expect(sources[0].accounts[0].usageLimits.windows[0].usedPercent == 12)
    }
}

/// scheduledTasksSettings.logic.ts, the labels and webhook helpers.
struct ScheduledTaskLogicTests {
    @Test func schedulePayloads() {
        var d = ScheduledTaskDraft()
        #expect(ScheduledTaskLogic.schedulePayload(d) == .object(["type": .string("fixed_time"), "timeOfDay": .string("09:00"),
                                                                "weekdays": .array([1, 2, 3, 4, 5].map { .number($0) })]))
        d.weekdays = Set(0...6)
        #expect(ScheduledTaskLogic.schedulePayload(d)?["weekdays"] == nil)
        d.scheduleMode = .interval
        d.intervalMinutes = "1.5"
        #expect(ScheduledTaskLogic.schedulePayload(d)?["everyMs"] == .number(90_000))
        d.scheduleMode = .webhook
        d.maxDeliveryAgeMinutes = "0"
        #expect(ScheduledTaskLogic.schedulePayload(d) == nil)
        d.maxDeliveryAgeMinutes = ""
        d.signatureEnabled = true
        d.signatureSecret = " s3cret "
        let w = ScheduledTaskLogic.schedulePayload(d)
        #expect(w?["maxDeliveryAgeMinutes"] == .null)
        #expect(w?["signature"]?["secret"] == .string("s3cret"))
        #expect(w?["signature"]?["header"] == .string("x-hub-signature-256"))
        #expect(ScheduledTaskLogic.parseMaxDeliveryAge("1440") == .some(1440))
        #expect(ScheduledTaskLogic.parseMaxDeliveryAge("1441") == nil)
        #expect(ScheduledTaskLogic.parseMaxDeliveryAge("2.5") == nil)
    }

    /// 3473 webhook filters and dedupe (scheduledTasksSettings.logic.ts:102-198, scheduledTaskWebhook.ts:75-131).
    @Test func webhookFiltersAndDedupe() {
        let t = ScheduledTask(json: UsageTests.json(#"""
        {"id": "t1", "title": "Hook", "prompt": "P", "enabled": true, "projectId": "p", "threadId": null,
         "schedule": {"type": "webhook", "signature": null, "maxDeliveryAgeMinutes": null,
                      "dedupe": {"replayKey": "{{headers.delivery-id}}", "coalesceWindowSeconds": 300},
                      "filters": [{"path": "body.action", "op": "in", "value": ["opened", "reopened"]}, {"path": "headers.x-event", "op": "exists"}]},
         "workspaceStrategy": {"type": "root"}, "modelSelection": {"instanceId": "c", "model": "m"},
         "runtimeMode": "full-access", "interactionMode": "default", "createdBy": {}, "creationSource": "web",
         "createdAt": "2026-10-10T00:00:00.000Z", "updatedAt": "2026-10-10T00:00:00.000Z", "nextRunAt": null,
         "lastRunAt": null, "lastRunStatus": "never", "lastRunError": null, "runCount": 0}
        """#))!
        var d = ScheduledTaskLogic.draft(t)
        #expect(d.replayKey == "{{headers.delivery-id}}" && d.coalesceKey == "" && d.coalesceWindowSeconds == "300")
        #expect(d.filters.map(\.value) == ["opened, reopened", ""] && d.filters.map(\.op) == ["in", "exists"])
        // Untouched filters and dedupe stay out of the payload (#57717); an edited dedupe goes with empty fields left out.
        var w = ScheduledTaskLogic.schedulePayload(d)
        #expect(w?["filters"] == nil)
        #expect(w?["dedupe"] == nil)
        d.coalesceKey = "{{body.id}}"
        w = ScheduledTaskLogic.schedulePayload(d)
        #expect(w?["dedupe"] == .object(["replayKey": .string("{{headers.delivery-id}}"), "coalesceKey": .string("{{body.id}}"),
                                        "coalesceWindowSeconds": .number(300)]))
        d.coalesceKey = ""
        d.filters[0].value = "opened,  closed, "
        d.filters.append(ScheduledTaskLogic.emptyFilterDraft())
        d.filters[2].path = " query.source "
        d.filters[2].op = "startsWith"
        d.replayKey = ""; d.coalesceWindowSeconds = ""
        w = ScheduledTaskLogic.schedulePayload(d)
        #expect(w?["dedupe"] == .object([:]))
        #expect(w?["filters"] == .array([
            .object(["path": .string("body.action"), "op": .string("in"), "value": .array([.string("opened"), .string("closed")])]),
            .object(["path": .string("headers.x-event"), "op": .string("exists")]),
            .object(["path": .string("query.source"), "op": .string("startsWith"), "value": .string("")]),
        ]))
        // Clearing every row sends [] to clear the stored ones.
        var cleared = d
        cleared.filters = []
        #expect(ScheduledTaskLogic.schedulePayload(cleared)?["filters"] == .array([]))
        // Errors: the row's message, then each bad key and the window as their own toasts.
        d.title = "T"
        d.filters[2].path = "path.x"
        let upsert = { ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("c", "m"), storedSecret: false) }
        #expect(upsert() == .failure(.invalidFilter("Filter 3 needs a path under body, headers or query, and a value.")))
        d.filters[2].path = "query"
        d.replayKey = "delivery"
        d.coalesceKey = "{{body.id}}"
        d.coalesceWindowSeconds = "5"
        #expect(upsert() == .failure(.several([.invalidWebhook("Duplicate request key must contain a valid request placeholder."),
                                               .invalidWebhook("Coalesce window must be whole seconds from 10 to 3600.")])))
        #expect(ScheduledTaskLogic.isDedupeTemplate("{{ request }}") && ScheduledTaskLogic.isDedupeTemplate("gh-{{headers.x-id}}"))
        #expect(!ScheduledTaskLogic.isDedupeTemplate("{{body}} }}") && !ScheduledTaskLogic.isDedupeTemplate("{{ query..a }}"))
        #expect(ScheduledTaskLogic.parseFilterDrafts(Array(repeating: .init(id: "x", path: "body"), count: 17))
                == .failure(.init(message: "Use at most 16 filters.")))
    }

    @Test func taskRoundTripsThroughTheDraft() {
        let t = ScheduledTask(json: UsageTests.json(#"""
        {"id": "t1", "title": "Nightly", "prompt": "Check", "enabled": true, "schedule": {"type": "interval", "everyMs": 900000},
         "projectId": "p", "threadId": null, "workspaceStrategy": {"type": "worktree", "baseRef": "dev", "startFromOrigin": true},
         "modelSelection": {"instanceId": "claudeAgent", "model": "claude-haiku-5-5", "options": [{"id": "effort", "value": "low"}]},
         "runtimeMode": "approval-required", "interactionMode": "plan", "createdBy": {}, "creationSource": "web",
         "createdAt": "2026-10-10T00:00:00.000Z", "updatedAt": "2026-10-10T00:00:00.000Z", "nextRunAt": "2026-10-10T12:15:00.000Z",
         "lastRunAt": null, "lastRunStatus": "never", "lastRunError": null, "runCount": 0}
        """#))!
        let d = ScheduledTaskLogic.draft(t)
        #expect(d.scheduleMode == .interval && d.intervalMinutes == "15")
        #expect(d.baseRef == "dev" && d.startFromOrigin)
        #expect(d.modelKey == "claudeAgent:claude-haiku-5-5")
        let input = try? ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("claudeAgent", "claude-haiku-5-5"),
                                                        storedSecret: false).get()
        // The model's options survive an unchanged pick; modes are kept.
        #expect(input?["modelSelection"]?["options"] != nil)
        #expect(input?["requireExisting"] == .bool(true))
        #expect(input?["runtimeMode"] == .string("approval-required"))
        #expect(input?["schedule"]?["everyMs"] == .number(900_000))
    }

    @Test func validation() {
        var d = ScheduledTaskDraft()
        #expect(ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("c", "m"), storedSecret: false) == .failure(.incomplete))
        d.title = "T"; d.prompt = "P"
        d.scheduleMode = .interval
        d.intervalMinutes = "0.5"
        #expect(ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("c", "m"), storedSecret: false) == .failure(.invalidInterval))
        d.scheduleMode = .webhook
        d.signatureEnabled = true
        #expect(ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("c", "m"), storedSecret: false) == .failure(.signatureSecret))
        #expect((try? ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("c", "m"), storedSecret: true).get()) != nil)
        d.scheduleMode = .fixed
        d.workspaceMode = .existingWorktree
        #expect(ScheduledTaskLogic.upsertInput(d, projectId: "p", projectExists: true, selection: ("c", "m"), storedSecret: false) == .failure(.checkoutPath))
    }

    @Test func labels() {
        #expect(ScheduledTaskLogic.scheduleLabel(.interval(everyMs: 900_000)) == "Every 15 min")
        #expect(ScheduledTaskLogic.scheduleLabel(.interval(everyMs: 30_000)) == "Every 30 sec")
        #expect(ScheduledTaskLogic.scheduleLabel(.fixedTime(timeOfDay: "09:00", weekdays: [1, 2, 3, 4, 5])) == "Weekdays at 09:00")
        #expect(ScheduledTaskLogic.scheduleLabel(.fixedTime(timeOfDay: "07:30", weekdays: nil)) == "Daily at 07:30")
        #expect(ScheduledTaskLogic.scheduleLabel(.fixedTime(timeOfDay: "07:30", weekdays: [0, 6])) == "Sun, Sat at 07:30")
        // #44084: duplicates and bad days drop, days sort, and all seven read as Daily.
        #expect(ScheduledTaskLogic.scheduleLabel(.fixedTime(timeOfDay: "07:30", weekdays: [6, 0, 6, 9])) == "Sun, Sat at 07:30")
        #expect(ScheduledTaskLogic.scheduleLabel(.fixedTime(timeOfDay: "07:30", weekdays: [0, 1, 2, 3, 4, 5, 6])) == "Daily at 07:30")
        #expect(ScheduledTaskLogic.scheduleLabel(.fixedTime(timeOfDay: "07:30", weekdays: [5, 4, 3, 2, 1, 1])) == "Weekdays at 07:30")
        #expect(ScheduledTaskLogic.scheduleLabel(.webhook(signature: nil, maxDeliveryAgeMinutes: nil)) == "On webhook")
        let now = T3Timestamp.parseEpochMs("2026-10-10T12:00:00.000Z")!
        #expect(ScheduledTaskLogic.relativeLabel("2026-10-10T12:00:30.000Z", nowMs: now) == "in under a minute")
        #expect(ScheduledTaskLogic.relativeLabel("2026-10-10T12:05:00.000Z", nowMs: now) == "in 5m")
        #expect(ScheduledTaskLogic.relativeLabel("2026-10-10T15:00:00.000Z", nowMs: now) == "in 3h")
        #expect(ScheduledTaskLogic.relativeLabel("2026-10-13T12:00:00.000Z", nowMs: now) == "in 3d")
        #expect(ScheduledTaskLogic.relativeLabel("2026-10-10T11:00:00.000Z", nowMs: now) == "1h ago")
        #expect(ScheduledTaskLogic.relativeLabel(nil, nowMs: now) == "Not scheduled")
        #expect(ScheduledTaskLogic.outcomeLabel("rejected_signature") == "Bad signature")
        #expect(ScheduledTaskLogic.outcomeTone("expired") == "warning")
        // scheduledTasksSettings.logic.ts:131-147 and ScheduledTasksSettings.tsx:335-347 (3473).
        #expect(ScheduledTaskLogic.outcomeLabel("accepted", pendingWindow: true) == "Opened window")
        #expect(ScheduledTaskLogic.outcomeLabel("coalesced") == "Coalesced")
        #expect(ScheduledTaskLogic.outcomeLabel("future_outcome") == "future outcome")
        #expect(["duplicate", "coalesced", "filtered", "rejected_signature", "future_outcome"].map(ScheduledTaskLogic.outcomeTone)
            == ["warning", "warning", "outline", "error", "outline"])
        #expect(ScheduledTaskWebhookDelivery(json: .object(["id": .string("d"), "receivedAt": .string("t"), "outcome": .string("accepted"), "pendingWindow": .bool(true)]))?.pendingWindow == true)
    }

    @Test func webhookAddresses() {
        let ep = ScheduledTaskWebhookEndpoint(path: "/api/scheduled-tasks/webhook/tok", url: nil, hasSecret: false)
        let local = ScheduledTaskLogic.webhookAddress(ep, httpBaseURL: URL(string: "http://127.0.0.1:47391"))
        #expect(local.address == "http://127.0.0.1:47391/api/scheduled-tasks/webhook/tok" && local.copyable)
        #expect(local.note?.hasPrefix("Only this computer") == true)
        let none = ScheduledTaskLogic.webhookAddress(ep, httpBaseURL: nil)
        #expect(!none.copyable && none.address == ep.path)
        let connect = ScheduledTaskLogic.webhookAddress(ScheduledTaskWebhookEndpoint(path: "/p", url: "https://x.t3.codes/w", hasSecret: true), httpBaseURL: nil)
        #expect(connect.note == nil && connect.address == "https://x.t3.codes/w")
    }

    @Test func deliveriesDecode() {
        let d = ScheduledTaskWebhookDelivery(json: UsageTests.json(#"""
        {"id": "d1", "taskId": "t1", "receivedAt": "2026-10-10T11:00:00.000Z", "method": "POST", "contentType": "application/json", "bodyBytes": 2,
         "outcome": "accepted", "signatureVerified": true, "missingFields": ["body.x"], "error": null, "query": "a=1",
         "headers": {"b": "2", "a": "1"}, "body": "{}", "bodyTruncated": false, "renderedPrompt": "Handle"}
        """#))
        #expect(d?.headers.map(\.0) == ["a", "b"])
        #expect(d?.missingFields == ["body.x"])
        #expect(ScheduledTask.list(UsageTests.json(#"{"tasks": [{"id": "x", "schedule": {"type": "cron"}}]}"#)).isEmpty)
    }
}

/// Nightly 4928 reset choices (packages/shared/src/usageLimits.ts `resetCreditChoices`, #34106).
struct ResetChoices4928Tests {
    @Test func optionsBecomeOneChoiceEach() throws {
        let json: JSONValue = .object(["checkedAt": .string("2026-11-19T00:00:00Z"), "windows": .array([]),
            "resetCredits": .object(["availableCount": .number(3), "options": .array([
                .object(["creditId": .string("weekly"), "label": .string("Weekly reset"), "description": .string("Clears the weekly window."), "availableCount": .number(2)]),
                .object(["creditId": .string("fable"), "label": .string("Fable reset"), "description": .string("Refills Fable only."), "availableCount": .number(1),
                         "expiresAt": .string("2026-11-20T00:00:00Z")]),
                .object(["creditId": .string("broken")]),
            ])])])
        let credits = try #require(ProviderUsageLimits(json: json)?.resetCredits)
        #expect(credits.options?.map(\.creditId) == ["weekly", "fable"])
        let now = T3Timestamp.parseEpochMs("2026-11-19T00:00:00Z")!
        let choices = UsageLimitsLogic.resetChoices(credits, target: .instance("claude"), nowMs: now)
        #expect(choices.map(\.summary) == ["Weekly reset · 2 left", "Fable reset · 1 left · expires in 1d 0h"])
        #expect(choices.map(\.actionLabel) == ["Use", "Use"])
        #expect(choices[1].confirmDescription == "Fable reset: Refills Fable only. This cannot be undone.")
        #expect(choices[1].target.payload == .object(["instanceId": .string("claude"), "creditId": .string("fable")]))
        // A 3824 server lists no options: one choice, the banked count.
        let plain = UsageLimitsLogic.resetChoices(UsageResetCredits(availableCount: 1), target: .instance("claude"), nowMs: now)
        #expect(plain.map(\.actionLabel) == ["Use reset"])
        #expect(plain[0].target == .instance("claude"))
    }
}
