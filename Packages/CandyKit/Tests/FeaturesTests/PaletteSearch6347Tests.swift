import Foundation
import Testing
import T3Protocol
@testable import Features

// The cases packages/shared/src/paletteSearch.test.ts gained by Nightly 6347, and the accent and script cases of the
// commits that rewrote paletteSearch.ts after 3669 (23057ddd0d, 448493f1e3, 57fbce7570, c2d5c2d1c1, fd967044a8,
// 74eaca7d5a, 4fec70c4ba, ca36afaeb1, 16a2033d58, 751e6d7ca8, 331bed0dc9, b4c78c7410, 2c2a6b2e84), as tables.
private typealias PS = PaletteScoring
private typealias Subject = PS.ThreadSearchSubject
private typealias R = PS.SearchRange
private let now = 1_792_713_600_000.0
private let day = 24.0 * 60 * 60 * 1_000

private func thread(_ title: String, id: String? = nil, branch: String? = nil, projectTitle: String? = nil,
                    environmentLabel: String? = nil, pullRequests: [Subject.PullRequest] = [], issues: [Subject.Issue] = [],
                    activityAt: Double = now - 30 * day, opens: ThreadOpens? = nil, untouchedAutomated: Bool = false,
                    settled: Bool = false, pinned: Bool = false) -> Subject {
    Subject(id: id, title: title, branch: branch, projectTitle: projectTitle, environmentLabel: environmentLabel,
            pullRequests: pullRequests, issues: issues, activityAt: activityAt, opens: opens,
            untouchedAutomated: untouchedAutomated, settled: settled, pinned: pinned)
}

@MainActor private func rankTitles(_ query: String, _ threads: [Subject]) -> [String] {
    let normalized = PS.foldSearchQuery(query)
    return PS.rankSearchItems(threads) { PS.scoreThreadSearch(normalized, $0, now: now, typos: $1) }.map(\.item.title)
}

private func r(_ start: Int, _ end: Int) -> R { R(start: start, end: end) }

@Suite @MainActor
struct PaletteSearch6347Tests {
    @Test("a vowel sign continues the word, so किताबें is a prefix match for किताब")
    func indicPrefix() {
        #expect(rankTitles("किताब", [thread("मेरी किताबें", activityAt: now), thread("मेरी किताब")]) == ["मेरी किताब", "मेरी किताबें"])
        #expect(PS.scoreThreadSearch(PS.foldSearchQuery("ताब"), thread("किताब सूची"), now: now) == nil)
        #expect(rankTitles("\"open शक्\"", [thread("Open शक्\u{200D}ति"), thread("Open शक्")]) == ["Open शक्"])
        #expect(rankTitles("\"open किताब\"", [thread("Open किताबें"), thread("Open किताब")]) == ["Open किताब"])
    }

    @Test("orders equal matches by use even when both reach the use cap, settled and pinned breaking ties")
    func lifecycle() {
        let settledOld = thread("Verification rules: pre-merge fresh base", activityAt: now - 2 * day,
                                opens: ThreadOpens(openedAt: now - 2 * day, score: 4), settled: true)
        let pinnedBusy = thread("Merge queue", activityAt: now - day / 12, opens: ThreadOpens(openedAt: now, score: 53), pinned: true)
        #expect(rankTitles("merge", [settledOld, pinnedBusy]) == ["Merge queue", "Verification rules: pre-merge fresh base"])
        #expect(rankTitles("triage", [
            thread("Daily triage run", activityAt: now, untouchedAutomated: true),
            thread("Triage older settled", activityAt: now - 2 * day, settled: true),
            thread("Triage active", activityAt: now - 2 * day),
            thread("Triage pinned", activityAt: now - 2 * day, pinned: true),
        ]) == ["Triage pinned", "Triage active", "Triage older settled", "Daily triage run"])
        #expect(rankTitles("math", [
            thread("Math heavily opened settled", activityAt: now - 2 * day, opens: ThreadOpens(openedAt: now - day, score: 170), settled: true),
            thread("Math lab design", activityAt: now, opens: ThreadOpens(openedAt: now, score: 3)),
            thread("Math lab busy active", activityAt: now, opens: ThreadOpens(openedAt: now, score: 12)),
        ]) == ["Math lab busy active", "Math lab design", "Math heavily opened settled"])
    }

    @Test("the project explains its own words and one field explains the rest")
    func projectHints() {
        let lakebed = thread("Weekly notes", projectTitle: "lakebed", environmentLabel: "BeeBox",
                             pullRequests: [.init(number: 243, title: "perf: faster cold starts")])
        #expect(PS.scoreThreadSearch("lakebed perf", lakebed, now: now)?.explain?() == PS.SearchMatchHint(
            field: "pull-request", label: "PR", text: "#243 perf: faster cold starts", ranges: [r(5, 9)]))
        for query in ["lakebed beebox", "beebox lakebed", "lakebed on beebox"] {
            #expect(PS.scoreThreadSearch(query, lakebed, now: now)?.explain?() == PS.SearchMatchHint(
                field: "project", label: "Project", text: "lakebed", ranges: [r(0, 7)]), "\(query)")
        }
        #expect(PS.scoreThreadSearch("lakebed beebox perf", lakebed, now: now)?.explain?()?.field == "pull-request")
    }

    @Test("matches NFD decomposed titles and project names the same as NFC")
    func decomposed() {
        let nfdResume = "Re\u{301}sume\u{301}"
        let search = { (query: String, subject: Subject) in PS.scoreThreadSearch(PS.foldSearchQuery(query), subject, now: now) }
        for query in ["resume", "résumé", nfdResume] {
            let match = search(query, thread(nfdResume))
            #expect(match?.quality == 1.5, "\(query)")
            #expect(match?.ranges == [r(0, nfdResume.utf16.count)], "\(query)")
        }
        #expect(PS.scoreSearchTerms(PS.foldSearchQuery("deploy"), ["De\u{301}ploy"])?.ranges == [r(0, 7)])
        let kana = "パッケージ".decomposedStringWithCanonicalMapping
        for (title, typed) in [(kana, "パッケージ"), ("ｶ゙イド", "ｶ゙イド")] {
            for query in ["\"\(typed)\"", typed] {
                let match = search(query, thread(title))
                #expect(match?.quality == 1.5 && match?.ranges == [r(0, title.utf16.count)], "\(query)")
            }
        }
        let nfcPrefix = search("cafe", thread("Caféteria"))
        let prefix = search("cafe", thread("Cafe\u{301}teria"))
        #expect(prefix?.wholeWords == false && prefix?.quality == nfcPrefix?.quality && prefix?.ranges == [r(0, 5)])
        // Swift's `==` calls both spellings equal, so the field cache must not hand one the other's offsets.
        #expect(search("cafe", thread("Caf\u{e9}teria"))?.ranges == [r(0, 4)])
        #expect(search("cafe", thread("Cafe\u{301}"))?.quality == 1.5)
        #expect(search("cafe", thread("Cafe\u{301}"))?.ranges == [r(0, 5)])
        #expect(search("resume layout", thread("Fix \(nfdResume) layout"))?.quality == 1.25)
        #expect(search("my cafe", thread("My cafe\u{301}"))?.quality == 1.5)
        #expect(search("pi docs", thread("Add API docs", projectTitle: "pi"))?.quality == 0.875)
        let joined: [(String, String, [R])] = [
            ("resumetools", "\(nfdResume) Tools", [r(0, 8), r(9, 14)]),
            ("cafes", "Cafe\u{301}'s", [r(0, 5), r(6, 7)]),
            ("cafetools", "Cafe\u{301} Tools", [r(0, 5), r(6, 11)]),
            ("lecole", "L'e\u{301}cole", [r(0, 1), r(2, 8)]),
        ]
        for (query, title, ranges) in joined {
            let match = search(query, thread(title))
            #expect(match?.quality == 0.6 && match?.ranges == ranges, "\(query) in \(title)")
        }
        #expect(search("etap", thread("Fix e\u{301}t app")) == nil)
        let typo = { (query: String, title: String) in PS.scoreThreadSearch(PS.foldSearchQuery(query), thread(title), now: now, typos: true) }
        #expect(typo("resuem", nfdResume)?.quality == 0.45)
        #expect(typo("resuem", nfdResume)?.ranges == [r(0, 8)])
        #expect(typo("edietur", "e\u{301}diteur")?.ranges == [r(0, 8)])
        #expect(typo("パッケジ", kana)?.quality == 0.45)
        #expect(typo("パッケジ", kana)?.ranges == [r(0, kana.utf16.count)])
    }

    @Test("ranks threads linked to the pull request or issue a query names first")
    func linkedItems() {
        let url = "https://github.com/pingdotgg/t3code/pull/22889"
        let issueUrl = "https://github.com/pingdotgg/t3code/issues/22889"
        let pullRequest = { (repository: String, number: Int, link: String) in
            Subject.PullRequest(number: number, references: ["\(repository)#\(number)", link.isEmpty ? "https://github.com/\(repository)/pull/\(number)" : link])
        }
        let issue = { (key: String, url: String) in Subject.Issue(displayKey: key, title: "Crash on start", scope: "pingdotgg/t3code", url: url) }
        let linked = [
            thread("Shipped it", pullRequests: [pullRequest("pingdotgg/t3code", 22889, "\(url)/files")]),
            thread("Crash report", issues: [issue("#22889", "\(issueUrl)#top")]),
        ]
        let others = [
            thread("Longer number", pullRequests: [pullRequest("pingdotgg/t3code", 228890, "")], activityAt: now, pinned: true),
            thread("Repo named issues", pullRequests: [pullRequest("acme/issues", 7, "")]),
            thread("Linear work", issues: [issue("ENG-41", "https://linear.app/acme/issue/ENG-41/x")]),
        ]
        let rankWith = { (query: String) -> [String] in
            // A pinned thread titled with the query, and one picked for it, both rank below.
            let opens = ThreadOpens(openedAt: now, score: 12, picks: [.init(query: PS.foldSearchQuery(query), at: now)])
            return rankTitles(query, [thread(query, activityAt: now, pinned: true), thread("Notes \(query)", opens: opens)] + others + linked)
        }
        for query in ["22889", "#22889", "pingdotgg/t3code#22889"] {
            #expect(Array(rankWith(query).prefix(2)) == ["Shipped it", "Crash report"], "\(query)")
        }
        for query in ["pr 22889", url, "\(url)/files?w=1"] {
            #expect(rankWith(query).first == "Shipped it", "\(query)")
            #expect(rankWith(query).dropFirst().first != "Crash report", "\(query)")
        }
        for query in ["issue 22889", issueUrl] {
            #expect(rankWith(query).first == "Crash report", "\(query)")
            #expect(rankWith(query).dropFirst().first != "Shipped it", "\(query)")
        }
        #expect(rankWith("eng-41").first == "Linear work")
        for query in ["\(url)abc", "pingdotgg/t3code#22889 notes", "2288", "https://github.com/acme/issues/pull/8"] {
            #expect(!["Shipped it", "Crash report", "Repo named issues"].contains(rankWith(query).first ?? ""), "\(query)")
        }
        #expect(PS.scoreThreadSearch("#22889", linked[1], now: now)?.explain?() == PS.SearchMatchHint(
            field: "issue", label: "Issue", text: "#22889 Crash on start", ranges: [r(0, 6)]))
        #expect(PS.findNamedThreadPullRequest("#22889", linked[0].pullRequests)?.number == 22889)
        #expect(PS.findNamedThreadPullRequest("2288", linked[0].pullRequests) == nil)
    }

    @Test("ranks user-authored message matches ahead of verbose assistant mentions, and phrases above title matches")
    func messageSources() {
        struct Hit { var key: String; var source: String; var quality: Double; var hits: Int }
        let subjects = ["user-asked": thread("Search notes", activityAt: now - day), "agent-chatty": thread("Codebase tour", activityAt: now - day)]
        let ranked = PS.rankMessageMatches([Hit(key: "agent-chatty", source: "assistant", quality: 1, hits: 2),
                                            Hit(key: "user-asked", source: "user", quality: 1, hits: 1)],
                                           quality: { $0.quality }, hits: { $0.hits }, messageCreatedAt: { _ in nil }, source: { $0.source },
                                           subjectOf: { subjects[$0.key] }, normalizedQuery: "search", now: now)
        #expect(ranked.map(\.key) == ["user-asked", "agent-chatty"])
    }

    @Test("trims home folders from project search paths")
    func projectPaths() {
        let cases: [(String, String)] = [
            ("/Users/theo/code/t3code", "code/t3code"), ("/Users/theo", ""), ("/home/theo/t3code", "t3code"), ("/home/theo", ""),
            ("/var/home/theo/app", "app"), ("/mnt/c/Users/theo/app", "app"), ("C:\\Users\\theo\\dev\\app\\", "dev/app"),
            ("/work/acme/clients/api", "work/acme/clients/api"),
        ]
        for (path, term) in cases { #expect(PS.projectSearchPathTerm(path) == term, "\(path)") }
    }

    @Test("widens a highlight that ends inside a grapheme to the whole grapheme")
    func graphemes() {
        let text = "किताबें पढ़ो 👍🏽"
        let highlighted = { (ranges: [R]) in PS.splitSearchText(text, ranges).filter(\.highlighted).map(\.text) }
        #expect(highlighted(PS.findSearchTokenRanges(text, query: "किताबे")) == ["किताबें"])
        #expect(highlighted([r(13, 15)]) == ["👍🏽"])
        #expect(PS.findSearchTokenRanges("Le Cafe\u{301} ouvert", query: "cafe") == [r(3, 8)])
        #expect(PS.findSearchTokenRanges("Cafe\u{301}Tools", query: "tools") == [r(5, 10)])
    }

    // Expected values from T3 6347 paletteSearch.ts run under node: the commits' own tests changed after them.
    @Test("message grades through accents, scripts and emoji", arguments: [
        ("try eko sale", "\u{1eb9}\u{301}ko", PS.MessageMatch(quality: 1.0, offset: 4)),
        ("\u{441}\u{43a}\u{430}\u{436}\u{438} \u{43f}\u{440}\u{438}\u{432}\u{435}\u{442}", "\u{43f}\u{440}\u{438}\u{432}\u{435}\u{301}\u{442}", PS.MessageMatch(quality: 1.0, offset: 6)),
        ("try eko sale", "\"\u{1eb9}\u{301}ko sale\"", PS.MessageMatch(quality: 1.25, offset: 4)),
        ("\u{92c}\u{93e}\u{924}\u{91a}\u{940}\u{924} \u{905}\u{92c}\u{924}", "\u{92c}\u{93e}\u{924}", PS.MessageMatch(quality: 0.8, offset: 0)),
        ("\u{e01}\u{e34}\u{e19}\u{e02}\u{e49}\u{e32}\u{e27} \u{e2d}\u{e01}\u{e19}", "\u{e01}\u{e34}\u{e19}", PS.MessageMatch(quality: 0.8, offset: 0)),
        ("\u{e01}\u{e19}", "\u{e01}\u{e34}\u{e19}", nil),
        ("\u{92c}\u{924} \u{915}\u{930}\u{94b} \u{92c}\u{93e}\u{924}\u{91a}\u{940}\u{924}", "\"\u{92c}\u{93e}\u{924} \u{915}\u{930}\u{94b}\"", nil),
        ("\u{92c}\u{924} \u{915}\u{930}\u{94b}", "\u{92c}\u{93e}\u{924} \u{915}\u{930}\u{94b}", nil),
        ("re\u{301}sume\u{301} draft", "\"resume draft\"", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("re\u{301}sume\u{301} draft", "\"r\u{e9}sum\u{e9} draft\"", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("re\u{301}sume\u{301} draft", "resume draft", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("Open re\u{301}sume\u{301}", "\"resume\"", PS.MessageMatch(quality: 1.0, offset: 5)),
        ("Open re\u{301}sume\u{301}", "r\u{e9}sum\u{e9}", PS.MessageMatch(quality: 1.0, offset: 5)),
        ("re\u{301}sume\u{301}s draft", "\"resume draft\"", nil),
        ("re\u{301}sume\u{301}s", "\"resume\"", nil),
        ("re\u{301}sume\u{301}s", "resume", PS.MessageMatch(quality: 0.8, offset: 0)),
        ("re\u{301}\u{301}\u{301}\u{301}sume draft", "\"resume draft\"", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("a\u{1ab0}bc draft", "\"abc draft\"", nil),
        ("Cafe\u{301} install", "\"cafe install\"", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("Cafe\u{301} install", "\"caf\u{e9} install\"", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("Cafe\u{301} install", "cafe install", PS.MessageMatch(quality: 1.25, offset: 0)),
        ("Cafe\u{301}install", "\"cafe install\"", nil),
        ("Cafe\u{93f} install", "\"cafe install\"", nil),
        ("Cafe\u{301} resume\u{301}s", "\"cafe resume\"", nil),
        ("x\u{301}cafe install, then cafe is open", "cafe install", PS.MessageMatch(quality: 1.1, offset: 7)),
        ("\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301} unrelated install", "\"\u{301} install\"", nil),
        ("\u{26a0}\u{fe0f}Fix login", "fix", PS.MessageMatch(quality: 1.0, offset: 2)),
        ("\u{915}\u{93f}\u{26a0}\u{fe0f}Fix", "\"\u{26a0}\u{fe0f}Fix\"", PS.MessageMatch(quality: 1.0, offset: 2)),
        ("\u{e09}\u{e31}\u{e19}\u{e21}\u{e35}\u{e07}\u{e32}\u{e19}", "\u{e07}\u{e32}\u{e19}", PS.MessageMatch(quality: 1.0, offset: 5)),
        ("\u{986}\u{9ae}\u{9bf} \u{9ac}\u{9be}\u{982}\u{9b2}\u{9be}\u{9a6}\u{9c7}\u{9b6}\u{9c7} \u{9a5}\u{9be}\u{995}\u{9bf}", "\u{9ac}\u{9be}\u{982}\u{9b2}\u{9be}", PS.MessageMatch(quality: 0.8, offset: 4)),
        ("Open Cafe\u{301}Tools", "tools", PS.MessageMatch(quality: 1.0, offset: 10)),
        ("\u{1f680} launching, then \u{1f680} launch", "\"\u{1f680} launch\"", PS.MessageMatch(quality: 1.25, offset: 19)),
        ("\u{92e}\u{941}\u{91d}\u{947} \u{915}\u{93f}\u{924}\u{93e}\u{92c} \u{91a}\u{93e}\u{939}\u{93f}\u{90f}", "\u{924}\u{93e}\u{92c}", nil),
        ("Open \u{915}\u{93f}\u{924}\u{93e}\u{92c}\u{947}\u{902}", "\"open \u{915}\u{93f}\u{924}\u{93e}\u{92c}\"", nil),
        ("Open \u{936}\u{915}\u{94d}\u{200d}\u{924}\u{93f}", "\"open \u{936}\u{915}\u{94d}\"", nil),
    ] as [(String, String, PS.MessageMatch?)])
    func messageGrades(_ text: String, _ query: String, _ expected: PaletteScoring.MessageMatch?) {
        #expect(PS.messageMatcher(query)(text) == expected, "\(query) in \(text)")
    }

    @Test("message quality across paragraphs and headings")
    func messageParagraphs() {
        let quality = { (text: String, query: String) in PS.messageMatcher(query)(text)?.quality }
        #expect(quality("The alpha\n\nbravo update", "alpha bravo") == 1.1)
        #expect(quality("The alpha\nbravo update", "alpha bravo") == 1.25)
        #expect(quality("# Quartz\nDiagnostics on", "quartz diagnostics") == 1.1)
        #expect(quality("~~~\n# install\nnpm i\n~~~", "install npm") == 1.25)
        let padding = String(repeating: "padding ", count: 40)
        let distantFilter = "to \(padding)deploy"
        #expect(PS.messageMatcher("to deploy")(distantFilter) == PS.MessageMatch(quality: 1.0, offset: (distantFilter as NSString).range(of: "deploy").location))
        let nearbyFilter = "deploy early. \(padding)CI pipeline deploy failed"
        #expect(PS.messageMatcher("ci deploy")(nearbyFilter) == PS.MessageMatch(quality: 1.0, offset: (nearbyFilter as NSString).range(of: "CI pipeline").location))
    }

    @Test("highlight ranges across accents, dotted capitals and scripts", arguments: [
        ("\u{130}, then \u{130}stanbul guide", "\u{130}stanbul", [r(8, 16)]),
        ("\u{130}, then \u{130}stanbul guide", "\u{130}STANBUL guide", [r(8, 16), r(17, 22)]),
        ("\u{130}, then \u{130}stanbul guide", "\"\u{130}stanbul guide\"", [r(8, 22)]),
        ("\u{926}\u{93f}\u{932}\u{94d}\u{932}\u{940} \u{92e}\u{947}\u{902} \u{92e}\u{94c}\u{938}\u{92e} \u{92e}\u{947}\u{930}\u{93e}", "\u{92e}\u{947}\u{902}", [r(7, 10)]),
        ("Foo BarFoo Bar", "\"foo bar\"", [r(0, 7), r(7, 14)]),
        ("i i\u{307} i i", "\"\u{130} i\"", [r(0, 4), r(5, 8)]),
        ("list and \u{130}st", "ist \u{130}st", [r(1, 4), r(9, 12)]),
        ("list and \u{130}st", "\u{130}st ist", [r(1, 4), r(9, 12)]),
        ("Le Cafe\u{301} ouvert", "cafe", [r(3, 8)]),
        ("try eko sale", "\u{1eb9}\u{301}ko", [r(4, 7)]),
        ("\u{441}\u{43a}\u{430}\u{436}\u{438} \u{43f}\u{440}\u{438}\u{432}\u{435}\u{442}", "\u{43f}\u{440}\u{438}\u{432}\u{435}\u{301}\u{442}", [r(6, 12)]),
        ("try eko sale", "\"\u{1eb9}\u{301}ko sale\"", [r(4, 12)]),
        ("run \u{b4}\u{b4}\u{b4} now", "run \u{b4}\u{b4}\u{b4} now", [r(0, 3), r(8, 11)]),
        ("npm is not the command: run 'npm' now", "run 'npm' now", [r(24, 27), r(28, 33), r(34, 37)]),
        ("\u{65e5}\u{672c}\u{65e5}\u{672c}", "\"\u{65e5}\u{672c}\"", [r(0, 2), r(2, 4)]),
        ("re\u{301}sume\u{301} draft", "\"resume draft\"", [r(0, 14)]),
        ("re\u{301}sume\u{301} draft", "\"r\u{e9}sum\u{e9} draft\"", [r(0, 14)]),
        ("re\u{301}sume\u{301} draft", "resume draft", [r(0, 8), r(9, 14)]),
        ("Open re\u{301}sume\u{301}", "\"resume\"", [r(5, 13)]),
        ("Open re\u{301}sume\u{301}", "r\u{e9}sum\u{e9}", [r(5, 13)]),
        ("re\u{301}sume\u{301}s draft", "\"resume draft\"", []),
        ("re\u{301}sume\u{301}s", "\"resume\"", []),
        ("re\u{301}sume\u{301}s", "resume", [r(0, 8)]),
        ("re\u{301}\u{301}\u{301}\u{301}sume draft", "\"resume draft\"", [r(0, 16)]),
        ("a\u{1ab0}bc draft", "\"abc draft\"", []),
        ("Cafe\u{301} install", "\"cafe install\"", [r(0, 13)]),
        ("Cafe\u{301} install", "\"caf\u{e9} install\"", [r(0, 13)]),
        ("Cafe\u{301} resume\u{301}", "\"cafe resume\"", [r(0, 13)]),
        ("Le Caf\u{e9} r\u{e9}sum\u{e9} ci", "CAFE resume ci", [r(3, 7), r(8, 14)]),
        ("Cafe\u{301}Tools", "tools", [r(5, 10)]),
        ("\u{30cf}\u{309a}\u{30f3}", "\u{30d1}\u{30f3}", [r(0, 3)]),
    ] as [(String, String, [R])])
    func highlights(_ text: String, _ query: String, _ expected: [PaletteScoring.SearchRange]) {
        #expect(PS.findSearchTokenRanges(text, query: query) == expected, "\(query) in \(text)")
    }

    @Test("quoted title ranges through decomposed accents", arguments: [
        ("Caf\u{e9} install", "\"caf\u{e9} install\"", [r(0, 12)]),
        ("Cafe\u{301} install", "\"caf\u{e9} install\"", [r(0, 13)]),
        ("Cafe\u{301}install", "\"caf\u{e9} install\"", nil),
        ("Cafe\u{93f} install", "\"caf\u{e9} install\"", nil),
        ("\u{43a}\u{430}\u{444}\u{435}\u{301} install", "\"\u{43a}\u{430}\u{444}\u{435} install\"", [r(0, 13)]),
        ("Open Cafe\u{301}teria", "\"open cafe\"", nil),
        ("Open Cafe\u{301} today", "\"open cafe\"", [r(0, 10)]),
        ("Open Cafe\u{1ab0}teria", "\"open cafe\"", nil),
        ("Open Caf\u{e9}Tools", "\"open cafe\"", [r(0, 9)]),
        ("Open Cafe\u{301}Tools", "\"open cafe\"", [r(0, 10)]),
        ("Open r\u{e9}sum\u{e9}", "\"open re\u{301}sume\u{301}\"", [r(0, 11)]),
        ("Open re\u{301}sume\u{301}", "\"open re\u{301}sume\u{301}\"", [r(0, 13)]),
        ("Re\u{301}sume\u{301} open", "\"re\u{301}sume\u{301} open\"", [r(0, 13)]),
        ("Open re\u{301}sume\u{301}s", "\"open re\u{301}sume\u{301}\"", nil),
        ("Open e\u{323}\u{301}ko", "\"open e\u{323}\u{301}ko\"", [r(0, 10)]),
    ] as [(String, String, [R]?)])
    func quotedTitles(_ title: String, _ query: String, _ expected: [PaletteScoring.SearchRange]?) {
        #expect(PS.scoreThreadSearch(PS.foldSearchQuery(query), thread(title, activityAt: 0), now: 0)?.ranges == expected, "\(query) in \(title)")
    }
}
