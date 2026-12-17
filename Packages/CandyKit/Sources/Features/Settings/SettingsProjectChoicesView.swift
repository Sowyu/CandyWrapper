import AppKit
import DesignSystem

/// `SettingsScopeNotice inline target="project"` (6316 SettingsScopeNotice.tsx:93-170): a group of project rows, each
/// its icon, name and muted path on one baseline, and a chevron. Projects' "Your projects" section holds it.
final class SettingsProjectChoicesView: DSView, SettingsGroupRow {
    private let group: SettingsGroupView
    let count: Int

    init(context: SettingsPageContext) {
        let duplicates = Dictionary(grouping: context.scope.projectMenu, by: \.displayName)
        group = SettingsGroupView(rows: context.scope.projectMenu.map { project in
            ProjectChoice(project: project, secondary: Self.secondary(project, duplicates: duplicates[project.displayName, default: []].count,
                                                                          environments: context.scope.environments)) { [weak context] in
                context?.selectScope?(SettingsScopeSelection(machine: context?.scope.selection.machine, project: project.key))
            }
        })
        count = context.scope.projectMenu.count
        super.init(frame: .zero)
        addSubview(group)
    }

    /// Archived, then the machines when another project shares the name, then the path, joined by " · ".
    static func secondary(_ project: SettingsScopeProject, duplicates: Int, environments: [SettingsScopeEnvironment]) -> String {
        let machines = duplicates > 1
            ? project.members.compactMap { member in environments.first { $0.id == member.environmentId }?.label }.joined(separator: ", ") : ""
        return [machines, project.members.first?.workspaceRoot ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func height(forWidth width: CGFloat) -> CGFloat { group.height(forWidth: width) }

    override func layout() {
        super.layout()
        group.frame = bounds
    }

    /// `ITEM_ROW_CLASSNAME flex items-center gap-3`, 44pt.
    final class ProjectChoice: ControlView, SettingsGroupRow {
        private let icon: ProjectMonogramView
        let title: LabelView
        let detail: LabelView
        private let chevron = IconView(name: .chevronRight, size: 16, strokeColor: Themed.color(\.mutedForeground))

        init(project: SettingsScopeProject, secondary: String, selected: @escaping @MainActor @Sendable () -> Void) {
            icon = ProjectMonogramView(project.icon ?? ProjectIconSource(title: project.displayName, workspaceRoot: project.members.first?.workspaceRoot ?? ""))
            title = LabelView(project.displayName, font: DSFont.ui(14, weight: .medium))
            detail = LabelView(secondary, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            super.init(frame: .zero)
            title.lineHeight = 20
            detail.lineHeight = 16
            [icon, title, detail, chevron].forEach(addSubview)
            scalesWhenPressed = false
            action = selected
            setAccessibilityLabel(project.displayName)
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
