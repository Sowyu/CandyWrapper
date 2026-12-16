import AppKit
import DesignSystem
import T3Protocol

/// One agent a 6316 server asks about (`UsageAccessPrompt`, UsageAccessDialog.tsx:37-43).
public struct UsageAccessPrompt: Equatable, Sendable {
    public var environmentId: String
    /// Shown only when the prompt spans environments.
    public var environmentLabel: String
    public var instanceId: String
    public var driver: String
    /// The agent's name as the providers list names it.
    public var label: String

    public init(environmentId: String, environmentLabel: String, instanceId: String, driver: String, label: String) {
        self.environmentId = environmentId; self.environmentLabel = environmentLabel
        self.instanceId = instanceId; self.driver = driver; self.label = label
    }

    /// `promptKey`: environment and instance.
    public var key: String { environmentId + "\u{0}" + instanceId }
}

/// Builds the prompts from what each selected environment reports.
public enum UsageAccessPrompts {
    /// `resolveProviderInstanceDisplayName`: the provider's display name, else its driver's.
    static func label(instanceId: String, driver: String, providers: [ServerProvider]) -> String {
        let p = providers.first { $0.instanceId.rawValue == instanceId }
        if let name = p?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return UsageProviderLabels.driverLabel(p?.driver ?? driver)
    }

    /// UsagePage.tsx:242-249: every selected environment's `accessRequests`, in order.
    public static func fromSummaries(_ envs: [(id: String, label: String, requests: [UsageAccessRequest], providers: [ServerProvider])]) -> [UsageAccessPrompt] {
        envs.flatMap { e in
            e.requests.map { r in
                UsageAccessPrompt(environmentId: e.id, environmentLabel: e.label, instanceId: r.instanceId, driver: r.driver,
                                  label: label(instanceId: r.instanceId, driver: r.driver, providers: e.providers))
            }
        }
    }

    /// The Limits view reads no usage summary, so it asks for the agents whose limits say `needsUsageAccess`.
    public static func fromLimits(_ envs: [(id: String, label: String, providers: [ServerProvider])]) -> [UsageAccessPrompt] {
        envs.flatMap { e in
            e.providers.filter { $0.usageLimits?.needsUsageAccess == true }.map { p in
                UsageAccessPrompt(environmentId: e.id, environmentLabel: e.label, instanceId: p.instanceId.rawValue, driver: p.driver,
                                  label: label(instanceId: p.instanceId.rawValue, driver: p.driver, providers: e.providers))
            }
        }
    }
}

/// `UsageAccessQuestion` (6316 apps/web/src/components/usage/UsageAccessDialog.tsx:213-247, #43948): the Usage page's
/// content until every listed agent has an answer. A `max-w-sm` column centred in `min(34rem, 70vh)`: the title and
/// intro, a settings group per environment with a switch per agent (all on), then `Don't allow` and `Allow`.
/// Redesign draws the same parts through its own group, switch and button styles.
public final class UsageAccessQuestionView: DSView, SettingsGroupRow {
    public let prompts: [UsageAccessPrompt]
    /// Called with every prompt and the keys left switched on, or none for `Don't allow`.
    public var onAnswer: (([UsageAccessPrompt], Set<String>) -> Void)?
    public var isSaving = false { didSet { applyState() } }

    private var declined: Set<String> = []
    private let title = UsageStyle.label(UsageAccess.title, 20, .semibold, lineHeight: 27.5)
    private let intro = TextBlockView()
    private var groups: [(heading: LabelView?, group: SettingsGroupView)] = []
    private var switches: [(key: String, view: SwitchView)] = []
    let deny = ButtonView("Don't allow", variant: .outline)
    let allow = ButtonView("Allow")
    private var viewportHeight: CGFloat = 0

    public init(prompts: [UsageAccessPrompt]) {
        self.prompts = prompts
        super.init(frame: .zero)
        intro.text = UsageAccess.intro
        intro.font = DSFont.ui(14)
        intro.lineHeight = 20
        intro.color = Themed.color(\.mutedForeground)
        addSubview(title)
        addSubview(intro)
        var environments: [String] = []
        for p in prompts where !environments.contains(p.environmentId) { environments.append(p.environmentId) }
        for env in environments {
            let group = prompts.filter { $0.environmentId == env }
            let heading = environments.count > 1 ? UsageStyle.label(group[0].environmentLabel, 12, .medium, color: Themed.color(\.mutedForeground)) : nil
            let rows: [any SettingsGroupRow] = group.map { p in
                let row = UsageAccessAgentRow(prompt: p)
                row.toggle.onChange = { [weak self] on in self?.toggle(p.key, on) }
                switches.append((p.key, row.toggle))
                return row
            }
            let card = SettingsGroupView(rows: rows)
            if let heading { addSubview(heading) }
            addSubview(card)
            groups.append((heading, card))
        }
        addSubview(deny)
        addSubview(allow)
        deny.action = { [weak self] in guard let self else { return }; self.onAnswer?(self.prompts, []) }
        allow.action = { [weak self] in
            guard let self else { return }
            self.onAnswer?(self.prompts, Set(self.prompts.map(\.key)).subtracting(self.declined))
        }
        applyState()
    }

    private func toggle(_ key: String, _ on: Bool) {
        if on { declined.remove(key) } else { declined.insert(key) }
        applyState()
    }

    /// The keys still switched on.
    public var allowedKeys: Set<String> { Set(prompts.map(\.key)).subtracting(declined) }

    private func applyState() {
        deny.isEnabled = !isSaving
        // `noneSelected` disables Allow.
        allow.isEnabled = !isSaving && !allowedKeys.isEmpty
        for s in switches { s.view.isEnabled = !isSaving }
    }

    /// Sets the visible height the column centres in (`min-h-[min(34rem,70vh)]`).
    func setViewport(height: CGFloat) { viewportHeight = height }

    private func contentHeight(_ width: CGFloat) -> CGFloat {
        let w = min(width, 384)
        var h = title.intrinsicContentSize.height + 4 + intro.height(forWidth: w) + 20
        for (i, g) in groups.enumerated() {
            if let heading = g.heading { h += heading.intrinsicContentSize.height + 8 }
            h += g.group.height(forWidth: w) + (i < groups.count - 1 ? 16 : 0)
        }
        return h + 20 + allow.intrinsicContentSize.height
    }

    private var minHeight: CGFloat { min(544, viewportHeight * 0.7) }

    public func height(forWidth width: CGFloat) -> CGFloat { max(contentHeight(width), minHeight) }

    public override func layout() {
        super.layout()
        let w = min(bounds.width, 384)
        let x = (bounds.width - w) / 2
        var y = max(0, (bounds.height - contentHeight(bounds.width)) / 2)
        let th = title.intrinsicContentSize.height
        title.frame = NSRect(x: x, y: y, width: w, height: th)
        y += th + 4
        let ih = intro.height(forWidth: w)
        intro.frame = NSRect(x: x, y: y, width: w, height: ih)
        y += ih + 20
        for (i, g) in groups.enumerated() {
            if let heading = g.heading {
                let hh = heading.intrinsicContentSize.height
                heading.frame = NSRect(x: x + 4, y: y, width: w - 8, height: hh)
                y += hh + 8
            }
            let gh = g.group.height(forWidth: w)
            g.group.frame = NSRect(x: x, y: y, width: w, height: gh)
            y += gh + (i < groups.count - 1 ? 16 : 0)
        }
        y += 20
        let a = allow.intrinsicContentSize, d = deny.intrinsicContentSize
        allow.frame = NSRect(x: x + w - a.width, y: y, width: a.width, height: a.height)
        deny.frame = NSRect(x: allow.frame.minX - 8 - d.width, y: y, width: d.width, height: d.height)
    }
}

/// One agent: its icon, name and what a grant reads, then the switch (`px-3.5 py-3`, gap 12).
final class UsageAccessAgentRow: DSView, SettingsGroupRow {
    let toggle = SwitchView(isOn: true)
    private let icon: NSView
    private let name: LabelView
    private let reads = TextBlockView()

    init(prompt: UsageAccessPrompt) {
        icon = ProviderIcon.make(driver: prompt.driver, displayName: prompt.label, size: 16, color: Themed.color(\.foreground))
        name = UsageStyle.label(prompt.label, 14, .medium)
        super.init(frame: .zero)
        reads.text = UsageAccess.reads(driver: prompt.driver)
        reads.font = DSFont.ui(12)
        reads.lineHeight = 16
        reads.color = Themed.color(\.mutedForeground)
        toggle.setAccessibilityLabel(prompt.label)
        [icon, name, reads, toggle].forEach(addSubview)
    }

    private func textWidth(_ width: CGFloat) -> CGFloat { max(0, width - 28 - 16 - 12 - 12 - toggle.intrinsicContentSize.width) }

    func height(forWidth width: CGFloat) -> CGFloat {
        max(name.intrinsicContentSize.height + 2 + reads.height(forWidth: textWidth(width)), toggle.intrinsicContentSize.height) + 24
    }

    override func layout() {
        super.layout()
        let tw = textWidth(bounds.width)
        let nh = name.intrinsicContentSize.height, rh = reads.height(forWidth: tw)
        let textH = nh + 2 + rh
        let top = (bounds.height - textH) / 2
        icon.frame = NSRect(x: 14, y: (bounds.height - 16) / 2, width: 16, height: 16)
        name.frame = NSRect(x: 42, y: top, width: tw, height: nh)
        reads.frame = NSRect(x: 42, y: top + nh + 2, width: tw, height: rh)
        let s = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: bounds.width - 14 - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }
}
