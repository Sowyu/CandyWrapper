import Testing
@testable import Features

/// Tool text takes JSON colors only when it is JSON (`isJsonToolText`, itemDetail.test.ts:25-35 at 6360, T3 74f98bd35a #57940).
struct JSONToolTextTests {
    @Test func classifiesToolText() {
        let cases: [(String, Bool)] = [
            (#"{"screenshot":{"mimeType":"image/png"}}"#, true),
            ("{\"count\":1}\n\nFinished.", false),
            ("\n{\"a\":1}\n{\"b\":2}", true),
            ("-1\n\n\"done\"", true),
            ("src/a.ts(1,2): error TS2304\n\nFound 1 error.", false),
            ("Done.", false),
            ("", false),
        ]
        for (text, expected) in cases { #expect(WorkDetail.isJSONToolText(text) == expected, "\(text.debugDescription)") }
    }
}
