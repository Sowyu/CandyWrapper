import Foundation
@testable import T3Store
import Testing

/// T3's recentThreadSwitcher.logic.test.ts and recentThreadVisits.logic.test.ts at 6316.
struct RecentThreadSwitcherTests {
    typealias S = RecentThreadSwitcher
    static func keys(_ n: Int) -> [String] { (0..<n).map { "t\($0)" } }
    static let cold = S.Options(backwards: false, covered: false, ownCount: 0)

    static func opened(_ order: [String], _ o: S.Options = cold) -> S.Open { S.open(order, o).state! }

    @Test func tapsToThePreviousThreadOrToTheCoveredOne() {
        #expect(S.tapTarget(Self.keys(4), Self.cold) == "t1")
        #expect(S.tapTarget(Self.keys(3), S.Options(backwards: true, covered: true, ownCount: 0)) == "t0")
        #expect(S.tapTarget(["a"], S.Options(backwards: false, covered: true, ownCount: 0)) == "a")
        #expect(S.tapTarget(["a"], Self.cold) == nil)
        #expect(S.tapTarget([], Self.cold) == nil)
    }

    @Test func goesBackToTheOldestOwnVisitElseTheLastRow() {
        #expect(Self.opened(Self.keys(10), S.Options(backwards: true, covered: false, ownCount: 3)).highlight == 2)
        #expect(Self.opened(Self.keys(10), S.Options(backwards: true, covered: false, ownCount: 1)).highlight == 9)
    }

    @Test func tabsBothWaysWithWrapping() {
        let state = Self.opened(Self.keys(3))
        let next = S.update(state, .tab(backwards: false)).state!
        #expect(next.highlight == 2 && next.shown)
        #expect(S.update(next, .tab(backwards: false)).state!.highlight == 0)
        let first = S.update(state, .tab(backwards: true)).state!
        #expect(S.update(first, .tab(backwards: true)).state!.highlight == 2)
        // The thread on screen is no target.
        #expect(S.update(state, .choose(0)) == S.Result(state: nil, switchTo: nil))
        #expect(S.update(state, .choose(2)).switchTo == "t2")
    }

    @Test func keyEvents() {
        #expect(S.keyEvent(key: "Tab", ctrl: false, shift: false, command: nil) == .commit)
        #expect(S.keyEvent(key: "Enter", ctrl: true, shift: false, command: S.nextCommand) == .tab(backwards: false))
        #expect(S.keyEvent(key: "Tab", ctrl: true, shift: true, command: nil) == .tab(backwards: true))
        #expect(S.keyEvent(key: "Escape", ctrl: true, shift: false, command: nil) == .cancel)
        #expect(S.keyEvent(key: "a", ctrl: true, shift: false, command: nil) == nil)
    }

    static func candidates(_ n: Int) -> [(key: String, recentUse: Double)] { (0..<n).map { ("f\($0)", Double($0)) } }

    @Test func listLeavesOutHiddenVisits() {
        let list = S.list(visits: ["c", "b", "a"], visible: ["a", "c", "f0", "f1"]) { Self.candidates(2) }
        #expect(list.keys == ["c", "a", "f1", "f0"] && list.ownCount == 2)
    }

    @Test func listFillsToTheLimitWithoutDuplicates() {
        let fill = [(key: "a", recentUse: 1000.0)] + Self.candidates(12)
        let list = S.list(visits: ["b", "a"], visible: Set(["a", "b"] + fill.map(\.key))) { fill }
        #expect(list.keys.count == S.limit)
        #expect(Array(list.keys.dropFirst(2)) == ["f11", "f10", "f9", "f8", "f7", "f6", "f5", "f4"])
    }

    @Test func listNeverCutsVisits() {
        let visits = (0..<11).map { "v\($0)" }
        let list = S.list(visits: visits, visible: Set(visits + ["f0"])) { Self.candidates(1) }
        #expect(list.keys == visits && list.ownCount == 11)
        #expect(S.record("b", in: ["a", "b", "c"]) == ["b", "a", "c"])
    }
}
