import AppKit
import DesignSystem
import T3Protocol

/// `useHostedFilterOptions` (6360 PullRequestListFilters.tsx:300-317) for one open Author or Labels
/// submenu: the query goes to the host 250 ms after the typing stops, and until the answer for the
/// current text arrives the host's rows are empty and the search is busy. Answers are remembered across
/// searches, so a choice found earlier keeps its color (#43862, #43918).
@MainActor
final class HostedFilterSearch {
    static let debounce: Duration = .milliseconds(250)

    let kind: String
    let maxLength: Int
    let reload = MenuSearchReload()
    private let search: ((String, String) async throws -> PullRequestFilterOptions)?
    private var typed: String?
    private var sent: String?
    private var answer = PullRequestFilterOptions()
    private var failed = false
    private var task: Task<Void, Never>?
    private(set) var seenLabels: [PullRequestLabel] = []
    private(set) var seenAuthors: [PullRequestActor] = []

    init(kind: String, maxLength: Int = 100, search: ((String, String) async throws -> PullRequestFilterOptions)?) {
        self.kind = kind; self.maxLength = maxLength; self.search = search
    }

    deinit { task?.cancel() }

    /// The host's rows for `query`, asking for them when the text changed.
    func answer(for query: String) -> (labels: [PullRequestLabel], authors: [PullRequestActor], pending: Bool, failed: Bool) {
        let text = String(query.trimmingCharacters(in: .whitespaces).prefix(maxLength))
        if text != typed { ask(text) }
        guard sent == text else { return ([], [], true, false) }
        return (answer.labels, answer.authors, false, failed)
    }

    private func ask(_ text: String) {
        typed = text
        task?.cancel()
        guard let search else { sent = text; answer = PullRequestFilterOptions(); failed = false; return }
        let kind = kind
        // The first read, with no query, goes at once, as `useDebouncedValue` starts with its value.
        let wait = sent == nil && text.isEmpty ? nil : Self.debounce
        task = Task { [weak self] in
            if let wait { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            let result: PullRequestFilterOptions?
            do { result = try await search(kind, text) } catch { result = nil }
            guard !Task.isCancelled, let self else { return }
            self.sent = text
            self.answer = result ?? PullRequestFilterOptions()
            self.failed = result == nil
            self.seenLabels = PullRequestListLogic.rememberLabels(self.seenLabels, self.answer.labels)
            self.seenAuthors = PullRequestListLogic.rememberAuthors(self.seenAuthors, self.answer.authors)
            self.reload.run()
        }
    }
}

/// The label's color dot in the Labels filter (`size-2.5 rounded-full`, `bg-muted-foreground` without a color).
final class LabelDotView: DSView {
    private let color: NSColor?
    init(_ color: NSColor?) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 10, height: 10) }
    override func layout() { super.layout(); layer?.cornerRadius = min(bounds.width, bounds.height) / 2 }
    override func updateLayer() { layer?.backgroundColor = (color ?? Themed.color(\.mutedForeground)).cgColor(in: self) }
}
