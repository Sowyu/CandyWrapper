import Foundation
import T3Protocol

/// One entry of the Changes scope's comparison target picker (lib/baseRefChoices.ts): a local branch paired
/// with its remote, origin first, then the remote-only refs.
public struct DiffBaseRefChoice: Equatable, Sendable {
    public var id: String
    public var label: String
    public var local: VcsRef?
    public var remote: VcsRef?

    /// `buildBaseRefChoices`.
    public static func build(local: [VcsRef], remote: [VcsRef]) -> [DiffBaseRefChoice] {
        func branchName(_ ref: VcsRef) -> String {
            if let remoteName = ref.remoteName, ref.name.hasPrefix(remoteName + "/") { return String(ref.name.dropFirst(remoteName.count + 1)) }
            return ref.name
        }
        var unused = remote
        var choices = local.map { l -> DiffBaseRefChoice in
            let matches = unused.filter { branchName($0) == l.name }
            let pick = matches.first { $0.remoteName == "origin" } ?? matches.first
            if let pick, let i = unused.firstIndex(of: pick) { unused.remove(at: i) }
            return DiffBaseRefChoice(id: "local:\(l.name)", label: l.name, local: l, remote: pick)
        }
        choices += unused.map { DiffBaseRefChoice(id: "remote:\($0.name)", label: $0.name, local: nil, remote: $0) }
        return choices
    }

    /// `valueForBaseRefChoice`: the remote name when that is the picked ref, else the local one.
    public func value(selected: String?) -> String {
        if let selected, selected == remote?.name { return selected }
        return local?.name ?? remote?.name ?? id
    }
}

public extension DiffBaseRefChoice {
    /// `filterBaseRefChoices` (lib/baseRefChoices.ts:50-62): a choice matches on its label, local or remote name.
    static func filter(_ choices: [DiffBaseRefChoice], query: String) -> [DiffBaseRefChoice] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return choices }
        return choices.filter { choice in
            refSearchMatches(choice.label, query) || choice.local.map { refSearchMatches($0.name, query) } == true
                || choice.remote.map { refSearchMatches($0.name, query) } == true
        }
    }

    /// `refSearchMatches` (shared/git.ts:367-378): a code-unit substring match after lowercasing and folding
    /// final sigma, tried as typed and in NFD.
    static func refSearchMatches(_ name: String, _ query: String) -> Bool {
        func fold(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "ς", with: "σ") }
        func has(_ a: String, _ b: String) -> Bool { (fold(a) as NSString).range(of: fold(b), options: .literal).location != NSNotFound }
        return has(name, query) || has(name.decomposedStringWithCanonicalMapping, query.decomposedStringWithCanonicalMapping)
    }
}
