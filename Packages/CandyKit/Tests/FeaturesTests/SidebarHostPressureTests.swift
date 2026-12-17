import AppKit
import Testing
@testable import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// The sidebar's machine load warning (SidebarHostPressureWarning.tsx:47-332 at 6316).
@MainActor
struct SidebarHostPressureTests {
    static let full = HostPressure(disk: .severe, diskFreeBytes: 2 * 1024 * 1024 * 1024,
                                   heaviestAgents: [.init(threadId: "t1", agent: "claude", memoryBytes: 3 * 1024 * 1024 * 1024)],
                                   severeSince: ["disk": 5])

    @Test func titlesNameTheMachineOrCountThem() {
        let studio = HostPressureWarning.Strained(environmentId: "a", label: "Studio", pressure: Self.full, kinds: [.disk])
        #expect(HostPressureWarning.title([studio]) == "Studio is almost out of disk space")
        var mini = studio
        mini.environmentId = "b"
        #expect(HostPressureWarning.title([studio, mini]) == "2 machines are almost out of disk space")
        mini.kinds = [.io]
        #expect(HostPressureWarning.title([studio, mini]) == "2 machines need attention")
        mini.kinds = [.cpu]
        var busy = mini
        busy.kinds = [.io]
        #expect(HostPressureWarning.title([mini, busy]) == "2 machines are overloaded")
    }

    @Test func rowsMarkTheHeaviestThreadsOnlyWhileMemoryOrCPUStrains() {
        // A full disk names no culprit (resourceTelemetry.ts:110-121).
        #expect(HostPressureWarning.threadNotes([("a", Self.full)], bytes: DiagnosticsFormat.bytes).isEmpty)
        var memory = Self.full
        memory.memory = .severe
        let notes = HostPressureWarning.threadNotes([("a", memory)], bytes: DiagnosticsFormat.bytes)
        #expect(notes == [ThreadId("t1").scoped(to: "a"): "Using 3.00 GB while this machine is low on memory. Stopping it helps the rest."])
        var cpu = HostPressure(cpu: .severe, heaviestAgents: [.init(threadId: "t2", agent: "codex", memoryBytes: 1, cpuCores: 2)])
        #expect(HostPressureWarning.threadNotes([("b", cpu)], bytes: DiagnosticsFormat.bytes).values.first
                == "Using 2 cores while this machine is overloaded. Stopping it helps the rest.")
        cpu.cpu = .elevated
        #expect(HostPressureWarning.threadNotes([("b", cpu)], bytes: DiagnosticsFormat.bytes).isEmpty)
    }

    @Test func popoverExplainsListsAgentsAndOffersHides() {
        let studio = HostPressureWarning.Strained(environmentId: "a", label: "Studio", pressure: Self.full, kinds: [.disk])
        let body = HostPressurePopoverView([studio], canHideUntilClear: true)
        #expect(body.texts == [
            "Studio is almost out of disk space",
            "2.00 GB left where T3 Code keeps its data and worktrees. Agents fail once it is full. Remove worktrees you no longer need.",
            "claude 3.00 GB",
            "Dismiss notice", "Until it clears", "For 1 hour", "Until tomorrow",
        ])
        #expect(!HostPressurePopoverView([studio], canHideUntilClear: false).texts.contains("Until it clears"))
        let cpu = HostPressure.Agent(threadId: nil, agent: "codex", memoryBytes: 1, cpuCores: 1.5)
        #expect(HostPressureWarning.usage(cpu, rankedByMemory: false, bytes: DiagnosticsFormat.bytes) == "1.5 cores")
    }

    /// T3's popover measured in the official app: the title's line is 14 (`leading-none`), the explanation wraps at
    /// 256 (`max-w-64`) after "so", and the body ends at 175.
    @Test func overloadNoticeMatchesT3sMeasures() throws {
        let mini = HostPressureWarning.Strained(environmentId: "a", label: "sandbox-mac", pressure: HostPressure(cpu: .severe), kinds: [.cpu])
        let body = HostPressurePopoverView([mini], canHideUntilClear: true)
        #expect(body.subviews[0].frame.height == 14)
        #expect(body.subviews[1].frame == NSRect(x: 0, y: 18, width: 256, height: 32))
        #expect(body.intrinsicContentSize.height == 175)
        try Leftovers6316Tests.render("sidebar-host-pressure", size: NSSize(width: 344, height: 220)) {
            let host = DSView(frame: NSRect(x: 0, y: 0, width: 344, height: 220))
            let popover = PopoverView(content: HostPressurePopoverView([mini], canHideUntilClear: true), padding: .compact, width: .md)
            popover.frame = NSRect(origin: NSPoint(x: 11, y: 10), size: popover.intrinsicContentSize)
            host.addSubview(popover)
            return host
        }
    }

    @Test func buttonHidesWithoutStrainedMachines() {
        let button = SidebarHostPressureButton()
        #expect(button.isHidden)
        button.update([HostPressureWarning.Strained(environmentId: "a", label: "Studio", pressure: Self.full, kinds: [.disk])])
        #expect(!button.isHidden)
        button.update([])
        #expect(button.isHidden)
    }
}
