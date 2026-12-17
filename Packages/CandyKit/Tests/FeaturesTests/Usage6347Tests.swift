import Testing
@testable import T3Protocol
@testable import Features

/// Usage rows ported from T3 6347 that earlier audits missed.
@MainActor
struct Usage6347Tests {
    static func target(_ id: String, prices: [String: UsageModelPrice]? = [:], aliases: [String: String]? = [:]) -> UsagePriceTarget {
        UsagePriceTarget(environmentId: id, label: id.uppercased(), prices: prices, aliases: aliases, unavailable: nil)
    }

    // usageFormat.test.ts "percent formatting" (#44246).
    @Test(arguments: [(0.9996, ">99.9%"), (0.999, "99.9%"), (1.0, "100.0%"), (0.0004, "<0.1%")])
    func percentShortOfTheWholeStaysBelow100(share: Double, expected: String) {
        #expect(UsageFormat.percent(share) == expected)
    }

    // usageLimitsCopy.ts (#53822): under a minute left reads 1m, never 0m.
    @Test(arguments: [(30_000.0, "1m"), (0.0, "0m"), (-5.0, "0m"), (90_000.0, "1m"), (3_600_000.0, "1h 0m")])
    func durationNeverReadsZeroEarly(ms: Double, expected: String) {
        #expect(UsageLimitsLogic.duration(ms) == expected)
    }

    // UsageProviderChart.test.ts (#45608, #45947): whole tokens and whole cents as the smallest step.
    @Test func chartTicksNeverRepeatALabel() {
        let tokens = UsageChartLogic.niceScale(3, minStep: 1)
        #expect(tokens.ticks == [0, 1, 2, 3])
        let cents = UsageChartLogic.niceScale(0.02, minStep: 0.01).ticks
        #expect(cents.count == 3)
        #expect(cents.allSatisfy { ($0 * 100 - ($0 * 100).rounded()).magnitude < 1e-9 })
    }

    // usageBreakdown.test.ts "breakdownHourLabel" (#45932).
    @Test func springForwardDatesTheRepeatedWallHour() {
        let hours = UsageFormat.enumerateHourStarts("2026-03-07T14:30:00.000Z", "2026-03-08T14:30:00.000Z")
        let zone = "America/New_York"
        #expect([hours.first, hours.last] == ["2026-03-07T14:30:00.000Z", "2026-03-08T13:30:00.000Z"])
        #expect(UsageFormat.breakdownHourLabel(hours.first!, hours: hours, timeZone: zone) == "Mar 7, 9 AM")
        #expect(UsageFormat.breakdownHourLabel(hours.last!, hours: hours, timeZone: zone) == "Mar 8, 9 AM")
        #expect(UsageFormat.breakdownHourLabel(hours[1], hours: hours, timeZone: zone) == "10 AM")
    }

    // usagePriceForm.test.ts (#49236): a positive price too small to represent is refused, not saved as free.
    @Test func refusesPricesThatRoundToFree() {
        let form: [UsagePriceLogic.Field: String] = [.input: "2", .output: "1"]
        #expect(UsagePriceLogic.parse(model: "m", form.merging([.cacheRead: "1e-324"]) { $1 }) == nil)
        #expect(UsagePriceLogic.parse(model: "m", form.merging([.input: "0,1e-400"]) { $1 }) == nil)
        #expect(UsagePriceLogic.parse(model: "m", form.merging([.cacheRead: "0e-324"]) { $1 })?.price.cacheRead == 0)
        #expect(UsagePriceLogic.parse(model: "m", form.merging([.cacheRead: "0.000e-999"]) { $1 })?.price.cacheRead == 0)
    }

    // usagePriceTable.test.ts (#47605, #50685): clearing leaves automatically priced environments alone.
    @Test func clearingLeavesAutomaticPricingAlone() {
        let mapped = Self.target("a", aliases: ["example": "example-model"]), plain = Self.target("b")
        let cleared = UsagePriceDraft(id: "model:example", model: "example", isNew: false, alias: "")
        #expect(UsagePriceLogic.changes(mapped, [cleared]).changes == [.alias(model: "example", nil)])
        #expect(UsagePriceLogic.changes(plain, [cleared]) == (changes: [], errors: [:]))
        let price = UsageModelPrice(input: 2, output: 1)
        let cache = UsagePriceDraft(id: "model:example", model: "example", isNew: false, values: [.cacheRead: ""])
        let custom = UsagePriceLogic.changes(Self.target("a", prices: ["example": UsageModelPrice(input: 2, output: 1, cacheRead: 1)]), [cache])
        #expect(custom.changes == [.price(model: "example", price)])
        #expect(UsagePriceLogic.changes(Self.target("b"), [cache]).changes.isEmpty)
    }

    // usageLimits.ts antigravityWindowGroup (#49811, #55141): Gemini, then Claude and GPT, then the rest.
    @Test func antigravityWindowsGroupByFamily() {
        let w = [UsageLimitWindow(id: "other-weekly", kind: "weekly", label: "Other weekly", usedPercent: 1),
                 UsageLimitWindow(id: "3p-session", kind: "session", label: "Claude and GPT session", usedPercent: 1),
                 UsageLimitWindow(id: "gemini-weekly", kind: "weekly", label: "Weekly", usedPercent: 1),
                 UsageLimitWindow(id: "gemini-session", kind: "session", label: "Session", usedPercent: 1)]
        let limits = ProviderUsageLimits(checkedAt: "", windows: w)
        #expect(UsageLimitsLogic.orderedWindows("antigravity", limits).windows.map(\.id)
                == ["gemini-session", "gemini-weekly", "3p-session", "other-weekly"])
        #expect(UsageLimitsLogic.orderedWindows("codex", limits).windows.map(\.id) == w.map(\.id))
    }

    // usageLimits.ts poolKey (#46206) and hasProviderUsageLimits (#43740).
    @Test func codexSlotsPoolByKindAndQuotaErrorsSayNothing() {
        let primary = UsageLimitWindow(id: "primary", kind: "session", label: "5h", usedPercent: 1)
        let credits = UsageLimitWindow(id: "individual", kind: "session", label: "Credits", usedPercent: 1)
        #expect(UsageLimitsLogic.poolKey("codex", primary) == "session")
        #expect(UsageLimitsLogic.poolKey("codex", credits) == "session:individual")
        #expect(UsageLimitsLogic.poolKey("claudeAgent", primary) == "session:primary")
        let hub = UsageLimitSourceSnapshot(id: "h", label: "Hub", accounts: [], error: "down")
        #expect(UsageLimitsLogic.hasLimits(driver: "codex", providers: [], sources: [hub]))
        let quota = UsageLimitSourceSnapshot(id: "q", label: "Quota", accounts: [], error: "down", kind: "http")
        #expect(!UsageLimitsLogic.hasLimits(driver: "codex", providers: [], sources: [quota]))
    }
}
