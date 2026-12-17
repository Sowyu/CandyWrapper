import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// A palette thread row's pull request number (`ThreadSearchPullRequestNumber`, 6347 ThreadStatusIndicators.tsx,
/// #53569, #55228, #55268): the pull request the query names, else the thread's current one when its terms match.
/// A named pull request outside the linked group shows alone, without the group's state or count.
public struct PalettePullRequestNumber: Equatable, Sendable {
    public var number: Int
    /// `+n` after the number: the stack's other layers or the other linked pull requests.
    public var more: Int
    /// nil is `text-muted-foreground`: no known state.
    public var tone: PullRequestStateTone?
    public var label: String

    @MainActor public static func make(_ thread: ThreadShell, query: String) -> PalettePullRequestNumber? {
        let named = PaletteScoring.findNamedThreadPullRequest(PaletteScoring.foldSearchQuery(query), PaletteScoring.searchPullRequests(thread))
        guard named != nil || PaletteSearch.pullRequestMatches(ThreadPullRequests.searchTerms(thread), query: query) else { return nil }
        func names(_ url: String) -> Bool { named.map { PaletteScoring.referencesNameLink($0.references, url) } ?? false }
        let links = ThreadPullRequests.visible(thread.pullRequests ?? [])
        let badge = ThreadPullRequests.badge(links)
        let current = ThreadPullRequests.current(links)
        // Stored references already carry a number, so the badge shows before details load.
        let stored: (number: Int, url: String)? = current.map { ($0.number, $0.url) }
            ?? [thread.linkedPullRequest, thread.shownBranchPullRequest].compactMap { $0 }.first { r in
                named != nil ? names(r.url) : PaletteSearch.pullRequestMatches(["#\(r.number)", "\(r.repository)#\(r.number)", r.url], query: query)
            }.map { ($0.number, $0.url) }
        guard let number = named?.number ?? stored?.number else { return nil }
        let matchesCurrent = named == nil || stored.map { names($0.url) } == true
        // A branch pull request can match without belonging to the linked group, even at the same number.
        let inGroup = matchesCurrent || links.contains { names($0.url) }
        let url = matchesCurrent ? stored?.url : named?.references.first { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
        let snapshot = matchesCurrent ? current?.snapshot : nil
        let status = snapshot.map { PullRequestStateTone(state: $0.state.rawValue, isDraft: $0.isDraft) }
        let lead = status.map { "PR #\(number) - \($0.label)" + (snapshot.map { ": \($0.title)" } ?? "") } ?? "PR #\(number), status pending"
        if inGroup, let badge {
            let aggregate = PullRequestStateTone(rawValue: badge.state) ?? .open
            switch badge.kind {
            case .stack(let layers):
                // Only stacks name the number in their label.
                return .init(number: number, more: layers - 1, tone: aggregate,
                             label: "#\(number), Stack of \(layers) pull requests, \(aggregate.label.lowercased())")
            case .pullRequest(let others) where others > 0:
                guard url != nil else { return nil }
                return .init(number: number, more: others, tone: aggregate,
                             label: "\(lead), and \(others) more linked; overall \(aggregate.label.lowercased())")
            default: break
            }
        }
        guard url != nil else { return nil }
        return .init(number: number, more: 0, tone: status, label: lead)
    }
}

/// The number on a palette thread row: `#n` in mono, `+n` at 60%, `text-xs tabular-nums` in the state's tone.
/// The row is the button, so this only draws.
public final class PalettePullRequestNumberView: DSView {
    private let number = LabelView("", font: DSFont.mono(12))
    private let more = LabelView("", font: DSFont.ui(12))
    private let tone: PullRequestStateTone?
    private let settled: Bool

    public init(_ badge: PalettePullRequestNumber, settled: Bool) {
        tone = badge.tone
        self.settled = settled
        super.init(frame: .zero)
        number.text = "#\(badge.number)"
        more.text = badge.more > 0 ? "+\(badge.more)" : ""
        more.isHidden = badge.more == 0
        for l in [number, more] { l.lineHeight = 16; addSubview(l) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(badge.label)
        restyle()
    }

    public required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private var numberWidth: CGFloat { ceil(number.textWidth) + 1 }
    public override var intrinsicContentSize: NSSize {
        NSSize(width: numberWidth + (more.isHidden ? 0 : 2 + ceil(more.textWidth) + 1), height: 16)
    }

    public override func layout() {
        super.layout()
        number.frame = NSRect(x: 0, y: 0, width: numberWidth, height: 16)
        more.frame = NSRect(x: numberWidth + 2, y: 0, width: max(0, bounds.width - numberWidth - 2), height: 16)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    private func restyle() {
        let color = settled ? Themed.color(\.contrastSecondaryLabel) : tone.map(PullRequestStyle.color) ?? Themed.color(\.contrastMutedForeground)
        number.color = color
        more.color = color.withAlphaComponent(color.alphaComponent * 0.6)
    }
}
