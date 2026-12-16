import Foundation
import Testing
@testable import T3Store

/// `scope: "project"` options (providerPolicy.ts:72-77, ComposerPendingApprovalActions.tsx:63-68 at 6316).
struct ApprovalScopeTests {
    @Test func projectOptionsNeedTheSettingsGrant() throws {
        let json = #"[{"decision":"decline","label":"No"},{"decision":"acceptForSession","label":"Remember","scope":"project"},{"decision":"accept","label":"Yes"}]"#
        let options = try JSONDecoder().decode([ApprovalOption].self, from: Data(json.utf8))
        let approval = PendingApproval(requestId: "r", requestKind: .command, options: options)
        #expect(approval.menuOptions(canRemember: false).isEmpty)
        #expect(approval.menuOptions(canRemember: true).map(\.displayLabel) == ["Always allow in this project"])
        #expect(approval.buttonOptions.map(\.label) == ["No", "Yes"])
    }
}

/// Ports the `approvalTextParts` cases of threadRequests.test.ts:481-560 (packages/client-runtime at 6316).
struct ApprovalTextTests {
    static func read(_ parts: [ApprovalText.Part]) -> String {
        parts.map { $0.named ? "<\($0.text)>" : $0.text }.joined()
    }

    static func named(_ text: String) -> String { read(ApprovalText.parts(text).parts) }

    @Test func namesWhatAScreenWouldNotDraw() {
        #expect(Self.named("echo one\rtwo\r\n\tthree") == "echo one<\\r>two<\\r>\n\tthree")
        #expect(Self.named("a\u{8}\u{1B}[2K\u{0}\u{7F}\u{85}\u{B}\u{C}") == "a<\\b\\e>[2K<U+0000U+007FU+0085U+000BU+000C>")
        #expect(Self.named("a\u{2028}b\u{2029}c\u{202E}d\u{2067}e\u{200B}f\u{200D}g\u{E0072}")
            == "a<U+2028>b<U+2029>c<U+202E>d<U+2067>e<U+200B>f<U+200D>g<U+E0072>")
        #expect(Self.named("a\u{FE00} a\u{E0100} é\u{34F} \u{3164} a\u{180B} \u{180E} \u{61C}")
            == "a<U+FE00> a<U+E0100> é<U+034F> <U+3164> a<U+180B> <U+180E> <U+061C>")
        let drawn = "git commit -m 'café é 漢字 نمی'\n\tgit push"
        #expect(ApprovalText.parts(drawn).parts == [.init(drawn)])
        #expect(ApprovalText.parts("") == .init(parts: [], tail: [], shownLength: 0, hiddenLength: 0, length: 0))
    }

    @Test func emojiJoinersAndSelectorsStay() {
        let family = "\u{1F469}\u{200D}\u{1F4BB} \u{2764}\u{FE0F} 1\u{FE0F}\u{20E3} \u{1F44B}\u{1F3FD}\u{200D}\u{1F4BB}"
        #expect(Self.named(family) == family)
    }

    @Test func cutsLongTextInTheMiddle() {
        var limit = ApprovalText.Limit()
        limit.length = 8; limit.namedRuns = 2; limit.tailLength = 3; limit.tailNamedRuns = 1
        func scan(_ text: String) -> [String] {
            let s = ApprovalText.parts(text, limit: limit)
            return [Self.read(s.parts), "\(s.hiddenLength)", Self.read(s.tail)]
        }
        #expect(scan("abcdefg") == ["abcdefg", "0", ""])
        #expect(scan("abcdefgh") == ["abcdefgh", "0", ""])
        #expect(scan("a\r\rb\rc") == ["a<\\r\\r>b<\\r>c", "0", ""])
        #expect(scan("abcdefghi") == ["abcde", "1", "ghi"])
        #expect(scan("abcdefghijklmnop sh x") == ["abcde", "13", "h x"])
        #expect(scan("abcd\u{1F469}fgh") == ["abcd", "2", "fgh"])
        #expect(scan("abcdefg\u{1F469}h") == ["abcde", "2", "\u{1F469}h"])
        #expect(scan("abcdef\u{1F469}hi") == ["abcde", "3", "hi"])
        #expect(scan("abcdefg\r\u{202E}") == ["abcde", "1", "g<\\rU+202E>"])
        #expect(scan("abcdefg\ra\r") == ["abcde", "3", "a<\\r>"])
        #expect(scan("\ra\rb\rcde") == ["<\\r>a<\\r>b", "1", "cde"])
        #expect(scan("a\rb\rc\rd") == ["a<\\r>b<\\r>c<\\r>d", "0", ""])
    }
}
