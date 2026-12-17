import Foundation
import Testing
import T3Protocol
@testable import Features

/// Redesign's header cost estimate: API prices per million tokens over each provider turn's totals.
@Suite struct ThreadCostEstimateTests {
    @Test func pricesSplitInputIntoUncachedCachedAndWritten() throws {
        let opus = try #require(ThreadCostEstimate.price("claude-opus-5-5"))
        // 1M input of which 600k cache reads and 100k writes, plus 50k output.
        let tokens = ThreadCostEstimate.Tokens(input: 1_000_000, cached: 600_000, cacheWrite: 100_000, output: 50_000)
        // 300k at $4, 600k at $0.20, 100k at $5 and 50k at $20.
        #expect(abs(tokens.cost(opus) - (1.2 + 0.12 + 0.5 + 1.0)) < 1e-9)
        #expect(ThreadCostEstimate.label(2.8249) == "$2.82")
        #expect(ThreadCostEstimate.label(0.001) == "$0.00")
    }

    @Test func theBreakdownSplitsTheSameTotalByKind() throws {
        let opus = try #require(ThreadCostEstimate.price("claude-opus-5-5"))
        let tokens = ThreadCostEstimate.Tokens(input: 1_000_000, cached: 600_000, cacheWrite: 100_000, output: 50_000)
        var b = ThreadCostEstimate.Breakdown()
        b.add(tokens, opus, model: "claude-opus-5-5")
        b.add(tokens, opus, model: "claude-opus-5-5")
        #expect(abs(b.inputUSD - 2.4) < 1e-9 && abs(b.cachedUSD - 0.24) < 1e-9 && abs(b.cacheWriteUSD - 1) < 1e-9 && abs(b.outputUSD - 2) < 1e-9)
        #expect(abs(b.usd - 2 * tokens.cost(opus)) < 1e-9)
        #expect(b.models == ["claude-opus-5-5"] && b.tokens.input == 2_000_000)
    }

    @Test func modelNamesIgnoreContextTagsAndDatesAndUnknownModelsHaveNoPrice() {
        #expect(ThreadCostEstimate.price("claude-opus-5-5[1m]") == ThreadCostEstimate.price("claude-opus-5-5"))
        #expect(ThreadCostEstimate.price("claude-haiku-4-5-20251001") != nil)
        #expect(ThreadCostEstimate.price("gpt-6.1-sol") != nil)
        #expect(ThreadCostEstimate.price("muse-spark-1.3") == nil)
    }

    @Test func aTurnUsesItsTotalsElseItsLatestRequest() throws {
        let done = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"status":"completed","tokenUsage":{"inputTokens":9,"outputTokens":9,"usedTokens":18},
         "turnTokenUsage":{"usageScope":"main_agent","usageStatus":"complete","hasSubagents":false,
                           "inputTokens":1000,"cachedInputTokens":400,"cacheCreationTokens":100,"outputTokens":50}}
        """.utf8))
        #expect(ThreadCostEstimate.tokens(done) == .init(input: 1000, cached: 400, cacheWrite: 100, output: 50))
        let running = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"status":"running","tokenUsage":{"inputTokens":700,"cachedInputTokens":200,"outputTokens":30,"usedTokens":730}}
        """.utf8))
        // A running turn's `tokenUsage` is its latest request alone, so it counts nothing until the turn ends.
        #expect(ThreadCostEstimate.tokens(running) == nil)
        let ended = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"status":"interrupted","tokenUsage":{"inputTokens":700,"cachedInputTokens":200,"outputTokens":30,"usedTokens":730}}
        """.utf8))
        #expect(ThreadCostEstimate.tokens(ended) == .init(input: 700, cached: 200, output: 30))
        let empty = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"status":"pending"}"#.utf8))
        #expect(ThreadCostEstimate.tokens(empty) == nil)
    }

    /// A projection whose every turn ran on `model`, one turn of `input` and `output` tokens.
    private func thread(_ model: String, input: Double, output: Double) throws -> ThreadProjection {
        var p = try #require(try ThreadPreview.projection(titled: ThreadPreview.commandsThread))
        for i in p.runs.indices { p.runs[i].modelSelection = ModelSelection(instanceId: "claudeAgent", model: model) }
        p.providerTurns = [.object(["turnTokenUsage": .object(["inputTokens": .number(input), "outputTokens": .number(output)])])]
        return p
    }

    /// This thread's own totals on 2026-12-17, whose writes all went to the 1-hour cache: the card said $182.64.
    @Test func hourCacheWritesCostTwiceTheInputPrice() throws {
        var p = try thread("claude-fable-5-2", input: 0, output: 0)
        func turn(ttl: Double?, write: Double) -> JSONValue {
            var usage: [String: JSONValue] = ["inputTokens": .number(write), "outputTokens": .number(0), "usedTokens": .number(write)]
            if let ttl { usage["promptCacheTtlMs"] = .number(ttl) }
            return .object(["status": .string("completed"), "tokenUsage": .object(usage),
                            "turnTokenUsage": .object(["inputTokens": .number(write), "cacheCreationTokens": .number(write), "outputTokens": .number(0)])])
        }
        // $16 per million, also for the turn whose last request wrote nothing and so names no lifetime.
        p.providerTurns = [turn(ttl: nil, write: 1_000_000), turn(ttl: 3_600_000, write: 1_000_000)]
        #expect(abs(ThreadCostEstimate.own(p).cacheWriteUSD - 32) < 1e-9)
        p.providerTurns = [turn(ttl: 300_000, write: 1_000_000)]
        #expect(abs(ThreadCostEstimate.own(p).cacheWriteUSD - 10) < 1e-9)
        // GPT's cache writes keep their own price.
        #expect(ThreadCostEstimate.price("gpt-6.1-sol", cacheTtlMs: 3_600_000, fast: true) == ThreadCostEstimate.price("gpt-6.1-sol"))
    }

    /// The "Strip pictures" sandbox thread of 2026-12-17: three of Claude's own subagents, whose transcripts cost $0.0092.
    @Test func claudesOwnSubagentsCountFromTheTurnsOtherUsage() throws {
        var p = try thread("claude-haiku-5-5", input: 0, output: 0)
        p.subagents = []
        func turn(other: Bool) -> JSONValue {
            var usage: [String: JSONValue] = ["inputTokens": .number(124_333), "cachedInputTokens": .number(82_830), "cacheCreationTokens": .number(41_499),
                                              "outputTokens": .number(2_449), "hasSubagents": .bool(other)]
            if other { usage["otherUsage"] = .object(["inputTokens": .number(240_464), "outputTokens": .number(578)]) }
            return .object(["status": .string("completed"), "tokenUsage": .object(["promptCacheTtlMs": .number(3_600_000)]), "turnTokenUsage": .object(usage)])
        }
        p.providerTurns = [turn(other: false)]
        let alone = ThreadCostEstimate.own(p)
        #expect(abs(alone.usd - 0.010353) < 1e-6 && !alone.isEstimated && alone.label == "$0.01")
        p.providerTurns = [turn(other: true)]
        let both = ThreadCostEstimate.own(p)
        #expect(both.ownUSD == alone.ownUSD && both.otherHasSubagents && both.label == "≈ $0.02")
        #expect(both.otherUSD > 0.0092 && both.otherUSD < 0.0125)
        // A subagent's estimate marks the whole figure and counts in its row.
        let parent = try thread("claude-fable-5-2", input: 1_000_000, output: 0)
        let all = try #require(ThreadCostEstimate.breakdown(parent, id: "p") { $0 == "p" ? [.init(id: "c", title: "Helper", own: both)] : [] })
        #expect(all.isEstimated && abs(all.subagentsUSD - both.usd) < 1e-12)
    }

    @Test func fastModeDoublesTheModelsThatHaveIt() throws {
        #expect(ThreadCostEstimate.price("claude-opus-5-5[1m]", cacheTtlMs: nil, fast: true) == .init(input: 8, cachedInput: 0.4, cacheWrite: 10, output: 40))
        #expect(ThreadCostEstimate.price("claude-sonnet-5-5", cacheTtlMs: nil, fast: true) == ThreadCostEstimate.price("claude-sonnet-5-5"))
        #expect(ThreadCostEstimate.price("claude-opus-4-8", cacheTtlMs: nil, fast: true) == ThreadCostEstimate.price("claude-opus-4-8"))
    }

    @Test func theCardSaysWhatItStillLeavesOut() throws {
        var p = try thread("claude-opus-5-5", input: 1_000_000, output: 0)
        p.providerTurns.append(.object(["status": .string("running")]))
        var b = try #require(ThreadCostEstimate.breakdown(p))
        #expect(b.runningTurns == 1 && b.label == "$4.00")
        #expect(ThreadCostDetailsView.note(b) == "Priced as claude-opus-5-5. 1 running turn counts when it ends.")
        b.subagentListUnread = true
        #expect(b.label == "≥ $4.00" && ThreadCostDetailsView.note(b).contains("Finished subagents may be missing"))
    }

    /// A 6316 server answers the cost read with only the asked slices: transcript arrays empty, `visibleTurnItems: []`
    /// (ws.ts:3005-3041). The child costs the same as from its whole projection.
    @Test func aSliceReadCostsTheSameAsTheWholeProjection() throws {
        let full = try thread("claude-haiku-5-5", input: 1_000_000, output: 100_000)
        var slice = full
        slice.messages = []; slice.turnItems = []; slice.visibleTurnItems = []; slice.plans = []
        slice.checkpoints = []; slice.subagents = []; slice.runtimeRequests = []
        #expect(!full.visibleTurnItems.isEmpty)
        #expect(ThreadCostEstimate.own(slice) == ThreadCostEstimate.own(full))
        let input = ThreadCostEstimate.sliceRequest("child")
        #expect(input["threadId"]?.stringValue == "child" && input["omitCheckpointFiles"] == .bool(true))
        #expect(input["fields"] == .array(["runs", "attempts", "nodes", "providerTurns"].map(JSONValue.string)))
    }

    @Test func subagentThreadsAddTheirOwnCostNestedOnesIncluded() throws {
        let root = ThreadId("env:root"), a = ThreadId("env:a"), b = ThreadId("env:b"), c = ThreadId("env:c"), d = ThreadId("env:d")
        let haiku = ThreadCostEstimate.own(try thread("claude-haiku-5-5", input: 1_000_000, output: 100_000))
        let sonnet = ThreadCostEstimate.own(try thread("claude-sonnet-5-5", input: 1_000_000, output: 0))
        let unpriced = ThreadCostEstimate.own(try thread("muse-spark-1.3", input: 10, output: 10))
        #expect(unpriced.unpricedModels == ["muse-spark-1.3"] && unpriced.models.isEmpty)
        // a (haiku) runs b (sonnet), which runs c (unread); d priced on an unknown model; b also lists the root, a cycle.
        let tree: [ThreadId: [ThreadCostEstimate.SubagentThread]] = [
            root: [.init(id: a, title: "A", own: haiku), .init(id: d, title: "D", own: unpriced)],
            a: [.init(id: b, title: "B", own: sonnet)],
            b: [.init(id: c, title: "C", own: nil), .init(id: root, title: "Root", own: haiku)],
        ]
        let result = try #require(ThreadCostEstimate.breakdown(try thread("claude-opus-5-5", input: 1_000_000, output: 0), id: root) { tree[$0] ?? [] })
        // Opus $4, haiku $0.10 + $0.05, sonnet $2.
        #expect(abs(result.ownUSD - 4) < 1e-9)
        #expect(result.subagents.map(\.title) == ["A", "B"])
        #expect(result.subagents.map(\.models) == [["claude-haiku-5-5"], ["claude-sonnet-5-5"]])
        #expect(abs(result.subagentsUSD - 2.15) < 1e-9 && abs(result.usd - 6.15) < 1e-9)
        #expect(result.subagentsUnread == 1 && result.unpricedModels == ["muse-spark-1.3"] && result.isLowerBound)
        #expect(ThreadCostDetailsView.note(result) == "Priced as claude-opus-5-5. Includes subagents' own tokens, each at its own model's price. "
            + "Turns on muse-spark-1.3 left out: no price. 1 subagent left out: usage couldn't be read.")
        // The open thread on a model without a price still shows its priced subagents, as a lower bound.
        let unpricedRoot = try #require(ThreadCostEstimate.breakdown(try thread("muse-spark-1.3", input: 1, output: 1), id: root) { tree[$0] ?? [] })
        #expect(abs(unpricedRoot.usd - 2.15) < 1e-9 && unpricedRoot.label == "≥ $2.15")
    }

    /// The memo answers what `own` does after a new provider turn, another model and another thread, and keeps its
    /// answer while only the turn items change.
    @Test func theMemoFollowsEveryInputOwnReads() throws {
        let memo = ThreadCostEstimate.OwnMemo()
        var p = try thread("claude-opus-5-5", input: 1_000_000, output: 0)
        #expect(memo.own(p) == ThreadCostEstimate.own(p))
        p.visibleTurnItems = []
        #expect(memo.own(p) == ThreadCostEstimate.own(p))
        p.providerTurns.append(.object(["turnTokenUsage": .object(["inputTokens": .number(500_000), "outputTokens": .number(0)])]))
        #expect(memo.own(p) == ThreadCostEstimate.own(p) && abs(memo.own(p).usd - 6) < 1e-9)
        for i in p.runs.indices { p.runs[i].modelSelection = ModelSelection(instanceId: "claudeAgent", model: "claude-haiku-5-5") }
        #expect(memo.own(p) == ThreadCostEstimate.own(p) && memo.own(p).models == ["claude-haiku-5-5"])
        let other = try thread("claude-sonnet-5-5", input: 1_000_000, output: 0)
        #expect(memo.own(other) == ThreadCostEstimate.own(other) && memo.own(other).models == ["claude-sonnet-5-5"])
    }

    @Test func aThreadWithNoUsageOfItsOwnStillShowsItsSubagents() throws {
        var empty = try thread("claude-opus-5-5", input: 0, output: 0)
        empty.providerTurns = []
        let child = ThreadCostEstimate.own(try thread("claude-haiku-5-5", input: 1_000_000, output: 0))
        let result = try #require(ThreadCostEstimate.breakdown(empty, id: "env:root") { _ in [.init(id: "env:a", title: "A", own: child)] })
        #expect(result.models.isEmpty && abs(result.usd - 0.1) < 1e-9)
        #expect(ThreadCostEstimate.breakdown(empty, id: "env:root") { _ in [] } == nil)
    }

    /// The figure while a turn streams: each request replaces the turn's `tokenUsage`, and the total arrives at the end.
    @Test func theFigureHoldsStillWhileATurnRunsAndMovesOnceWhenItEnds() throws {
        var p = try thread("claude-opus-5-5", input: 1_000_000, output: 0)
        let done = try #require(ThreadCostEstimate.usd(p))
        func request(_ input: Double) -> JSONValue {
            .object(["id": .string("t2"), "status": .string("running"), "tokenUsage": .object(["inputTokens": .number(input), "outputTokens": .number(10), "usedTokens": .number(input)])])
        }
        // Requests of 50k, then 20k after a compaction, then 80k: the old figure followed them up and down.
        for input in [50_000.0, 20_000, 80_000] {
            p.providerTurns = [p.providerTurns[0], request(input)]
            #expect(ThreadCostEstimate.usd(p) == done)
        }
        p.providerTurns[1] = .object(["id": .string("t2"), "status": .string("completed"),
                                      "turnTokenUsage": .object(["inputTokens": .number(500_000), "outputTokens": .number(0)])])
        #expect(abs(try #require(ThreadCostEstimate.usd(p)) - (done + 2)) < 1e-9)
    }

    @Test func aTurnWithoutAnAttemptKeepsItsOwnRunsModelAfterASwitch() throws {
        var p = try thread("claude-opus-5-5", input: 0, output: 0)
        var first = try #require(p.runs.first)
        first.id = "run-old"; first.ordinal = 1; first.modelSelection = ModelSelection(instanceId: "claudeAgent", model: "claude-haiku-5-5")
        var latest = first
        latest.id = "run-new"; latest.ordinal = 99; latest.modelSelection = ModelSelection(instanceId: "claudeAgent", model: "claude-opus-5-5")
        p.runs = [first, latest]
        p.nodes = [ExecutionNode(id: "node-old", threadId: p.thread.id, runId: "run-old", parentNodeId: nil, rootNodeId: "node-old", kind: "root", status: "completed")]
        p.attempts = []
        p.providerTurns = [.object(["id": .string("t1"), "status": .string("completed"), "nodeId": .string("node-old"), "runAttemptId": .null,
                                    "turnTokenUsage": .object(["inputTokens": .number(1_000_000), "outputTokens": .number(0)])])]
        // Priced as haiku ($0.10), the run it ran in, not the latest run's opus ($4).
        let b = try #require(ThreadCostEstimate.breakdown(p))
        #expect(b.models == ["claude-haiku-5-5"] && abs(b.usd - 0.1) < 1e-9)
    }

    @Test func aSubagentThreadWithoutRunsIsPricedAtTheThreadsModel() throws {
        var p = try thread("claude-opus-5-5", input: 1_000_000, output: 0)
        p.runs = []
        guard case .object(var raw) = p.thread.raw else { Issue.record("thread isn't an object"); return }
        raw["modelSelection"] = .object(["instanceId": .string("codex"), "model": .string("gpt-6-luna")])
        p.thread = try JSONDecoder().decode(AppThread.self, from: JSONEncoder().encode(JSONValue.object(raw)))
        let b = try #require(ThreadCostEstimate.breakdown(p))
        #expect(b.models == ["gpt-6-luna"] && abs(b.usd - 0.1) < 1e-9)
    }

    @Test func theFigureWaitsForASubagentsFirstReadInsteadOfJumping() throws {
        let p = try thread("claude-opus-5-5", input: 1_000_000, output: 0)
        let child = ThreadCostEstimate.own(try thread("claude-haiku-5-5", input: 1_000_000, output: 0))
        #expect(ThreadCostEstimate.breakdown(p, id: "env:root") { _ in [.init(id: "env:a", title: "A", own: nil, reading: true)] } == nil)
        let read = try #require(ThreadCostEstimate.breakdown(p, id: "env:root") { _ in [.init(id: "env:a", title: "A", own: child)] })
        #expect(abs(read.usd - 4.1) < 1e-9)
        // A failed read shows the thread's own figure and says a subagent was left out.
        let failed = try #require(ThreadCostEstimate.breakdown(p, id: "env:root") { _ in [.init(id: "env:a", title: "A", own: nil)] })
        #expect(abs(failed.usd - 4) < 1e-9 && failed.subagentsUnread == 1)
    }

    @Test func unpricedAndPartialTurnsMakeTheFigureALowerBound() throws {
        var p = try thread("claude-opus-5-5", input: 1_000_000, output: 0)
        // All priced, all with totals: the plain figure, as before.
        let plain = try #require(ThreadCostEstimate.breakdown(p))
        #expect(!plain.isLowerBound && plain.label == "$4.00" && ThreadCostDetailsView.note(plain) == "Priced as claude-opus-5-5.")
        // A turn on an unpriced model and a turn that ended without totals: the priced sum, at least.
        p.providerTurns.append(.object(["status": .string("interrupted"),
                                        "tokenUsage": .object(["inputTokens": .number(500_000), "outputTokens": .number(0)])]))
        let mixed = try #require(ThreadCostEstimate.breakdown(p))
        #expect(mixed.partialTurns == 1 && abs(mixed.usd - 6) < 1e-9 && mixed.label == "≥ $6.00")
        #expect(ThreadCostDetailsView.note(mixed) == "Priced as claude-opus-5-5. 1 turn counted from a partial report.")
        let unknown = try #require(ThreadCostEstimate.breakdown(p, id: "env:root") { _ in
            [.init(id: "env:a", title: "A", own: ThreadCostEstimate.own(try! self.thread("muse-spark-1.3", input: 10, output: 10)))]
        })
        #expect(unknown.unpricedModels == ["muse-spark-1.3"] && unknown.label == "≥ $6.00")
        #expect(ThreadCostDetailsView.note(unknown).hasSuffix("Turns on muse-spark-1.3 left out: no price. 1 turn counted from a partial report."))
        // Nothing priced at all: no figure.
        #expect(ThreadCostEstimate.breakdown(try thread("muse-spark-1.3", input: 1_000_000, output: 0)) == nil)
        #expect(ThreadCostEstimate.breakdown(try thread("muse-spark-1.3", input: 1, output: 1), id: "env:root") { _ in [] } == nil)
    }
}
