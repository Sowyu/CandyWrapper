import AppKit
import DesignSystem

/// `ScopeMenu` (6316 SettingsScopeSentence.tsx:206-474): a radio menu 288pt wide, or past six options a searchable
/// combobox 320pt wide. Rows show a second line, "Offline", a pin button and a check on the chosen row. Rows keep
/// the order they opened with while the menu stays open (`useOrderWhileOpen`), so a pin doesn't move a row away.
@MainActor
final class ScopeMenu {
    typealias Option = SettingsScopeAxis.Option

    struct All {
        var label: String
        var icon: IconName?
    }

    static let allValue = "all"

    /// The open scope menu the pin shortcut works on (`handleHighlightedPinKeyDown`).
    private(set) static weak var current: ScopeMenu?

    private weak var trigger: NSView?
    private let all: All?
    private let value: () -> String
    private let options: () -> [Option]
    private let leading: (Option) -> NSView?
    private let searchLabel: String
    private let onChange: (String) -> Void
    private let onPin: ((String, Bool) -> Void)?
    private weak var menu: MenuPopupView?
    private var order: [String]?
    private var query = ""
    /// Pins flipped while open, shown before the catalog write comes back.
    private var pinOverrides: [String: Bool] = [:]
    private var slots: [String: ProjectPinSlot] = [:]

    init(trigger: NSView, all: All?, value: @escaping () -> String, options: @escaping () -> [Option], leading: @escaping (Option) -> NSView?,
         searchLabel: String, onChange: @escaping (String) -> Void, onPin: ((String, Bool) -> Void)? = nil) {
        self.trigger = trigger; self.all = all; self.value = value; self.options = options; self.leading = leading
        self.searchLabel = searchLabel; self.onChange = onChange; self.onPin = onPin
    }

    var isOpen: Bool { menu?.window != nil }

    /// The options in the order they opened with, with local pin flips.
    private func ordered() -> [Option] {
        let current = options().map { o -> Option in
            var o = o
            if let flip = pinOverrides[o.value] { if o.pinned == flip { pinOverrides[o.value] = nil } else { o.pinned = flip } }
            return o
        }
        let kept = SettingsScopeAxis.keepOrder(current, order)
        order = (order ?? []) + kept.map(\.value).filter { !(order ?? []).contains($0) }
        return kept
    }

    private var usesCombobox = false

    func open() {
        guard let trigger, let host = trigger.popupHost else { return }
        order = nil; query = ""; pinOverrides = [:]
        let first = ordered()
        usesCombobox = first.count > SettingsScopeAxis.comboboxThreshold
        let menu = MenuPopupView(items: [], style: usesCombobox ? .combobox : .menu)
        menu.fixedWidth = usesCombobox ? 320 : 288 + 2 * MenuPopupView.inset
        menu.onHighlight = { [weak self] i in self?.revealPin(i) }
        if usesCombobox {
            menu.maximumHeight = 368 // `max-h-[min(var(--available-height),23rem)]`
            menu.autoHighlight = true
            menu.emptyText = "No matches found."
            menu.search = MenuSearch(placeholder: searchLabel) { [weak self] text in
                guard let self else { return [] }
                self.query = text
                return self.items(self.ordered())
            }
        } else {
            menu.setItems(items(first))
        }
        menu.hostPopup = host.open(menu, trigger: trigger, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4, fallbackAxisSide: .none),
                                   swallowsOutsideClick: true)
        self.menu = menu
        Self.current = self
        let chosen = menu.items.firstIndex { $0.isRadioChecked }
        if usesCombobox { menu.highlightOnOpen(chosen) } else if NSApp.currentEvent?.type == .keyDown { menu.highlightedIndex = chosen ?? 0 }
    }

    /// The scope changed under the open menu (a pin landed): rows update in place and keep their order.
    func refresh() {
        guard let menu, isOpen else { return }
        let highlighted = menu.highlightedIndex.flatMap { value(at: $0) }
        let reposition = menu.items.count
        menu.setItems(items(ordered()))
        if let highlighted { menu.highlightedIndex = menu.items.indices.first { value(at: $0) == highlighted } }
        if reposition != menu.items.count { menu.reposition() }
    }

    private var values: [String?] = []
    private func value(at i: Int) -> String? { values.indices.contains(i) ? values[i] : nil }

    private func items(_ ordered: [Option]) -> [MenuItem] {
        let chosen = value()
        var items: [MenuItem] = []
        var values: [String?] = []
        slots = [:]
        func add(_ item: MenuItem, _ value: String?) { items.append(item); values.append(value) }
        let shown = usesCombobox ? ordered.filter { SettingsScopeAxis.matches($0, query) } : ordered
        let needle = query.trimmingCharacters(in: .whitespaces)
        if let all, !usesCombobox || SettingsScopeAxis.matches(Option(value: Self.allValue, label: all.label), query) {
            var item = MenuItem.radio(all.label, checked: chosen == Self.allValue)
            item.icon = all.icon
            item.checkMark = true
            item.closesOnClick = true
            item.action = { [weak self] in self?.onChange(Self.allValue) }
            add(item, Self.allValue)
            if !usesCombobox { add(.separator, nil) }
        }
        // `isPinnedSectionBoundary`: one rule after the pinned run, and none while a query filters the rows.
        let boundary = ordered.first?.pinned == true ? ordered.firstIndex { $0.pinned != true } : nil
        for (i, o) in shown.enumerated() {
            if let boundary, boundary > 0, needle.isEmpty, i == boundary { add(.separator, nil) }
            var item = MenuItem.radio(o.label, checked: chosen == o.value)
            item.checkMark = true
            item.closesOnClick = true
            if !o.secondary.isEmpty { item.subtitle = o.secondary }
            if o.offline { item.trailingDetail = "Offline" }
            if leading(o) != nil {
                let make = leading
                item.leading = { make(o) ?? NSView() }
                item.leadingSize = 14
            }
            if let pinned = o.pinned, onPin != nil {
                let value = o.value
                item.accessory = { [weak self] in
                    let slot = ProjectPinSlot(name: o.label, pinned: pinned)
                    slot.onToggle = { self?.togglePin(value) }
                    self?.slots[value] = slot
                    return slot
                }
                item.accessoryWidth = 24
            }
            let value = o.value
            item.action = { [weak self] in self?.onChange(value) }
            add(item, o.value)
        }
        self.values = values
        return items
    }

    private func revealPin(_ i: Int?) {
        let v = i.flatMap { value(at: $0) }
        for (key, slot) in slots { slot.revealed = key == v }
    }

    private func togglePin(_ value: String) {
        guard let option = ordered().first(where: { $0.value == value }), let pinned = option.pinned else { return }
        pinOverrides[value] = !pinned
        onPin?(value, !pinned)
        refresh()
    }

    /// The pin shortcut on the highlighted row. True when it took the key.
    static func pinHighlighted() -> Bool {
        guard let menu = current, menu.isOpen, let i = menu.menu?.highlightedIndex, let value = menu.value(at: i),
              menu.ordered().first(where: { $0.value == value })?.pinned != nil, menu.onPin != nil else { return false }
        menu.togglePin(value)
        return true
    }
}

private extension MenuItem {
    var isRadioChecked: Bool { if case .radio(true) = kind { true } else { false } }
}
