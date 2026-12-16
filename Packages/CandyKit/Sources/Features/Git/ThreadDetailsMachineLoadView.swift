import AppKit
import DesignSystem
import T3Protocol

/// `server.getHostResources` (6316 contracts resourceTelemetry.ts:123-146). Disk fields are absent from older servers.
public struct HostResourcesSnapshot: Equatable, Sendable {
    public struct Disk: Equatable, Sendable {
        public var mount: String, label: String?, freeBytes: Double, totalBytes: Double, isT3Storage: Bool
    }
    public var cpuUtilization: Double?
    public var cpuCount: Int
    public var availableMemoryBytes: Double
    public var totalMemoryBytes: Double
    public var diskFreeBytes: Double?
    public var diskTotalBytes: Double?
    public var disks: [Disk]

    public init?(_ json: JSONValue) {
        guard let cpuCount = json["cpuCount"]?.intValue, let available = json["availableMemoryBytes"]?.doubleValue,
              let total = json["totalMemoryBytes"]?.doubleValue else { return nil }
        self.cpuCount = cpuCount
        cpuUtilization = json["cpuUtilization"]?.doubleValue
        availableMemoryBytes = available
        totalMemoryBytes = total
        diskFreeBytes = json["diskFreeBytes"]?.doubleValue
        diskTotalBytes = json["diskTotalBytes"]?.doubleValue
        disks = json["disks"]?.arrayValue?.compactMap { d in
            guard let mount = d["mount"]?.stringValue, let free = d["freeBytes"]?.doubleValue, let total = d["totalBytes"]?.doubleValue else { return nil }
            return Disk(mount: mount, label: d["label"]?.stringValue, freeBytes: free, totalBytes: total, isT3Storage: d["isT3Storage"]?.boolValue == true)
        } ?? []
    }

    /// `percentOf` (ThreadDetailsMachineLoad.logic.ts:3).
    static func percent(_ fraction: Double) -> Int { Int((max(0, min(1, fraction)) * 100).rounded()) }

    /// `summarizeHostStorage`'s primary volume (ThreadDetailsMachineLoad.logic.ts:46-109): T3's own volume, else the
    /// local disks together; nil when neither is known.
    public var primaryDisk: (free: Double, used: Double, total: Double, usedPercent: Int)? {
        if let free = diskFreeBytes, let total = diskTotalBytes, total > 0 {
            let f = min(total, max(0, free))
            return (f, total - f, total, Self.percent((total - f) / total))
        }
        let local = disks.filter { $0.totalBytes > 0 }
        let total = local.reduce(0) { $0 + $1.totalBytes }
        guard total > 0 else { return nil }
        let free = local.reduce(0) { $0 + min($1.totalBytes, max(0, $1.freeBytes)) }
        return (free, total - free, total, Self.percent((total - free) / total))
    }
}

/// The card's Machine load item (6316 ThreadDetailsMachineLoad.tsx:146-255, #50033): CPU, Memory and Disk of the
/// machine the thread runs on, as the usage rows draw them, colored by the machine's pressure levels.
public enum ThreadDetailsMachineLoad {
    static func tone(_ level: HostPressure.Level?) -> ThreadDetailsUsageRow.Tone? {
        switch level { case .severe?: .error; case .elevated?: .warning; default: nil }
    }

    public static func rows(_ s: HostResourcesSnapshot, pressure: HostPressure?) -> [ThreadDetailsUsageRow] {
        let bytes = StorageCleanupReport.formatBytes
        // CPU and storage stalls both slow work, so the CPU row carries the worse of the two.
        let cpuTone = pressure.flatMap { tone(max($0.cpu, $0.io)) }
        var rows = [ThreadDetailsUsageRow(
            label: "CPU", fill: s.cpuUtilization.map { Double(HostResourcesSnapshot.percent($0)) }, tone: cpuTone,
            value: s.cpuUtilization.map { "\(HostResourcesSnapshot.percent($0))%" } ?? "Unavailable",
            tooltip: [cpuTone == nil ? "\(s.cpuCount) \(s.cpuCount == 1 ? "CPU" : "CPUs")" : "Work waits for a free CPU or for the disk, so agents run slowly."],
            muted: true)]
        let used = s.totalMemoryBytes - s.availableMemoryBytes
        let memory = pressure?.memory
        rows.append(ThreadDetailsUsageRow(
            label: "Memory", fill: s.totalMemoryBytes > 0 ? Double(HostResourcesSnapshot.percent(used / s.totalMemoryBytes)) : nil,
            tone: tone(memory), value: "\(bytes(used)) / \(bytes(s.totalMemoryBytes))",
            tooltip: [memory == nil || memory == HostPressure.Level.none ? "\(bytes(s.availableMemoryBytes)) available"
                      : "Agents keep waiting while the system frees up memory."],
            muted: true))
        if let disk = s.primaryDisk {
            var tip: [String] = []
            switch pressure?.disk {
            case .severe?: tip += ["Almost out of disk space · \(bytes(disk.free)) free", "Agents fail once the disk is full. Free space or remove unused worktrees."]
            case .elevated?: tip.append("Running low on disk space · \(bytes(disk.free)) free")
            default: break
            }
            tip += ["\(bytes(disk.free)) free of \(bytes(disk.total))", "\(disk.usedPercent)% used"]
            // ponytail: the tooltip names the primary volume only; port DiskTooltip's per-disk table if several disks matter
            rows.append(ThreadDetailsUsageRow(label: "Disk", fill: Double(disk.usedPercent), tone: tone(pressure?.disk),
                                              value: "\(bytes(disk.used)) / \(bytes(disk.total))", tooltip: tip, muted: true))
        }
        return rows
    }
}

/// The Machine load section. It reads `fetch` every 15 s, each read given up after 5 s by the caller, only while
/// `active` (the item is on and the machine connected) and the section is on screen in a visible window
/// (`liveHostResources`, client-runtime state/server.ts:2205-2212). Otherwise it holds no task.
public final class ThreadDetailsMachineLoadView: DSView {
    public let section = ThreadDetailsUsageSectionView()
    public var fetch: (@MainActor () async throws -> JSONValue)?
    public var pressure: HostPressure? { didSet { if pressure != oldValue { render() } } }
    /// The item is on and the machine connected. Turning it off drops the sample, so a reconnect shows only a new one.
    public var active = false { didSet { if active != oldValue { if !active { snapshot = nil }; sync(); onResize?() } } }
    public var onResize: (@MainActor () -> Void)?
    private(set) var snapshot: HostResourcesSnapshot? { didSet { if snapshot != oldValue { render() } } }
    private var poll: Task<Void, Never>?
    private var occlusion: NSObjectProtocol?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(section)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public var isEmpty: Bool { section.isEmpty }
    public var preferredHeight: CGFloat { section.preferredHeight }
    public var separated: Bool { get { section.separated } set { section.separated = newValue } }

    /// A new thread or machine: the old sample doesn't describe it.
    public func reset() { snapshot = nil; poll?.cancel(); poll = nil; sync() }

    private func render() {
        let rows = snapshot.map { ThreadDetailsMachineLoad.rows($0, pressure: pressure) } ?? []
        guard rows != section.rows else { return }
        section.rows = rows
        onResize?()
    }

    private var onScreen: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible)
    }

    private func sync() {
        let polling = active && fetch != nil && onScreen
        if !polling { poll?.cancel(); poll = nil; return }
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let fetch = self?.fetch else { return }
                if let value = try? await fetch(), !Task.isCancelled, let s = HostResourcesSnapshot(value) { self?.snapshot = s }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    public override func layout() {
        super.layout()
        section.frame = bounds
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion); self.occlusion = nil }
        if let window {
            occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
        sync()
    }

    public override func viewDidHide() { super.viewDidHide(); sync() }
    public override func viewDidUnhide() { super.viewDidUnhide(); sync() }
}
