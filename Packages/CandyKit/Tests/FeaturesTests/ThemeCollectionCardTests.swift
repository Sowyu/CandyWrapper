import AppKit
import DesignSystem
import Testing
@testable import Features

/// A collection of saved themes shows as one card with a variant picker per appearance (ThemeSettings.tsx at 6360,
/// cases from ThemeImportDialog.browser.test.tsx #44807).
@MainActor
struct ThemeCollectionCardTests {
    private static let cat = ThemeDefinition.Collection(id: "acme.cat", label: "Catppuccin")
    private static func theme(_ label: String, _ appearance: ThemeAppearance, collection: ThemeDefinition.Collection? = cat) -> ThemeDefinition {
        ThemeDefinition(id: label.lowercased().replacingOccurrences(of: " ", with: "-"), label: label, appearance: appearance,
                        colors: [.accent: "#3b82f6", .canvas: appearance == .light ? "#ffffff" : "#000000"], collection: collection)
    }
    private static let variants = [theme("Catppuccin Latte", .light), theme("Catppuccin Mocha", .dark), theme("Catppuccin Frappe", .dark)]

    @Test(arguments: [
        (["Catppuccin Latte", "Catppuccin Mocha", "Catppuccin Frappe"], ["Latte", "Mocha", "Frappe"]),
        (["One Dark Pro", "One Dark Pro Flat"], ["Pro", "Pro Flat"]),
        (["Solo"], ["Solo"]),
        (["Same Name", "same name"], ["Name", "name"]),
        (["Foo", "Bar"], ["Foo", "Bar"]),
    ])
    func variantLabelsDropTheSharedWords(_ labels: [String], _ expected: [String]) {
        #expect(ThemeVariantNavigation.variantLabels(labels) == expected)
    }

    @Test func savedThemesGroupByCollectionInFirstSeenOrder() {
        let other = Self.theme("Plain", .dark, collection: nil)
        let groups = AppearanceSettingsView.collectionGroups([Self.variants[0], other, Self.variants[1], Self.variants[2]])
        #expect(groups.map { $0.map(\.label) } == [["Catppuccin Latte", "Catppuccin Mocha", "Catppuccin Frappe"], ["Plain"]])
    }

    private func picker(onSelect: @escaping @MainActor (Int, ThemeAppearance) -> Void = { _, _ in }) -> ThemeVariantPickerView {
        let labels = ThemeVariantNavigation.variantLabels(Self.variants.map(\.label))
        let options = Self.variants.enumerated().flatMap { i, t in
            ThemeCardDefinition(t).previews.map { ThemeVariantNavigation.Option(themeIndex: i, label: labels[i], activeModes: i == 1 ? [.dark] : [], preview: $0) }
        }
        let view = ThemeVariantPickerView(.init(collectionId: Self.cat.id, collectionLabel: Self.cat.label, options: options, onSelectAndUse: onSelect))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 80)
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test func triggersNameTheirVariantAndOptionCount() {
        let view = picker()
        let light = view.groups.first { $0.mode == .light }!, dark = view.groups.first { $0.mode == .dark }!
        #expect(light.trigger.accessibilityLabel() == "Use light variant, currently Latte")
        #expect(dark.trigger.accessibilityLabel() == "Choose dark variant, 2 options, currently Mocha")
        #expect(light.children.isEmpty)
        #expect(dark.children.map { $0.accessibilityLabel() } == ["Use Mocha for dark mode, currently active", "Use Frappe for dark mode"])
        // ±52 from the middle, 56pt, `top-2`.
        #expect(light.trigger.frame == NSRect(x: 150 - 52 - 28, y: 8, width: 56, height: 56))
        #expect(dark.trigger.frame == NSRect(x: 150 + 52 - 28, y: 8, width: 56, height: 56))
    }

    @Test func escapeClosesAnOpenFanBeforeSettings() {
        let view = picker()
        let dark = view.groups.first { $0.mode == .dark }!
        #expect(!view.takeRouteModalEscape())
        view.setOpen(.dark)
        #expect(dark.children.allSatisfy { $0.isOpen })
        #expect(dark.children[1].frame.origin == NSPoint(x: 150 + 52 + 34 - 14, y: 4 + 5))
        #expect(view.takeRouteModalEscape())
        #expect(view.openMode == nil)
        #expect(dark.children.allSatisfy { !$0.isOpen })
        // A one-option appearance has no fan, so Escape goes on to close Settings.
        view.setOpen(.light)
        #expect(!view.takeRouteModalEscape())
    }

    @Test func closedOptionsTakeNoClicks() {
        var picked: [(Int, ThemeAppearance)] = []
        let view = picker { picked.append(($0, $1)) }
        let option = view.groups.first { $0.mode == .dark }!.children[1]
        #expect(option.hitTest(NSPoint(x: option.frame.midX, y: option.frame.midY)) == nil)
        view.setOpen(.dark)
        option.performAction()
        #expect(picked.count == 1 && picked[0].0 == 2 && picked[0].1 == .dark)
    }

    @Test func removalGridEnablesRemoveOnlyWithATick() {
        var last: Set<String> = ["x"]
        let grid = ThemeRemovalGridView(themes: Self.variants) { last = $0 }
        grid.frame = NSRect(x: 0, y: 0, width: 400, height: grid.intrinsicContentSize.height)
        grid.layoutSubtreeIfNeeded()
        // Two rows of 112 with an 8pt gap.
        #expect(grid.intrinsicContentSize.height == 232)
        grid.tiles[2].performAction()
        #expect(last == ["catppuccin-frappe"])
        grid.tiles[2].performAction()
        #expect(last.isEmpty)
    }
}
