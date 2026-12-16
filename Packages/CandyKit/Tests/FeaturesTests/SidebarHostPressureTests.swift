import AppKit
import Testing
import T3Protocol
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

    @Test func buttonHidesWithoutStrainedMachines() {
        let button = SidebarHostPressureButton()
        #expect(button.isHidden)
        button.update([HostPressureWarning.Strained(environmentId: "a", label: "Studio", pressure: Self.full, kinds: [.disk])])
        #expect(!button.isHidden)
        button.update([])
        #expect(button.isHidden)
    }
}
