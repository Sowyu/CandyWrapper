import Foundation
import T3Protocol

/// The review guide tour's rules (6360 client-runtime/reviewGuideTour.ts and the guide components).
public enum PullRequestGuideLogic {
    /// The most stops, excerpts, files, notes and questions a guide shows: the server's answer is untrusted.
    static let cap = 200

    /// `stepTourPosition`.
    public static func step(_ current: Int, _ delta: Int, stopCount: Int) -> Int { max(min(current + delta, stopCount - 1), 0) }

    /// `stopFilePaths`: excerpt paths, then file paths, once each.
    public static func filePaths(_ stop: PullRequestReviewGuide.Stop) -> [String] {
        var seen = Set<String>()
        return (stop.excerpts.map(\.path) + stop.files.map(\.path)).filter { seen.insert($0).inserted }
    }

    /// `stopSubline`: "Context, no code" or the file count.
    public static func subline(_ stop: PullRequestReviewGuide.Stop) -> String {
        let count = filePaths(stop).count
        return count == 0 ? "Context, no code" : count == 1 ? "1 file" : "\(count) files"
    }

    /// `ATTENTION_LABELS` in GuideStop.tsx.
    public static func attentionLabel(_ kind: String) -> String {
        switch kind {
        case "tradeoff": "A tradeoff to weigh"
        case "contract": "A contract to check"
        case "product": "A product call"
        case "accessibility": "An accessibility call"
        default: "A risk to judge"
        }
    }

    /// `noteMarker`: A to Z, then numbers.
    public static func marker(_ index: Int) -> String {
        index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : String(index + 1)
    }

    /// `letterStopNotes`: each note's marker, and per excerpt the lines inside it that carry notes.
    public static func letteredNotes(_ stop: PullRequestReviewGuide.Stop) -> (lettered: [(marker: String, note: PullRequestReviewGuide.Note)],
                                                                             byExcerpt: [[(line: Int, markers: [(marker: String, title: String)])]]) {
        let lettered = stop.notes.prefix(cap).enumerated().map { (marker: marker($0.offset), note: $0.element) }
        let byExcerpt = stop.excerpts.map { excerpt -> [(line: Int, markers: [(marker: String, title: String)])] in
            var order: [Int] = []
            var lines: [Int: [(marker: String, title: String)]] = [:]
            for (marker, note) in lettered where note.path == excerpt.path && note.line >= excerpt.start && note.line <= excerpt.end {
                if lines[note.line] == nil { order.append(note.line) }
                lines[note.line, default: []].append((marker, note.title))
            }
            return order.map { ($0, lines[$0] ?? []) }
        }
        return (lettered, byExcerpt)
    }

    /// The excerpt header (GuideExcerpt.tsx, #46271): one diff line reads in the singular.
    public static func excerptHeader(side: String, shown: Int, total: Int) -> String {
        let lines = total == 1 ? "diff line" : "diff lines"
        return (side == "old" ? "removed code, showing" : "showing") + " \(shown) of \(total) \(lines)"
    }

    /// `excerptRows`: the diff rows an excerpt covers, as indices into `diff.lines`. A new-side excerpt that starts on
    /// an addition takes the deletions just above it in the same hunk; an old-side one ending on a deletion takes the
    /// additions after it.
    public static func excerptRows(_ diff: UnifiedDiff, file: UnifiedDiff.File, side: String, start: Int, end: Int) -> (rows: [Int], total: Int) {
        let rows = file.hunks.enumerated().flatMap { h, hunk in hunk.lines.map { (index: $0, hunk: h) } }
        func line(_ i: Int) -> Int {
            let l = diff.lines[rows[i].index]
            return Int(side == "new" ? (l.kind == .deletion ? 0 : l.newNumber) : (l.kind == .addition ? 0 : l.oldNumber))
        }
        func inRange(_ i: Int) -> Bool { let n = line(i); return n > 0 && n >= start && n <= end }
        guard var first = rows.indices.first(where: inRange), var last = rows.indices.last(where: inRange) else { return ([], rows.count) }
        func kind(_ i: Int) -> UnifiedDiff.Line.Kind { diff.lines[rows[i].index].kind }
        if side == "new", kind(first) == .addition {
            while first > 0, kind(first - 1) == .deletion, rows[first - 1].hunk == rows[first].hunk { first -= 1 }
        }
        if side == "old", kind(last) == .deletion {
            while last < rows.count - 1, kind(last + 1) == .addition, rows[last + 1].hunk == rows[last].hunk { last += 1 }
        }
        return (rows[first...last].map(\.index), rows.count)
    }

    /// `rowsToPatch`: the excerpt's rows as their own patch, one `@@` header per hunk they come from.
    public static func excerptDiff(_ diff: UnifiedDiff, file: UnifiedDiff.File, rows: [Int]) -> UnifiedDiff {
        guard !rows.isEmpty else { return UnifiedDiff("") }
        let hunkOf = Dictionary(uniqueKeysWithValues: file.hunks.enumerated().flatMap { h, hunk in hunk.lines.map { ($0, h) } })
        var text = "diff --git a/\(file.oldPath ?? file.path) b/\(file.path)\n--- a/\(file.oldPath ?? file.path)\n+++ b/\(file.path)\n"
        var start = 0
        while start < rows.count {
            var end = start
            while end + 1 < rows.count, hunkOf[rows[end + 1]] == hunkOf[rows[start]] { end += 1 }
            let group = rows[start...end].map { diff.lines[$0] }
            let oldCount = group.filter { $0.kind != .addition }.count, newCount = group.filter { $0.kind != .deletion }.count
            // The positions before the group's first row on each side; git names the line before an empty side.
            let oldAt = Int(group.first { $0.kind != .addition }?.oldNumber ?? 0), newAt = Int(group.first { $0.kind != .deletion }?.newNumber ?? 0)
            let oldStart = oldCount == 0 ? max(Self.positionBefore(diff, file, rows[start], old: true), 0) : oldAt
            let newStart = newCount == 0 ? max(Self.positionBefore(diff, file, rows[start], old: false), 0) : newAt
            text += "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n"
            for line in group {
                text += (line.kind == .addition ? "+" : line.kind == .deletion ? "-" : " ") + diff.text(line) + "\n"
                if line.noNewline { text += "\\ No newline at end of file\n" }
            }
            start = end + 1
        }
        return UnifiedDiff(text)
    }

    /// The last line number on a side before row `index` in its hunk, for an excerpt with nothing on that side.
    private static func positionBefore(_ diff: UnifiedDiff, _ file: UnifiedDiff.File, _ index: Int, old: Bool) -> Int {
        guard let hunk = file.hunks.first(where: { $0.lines.contains(index) }) else { return 0 }
        var at = (old ? hunk.oldStart : hunk.newStart) - 1
        for i in hunk.lines.lowerBound..<index {
            let l = diff.lines[i]
            if old ? l.kind != .addition : l.kind != .deletion { at = Int(old ? l.oldNumber : l.newNumber) }
        }
        return at
    }
}
