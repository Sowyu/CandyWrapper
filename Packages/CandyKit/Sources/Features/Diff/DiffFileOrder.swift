import Foundation

/// `orderDiffFilesForReview` (5258 packages/client-runtime/src/diffFileOrder.ts:280-292, #26760): source files with
/// dependencies before dependents, tests after the source they cover, generated files last, then regrouped in tree
/// order so each directory stays together. `lines(i)` gives file `i`'s added and removed lines, read for imports.
/// Returns the indices of `paths` in review order.
public func orderDiffFilesForReview(_ paths: [String], lines: (Int) -> [String]) -> [Int] {
    let ordered = DiffFileOrder.orderByImportsAndTier(paths, lines: lines)
    let tree = orderDiffPathsLikeTree(ordered.map { paths[$0] })
    return tree.map { ordered[$0] }
}

enum DiffFileOrder {
    enum Tier { case source, test, generated }

    /// 6347 `GENERATED_FILE_NAMES`: every known lockfile (#44723, #51602, #56149).
    static let generatedNames: Set<String> = [
        "pnpm-lock.yaml", "yarn.lock", "package-lock.json", "npm-shrinkwrap.json", "bun.lock", "bun.lockb", "deno.lock",
        "Cargo.lock", "go.sum", "go.work.sum", "gradle.lockfile", "composer.lock", "Gemfile.lock", "packages.lock.json",
        "Pipfile.lock", "poetry.lock", "pdm.lock", "uv.lock", "pixi.lock", "flake.lock", "Podfile.lock", "MODULE.bazel.lock",
        "Package.resolved", "pubspec.lock", "mix.lock", ".terraform.lock.hcl",
    ]
    static let generatedDirectories: Set<String> = ["__snapshots__", "__generated__", "dist", "build", "vendor"]
    static let testDirectories: Set<String> = ["__tests__", "tests", "test"]
    /// `.mts` also ends in `.ts`, so longer extensions come first.
    static let moduleExtensions = [".mts", ".cts", ".mjs", ".cjs", ".tsx", ".jsx", ".ts", ".js"]
    static let importSpecifier = try! NSRegularExpression(
        pattern: #"(?:\bfrom|\bimport|\brequire\s*\()\s*\(?\s*["']([^"']+)["']"#)
    static let testName = try! NSRegularExpression(pattern: #"\.(?:test|spec)\."#)
    /// `_test` (Go, Python, Dart, Elixir), `_spec` (RSpec) and pytest's `test_x.py` name tests (#57485).
    static let affixedTestName = try! NSRegularExpression(pattern: #"_test\.(?:go|py|dart|exs)$|_spec\.rb$|^test_(.+)\.py$"#)

    /// `diffFileTier` (:29-50).
    static func tier(_ path: String) -> Tier {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let name = segments.last ?? ""
        let directories = segments.dropLast()
        if generatedNames.contains(name) || name.hasSuffix(".snap") || name.hasSuffix(".min.js") || name.hasSuffix(".min.css")
            || name.contains(".generated.") || directories.contains(where: generatedDirectories.contains) {
            return .generated
        }
        if matches(testName, name) || matches(affixedTestName, name) || directories.contains(where: testDirectories.contains) { return .test }
        return .source
    }

    static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func fileName(_ path: String) -> String { path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? "" }

    /// `baseName`: the file name without its last extension.
    static func baseName(_ path: String) -> String {
        let name = fileName(path)
        guard let dot = name.lastIndex(of: ".") else { return name }
        return String(name[..<dot])
    }

    /// `stripModuleExtension`: only the extensions an import may leave out, so `b.logic` keeps its dot.
    static func stripModuleExtension(_ path: String) -> String {
        guard let ext = moduleExtensions.first(where: path.hasSuffix) else { return path }
        return String(path.dropLast(ext.count))
    }

    static func moduleName(_ path: String) -> String { stripModuleExtension(fileName(path)) }

    /// nil when the specifier climbs above the repository root (#44987).
    static func resolveRelative(_ from: String, _ specifier: String) -> String? {
        var segments = from.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)
        for part in specifier.split(separator: "/", omittingEmptySubsequences: false) {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if segments.isEmpty { return nil }
                segments.removeLast()
            } else {
                segments.append(String(part))
            }
        }
        return segments.joined(separator: "/")
    }

    /// `importedPaths` (6347). An exact path wins (#44591), and a relative import never falls back to a same-named
    /// module elsewhere (#44623).
    static func importedPaths(_ path: String, _ lines: [String], exactPaths: Set<String>, byModulePath: [String: String],
                              byModuleName: [String: String]) -> Set<String> {
        var imported: Set<String> = []
        for line in lines where line.contains("from") || line.contains("import") || line.contains("require") {
            for match in importSpecifier.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let range = Range(match.range(at: 1), in: line) else { continue }
                // Bundler queries such as `?worker` or `?url` name the same file.
                var specifier = String(line[range])
                if let q = specifier.firstIndex(of: "?") { specifier = String(specifier[..<q]) }
                let isRelative = specifier.hasPrefix(".")
                guard !specifier.isEmpty, let resolvedPath = isRelative ? resolveRelative(path, specifier) : specifier else { continue }
                let resolved = stripModuleExtension(resolvedPath)
                // `.` or `..` that lands on the repository root can only mean its index file.
                let target = resolvedPath.isEmpty
                    ? byModulePath["index"]
                    : (exactPaths.contains(resolvedPath) ? resolvedPath : nil) ?? byModulePath[resolved]
                        ?? byModulePath[resolved + "/index"] ?? (isRelative ? nil : byModuleName[moduleName(resolved)])
                if let target, target != path { imported.insert(target) }
            }
        }
        return imported
    }

    /// `orderByImports` (:146-195): a topological order that always takes the alphabetically first ready file, and
    /// breaks a cycle with the first file not yet listed.
    static func orderByImports(_ paths: [String], _ imports: [String: Set<String>]) -> [String] {
        let sorted = paths.sorted { $0.localizedCompare($1) == .orderedAscending }
        let index = Dictionary(sorted.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var inDegree = [Int](repeating: 0, count: sorted.count)
        var dependents = [[Int]](repeating: [], count: sorted.count)
        for (i, path) in sorted.enumerated() {
            for dependency in imports[path] ?? [] {
                guard let d = index[dependency] else { continue }
                inDegree[i] += 1
                dependents[d].append(i)
            }
        }
        // ponytail: linear min over the ready list, a heap (T3's #42233) if PRs with thousands of files feel slow
        var ready = sorted.indices.filter { inDegree[$0] == 0 }
        var emitted = [Bool](repeating: false, count: sorted.count)
        var nextRemaining = 0
        var ordered: [String] = []
        for _ in sorted.indices {
            let next: Int
            if let m = ready.indices.min(by: { ready[$0] < ready[$1] }) {
                next = ready.remove(at: m)
            } else {
                while emitted[nextRemaining] { nextRemaining += 1 }
                next = nextRemaining
                nextRemaining += 1
            }
            emitted[next] = true
            ordered.append(sorted[next])
            for dependent in dependents[next] where !emitted[dependent] {
                inDegree[dependent] -= 1
                if inDegree[dependent] == 0 { ready.append(dependent) }
            }
        }
        return ordered
    }

    /// `testedSourcePosition` (6347): `a.logic.test.ts` covers `a.logic.ts`, `a.browser.test.ts` covers `a.ts`, and a
    /// source beside the test wins over a same-named one in another folder (#45077).
    static func testedSourcePosition(_ path: String, _ positions: [String: Int], _ pathPositions: [String: Int]) -> Int {
        let directory = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        var name = fileName(path)
        if let match = name.range(of: #"\.(?:test|spec)\..*$"#, options: .regularExpression) { name.removeSubrange(match) }
        name = affixedTestName.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: "$1")
        return longestPrefixPosition(name) { pathPositions[directory + $0] }
            ?? longestPrefixPosition(name) { positions[$0] } ?? Int.max
    }

    static func longestPrefixPosition(_ name: String, _ positionOf: (String) -> Int?) -> Int? {
        var prefix = name
        while true {
            if let p = positionOf(prefix) { return p }
            guard let dot = prefix.lastIndex(of: "."), dot != prefix.startIndex else { return nil }
            prefix = String(prefix[..<dot])
        }
    }

    /// `stripExtension`: the path without the last extension of its file name.
    static func stripExtension(_ path: String) -> String {
        guard let dot = path.lastIndex(of: ".") else { return path }
        if let slash = path.lastIndex(of: "/"), slash > dot { return path }
        return String(path[..<dot])
    }

    /// `orderByImportsAndTier` (:211-268). Two files under one path (a type change) stay together.
    static func orderByImportsAndTier(_ paths: [String], lines: (Int) -> [String]) -> [Int] {
        var byPath: [String: [Int]] = [:]
        var unique: [String] = []
        for (i, path) in paths.enumerated() {
            if byPath[path] == nil { unique.append(path) }
            byPath[path, default: []].append(i)
        }
        let tiers = Dictionary(unique.map { ($0, tier($0)) }, uniquingKeysWith: { a, _ in a })
        let sources = unique.filter { tiers[$0] == .source }
        let exactPaths = Set(sources)
        var byModulePath: [String: String] = [:], byModuleName: [String: String] = [:]
        var ambiguous: Set<String> = []
        for path in sources {
            byModulePath[stripModuleExtension(path)] = path
            let name = moduleName(path)
            if byModuleName[name] != nil { ambiguous.insert(name) }
            byModuleName[name] = path
        }
        for name in ambiguous { byModuleName[name] = nil }
        // `./z` also names `z.d.ts` when the diff holds no real `z` module (6360 diffFileOrder.ts:290, #58206).
        for path in sources {
            if let m = path.wholeMatch(of: /(.+)\.d\.[cm]?ts/), byModulePath[String(m.1)] == nil { byModulePath[String(m.1)] = path }
        }
        var imports: [String: Set<String>] = [:]
        for path in sources {
            imports[path] = importedPaths(path, byPath[path]!.flatMap(lines), exactPaths: exactPaths,
                                          byModulePath: byModulePath, byModuleName: byModuleName)
        }
        let orderedSource = orderByImports(sources, imports)
        var positions: [String: Int] = [:], pathPositions: [String: Int] = [:]
        for (i, path) in orderedSource.enumerated() {
            if positions[baseName(path)] == nil { positions[baseName(path)] = i }
            pathPositions[stripExtension(path)] = i
        }
        let byName = { (l: String, r: String) in l.localizedCompare(r) == .orderedAscending }
        let testPositions = Dictionary(unique.filter { tiers[$0] == .test }.map { ($0, testedSourcePosition($0, positions, pathPositions)) },
                                       uniquingKeysWith: { a, _ in a })
        let tests = testPositions.keys.sorted { l, r in
            let a = testPositions[l]!, b = testPositions[r]!
            return a != b ? a < b : byName(l, r)
        }
        let generated = unique.filter { tiers[$0] == .generated }.sorted(by: byName)
        return (orderedSource + tests + generated).flatMap { byPath[$0]! }
    }
}
