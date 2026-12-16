import AppKit
import DesignSystem
import T3Protocol

/// What an MCP sign-in notice offers besides Sign in (6316 McpSignInCard.tsx, McpSignInAction.tsx:44-112).
struct McpNoticeState: Hashable {
    enum Offer: Hashable { case turnOff, dontAsk }
    /// `mcpSignIn.requested`: the notice draws as a card until the server signs in.
    var card = false
    var icon: String?
    var summary: String?
    /// The agent's own server, already turned off for T3's sessions.
    var turnedOff = false
    var offer: Offer?

    static func make(server: String, requested: Bool, listed: McpGatewayServer?, settings: [String: JSONValue]?, canWrite: Bool) -> McpNoticeState {
        var s = McpNoticeState(card: requested, icon: listed?.icon, summary: listed?.summary)
        guard let settings else { return s }
        s.turnedOff = McpServerNames.isAgentServerOff(settings, server)
        guard canWrite, !s.turnedOff else { return s }
        // Codex config overrides split keys on every dot, so a dotted name can't be turned off there.
        if !McpServerNames.isT3Server(settings, server), !server.contains(".") { s.offer = .turnOff }
        else if let dismissed = settings["dismissedMcpSignIns"]?.arrayValue, !dismissed.contains(.string(server)) { s.offer = .dontAsk }
        return s
    }
}

/// `McpSignInCard` (McpSignInCard.tsx:90-114): `rounded-xl border border-border/60 bg-card p-4`, `flex-col gap-3`; a 36pt
/// tile (`rounded-lg border bg-background`) with the 20pt server icon, "Sign in to <server>" (14 medium) over its address
/// (12 muted), an xs "Sign in", then "The agent needs this sign-in…" (14 muted). Redesign draws it as its own card.
final class McpSignInCardView: DSView {
    private let box = BoxView()
    private let tile = BoxView()
    private var icon: McpServerIconView
    private let title = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let summary = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let body = TextBlockView("The agent needs this sign-in to use the server. You'll finish it in your browser.",
                                     font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.mutedForeground))
    let button = ButtonView("Sign in", size: .xs)
    private var iconSource: String?

    override init(frame: NSRect) {
        icon = McpServerIconView(icon: nil, command: false, dimmed: false, size: 20)
        super.init(frame: frame)
        title.lineHeight = 20
        summary.lineHeight = 16
        [box, tile, icon, title, summary, button, body].forEach(addSubview)
        applyStyle()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var dither: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    private var pad: CGFloat { dither ? RedesignTokens.Space.m : 16 }
    private var gap: CGFloat { dither ? RedesignTokens.Space.s : 12 }

    func configure(server: String, icon source: String?, summary text: String?, action: @escaping @MainActor () -> Void) {
        title.text = "Sign in to \(server)"
        summary.text = text ?? ""
        summary.isHidden = text?.isEmpty ?? true
        button.action = action
        button.setAccessibilityLabel("Sign in to \(server)")
        if source != iconSource {
            iconSource = source
            icon.removeFromSuperview()
            icon = McpServerIconView(icon: source, command: false, dimmed: false, size: 20)
            addSubview(icon)
        }
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyStyle() }

    private func applyStyle() {
        var card = BoxStyle(), t = BoxStyle()
        if dither {
            card.radius = RedesignTokens.Card.radius; card.fill = RedesignTokens.Card.fill; card.border = RedesignTokens.Card.border
            t.radius = RedesignTokens.Radius.control; t.fill = Themed.color(\.background); t.border = RedesignTokens.Card.border
        } else {
            card.radius = 12; card.fill = Themed.color(\.card); card.border = Themed.color(\.border, 0.6)
            t.radius = 8; t.fill = Themed.color(\.background); t.border = Themed.color(\.border, 0.6)
        }
        box.boxStyle = card
        tile.boxStyle = t
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { pad + 36 + gap + body.height(forWidth: max(0, width - 2 * pad)) + pad }

    override func layout() {
        super.layout()
        box.frame = bounds
        let inner = bounds.width - 2 * pad
        tile.frame = NSRect(x: pad, y: pad, width: 36, height: 36)
        icon.frame = NSRect(x: pad + 8, y: pad + 8, width: 20, height: 20)
        let b = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - pad - b.width, y: pad + (36 - b.height) / 2, width: b.width, height: b.height)
        let textX = pad + 36 + 12, textW = max(0, button.frame.minX - 12 - textX)
        let textH: CGFloat = summary.isHidden ? 20 : 20 + 2 + 16
        title.frame = NSRect(x: textX, y: pad + (36 - textH) / 2, width: textW, height: 20)
        summary.frame = NSRect(x: textX, y: title.frame.maxY + 2, width: textW, height: 16)
        body.frame = NSRect(x: pad, y: pad + 36 + gap, width: inner, height: body.height(forWidth: inner))
    }
}
