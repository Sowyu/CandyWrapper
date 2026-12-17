import Foundation
import T3Protocol
import T3Store

/// The source identity survives inherited timeline rows (diffPanelStore.ts:1-30, 181-191).
public struct ToolCallDiffTarget: Hashable, Sendable {
    public var threadId: ThreadId
    public var itemId: TurnItemId
    public var revision: String
    public var runId: RunId?
    public var filePath: String?

    public init(threadId: ThreadId, itemId: TurnItemId, revision: String, runId: RunId? = nil, filePath: String? = nil) {
        self.threadId = threadId; self.itemId = itemId; self.revision = revision
        self.runId = runId; self.filePath = filePath
    }

    public init(_ row: ProjectedTurnItem) {
        threadId = row.sourceThreadId; itemId = row.sourceItemId
        revision = TurnItemDetail.revision(row.item)
        runId = row.item.runId; filePath = row.item["fileName"]?.stringValue
    }
}

/// Recorded provider patches and content, without reading the checkout (toolCallDiff.ts:1-77).
struct ToolCallDiff: Sendable {
    struct Content: Equatable, Sendable { var label: String; var text: String }
    var patch: String?
    var content: [Content] = []
    var truncated = false

    static func hasRecordedContent(_ item: TurnItem) -> Bool {
        ["diffStr", "oldStr", "newStr"].contains { item[$0]?.stringValue != nil }
    }

    init(fileName: String, diffStr: String? = nil, changes: [JSONValue] = [], oldStr: String? = nil, newStr: String? = nil,
         workspaceRoot: String? = nil) {
        let suffix = "\n… output truncated for transport"
        func recorded(_ value: String?) -> (String?, Bool) {
            guard let value, value.hasSuffix(suffix) else { return (value, false) }
            return (String(value.dropLast(suffix.count)), true)
        }
        let (diff, dt) = recorded(diffStr)
        let operation = changes.first?["operation"]?.stringValue
        let (before, bt) = recorded(oldStr ?? (operation == "delete" && diff == "" ? "" : nil))
        let (after, at) = recorded(newStr ?? (operation == "add" && diff == "" ? "" : nil))
        truncated = dt || bt || at
        // A cut inside a later file's header leaves a section without a hunk, which parses as a nameless file (#48866).
        var diffText = diff
        if dt, let text = diff, changes.count > 1 {
            let ns = text as NSString
            func last(_ s: String) -> Int { let at = ns.range(of: s, options: .backwards).location; return at == NSNotFound ? -1 : at }
            let lastHeader = max(last("\ndiff --git "), last("\nIndex: "))
            if lastHeader >= 0,
               ns.range(of: "\n@@", range: NSRange(location: lastHeader, length: ns.length - lastHeader)).location == NSNotFound {
                diffText = ns.substring(to: lastHeader + 1)
            }
        }
        patch = Self.relativeHeaderPaths(Self.normalize(diffText, fileName: fileName, changes: changes), workspaceRoot: workspaceRoot)
        if diff?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            if let before { content.append(.init(label: "Recorded content before", text: before)) }
            if let after { content.append(.init(label: "Recorded content after", text: after)) }
        }
    }

    init(_ item: TurnItem, workspaceRoot: String? = nil) {
        self.init(fileName: item["fileName"]?.stringValue ?? "", diffStr: item["diffStr"]?.stringValue,
                  changes: item["changes"]?.arrayValue ?? [], oldStr: item["oldStr"]?.stringValue, newStr: item["newStr"]?.stringValue,
                  workspaceRoot: workspaceRoot)
    }

    /// `JSON.stringify(text).slice(1, -1)`: the text as a Git-quoted header writes it.
    static func jsonEscaped(_ text: String) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes
        return String(String(decoding: try! encoder.encode(text), as: UTF8.self).dropFirst().dropLast())
    }

    private static let gitLine = try! NSRegularExpression(pattern: #"^diff --git ("a/(?:[^"\\]|\\.)*"|a/.+?) ("b/(?:[^"\\]|\\.)*"|b/.+?)(\r?)$"#)
    private static let nameLine = try! NSRegularExpression(pattern: #"^(---|\+\+\+)(\s+)(.*)$"#, options: [.dotMatchesLineSeparators])

    /// Claude records absolute paths, so header lines name files under the workspace relative to it, as other diffs
    /// do. Only headers change: from the start, `diff --git`, `Index:` (#48601), or `---`/`+++` after an empty line
    /// (#52565). A Git-quoted header escapes quotes, backslashes and tabs (#47325). (6347 toolCallDiff.ts)
    static func relativeHeaderPaths(_ patch: String?, workspaceRoot: String?) -> String? {
        guard let patch, !patch.isEmpty, let workspaceRoot else { return patch }
        let windows = workspaceRoot.range(of: #"^(?:[A-Za-z]:[\\/]|\\\\)"#, options: .regularExpression) != nil
        let separators: Set<Character> = windows ? ["\\", "/"] : ["/"]
        // JS `split(/\/+/)`: a run of separators splits once, so only the first and last parts can be empty.
        let parts = workspaceRoot.split(omittingEmptySubsequences: false, whereSeparator: separators.contains).map(String.init)
        var segments = [parts[0]] + parts.dropFirst().filter { !$0.isEmpty }
        while segments.last == "" { segments.removeLast() }
        guard let leaf = segments.last, segments.contains(where: { !$0.isEmpty }) else { return patch }
        // A matching POSIX header must contain the last workspace segment, raw or Git-quoted.
        if !windows, !patch.contains(leaf), !patch.contains(jsonEscaped(leaf)) { return patch }
        let separator = windows ? #"[\\/]+"# : "/+"
        func headerPrefix(_ quoted: Bool) -> NSRegularExpression? {
            let root = segments.map { NSRegularExpression.escapedPattern(for: quoted ? jsonEscaped($0) : $0) }.joined(separator: separator)
            return try? NSRegularExpression(pattern: "^(" + (quoted ? "\"" : "") + "(?:[ab]/)?)" + root + separator,
                                            options: windows ? [.caseInsensitive] : [])
        }
        guard let rawPrefix = headerPrefix(false), let quotedPrefix = headerPrefix(true) else { return patch }
        func relative(_ name: String) -> String {
            (name.hasPrefix("\"") ? quotedPrefix : rawPrefix)
                .stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: "$1")
        }
        func groups(_ regex: NSRegularExpression, _ line: String) -> [String]? {
            guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
        }
        var inHeader = true
        let lines = patch.components(separatedBy: "\n")
        return lines.indices.map { index in
            let line = lines[index]
            if line.hasPrefix("diff --git ") {
                inHeader = true
                // Split the names as Pierre's parser does, so a name with a space stays whole.
                guard let names = groups(Self.gitLine, line) else { return line }
                return "diff --git \(relative(names[0])) \(relative(names[1]))\(names[2])"
            }
            if line.hasPrefix("Index: ") {
                inHeader = true
                return "Index: " + relative(String(line.dropFirst("Index: ".count)))
            }
            if line.hasPrefix("@@") {
                inHeader = false
            } else if index > 0, lines[index - 1] == "" || lines[index - 1] == "\r", line.hasPrefix("--- "),
                      index + 1 < lines.count, lines[index + 1].hasPrefix("+++ ") {
                inHeader = true
            }
            guard inHeader, let name = groups(Self.nameLine, line) else { return line }
            return name[0] + name[1] + relative(name[2])
        }.joined(separator: "\n")
    }

    /// Re-diff each hunk after removing whitespace, retaining the recorded line text and numbers
    /// (diffRendering.ts:84-151). The file and hunk stay visible even if only whitespace changed.
    static func render(_ patch: String, ignoringWhitespace: Bool) -> UnifiedDiff {
        var diff = UnifiedDiff(patch)
        guard ignoringWhitespace else { return diff }
        let source = diff
        diff.lines = []
        for f in diff.files.indices {
            diff.files[f].additions = 0; diff.files[f].deletions = 0
            for h in diff.files[f].hunks.indices {
                let lines = source.files[f].hunks[h].lines.map { source.lines[$0] }
                let start = diff.lines.count
                // Re-diffing a one-sided hunk hides nothing but can move changed lines onto repeated context (#50392).
                if !lines.contains(where: { $0.kind == .addition }) || !lines.contains(where: { $0.kind == .deletion }) {
                    diff.lines += lines
                    diff.files[f].additions += lines.filter { $0.kind == .addition }.count
                    diff.files[f].deletions += lines.filter { $0.kind == .deletion }.count
                    diff.files[f].hunks[h].lines = start..<diff.lines.count
                    continue
                }
                let old = lines.filter { $0.kind != .addition }, new = lines.filter { $0.kind != .deletion }
                // Only what `git diff -w` ignores: Unicode spaces and the byte-order mark are real changes (#53183).
                let ignored: Set<Character> = [" ", "\t", "\r", "\n", "\r\n"]
                let before = old.map { source.text($0).filter { !ignored.contains($0) } }
                let after = new.map { source.text($0).filter { !ignored.contains($0) } }
                let changes = after.difference(from: before)
                var removed = Set<Int>(), inserted = Set<Int>()
                for change in changes {
                    switch change {
                    case .remove(let offset, _, _): removed.insert(offset)
                    case .insert(let offset, _, _): inserted.insert(offset)
                    }
                }
                var i = 0, j = 0
                while i < old.count || j < new.count {
                    if i < old.count, removed.contains(i) {
                        var line = old[i]; line.kind = .deletion; line.newNumber = 0
                        diff.lines.append(line); diff.files[f].deletions += 1; i += 1
                    } else if j < new.count, inserted.contains(j) {
                        var line = new[j]; line.kind = .addition; line.oldNumber = 0
                        diff.lines.append(line); diff.files[f].additions += 1; j += 1
                    } else if i < old.count, j < new.count {
                        var line = new[j]; line.kind = .context; line.oldNumber = old[i].oldNumber
                        diff.lines.append(line); i += 1; j += 1
                    } else { break }
                }
                diff.files[f].hunks[h].lines = start..<diff.lines.count
            }
        }
        return diff
    }

    private static func normalize(_ value: String?, fileName: String, changes: [JSONValue]) -> String? {
        guard var patch = value, !patch.isEmpty else { return value }
        let change = changes.first, operation = change?["operation"]?.stringValue
        // Multi-file `Index:` (OpenCode) and `diff --git` (Codex) patches are never raw file contents (#48866).
        let multiFilePatch = changes.count > 1 && (patch.hasPrefix("Index: ") || patch.hasPrefix("diff --git "))
        let raw = !multiFilePatch && (operation == "add" || operation == "delete")
        if patch.hasPrefix("diff --git ") || patch.hasPrefix("--- ") {
            if !raw { return patch }
            let parsed = UnifiedDiff(patch)
            if !parsed.files.isEmpty, parsed.files.allSatisfy({ file in
                let path = file.path.replacingOccurrences(of: "\\", with: "/")
                // A multi-file patch gives an empty added or deleted file a header and no hunk.
                return (!file.hunks.isEmpty || changes.count > 1) && changes.contains { recorded in
                    let recordedPath = (recorded["path"]?.stringValue ?? "").replacingOccurrences(of: "\\", with: "/")
                    let op = recorded["operation"]?.stringValue
                    return (op == "add" ? file.deletions == 0 : op == "delete" ? file.additions == 0 : true)
                        && (recordedPath == path || recordedPath.hasSuffix("/" + path))
                }
            }) { return patch }
        }
        if raw || !patch.drop(while: \.isWhitespace).hasPrefix("@@ ") {
            guard raw else { return patch }
            var lines = patch.components(separatedBy: "\n")
            let newline = patch.hasSuffix("\n")
            if newline { lines.removeLast() }
            let added = operation == "add", range = "1,\(lines.count)"
            patch = "@@ -\(added ? "0,0" : range) +\(added ? range : "0,0") @@\n"
                + lines.map { (added ? "+" : "-") + $0 }.joined(separator: "\n") + "\n"
                + (newline ? "" : "\\ No newline at end of file\n")
        }
        let old = change?["oldPath"]?.stringValue ?? fileName
        let new = change?["path"]?.stringValue ?? fileName
        func quote(_ path: String) -> String {
            let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes
            return String(decoding: try! encoder.encode(path), as: UTF8.self)
        }
        let mode = operation == "add" ? "new file mode 100644\n" : operation == "delete" ? "deleted file mode 100644\n" : ""
        return "diff --git \(quote("a/" + old)) \(quote("b/" + new))\n\(mode)--- \(operation == "add" ? "/dev/null" : quote("a/" + old))\n+++ \(operation == "delete" ? "/dev/null" : quote("b/" + new))\n"
            + patch.drop(while: \.isWhitespace)
    }
}
