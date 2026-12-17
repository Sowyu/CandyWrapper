import Testing
@testable import Features

/// Find in thread's matching at T3 6347 (shared/threadSearch.test.ts, #51477, #50330).
@Suite struct ThreadFindMatchingTests {
    static func offsets(_ text: String, _ query: String) -> [Int] { ThreadFindText.occurrences(text, query).map(\.location) }

    @Test(arguments: [
        ("Deploy the Deployment", "deploy", [0, 11]),
        ("aaaa", "aa", [0, 2]),
        ("İİİ needle", "needle", [4]),
        ("Visit İstanbul", "istanbul", [6]),
        ("Add \"use client\" at the top", "“use client”", [4]),
        ("Add “use client” at the top", "\"use client\"", [4]),
        ("(café) café", "(café)", [0]),
        ("한 하 ế ê".decomposedStringWithCanonicalMapping, "하", [4]),
        ("한 하 ế ê".decomposedStringWithCanonicalMapping, "ê", [11]),
        ("café cafe cafétéria cafeteria".decomposedStringWithCanonicalMapping, "cafe", [6, 23]),
        ("le café".decomposedStringWithCanonicalMapping, "le cafe", []),
        ("ée\u{301}e", "ée", [1]),
        // #58197 (6360): a query typed half composed, half decomposed ends on a whole character too.
        ("ée\u{301}\u{302}", "ée\u{301}", []),
        ("ée\u{301} x", "ée\u{301}", [0]),
        ("กิน नमस्ते ❤\u{FE0F}", "ก", [0]),
        ("กิน नमस्ते ❤\u{FE0F}", "नमस", [4]),
        ("กิน नमस्ते ❤\u{FE0F}", "❤", [11]),
        ("a  z", " z", [1]),
        ("xx use client and use  client", "use client", [3, 18]),
        ("use client", "client", [4]),
        ("use server", "use client", []),
    ])
    func occurrences(_ text: String, _ query: String, _ expected: [Int]) {
        #expect(Self.offsets(text, query) == expected)
    }

    @Test func eachFormKeepsItsLength() {
        let ranges = ThreadFindText.occurrences("Le café et le cafe\u{301}", "café")
        #expect(ranges.map(\.location) == [3, 14] && ranges.map(\.length) == [4, 5])
    }
}
