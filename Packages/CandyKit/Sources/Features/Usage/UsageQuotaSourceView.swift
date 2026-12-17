import AppKit
import DesignSystem
import T3Protocol

/// An `http` hub's quota accounts on Usage > Limits (UsageLimitsPooled.tsx:856-885 at 6360): a `rounded-xl border p-4`
/// card with the hub's name, then each account's name over its windows, `X% left · resets in` at the right.
final class UsageQuotaSourceView: DSView, SettingsGroupRow {
    private let decoration = BoxDecorationLayer()
    private let title: LabelView
    /// Per account: its heading and its windows' (label, figure) rows.
    private var accounts: [(LabelView, [(LabelView, LabelView)])] = []

    init(_ source: UsageLimitsLogic.QuotaSource, nowMs: Int64) {
        title = UsageStyle.label(source.label, 14, .medium)
        super.init(frame: .zero)
        decoration.host = self
        layer?.addSublayer(decoration)
        title.truncates = true
        addSubview(title)
        let showUsed = UsageStyle.showUsed
        for account in source.accounts.prefix(50) {
            let heading = UsageStyle.label(account.label, 14, .medium)
            heading.truncates = true
            addSubview(heading)
            let rows = account.windows.prefix(20).map { w -> (LabelView, LabelView) in
                let remaining = UsageLimitsLogic.remainingPercent(w)
                let figure = showUsed ? "\(UsageLimitsLogic.displayPercent(remaining, showUsed: true))% used" : "\(remaining)% left"
                let reset = UsageLimitsLogic.resetsIn(w, nowMs: nowMs).map { " · \($0)" } ?? ""
                let name = UsageStyle.label(w.label, 14, color: Themed.color(\.mutedForeground))
                name.truncates = true
                let value = UsageStyle.label(figure + reset, 14, color: Themed.color(\.mutedForeground))
                addSubview(name)
                addSubview(value)
                return (name, value)
            }
            accounts.append((heading, rows))
        }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        var box = BoxStyle()
        box.radius = 12
        box.border = Themed.color(\.border)
        decoration.boxStyle = box
    }

    /// `p-4`, the 20pt title, then `space-y-3` between it and each account; an account is `space-y-1` lines of 20.
    func height(forWidth width: CGFloat) -> CGFloat {
        16 + 20 + accounts.reduce(0) { h, a in h + 12 + 20 + CGFloat(a.1.count) * (4 + 20) } + 16
    }

    override func layout() {
        super.layout()
        decoration.layout(boxSize: bounds.size)
        let w = bounds.width - 32
        title.frame = NSRect(x: 16, y: 16, width: w, height: 20)
        var y: CGFloat = 36
        for (heading, rows) in accounts {
            y += 12
            heading.frame = NSRect(x: 16, y: y, width: w, height: 20)
            y += 20
            for (name, value) in rows {
                y += 4
                // `flex justify-between gap-3`: the figure keeps its width, the label truncates.
                let vw = min(w, ceil(value.textWidth) + 1)
                value.frame = NSRect(x: 16 + w - vw, y: y, width: vw, height: 20)
                name.frame = NSRect(x: 16, y: y, width: max(0, w - vw - 12), height: 20)
                y += 20
            }
        }
    }
}
