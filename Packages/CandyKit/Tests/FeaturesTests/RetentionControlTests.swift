import AppKit
import Testing
@testable import DesignSystem
@testable import Features

/// StorageSettings.browser.test.tsx at 6360 (#49164, #49010): a typed age is a draft until Return or leaving the row.
@MainActor
struct RetentionControlTests {
    @Test func escapeDiscardsATypedAge() {
        let control = RetentionControl(label: "Archived threads")
        var saved: [Int?] = []
        control.onChange = { saved.append($0) }
        control.value = 30
        control.field.input.text = "45"
        #expect(control.field.hasDraft)
        #expect(control.field.takesEscape?() == true)
        #expect(control.field.text == "30")
        #expect(!control.field.hasDraft)
        // Nothing to discard: Escape goes on to close Settings.
        #expect(control.field.takesEscape?() == false)
        #expect(saved.isEmpty)
    }

    @Test func switchingOffDropsTheDraft() {
        let control = RetentionControl(label: "Archived threads")
        var saved: [Int?] = []
        control.onChange = { saved.append($0) }
        control.value = 30
        control.field.input.text = "2"
        control.toggle.onChange?(false)
        #expect(saved == [nil])
        #expect(control.field.text == "30")
        // Return outside any click commits as before.
        #expect(control.field.shouldCommit?(false) == true)
    }
}
