import Foundation

/// `HostPressure` (6316 contracts resourceTelemetry.ts:15-120): whether work on a machine is stalling, by cause. It
/// arrives as `hostPressureUpdated` on `subscribeServerConfig` to a client that passes `hostPressure: true`, which a
/// client may do only when the server advertises the `hostPressure` capability (older clients reject the event).
public struct HostPressure: Codable, Hashable, Sendable {
    public enum Level: String, Codable, Sendable, Comparable {
        case none, elevated, severe
        var rank: Int { switch self { case .none: 0; case .elevated: 1; case .severe: 2 } }
        public static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
    }

    /// `HOST_PRESSURE_KINDS`, in T3's order.
    public enum Kind: String, Codable, Sendable, CaseIterable { case memory, disk, cpu, io }

    public struct Agent: Codable, Hashable, Sendable {
        /// Nil for a process several threads share, such as a Codex app-server.
        public var threadId: String?
        /// What launched it, such as `claude` or `codex`.
        public var agent: String
        public var memoryBytes: Double
        public var cpuCores: Double?
        public init(threadId: String?, agent: String, memoryBytes: Double, cpuCores: Double? = nil) {
            self.threadId = threadId; self.agent = agent; self.memoryBytes = memoryBytes; self.cpuCores = cpuCores
        }
    }

    /// macOS reports memory pressure and T3's agents count toward it: when it started and their bytes.
    public struct MacOSMemory: Codable, Hashable, Sendable {
        public var since: Double
        public var agentBytes: Double?
        public init(since: Double, agentBytes: Double?) { self.since = since; self.agentBytes = agentBytes }
    }

    public var memory: Level
    public var cpu: Level
    public var io: Level
    public var disk: Level
    public var diskFreeBytes: Double?
    public var heaviestAgents: [Agent]
    /// Absent from an older server; present and null when macOS reports pressure T3 can't attribute.
    public var macOSMemory: MacOSMemory??
    /// When each severe kind became severe, in server epoch ms. A new time is a new episode, which brings back a
    /// warning hidden "until it clears". Absent from a server that doesn't send it.
    public var severeSince: [String: Double]?

    public init(memory: Level = .none, cpu: Level = .none, io: Level = .none, disk: Level = .none, diskFreeBytes: Double? = nil,
                heaviestAgents: [Agent] = [], macOSMemory: MacOSMemory?? = .none, severeSince: [String: Double]? = nil) {
        self.memory = memory; self.cpu = cpu; self.io = io; self.disk = disk; self.diskFreeBytes = diskFreeBytes
        self.heaviestAgents = heaviestAgents; self.macOSMemory = macOSMemory; self.severeSince = severeSince
    }

    private enum CodingKeys: String, CodingKey { case memory, cpu, io, disk, diskFreeBytes, heaviestAgents, macOSMemory, severeSince }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func level(_ key: CodingKeys) -> Level { (try? c.decode(Level.self, forKey: key)) ?? .none }
        memory = level(.memory); cpu = level(.cpu); io = level(.io); disk = level(.disk)
        diskFreeBytes = try c.decodeIfPresent(Double.self, forKey: .diskFreeBytes)
        heaviestAgents = (try? c.decodeIfPresent([Agent].self, forKey: .heaviestAgents)) ?? []
        if c.contains(.macOSMemory) {
            macOSMemory = .some(try? c.decode(MacOSMemory.self, forKey: .macOSMemory))
        } else {
            macOSMemory = .none
        }
        severeSince = try? c.decodeIfPresent([String: Double].self, forKey: .severeSince)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(memory, forKey: .memory); try c.encode(cpu, forKey: .cpu); try c.encode(io, forKey: .io); try c.encode(disk, forKey: .disk)
        try c.encode(diskFreeBytes, forKey: .diskFreeBytes)
        try c.encode(heaviestAgents, forKey: .heaviestAgents)
        if case .some(let memory) = macOSMemory { try c.encode(memory, forKey: .macOSMemory) }
        try c.encodeIfPresent(severeSince, forKey: .severeSince)
    }

    public func level(_ kind: Kind) -> Level {
        switch kind { case .memory: memory; case .disk: disk; case .cpu: cpu; case .io: io }
    }

    /// `hostPressureCulprit` (6316 contracts resourceTelemetry.ts:110-121): the thread's agent among the heaviest while
    /// macOS reports memory pressure or memory or CPU is severe.
    public func culprit(threadId: String) -> Agent? {
        guard macOS != nil || memory == .severe || cpu == .severe else { return nil }
        return heaviestAgents.first { $0.threadId == threadId }
    }

    /// The macOS memory reading when present and not null.
    public var macOS: MacOSMemory? { if case .some(.some(let m)) = macOSMemory { m } else { nil } }

    /// `hostPressureRanking`: memory or cores, whichever the server ranked the agents by.
    public var rankedByMemory: Bool { macOS != nil || !(cpu > memory) }

    /// `hostPressureWarningKinds`: the severe kinds; macOS's own memory pressure warns from `elevated`, and a null
    /// macOS reading silences memory.
    public var warningKinds: [Kind] {
        let severe = Kind.allCases.filter { level($0) == .severe }
        if case .some(.none) = macOSMemory { return severe.filter { $0 != .memory } }
        if macOS != nil, memory == .elevated { return [.memory] + severe }
        return severe
    }

    /// The episode a warning belongs to (`episodeOf`, hostPressureDismissals.ts).
    public func episode(_ kind: Kind) -> Double? {
        if kind == .memory, let macOS { return macOS.since }
        return severeSince?[kind.rawValue]
    }
}

/// Hidden machine load warnings on this device (6316 client-runtime hostPressureDismissals.ts).
public struct HostPressureDismissal: Codable, Hashable, Sendable {
    public var environmentId: String
    public var kind: HostPressure.Kind
    /// The episode's start; nil from a server that does not send it.
    public var since: Double?
    /// When it may show again, in epoch ms; nil hides it until the episode ends.
    public var until: Double?

    public init(environmentId: String, kind: HostPressure.Kind, since: Double?, until: Double?) {
        self.environmentId = environmentId; self.kind = kind; self.since = since; self.until = until
    }

    public enum Hide: Sendable { case untilClear, hour, tomorrow }

    /// `shownHostPressureKinds`: the warning kinds not hidden. A timed hide lasts until its time; "until it clears"
    /// covers one episode.
    public static func shown(_ dismissals: [HostPressureDismissal], environmentId: String, pressure: HostPressure, now: Double) -> [HostPressure.Kind] {
        pressure.warningKinds.filter { kind in
            !dismissals.contains { d in
                d.environmentId == environmentId && d.kind == kind
                    && (d.until.map { now < $0 } ?? (d.since == pressure.episode(kind)))
            }
        }
    }

    /// `canHideHostPressureUntilClear`: without episode times the end is unknowable, so only timed hides.
    public static func canHideUntilClear(_ pressures: [HostPressure]) -> Bool { pressures.allSatisfy { $0.severeSince != nil } }

    /// `hideHostPressure`: hides the kinds the notice showed and drops expired hides.
    public static func hide(_ dismissals: [HostPressureDismissal], shown: [(environmentId: String, pressure: HostPressure, kinds: [HostPressure.Kind])],
                            _ hide: Hide, now: Double, calendar: Calendar = .current) -> [HostPressureDismissal] {
        let added = shown.flatMap { target in
            target.kinds.map { kind -> HostPressureDismissal in
                let since = target.pressure.episode(kind)
                let until: Double? = switch hide {
                case .tomorrow: tomorrowMorning(now, calendar: calendar)
                case .hour: now + 3_600_000
                case .untilClear: since == nil ? now + 3_600_000 : nil
                }
                return HostPressureDismissal(environmentId: target.environmentId, kind: kind, since: since, until: until)
            }
        }
        let kept = dismissals.filter { d in
            !added.contains { $0.environmentId == d.environmentId && $0.kind == d.kind } && (d.until.map { now < $0 } ?? true)
        }
        return kept + added
    }

    /// 9:00 the next local day.
    static func tomorrowMorning(_ now: Double, calendar: Calendar) -> Double {
        let date = Date(timeIntervalSince1970: now / 1000)
        let next = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: next) ?? next
        return morning.timeIntervalSince1970 * 1000
    }

    /// The soonest a timed hide ends, so a view can check again then instead of on a clock.
    public static func nextExpiry(_ dismissals: [HostPressureDismissal], now: Double) -> Double? {
        dismissals.compactMap(\.until).filter { $0 > now }.min()
    }
}
