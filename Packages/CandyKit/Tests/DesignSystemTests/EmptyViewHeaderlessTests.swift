import AppKit
import Testing
@testable import DesignSystem

/// An empty state with no `EmptyHeader` (6316 PreviewEmptyState.tsx:37-51): `gap-6` joins the media's `mb-6` and the
/// description's `mt-1`, so it stands 48pt taller than the same state inside a header.
@MainActor @Suite struct EmptyViewHeaderlessTests {
    @Test func theRootGapSpacesEveryPart() {
        let message = "Type a URL above."
        let plain = EmptyView(title: "No preview yet", message: message, icon: .globe)
        let bare = EmptyView(title: "No preview yet", message: message, icon: .globe)
        bare.headerless = true
        #expect(bare.height(forWidth: 600) - plain.height(forWidth: 600) == 48)
    }
}
