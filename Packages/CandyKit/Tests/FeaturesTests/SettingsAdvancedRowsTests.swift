import AppKit
import Testing
import T3Protocol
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

    /// MicrophoneOrderList.tsx's drag handle: a row dropped one row higher moves up one place.
    @Test func microphoneGripReorders() {
        let list = MicrophoneOrderListView(frame: NSRect(x: 0, y: 0, width: 600, height: 110))
        list.order = [.systemDefault, .device(id: "usb", label: "USB Mic"), .device(id: "built", label: "Built-in")]
        var saved: [SpeechMicrophones.Entry]?
        list.onChange = { saved = $0 }
        let rows = list.subviews.compactMap { $0 as? MicrophoneOrderListView.Row }
        rows[2].grip.onDrag?(-40)
        #expect(rows[2].lifted)
        rows[2].grip.onDrop?(-40)
        #expect(saved == [.systemDefault, .device(id: "built", label: "Built-in"), .device(id: "usb", label: "USB Mic")])
        // A small nudge lands where it started.
        saved = nil
        list.subviews.compactMap { $0 as? MicrophoneOrderListView.Row }[0].grip.onDrop?(10)
        #expect(saved == nil)
    }
}
