import AppKit
import Testing
@testable import DesignSystem

@MainActor
struct TextareaViewTests {
    /// `<Textarea size="sm" rows={2}>`, the Workflows reason field: two 20px lines, 3px padding and the border,
    /// 48px as measured in the 6316 web app; without `rows` the size's `min-h-16.5` holds.
    @Test func rowsReplaceTheMinimumHeight() {
        let field = TextareaView(placeholder: "Reason", size: .sm)
        #expect(field.height(forWidth: 400) == 68)
        field.rows = 2
        #expect(field.height(forWidth: 400) == 48)
    }
}
