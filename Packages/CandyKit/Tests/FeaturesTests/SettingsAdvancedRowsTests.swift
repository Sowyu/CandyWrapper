import AppKit
import Testing
@testable import Features

/// The in-card Advanced fold (AdvancedSettings.tsx:31-41).
@MainActor
struct SettingsAdvancedRowsTests {
    /// A row its page hides, like Translate for a model that can't translate, stays hidden and takes no height
    /// when the fold opens. Opening the fold once showed it as an empty row.
    @Test func openingKeepsRowsThePageHid() {
        let shown = SettingsAdvancedGroupHeader("Microphone"), hidden = SettingsAdvancedGroupHeader("Cleanup")
        hidden.isHidden = true
        let fold = SettingsAdvancedRows(rows: [shown, hidden])
        #expect(fold.height(forWidth: 600) == 40)
        fold.setOpen(true)
        #expect(hidden.isHidden)
        #expect(fold.height(forWidth: 600) == 40 + 1 + shown.height(forWidth: 600))
        hidden.isHidden = false
        #expect(fold.height(forWidth: 600) == 40 + 2 + shown.height(forWidth: 600) + hidden.height(forWidth: 600))
        fold.setOpen(false)
        #expect(!hidden.isHidden && fold.height(forWidth: 600) == 40)
    }
}
