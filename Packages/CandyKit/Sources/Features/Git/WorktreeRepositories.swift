import Foundation
import T3Protocol

/// Which tracked Git repositories a new worktree thread gets a worktree of (`WorktreeRepositoriesControl.tsx`,
/// client-runtime threadRepositories.ts:630-720 and worktreeRepositoryChoiceStore.ts at 6360).
public enum WorktreeRepositories {
    /// `WorktreeRepositoryChoice`: a tracked Git folder with commits.
    public struct Choice: Equatable, Sendable {
        /// What `workspaceStrategy.repositories[].path` takes.
        public var repositoryPath: String
        public var name: String
        /// The folder from the project folder, `/`-separated, when it sits inside it.
        public var relativePath: String?
        public init(repositoryPath: String, name: String, relativePath: String? = nil) {
            self.repositoryPath = repositoryPath; self.name = name; self.relativePath = relativePath
        }
    }

    /// `FILTER_ABOVE_CHOICES`: a checklist this long gets a filter.
    public static let filterAboveChoices = 8

    /// `worktreeRepositoryChoices`: the project's tracked Git folders in its order. One with no commit yet has
    /// nothing to check out, and the server leaves it out of a new worktree.
    public static func choices(folders: [WorkspaceFolder], projectRoot: String) -> [Choice] {
        folders.compactMap { folder in
            guard folder.state == "git", folder.hasCommits != false else { return nil }
            let relative = relativeFolderPath(from: projectRoot, to: folder.path)
            let inside = relative.map { !$0.isEmpty && $0 != ".." && !$0.hasPrefix("../") && !$0.hasPrefix("/") } ?? false
            return Choice(repositoryPath: folder.path, name: folder.name, relativePath: inside ? relative : nil)
        }
    }

    /// `relativeFolderPath` (threadRepositories.ts:137-157) for POSIX paths: case-sensitive segments.
    static func relativeFolderPath(from: String, to: String) -> String? {
        guard from.hasPrefix("/"), to.hasPrefix("/") else { return nil }
        let source = from.split(separator: "/"), target = to.split(separator: "/")
        var shared = 0
        while shared < source.count, shared < target.count, source[shared] == target[shared] { shared += 1 }
        return (Array(repeating: "..", count: source.count - shared) + target[shared...].map(String.init)).joined(separator: "/")
    }

    /// `WorktreeRepositorySelection`.
    public struct Selection: Equatable, Sendable {
        /// Chosen tracked paths, in the choices' order.
        public var selected: [String]
        public var label: String
        /// Nothing is selected only because the project tracks too many to take them all by default.
        public var needsChoice: Bool
        /// `workspaceStrategy.repositories`: nil until the user chooses, so the server applies its default.
        public var strategyRepositories: [String]?
    }

    /// `resolveWorktreeRepositorySelection`: without a choice it mirrors the server, all of them up to
    /// `TASK_FOLDER_DEFAULT_REPOSITORIES_MAX`, none above. Chosen paths the project no longer tracks drop once
    /// its folders are known. `choices` is nil while they load.
    public static func selection(choices: [Choice]?, chosen: [String]?) -> Selection {
        guard let choices else {
            return Selection(selected: chosen ?? [], label: "Repositories", needsChoice: false, strategyRepositories: chosen)
        }
        let takesAll = choices.count <= WorkspaceRPC.defaultRepositoriesMax
        let wanted = chosen.map(Set.init)
        let selected = choices.map(\.repositoryPath).filter { wanted?.contains($0) ?? takesAll }
        let needsChoice = chosen == nil && !takesAll
        let label = needsChoice ? "Choose repositories"
            : selected.isEmpty ? "No repositories"
            : selected.count != 1 && selected.count == choices.count ? "All repositories"
            : selected.count == 1 ? "1 repository" : "\(selected.count) repositories"
        return Selection(selected: selected, label: label, needsChoice: needsChoice, strategyRepositories: chosen == nil ? nil : selected)
    }

    /// `foldSearchText` (shared/path.ts:129-135): lowercased, Latin accents dropped, so "cafe" finds "Café" (#52027).
    // ponytail: folds accents on every script, T3 only on Latin letters; narrow it if a non-Latin match surprises someone
    public static func fold(_ text: String) -> String {
        text.allSatisfy(\.isASCII) ? text.lowercased() : text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    /// `matchesFilter`: the name or the shown path contains the folded filter.
    public static func matches(_ choice: Choice, filter: String) -> Bool {
        let filter = fold(filter.trimmingCharacters(in: .whitespaces))
        return filter.isEmpty || fold(choice.name).contains(filter) || fold(choice.relativePath ?? choice.repositoryPath).contains(filter)
    }

    /// The paths after the checkbox for `path` turns `on`, in the choices' order.
    public static func toggled(_ path: String, on: Bool, selected: [String], choices: [Choice]) -> [String] {
        let current = Set(selected)
        return choices.map(\.repositoryPath).filter { $0 == path ? on : current.contains($0) }
    }

    /// The launch's worktree strategy gains `repositories` once the user chose (useComposerSend.ts:1660-1670).
    /// Anything that is not a new worktree keeps its strategy.
    public static func applying(_ repositories: [String]?, to strategy: JSONValue) -> JSONValue {
        guard let repositories, case .object(var o) = strategy, o["type"]?.stringValue == "worktree" else { return strategy }
        // `PROJECT_TRACKED_FOLDERS_MAX` caps the wire array; the choices come from that same list.
        o["repositories"] = .array(repositories.prefix(64).map { .object(["path": .string($0)]) })
        return .object(o)
    }

    /// `planComposerTurn`'s base for a plain project folder (ChatView.logic.ts:1574-1580): the named branch, else
    /// `HEAD`, each repository's default branch.
    public static func plainProjectBaseRef(_ baseBranch: String) -> String { baseBranch.isEmpty ? "HEAD" : baseBranch }

    /// The toolbar text for a plain project folder starting a new worktree (BranchToolbar.tsx:974-982).
    public static func plainProjectBaseLabel(_ baseBranch: String) -> String {
        baseBranch.isEmpty ? "Each repository starts from its own default branch" : "Repositories start from \(baseBranch) where they have it"
    }
}

/// `worktreeRepositoryChoiceStore.ts`: per project, the repositories last chosen for a new worktree thread and the
/// branch a plain project folder's repositories start from. Saved in UserDefaults, written only on a change.
@MainActor
public final class WorktreeRepositoryChoiceStore {
    public static let shared = WorktreeRepositoryChoiceStore(defaults: .standard)
    private let defaults: UserDefaults
    private static let chosenKey = "worktreeRepositoryChoices.chosen.v1", baseKey = "worktreeRepositoryChoices.baseBranch.v1"
    private var chosen: [String: [String]]
    private var base: [String: String]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        chosen = defaults.dictionary(forKey: Self.chosenKey) as? [String: [String]] ?? [:]
        base = defaults.dictionary(forKey: Self.baseKey) as? [String: String] ?? [:]
    }

    /// The project's last choice, which a new draft starts from; nil before the first one.
    public func remembered(_ projectId: ProjectId) -> [String]? { chosen[projectId.rawValue] }
    public func remember(_ paths: [String], for projectId: ProjectId) {
        chosen[projectId.rawValue] = paths
        defaults.set(chosen, forKey: Self.chosenKey)
    }
    /// Empty until the user names one: each repository then starts from its own default branch.
    public func baseBranch(_ projectId: ProjectId) -> String { base[projectId.rawValue] ?? "" }
    public func setBaseBranch(_ branch: String, for projectId: ProjectId) {
        base[projectId.rawValue] = branch
        defaults.set(base, forKey: Self.baseKey)
    }
}
