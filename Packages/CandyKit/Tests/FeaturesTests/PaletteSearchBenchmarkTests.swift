import Foundation
import Testing
@testable import Features

/// ⌘K scores every thread on each keystroke. This times typing five queries letter by letter over 5,000 threads,
/// subjects kept across keystrokes as the palette keeps them, and prints the median keystroke in milliseconds.
@MainActor struct PaletteSearchBenchmarkTests {
    private static let subjects: [PaletteScoring.ThreadSearchSubject] = {
        let words = ["Fix", "sidebar", "lag", "auth", "redirect", "Résumé", "layout", "connect", "tunnel", "review",
                     "useThreadSearch", "JSONSchema", "parser.tsx", "deploy", "Café", "किताबें", "検索機能", "macOS",
                     "window", "GitHub", "Actions", "build", "terminal", "paste", "composer", "draft", "e\u{301}cole"]
        let projects = ["t3code", "lakebed", "slophouse", "CandyWrapper"]
        var out: [PaletteScoring.ThreadSearchSubject] = []
        var seed: UInt64 = 42
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        for index in 0..<5_000 {
            let count = 2 + index % 5
            let title = (0..<count).map { _ in words[next() % words.count] }.joined(separator: " ")
            out.append(.init(id: "thread-\(index)", title: title, branch: "t3/\(title.lowercased().replacingOccurrences(of: " ", with: "-"))",
                             projectTitle: projects[index % projects.count],
                             pullRequests: index % 7 == 0 ? [.init(number: 20_000 + index, title: "PR \(title)")] : [],
                             activityAt: 1_792_713_600_000 - Double(index) * 3_600_000))
        }
        return out
    }()

    @Test func keystrokeCost() {
        let queries = ["fix sidebar lag", "resume", "t3 connect", "20007", "authh", "\"sidebar lag\"", "किताब"]
        let clock = ContinuousClock()
        var samples: [Duration] = []
        var matched = 0
        for _ in 0..<3 {
            for query in queries {
                for end in query.indices.dropFirst() + [query.endIndex] {
                    let normalized = PaletteScoring.foldSearchQuery(String(query[..<end]))
                    samples.append(clock.measure {
                        matched += PaletteScoring.rankSearchItems(Self.subjects) { subject, typos in
                            PaletteScoring.scoreThreadSearch(normalized, subject, now: 1_792_713_600_000, typos: typos)
                        }.count
                    })
                }
            }
        }
        let sorted = samples.sorted()
        let ms = { (d: Duration) in Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15 }
        print("palette-bench median \(ms(sorted[sorted.count / 2])) ms, p90 \(ms(sorted[sorted.count * 9 / 10])) ms, matched \(matched)")
    }
}
