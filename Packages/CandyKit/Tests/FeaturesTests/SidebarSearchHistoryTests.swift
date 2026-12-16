import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// Recent thread searches (6316 cr/searchQueryHistory.ts, Sidebar.tsx:1672-1694, SidebarThreadHeader.tsx:88-113).
@MainActor @Suite(.serialized)
struct SidebarSearchHistoryTests {
    @Test func historyIsTrimmedDedupedNewestFirstAndCapped() {
        var history: [String] = []
        for q in ["  docs ", "release", "docs", "   "] { history = SearchQueryHistory.remember(history, q) }
        #expect(history == ["docs", "release"])
        let many = (1...12).reduce([String]()) { SearchQueryHistory.remember($0, "q\($1)") }
        #expect(many.count == 10 && many.first == "q12")
        #expect(SearchQueryHistory.read(["a", 3, " a ", "", "b"]) == ["a", "b"])
        #expect(SearchQueryHistory.read("nope").isEmpty)
    }

    @Test func clearingOrAnEmptyReturnRemembersTheQuery() throws {
        let suite = "cw-search-history-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let previous = SidebarContentView.searchHistoryDefaults
        SidebarContentView.searchHistoryDefaults = defaults
        defer { SidebarContentView.searchHistoryDefaults = previous; defaults.removePersistentDomain(forName: suite) }
        let sidebar = SidebarContentView()
        #expect(sidebar.search.historyButton.isHidden)
        sidebar.setSearchText("docs")
        sidebar.clearSearch()
        #expect(sidebar.search.history == ["docs"] && !sidebar.search.historyButton.isHidden)
        sidebar.setSearchText("nothing here")
        _ = sidebar.searchCommand(#selector(NSResponder.insertNewline(_:)))
        #expect(defaults.stringArray(forKey: SearchQueryHistory.defaultsKey) == ["nothing here", "docs"])
        // B7 (#30278): opening a result keeps the search and remembers it.
        sidebar.setSearchText("release")
        sidebar.selectSearchResult(ThreadId("t1"))
        #expect(sidebar.searchQuery == "release" && sidebar.search.history.first == "release")
        // Without a store, as in other tests, nothing is kept and no button shows.
        SidebarContentView.searchHistoryDefaults = nil
        let plain = SidebarContentView()
        plain.setSearchText("docs")
        plain.clearSearch()
        #expect(plain.search.history.isEmpty && plain.search.historyButton.isHidden)
    }
}
