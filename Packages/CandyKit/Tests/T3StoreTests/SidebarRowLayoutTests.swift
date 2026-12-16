import Foundation
import T3Protocol
@testable import T3Store
import Testing

/// T3 6316 packages/shared/src/sidebarRowLayout.test.ts and packages/client-runtime/src/threadRowLayout.test.ts,
/// plus line folding and the client settings keys.
struct SidebarRowLayoutTests {
    typealias L = SidebarRowLayouts
    static let lines = SidebarRowLine.allCases
    static let visible: [SidebarRowLine] = [.top, .middle, .bottom]

    static func with(_ line: String, _ items: [String]) -> StoredSidebarRowLayout {
        var layout = L.defaultStored; layout[line] = items; return layout
    }

    @Test func refusesBadAgentLayouts() throws {
        var side = L.defaultStored; side["side"] = []
        let cases: [(StoredSidebarRowLayout, String)] = [
            (side, "\"side\" is not a line"),
            (Self.with("keep", ["bottom,middle"]), "`keep` must be"),
            (Self.with("middle", ["title:bold"]), "not \"bold\""),
            (Self.with("middle", ["title", "time"]), "\"time\" appears more"),
            (Self.with("middle", []).merging(["hidden": ["title"]]) { $1 }, "title cannot"),
            (Self.with("hidden", []), "Missing: branch"),
            (Self.with("middle", Array(repeating: "spacer", count: 7)), "at most 6"),
        ]
        for (layout, problem) in cases {
            let found = try #require(L.problem(layout), "\(layout)")
            #expect(found.contains(problem), "\(found)")
        }
        #expect(L.problem([:]) == nil)
        #expect(L.problem(L.defaultStored) == nil)
    }

    @Test func toleratesJunkAndFillsInWhatItNeverMentions() {
        let layout = L.resolve(["top": ["", ":", "bogus", "branch:bogus"]])
        let placed = Self.lines.flatMap { layout[$0] }.filter { $0.id != .spacer }.map(\.id.rawValue).sorted()
        #expect(placed == SidebarRowItemId.allCases.filter { $0 != .spacer }.map(\.rawValue).sorted())
        #expect(!layout.hidden.contains { $0.id == .title })
        #expect(layout.keepLines.isEmpty)
        #expect(layout.token(.branch)?.form == .wide)
        #expect(L.resolve(L.stored(layout)) == layout)
    }

    @Test func defaultIsTodaysCardAndSavesEmpty() {
        let d = L.default
        #expect(d.top.map(\.id) == [.projectIcon, .projectName, .spacer, .time])
        #expect(d.middle.map(\.id) == [.title])
        #expect(d.bottom.map(\.id) == [.environment, .spacer, .terminals, .subagents, .pullRequest, .issues, .agents])
        #expect(d.hidden.map(\.id) == [.branch])
        #expect(L.stored(d).isEmpty)
        #expect(L.isDefault(L.resolve(Self.with("bottom", ["environment", "spacer", "terminals", "subagents", "pullRequest", "issues", "agents"]))))
        #expect(!L.isDefault(L.resolve(["middle": ["title"]])))
        // One kept line alone reads as both.
        #expect(L.resolve(Self.with("keep", ["middle"])).keepLines == [.middle, .bottom])
    }

    /// Mulberry32, seeded like T3's test, so a failure reproduces from its iteration.
    struct Mulberry32 {
        var state: UInt32
        mutating func next() -> Double {
            state = state &+ 0x6d2b79f5
            var t = (state ^ (state >> 15)) &* (state | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4294967296
        }
    }

    @Test(arguments: [L.defaultStored, L.mobileDefaultStored])
    func editsKeepEveryItemOnceAndSurviveASave(defaults: StoredSidebarRowLayout) {
        var random = Mulberry32(state: 42)
        func pick<T>(_ values: [T]) -> T { values[Int(random.next() * Double(values.count))] }
        for run in 0..<60 {
            var layout = L.resolve([:], defaults: defaults)
            for step in 0..<20 {
                let keys = Self.lines.flatMap { layout[$0].map(\.key) }
                let index = pick([0, 1, 3, Int.max])
                switch Int(random.next() * 5) {
                case 0: layout = L.move(layout, key: pick(keys), to: pick(Self.lines), at: index)
                case 1: layout = L.setForm(layout, key: pick(keys), pick([.wide, .compact]))
                case 2: layout = L.setSameHeight(layout, random.next() < 0.5)
                case 3: layout = L.insertSpacer(layout, line: pick(Self.visible), at: index).layout
                default: layout = L.hiding(layout, pick(SidebarRowItemId.allCases))
                }
                let tokens = Self.lines.flatMap { layout[$0] }
                #expect(Set(tokens.map(\.key)).count == tokens.count, "run \(run) step \(step)")
                #expect(tokens.filter { $0.id != .spacer }.count == SidebarRowItemId.allCases.count - 1)
                #expect(!layout.hidden.contains { $0.id == .title || $0.id == .spacer })
                let saved = L.stored(layout, defaults: defaults)
                #expect(L.stored(L.resolve(saved, defaults: defaults), defaults: defaults) == saved, "run \(run) step \(step)")
            }
        }
    }

    @Test func takesTheNewestAgentSetAndNoneOlderThanALocalEdit() {
        let sets = ["2026-11-27", "2026-11-29", "2026-11-28"].map { (layout: ["top": [$0]], setAt: $0) }
        #expect(L.newestAgentLayout(sets, localSetAt: "")?.setAt == "2026-11-29")
        #expect(L.newestAgentLayout(sets, localSetAt: "")?.layout == ["top": ["2026-11-29"]])
        #expect(L.newestAgentLayout(sets, localSetAt: "2026-11-29") == nil)
        #expect(L.newestAgentLayout([(layout: [:], setAt: "")], localSetAt: "") == nil)
        #expect(L.editedAt(localSetAt: "2027", now: "2026") == "2027")
        #expect(L.editedAt(localSetAt: "", now: "2026") == "2026")
    }

    @Test func linesWithNothingToShowFoldAndTheirProviderJoinsTheTitle() {
        let d = L.default
        // Only the provider and spacers on the bottom: it folds, the provider moves to the title line.
        let folded = L.resolveLines(d) { $0.id == .agents || $0.id == .title || $0.id == .time || $0.id == .projectName }
        #expect(folded.bottom == nil)
        #expect(folded.middle?.map(\.id) == [.title, .agents])
        // An environment keeps the bottom line.
        let full = L.resolveLines(d) { _ in true }
        #expect(full.bottom?.map(\.id) == d.bottom.map(\.id))
        // Same height keeps it.
        let kept = L.resolveLines(L.setSameHeight(d, true)) { $0.id == .agents }
        #expect(kept.bottom != nil)
        // A kept line with no items still folds.
        let empty = L.resolveLines(L.setSameHeight(L.resolve(["top": ["title", "time"], "middle": [], "bottom": ["agents"]]), true)) { _ in false }
        #expect(empty.middle == nil)
        #expect(empty.bottom != nil)
    }

    @Test func clientAndServerKeysDecode() {
        let client = ClientSettings(decoding: .object(["sidebarRowLayout": .object(["top": .array([.string("title")])])]))
        #expect(L.stored(client["sidebarRowLayout"]) == ["top": ["title"]])
        #expect(ClientSettings(decoding: nil).string("sidebarRowLayoutSetAt") == "")
        // A 5258 server sends neither key.
        let old = ServerSettingsValues(.object([:]))
        #expect(L.stored(old["defaultSidebarRowLayout"]).isEmpty)
        #expect(old.string("defaultSidebarRowLayoutSetAt") == "")
    }
}
