import Testing
import T3Protocol
@testable import Features

/// keybindings.test.ts and KeybindingsSettings.logic.test.ts at 6360 (#47126).
struct KeyStrokeLayoutTests {
    @Test func aLetterKeyThatTypesASymbolKeepsItsLetter() {
        // A custom layout types "." on H (key code 4) while Period (47) still types ".".
        let custom: (UInt16) -> String? = { [47: ".", 43: ",", 13: "w"][$0] }
        #expect(KeyStroke.duplicateSymbolLetterKey(".", keyCode: 4, layout: custom) == "h")
        // The symbol's own key stays the symbol.
        #expect(KeyStroke.duplicateSymbolLetterKey(".", keyCode: 47, layout: custom) == nil)
        // Dvorak types "," on W and "w" on Comma: no second key, so "," stays.
        let dvorak: (UInt16) -> String? = { [43: "w", 13: ","][$0] }
        #expect(KeyStroke.duplicateSymbolLetterKey(",", keyCode: 13, layout: dvorak) == nil)
        // An ordinary letter never asks the layout.
        #expect(KeyStroke.duplicateSymbolLetterKey("h", keyCode: 4, layout: { _ in Issue.record("asked"); return nil }) == nil)
    }
}
