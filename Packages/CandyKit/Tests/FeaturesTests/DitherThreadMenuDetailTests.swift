import AppKit
import DesignSystem
import Testing
import T3Store
@testable import Features

/// A checked row with a detail line in Redesign's thread menu: one label with a check while it's on, and the line that says what it
/// does under it and as its tooltip.
@MainActor @Suite struct DitherThreadMenuDetailTests {
    @Test func aCheckedRowReadsTheSameEitherWayAndSaysWhatItDoes() {
        let detail = "Shows this thread in every window."
        for on in [false, true] {
            let built = DitherThreadMenu.items([ThreadMenuItem("archive", "Archive"),
                                                ThreadMenuItem("pin-everywhere", "Show everywhere", checked: on, detail: detail)],
                                               presets: [], openInNewTab: false) { _ in }
            let row = built.items.first { $0.title == "Show everywhere" }
            if case .checkbox(let checked)? = row?.kind { #expect(checked == on) } else { Issue.record("not a checkbox row") }
            #expect(row?.subtitle == detail)
            #expect(row?.tooltip == detail)
            #expect(row?.widensForSubtitle == true)
        }
        // Other rows keep their plain look.
        let plain = DitherThreadMenu.items([ThreadMenuItem("archive", "Archive")], presets: [], openInNewTab: false) { _ in }
        #expect(plain.items.first?.subtitle == nil)
    }

    /// The header menu's key bindings go in the shortcut column, after Redesign's own in-menu key, never under the label.
    @Test func keyBindingsSitInTheShortcutColumn() {
        var s = ThreadActionMenu.State()
        s.shortcutLabels = ["thread.pin": "⇧⌘P", "thread.settle": "⇧⌘S"]
        let built = DitherThreadMenu.items(ThreadActionMenu.items(s), presets: [], openInNewTab: false) { _ in }
        let pin = built.items.first { $0.title == "Pin" }
        let settle = built.items.first { $0.title == "Settle" }
        #expect(pin?.shortcut == "⇧⌘P" && pin?.subtitle == nil && pin?.tooltip == nil)
        #expect(settle?.shortcut == "S" && settle?.subtitle == nil)
    }
}
