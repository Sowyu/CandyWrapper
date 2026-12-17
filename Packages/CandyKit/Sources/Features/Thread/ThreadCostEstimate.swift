import Foundation
import T3Protocol

/// What a thread would have cost at API prices, after Capy's tab bar figure; Redesign shows it in the thread header. Each provider turn reports its token
/// totals as `turnTokenUsage` when it ends (providerRuntime.ts:321-347, orchestrationV2.ts:989): input counts cache
/// reads and writes, output counts reasoning. A turn that ended without totals counts its latest request's
/// `tokenUsage` (orchestrationV2.ts:166-177). A running turn counts nothing until it ends: its `tokenUsage` is only
/// the latest request (ClaudeAdapterV2.ts:235-268, CodexAdapterV2.ts:194-206), so it would rise and fall.
public enum ThreadCostEstimate {
    /// USD per million tokens.
    public struct Price: Equatable, Sendable {
        public var input: Double, cachedInput: Double, cacheWrite: Double, output: Double
        public init(input: Double, cachedInput: Double, cacheWrite: Double? = nil, output: Double) {
            self.input = input; self.cachedInput = cachedInput; self.cacheWrite = cacheWrite ?? input * 1.25; self.output = output
        }

        /// Writes to Claude's 1-hour cache cost twice the input price, 5-minute ones 1.25 times.
        func withHourCache() -> Price { Price(input: input, cachedInput: cachedInput, cacheWrite: input * 2, output: output) }
        func doubled() -> Price { Price(input: input * 2, cachedInput: cachedInput * 2, cacheWrite: cacheWrite * 2, output: output * 2) }
    }

    // ponytail: a fixed table of the Claude and GPT models in use on 2026-10-22, from LiteLLM's
    // model_prices_and_context_window.json (the list T3's usage page prices from); turns on unknown models count nothing and mark the figure a lower bound.
    // Read the server's price table (usagePricing.ts) once the wire exposes it, or when prices change.
    static let prices: [String: Price] = [
        // platform.claude.com/docs/en/about-claude/pricing, read 2026-12-17.
        "claude-fable-5-2": Price(input: 8, cachedInput: 0.2, output: 40),
        "claude-fable-5-1": Price(input: 10, cachedInput: 0.25, output: 50),
        "claude-opus-5-5": Price(input: 4, cachedInput: 0.2, output: 20),
        "claude-sonnet-5-5": Price(input: 2, cachedInput: 0.1, output: 10), // cache hits $0.10, same page 2026-11-20
        "claude-fable-5": Price(input: 10, cachedInput: 1, output: 50),
        "claude-opus-5": Price(input: 5, cachedInput: 0.5, output: 25),
        "claude-sonnet-5": Price(input: 2, cachedInput: 0.2, output: 10),
        "claude-opus-4-8": Price(input: 5, cachedInput: 0.5, output: 25),
        "claude-opus-4-7": Price(input: 5, cachedInput: 0.5, output: 25),
        // ponytail: requests with over 100K prompt tokens cost five times this, and a turn's totals don't say which; price them once the wire splits requests
        "claude-haiku-5-5": Price(input: 0.1, cachedInput: 0.01, output: 0.5),
        "claude-opus-4-6": Price(input: 5, cachedInput: 0.5, output: 25),
        "claude-sonnet-4-6": Price(input: 3, cachedInput: 0.3, output: 15),
        "claude-haiku-4-5": Price(input: 1, cachedInput: 0.1, output: 5),
        "claude-opus-4-5": Price(input: 5, cachedInput: 0.5, output: 25),
        "gpt-6-astra": Price(input: 10, cachedInput: 1, output: 50),
        "gpt-6.1-sol": Price(input: 2, cachedInput: 0.1, output: 10),
        "gpt-6-sol": Price(input: 2, cachedInput: 0.2, output: 10),
        "gpt-6-luna": Price(input: 0.1, cachedInput: 0.01, output: 0.5),
        "gpt-5.6-sol": Price(input: 4, cachedInput: 0.4, output: 20),
        "gpt-5.6-terra": Price(input: 2, cachedInput: 0.2, output: 12),
        "gpt-5.6-luna": Price(input: 0.2, cachedInput: 0.02, output: 1.2),
        // developers.openai.com/api/docs/pricing, standard tier under 272K context, read 2026-11-20.
        "gpt-5.5": Price(input: 5, cachedInput: 0.5, output: 30),
        "gpt-5.4-mini": Price(input: 0.75, cachedInput: 0.075, output: 4.5),
    ]

    /// The price of `model`, ignoring a `[1m]` context tag and a date suffix such as `-20251001`.
    public static func price(_ model: String) -> Price? { prices[key(model)] }

    private static func key(_ model: String) -> String {
        var key = model.lowercased()
        if let bracket = key.firstIndex(of: "[") { key = String(key[..<bracket]) }
        return key.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }

    /// Models whose fast mode costs twice every price (Fast mode pricing, same page).
    private static let doubledWhenFast: Set<String> = ["claude-fable-5-2", "claude-opus-5-5", "claude-opus-5"]

    /// One turn's price: the model's, for the cache lifetime its requests wrote with (`promptCacheTtlMs`,
    /// orchestrationV2.ts:322 at 6360) and the run's fast mode.
    static func price(_ model: String, cacheTtlMs: Double?, fast: Bool) -> Price? {
        let key = key(model)
        guard var p = prices[key] else { return nil }
        if key.hasPrefix("claude-"), let cacheTtlMs, cacheTtlMs >= 3_600_000 { p = p.withHourCache() }
        return fast && doubledWhenFast.contains(key) ? p.doubled() : p
    }

    public struct Tokens: Equatable, Sendable {
        /// All input, cache reads and writes included.
        public var input: Double, cached: Double, cacheWrite: Double, output: Double
        public init(input: Double, cached: Double = 0, cacheWrite: Double = 0, output: Double) {
            self.input = input; self.cached = cached; self.cacheWrite = cacheWrite; self.output = output
        }
        public func cost(_ p: Price) -> Double {
            let uncached = max(0, input - cached - cacheWrite)
            return (uncached * p.input + cached * p.cachedInput + cacheWrite * p.cacheWrite + output * p.output) / 1_000_000
        }
    }

    /// The estimate split by kind of token, with the models it was priced as.
    public struct Breakdown: Equatable, Sendable {
        /// Summed over turns; `input` counts cache reads and writes.
        public var tokens = Tokens(input: 0, output: 0)
        public var inputUSD = 0.0, cachedUSD = 0.0, cacheWriteUSD = 0.0, outputUSD = 0.0
        /// In order of first use.
        public var models: [String] = []
        /// Every subagent thread under this one with usage, nested ones included, depth first.
        public var subagents: [Subagent] = []
        /// Subagent threads left out because their projection couldn't be read.
        public var subagentsUnread = 0
        /// Models without a price, in order of first use, this thread's and its subagents'. Their turns count nothing.
        public var unpricedModels: [String] = []
        /// Ended turns without totals, counted from their latest request alone.
        public var partialTurns = 0
        /// Turns still running, this thread's and its subagents'. They count once they end.
        public var runningTurns = 0
        /// The server's list of finished subagents couldn't be read, so some may be missing.
        public var subagentListUnread = false
        /// What Claude's own subagents and compaction used in this thread's turns (`otherUsage`, providerRuntime.ts:67-70).
        /// Their threads hold no totals, and the server doesn't say how much of the input was cached.
        public var other = Tokens(input: 0, output: 0)
        public var otherUSD = 0.0
        /// Some of `other` came from subagents.
        public var otherHasSubagents = false
        /// Part of the figure is a guess: this thread's `other`, or a subagent's.
        public var isEstimated = false
        /// The figure leaves something out, so the real cost is at least `usd`.
        public var isLowerBound: Bool { !unpricedModels.isEmpty || partialTurns > 0 || subagentsUnread > 0 || subagentListUnread }
        /// "$1.23", "≥ $1.23" when it is a lower bound, or "≈ $1.23" when part of it is a guess.
        public var label: String { (isEstimated ? "≈ " : isLowerBound ? "≥ " : "") + ThreadCostEstimate.label(usd) }
        /// This thread's own turns.
        public var ownUSD: Double { inputUSD + cachedUSD + cacheWriteUSD + outputUSD }
        public var subagentsUSD: Double { subagents.reduce(0) { $0 + $1.usd } }
        public var usd: Double { ownUSD + otherUSD + subagentsUSD }
        public init() {}
        /// Counts a turn's `otherUsage` at `p`, its input cached and written as the turn's own input `t` was.
        /// ponytail: one mix for all of it; price the real split once the server sends one.
        mutating func addOther(input: Double, output: Double, like t: Tokens, _ p: Price, subagents: Bool) {
            guard input > 0 || output > 0 else { return }
            let share = t.input > 0 ? input / t.input : 0
            let tokens = Tokens(input: input, cached: t.cached * share, cacheWrite: t.cacheWrite * share, output: output)
            other.input += input; other.cached += tokens.cached; other.cacheWrite += tokens.cacheWrite; other.output += output
            otherUSD += tokens.cost(p)
            if subagents { otherHasSubagents = true }
            isEstimated = true
        }
        mutating func add(_ t: Tokens, _ p: Price, model: String) {
            tokens.input += t.input; tokens.cached += t.cached; tokens.cacheWrite += t.cacheWrite; tokens.output += t.output
            inputUSD += max(0, t.input - t.cached - t.cacheWrite) * p.input / 1_000_000
            cachedUSD += t.cached * p.cachedInput / 1_000_000
            cacheWriteUSD += t.cacheWrite * p.cacheWrite / 1_000_000
            outputUSD += t.output * p.output / 1_000_000
            if !models.contains(model) { models.append(model) }
        }
    }

    /// One subagent thread's own turns, priced by its own models.
    public struct Subagent: Equatable, Sendable {
        public var title: String, models: [String], tokens: Tokens, usd: Double
    }

    /// A subagent thread as the card reads it: `own` is its `own(_:)` breakdown, nil when its projection
    /// couldn't be read. `reading` marks one whose first read is still in flight.
    public struct SubagentThread: Sendable {
        public var id: ThreadId, title: String, own: Breakdown?, reading: Bool
        public init(id: ThreadId, title: String, own: Breakdown?, reading: Bool = false) {
            self.id = id; self.title = title; self.own = own; self.reading = reading
        }
    }

    /// The thread's estimate in USD over its priced turns, or nil when no turn has a price.
    public static func usd(_ projection: ThreadProjection?) -> Double? { breakdown(projection)?.usd }

    /// The thread's estimate by kind of token, nil as `usd` is.
    public static func breakdown(_ projection: ThreadProjection?) -> Breakdown? {
        guard let projection else { return nil }
        let b = own(projection)
        guard !b.models.isEmpty else { return nil }
        return b
    }

    /// The open thread's estimate with every subagent thread under it, each priced by its own models. Subagent
    /// turns count in their own threads only: T3 scopes a turn's totals to the main agent (providerRuntime.ts:321-331).
    /// Nil when nothing priced has usage yet or a subagent's first read is in flight,
    /// so the figure appears once with its subagents instead of jumping when they arrive.
    public static func breakdown(_ projection: ThreadProjection, id: ThreadId, memo: OwnMemo? = nil,
                                 children: (ThreadId) -> [SubagentThread]) -> Breakdown? {
        var result = memo?.own(projection) ?? own(projection)
        var seen: Set<ThreadId> = [id], reading = false
        func walk(_ parent: ThreadId) {
            for child in children(parent) where seen.insert(child.id).inserted {
                if let b = child.own {
                    for m in b.unpricedModels where !result.unpricedModels.contains(m) { result.unpricedModels.append(m) }
                    result.partialTurns += b.partialTurns
                    result.runningTurns += b.runningTurns
                    if b.isEstimated { result.isEstimated = true }
                    if !b.models.isEmpty {
                        let tokens = Tokens(input: b.tokens.input + b.other.input, cached: b.tokens.cached + b.other.cached,
                                            cacheWrite: b.tokens.cacheWrite + b.other.cacheWrite, output: b.tokens.output + b.other.output)
                        result.subagents.append(Subagent(title: child.title, models: b.models, tokens: tokens, usd: b.ownUSD + b.otherUSD))
                    }
                } else if child.reading {
                    reading = true
                } else {
                    result.subagentsUnread += 1
                }
                walk(child.id)
            }
        }
        walk(id)
        if reading { return nil }
        return result.models.isEmpty && result.subagents.isEmpty ? nil : result
    }

    /// `own` for one thread's updates, worked out again only when what it reads changed: the runs, attempts, nodes,
    /// provider turns or the thread's model. On a long thread `own` takes 2.7 ms (900 runs, 3,600 nodes), and most
    /// updates only grow a reply or a tool row, which leave those arrays' storage as it was, so the check is cheap.
    public final class OwnMemo {
        private var inputs: (runs: [Run], attempts: [RunAttempt], nodes: [ExecutionNode], turns: [JSONValue], model: JSONValue?)?
        private var result = Breakdown()
        public init() {}

        public func own(_ projection: ThreadProjection) -> Breakdown {
            let model = projection.thread.raw["modelSelection"]
            if let inputs, inputs.runs == projection.runs, inputs.attempts == projection.attempts, inputs.nodes == projection.nodes,
               inputs.turns == projection.providerTurns, inputs.model == model { return result }
            inputs = (projection.runs, projection.attempts, projection.nodes, projection.providerTurns, model)
            result = ThreadCostEstimate.own(projection)
            return result
        }
    }

    /// The `orchestration.getThreadProjection` input for a child's `own` cost: only the records it reads. A 6316 server
    /// answers these slices without the transcript (`fields`, `omitCheckpointFiles`, orchestrationV2.ts:4547-4556;
    /// ws.ts:2999-3093, 63e3dfc951 #48483); older servers ignore the keys and answer the whole projection.
    public static func sliceRequest(_ threadId: ThreadId) -> JSONValue {
        .object(["threadId": .string(threadId.rawValue),
                 "fields": .array(["runs", "attempts", "nodes", "providerTurns"].map(JSONValue.string)),
                 "omitCheckpointFiles": .bool(true)])
    }

    /// The thread's own turns, no models when it has none. Turns on a model without a price only add to `unpricedModels`.
    public static func own(_ projection: ThreadProjection) -> Breakdown {
        let runByAttempt = Dictionary(projection.attempts.map { ($0.id.rawValue, $0.runId) }, uniquingKeysWith: { a, _ in a })
        let selectionByRun = Dictionary(projection.runs.compactMap { run in run.modelSelection.map { (run.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let runByNode = Dictionary(projection.nodes.compactMap { node in node.runId.map { (node.id.rawValue, $0) } }, uniquingKeysWith: { a, _ in a })
        // A turn with no run of its own, like a Codex subagent's turn in its child thread (CodexAdapterV2.ts:2648-2656),
        // takes the latest run's model, else the thread's (orchestrationV2.ts:378).
        let fallback = projection.runs.max { $0.ordinal < $1.ordinal }?.modelSelection?.model
            ?? projection.thread.raw["modelSelection"]?["model"]?.stringValue
        func ttl(_ turn: JSONValue) -> Double? { turn["tokenUsage"]?["promptCacheTtlMs"]?.doubleValue }
        // A turn whose last request wrote nothing has no lifetime; the thread's other turns wrote with the same one.
        let threadTtl = projection.providerTurns.lazy.compactMap(ttl).first
        var result = Breakdown()
        for turn in projection.providerTurns {
            guard let tokens = tokens(turn) else {
                if turn["status"]?.stringValue == "running" { result.runningTurns += 1 }
                continue
            }
            let run = turn["runAttemptId"]?.stringValue.flatMap { runByAttempt[$0] } ?? turn["nodeId"]?.stringValue.flatMap { runByNode[$0] }
            let selection = run.flatMap { selectionByRun[$0] }
            let model = selection?.model ?? fallback ?? "an unknown model"
            let fast = selection?.optionSelections.contains { $0.id == "fastMode" && $0.value == .bool(true) } ?? false
            guard let price = price(model, cacheTtlMs: ttl(turn) ?? threadTtl, fast: fast) else {
                if !result.unpricedModels.contains(model) { result.unpricedModels.append(model) }
                continue
            }
            if turn["turnTokenUsage"]?["inputTokens"]?.doubleValue == nil { result.partialTurns += 1 }
            result.add(tokens, price, model: model)
            if let usage = turn["turnTokenUsage"], let other = usage["otherUsage"] {
                // Claude's own subagents write to the 5-minute cache, at their own models' prices where the thread names them.
                let native = projection.subagents.filter { $0["origin"]?.stringValue == "provider_native" && $0["runId"]?.stringValue == run?.rawValue }
                let prices = native.compactMap { $0["model"]?.stringValue.flatMap { Self.price($0, cacheTtlMs: nil, fast: fast) } }
                result.addOther(input: other["inputTokens"]?.doubleValue ?? 0, output: other["outputTokens"]?.doubleValue ?? 0, like: tokens,
                                mean(prices) ?? Self.price(model, cacheTtlMs: nil, fast: fast) ?? price, subagents: usage["hasSubagents"]?.boolValue == true)
            }
        }
        return result
    }

    private static func mean(_ prices: [Price]) -> Price? {
        guard !prices.isEmpty else { return nil }
        func mean(_ key: KeyPath<Price, Double>) -> Double { prices.reduce(0) { $0 + $1[keyPath: key] } / Double(prices.count) }
        return Price(input: mean(\.input), cachedInput: mean(\.cachedInput), cacheWrite: mean(\.cacheWrite), output: mean(\.output))
    }

    /// A turn's totals, else its latest request once it has ended. Nil while it runs.
    static func tokens(_ turn: JSONValue) -> Tokens? {
        if let usage = turn["turnTokenUsage"], let input = usage["inputTokens"]?.doubleValue, let output = usage["outputTokens"]?.doubleValue {
            return Tokens(input: input, cached: usage["cachedInputTokens"]?.doubleValue ?? 0,
                          cacheWrite: usage["cacheCreationTokens"]?.doubleValue ?? 0, output: output)
        }
        let status = turn["status"]?.stringValue
        guard status != "running", status != "pending", let usage = turn["tokenUsage"],
              let input = usage["inputTokens"]?.doubleValue, let output = usage["outputTokens"]?.doubleValue else { return nil }
        return Tokens(input: input, cached: usage["cachedInputTokens"]?.doubleValue ?? 0, output: output)
    }

    /// "$0.00", as Capy's tab bar shows it.
    public static func label(_ usd: Double) -> String { String(format: "$%.2f", usd) }
}
