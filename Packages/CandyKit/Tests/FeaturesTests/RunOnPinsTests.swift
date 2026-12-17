import Foundation
import Testing
import DesignSystem
@testable import Features

/// Pins in the Run on picker (BranchToolbarEnvironmentSelector.tsx, useLogicalProjectEnvironments.ts and
/// useEnvironmentPin.ts at 6360; fc22f5ffed #49884).
@MainActor
struct RunOnPinsTests {
    static let options = [
        RunOnOption(environmentId: "b", label: "Box", machine: "server"),
        RunOnOption(environmentId: "here", label: "This Mac", machine: "laptop"),
        RunOnOption(environmentId: "a", label: "Attic", machine: "server", pinned: true),
    ]

    @Test func pinnedFirstThenThisMachineThenByLabel() {
        #expect(RunOnOption.ordered(Self.options, primaryId: "here").map(\.environmentId) == ["a", "here", "b"])
        #expect(RunOnOption.ordered(Self.options, primaryId: nil).map(\.environmentId) == ["a", "b", "here"])
    }

    /// One rule after the leading pinned run (`isPinnedSectionBoundary`), and a pin slot per row.
    @Test func listSeparatesThePinnedRun() {
        let control = RunOnControl()
        control.onPin = { _, _ in }
        control.options = RunOnOption.ordered(Self.options, primaryId: "here")
        let kinds = control.listItems().map { item -> String in
            switch item.kind { case .separator: "-"; case .label: "L"; default: item.accessory == nil ? "x" : "p" }
        }
        #expect(kinds == ["L", "p", "-", "p", "p"])
        control.options = Self.options.map { var o = $0; o.pinned = false; return o }
        #expect(!control.listItems().contains { if case .separator = $0.kind { true } else { false } })
    }

    /// Without a pin handler the rows carry no pin, as before.
    @Test func noPinsWithoutAHandler() {
        let control = RunOnControl()
        control.options = Self.options
        #expect(control.listItems().allSatisfy { $0.accessory == nil })
    }
}
