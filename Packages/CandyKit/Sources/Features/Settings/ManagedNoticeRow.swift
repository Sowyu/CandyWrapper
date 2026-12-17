import AppKit
import DesignSystem
import T3Protocol

/// `ManagedByOrganization` (ManagedPolicy.tsx:40-71 at 6360) in its `px-3 py-2 sm:px-4` box: the building mark and
/// "This environment is managed by {organization}.", muted `text-xs leading-relaxed`, then "Get help" when the policy
/// names a support page.
final class ManagedNoticeRow: DSView, SettingsGroupRow {
    private let icon = IconView(name: .building, size: 14, strokeColor: Themed.color(\.mutedForeground))
    private let label = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let help = DiagnosisLinkView("Get help", color: \.foreground)
    private var supportURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = 19.5
        help.action = { [weak self] in if let url = self?.supportURL { NSWorkspace.shared.open(url) } }
        for v in [icon, label, help] as [NSView] { addSubview(v) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(_ policy: ManagedPolicy) {
        label.text = policy.managedByLine
        supportURL = policy.supportURL
        help.isHidden = policy.supportURL == nil
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(policy.managedByLine)
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { 8 + 19.5 + 8 }

    override func layout() {
        super.layout()
        let inset: CGFloat = bounds.width >= 640 ? 16 : 12
        // `mt-0.5 size-3.5`, `gap-2`.
        icon.frame = NSRect(x: inset, y: 8 + 2.75, width: 14, height: 14)
        let x = inset + 14 + 8
        let room = max(0, bounds.width - inset - x)
        let helpWidth = help.isHidden ? 0 : help.intrinsicContentSize.width + 4
        let textWidth = min(ceil(label.textWidth) + 1, max(0, room - helpWidth))
        label.frame = NSRect(x: x, y: 8, width: textWidth, height: 19.5)
        // The text's own line box, so the underline 4 pt under the baseline stays inside the link.
        help.frame = NSRect(x: x + textWidth + 4, y: 8, width: help.intrinsicContentSize.width, height: 19.5)
    }
}
