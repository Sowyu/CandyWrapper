import AppKit
import DesignSystem

/// `SettingsScopeNotice` (6316 SettingsScopeNotice.tsx:36-194): an optional muted line (`space-y-3`), then a group of
/// rows, each its icon, name and muted secondary text on one baseline, and a chevron. `target="project"` lists
/// projects (Projects' "Your projects"), `target="environment"` environments with their addresses.
final class SettingsProjectChoicesView: DSView, SettingsGroupRow {
    private let group: SettingsGroupView
    private let message: TextBlockView?
    let count: Int

    init(context: SettingsPageContext) {
        let duplicates = Dictionary(grouping: context.scope.projectMenu, by: \.displayName)
        group = SettingsGroupView(rows: context.scope.projectMenu.map { project in
            let icon = ProjectMonogramView(project.icon ?? ProjectIconSource(title: project.displayName, workspaceRoot: project.workspaceRoot))
            return ProjectChoice(icon: icon, label: project.displayName,
                                 secondary: Self.secondary(project, duplicates: duplicates[project.displayName, default: []].count,
                                                           environments: context.scope.environments)) { [weak context] in
                context?.selectScope?(SettingsScopeSelection(machine: context?.scope.selection.machine, project: project.key))
            }
        })
        count = context.scope.projectMenu.count
        message = nil
        super.init(frame: .zero)
        addSubview(group)
    }

    /// `target="environment"`: every environment, or the `eligible` ones, each with its address.
    init(environmentsIn context: SettingsPageContext, message: String?, eligible: Set<String>? = nil) {
        let all = context.scope.environments
        let listed = all.filter { eligible?.contains($0.id) ?? true }
        group = SettingsGroupView(rows: listed.map { e in
            let l = SettingsScopeAxis.environmentLabels(e, all)
            let icon = EnvironmentMachineIcon.view(e.machine, size: 16, color: Themed.color(\.mutedForeground))
            return ProjectChoice(icon: icon, label: l.primary, secondary: l.secondary.isEmpty ? SettingsScopeAxis.environmentAddress(e) : l.secondary) {
                [weak context] in context?.selectScope?(SettingsScopeSelection(machine: e.id))
            }
        })
        count = listed.count
        self.message = message.map { text in
            let t = TextBlockView()
            t.text = text
            t.font = DSFont.ui(14)
            t.lineHeight = 20
            t.color = Themed.color(\.mutedForeground)
            return t
        }
        super.init(frame: .zero)
        if let line = self.message { addSubview(line) }
        addSubview(group)
    }

    /// Archived, then the machines when another project shares the name, then the path, joined by " · ".
    static func secondary(_ project: SettingsScopeProject, duplicates: Int, environments: [SettingsScopeEnvironment]) -> String {
        let machines = duplicates > 1 ? SettingsScopeAxis.projectMachines(project, environments) : []
        return ((project.archived ? ["Archived"] : []) + machines + [project.workspaceRoot]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The line's height plus `space-y-3`, or 0 without one. `px-3 sm:px-4`.
    private func messageHeight(_ width: CGFloat) -> CGFloat { message.map { $0.height(forWidth: max(0, width - 32)) + 12 } ?? 0 }

    func height(forWidth width: CGFloat) -> CGFloat { messageHeight(width) + group.height(forWidth: width) }

    override func layout() {
        super.layout()
        let top = messageHeight(bounds.width)
        message?.frame = NSRect(x: 16, y: 0, width: max(0, bounds.width - 32), height: max(0, top - 12))
        group.frame = NSRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
    }

    /// `ITEM_ROW_CLASSNAME flex items-center gap-3`, 44pt.
    final class ProjectChoice: ControlView, SettingsGroupRow {
        private let icon: NSView
        let title: LabelView
        let detail: LabelView
        private let chevron = IconView(name: .chevronRight, size: 16, strokeColor: Themed.color(\.mutedForeground))

        init(icon: NSView, label: String, secondary: String, selected: @escaping @MainActor @Sendable () -> Void) {
            self.icon = icon
            title = LabelView(label, font: DSFont.ui(14, weight: .medium))
            detail = LabelView(secondary, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            super.init(frame: .zero)
            title.lineHeight = 20
            detail.lineHeight = 16
            [icon, title, detail, chevron].forEach(addSubview)
            scalesWhenPressed = false
            action = selected
            setAccessibilityLabel(label)
        }

        func height(forWidth width: CGFloat) -> CGFloat { 44 }
        override func updateLayer() {
            layer?.backgroundColor = state.hoverOrPressed ? Themed.color(\.accent, 0.5).cgColor(in: self) : nil
            layer?.borderWidth = state.focusVisible ? 2 : 0
            layer?.borderColor = Themed.color(\.ring).cgColor(in: self)
        }
        override func layout() {
            super.layout()
            icon.frame = NSRect(x: 16, y: (bounds.height - 16) / 2, width: 16, height: 16)
            // `flex-1 items-baseline gap-2`: the name keeps its width up to what leaves 64pt (`min-w-16`) for the path.
            let room = max(0, bounds.width - 44 - 12 - 16 - 16)
            let nameWidth = detail.text.isEmpty ? room : min(ceil(title.textWidth), max(0, room - 8 - 64))
            title.frame = NSRect(x: 44, y: 12, width: nameWidth, height: 20)
            // A 12pt line in a 16pt box sits 2.75pt lower than a 14pt one in a 20pt box shares its baseline.
            detail.frame = NSRect(x: 44 + nameWidth + 8, y: 12 + 2.75, width: max(0, room - nameWidth - 8), height: 16)
            chevron.frame = NSRect(x: bounds.width - 32, y: (bounds.height - 16) / 2, width: 16, height: 16)
        }
    }
}
