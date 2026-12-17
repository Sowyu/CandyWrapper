import Foundation

/// Where a changed file opens (6360 diffFileActions.ts and DiffPanel.tsx `repositoryFileTarget`, #47394, #47610,
/// #48637): a Git scope lists paths from its repository's folder, which can sit inside the thread's folder or around it.
public enum DiffFileActions {
    /// The path relative to the thread's folder for the file viewer, or nil when it lies outside and opens in the
    /// editor at `absolute`.
    public struct Target: Equatable, Sendable {
        public var threadPath: String?
        public var absolute: String
    }

    public static func target(_ filePath: String, repositoryCwd: String, workspaceRoot: String) -> Target {
        let absolute = join(repositoryCwd, filePath)
        // A repository inside the thread's folder: its folder goes in front. A leading `~` reads as the home folder
        // and a POSIX backslash as a separator, so those open in the editor.
        if let folder = workspaceRelative(repositoryCwd, root: workspaceRoot) {
            guard !folder.hasPrefix("~"), !folder.contains("\\") else { return Target(threadPath: nil, absolute: absolute) }
            let path = folder == "." ? filePath : folder + "/" + filePath
            return Target(threadPath: resolve(path, workspaceRoot: workspaceRoot, repositoryRoot: nil), absolute: absolute)
        }
        // The thread's folder inside the repository: only the files below it open in the viewer.
        return Target(threadPath: resolve(filePath, workspaceRoot: workspaceRoot, repositoryRoot: repositoryCwd), absolute: absolute)
    }

    /// `resolveDiffPathForWorkspace`: the workspace-relative path, or nil when it leaves the workspace.
    public static func resolve(_ filePath: String, workspaceRoot: String?, repositoryRoot: String?) -> String? {
        let windows = [workspaceRoot, repositoryRoot].contains { ($0.map { FileLinks.isWindowsAbsolutePath($0) } ?? false) }
        if filePath.hasPrefix("/") || FileLinks.isWindowsAbsolutePath(filePath) {
            return workspaceRelative(filePath, root: workspaceRoot).flatMap { segments($0, windows: windows) }?.joined(separator: "/")
        }
        guard let file = segments(filePath, windows: windows) else { return nil }
        guard let workspace = workspaceSegments(workspaceRoot, repositoryRoot), !workspace.isEmpty else { return file.joined(separator: "/") }
        let insensitive = (repositoryRoot.map { FileLinks.isWindowsAbsolutePath($0) } ?? false)
        guard file.count >= workspace.count,
              zip(file, workspace).allSatisfy({ insensitive ? $0.lowercased() == $1.lowercased() : $0 == $1 }) else { return nil }
        let rest = file.dropFirst(workspace.count)
        return rest.isEmpty ? nil : rest.joined(separator: "/")
    }

    /// `joinDiffFilePath`: no tilde expansion or trimming, so `~` folders and names with edge spaces stay literal.
    static func join(_ cwd: String, _ relative: String) -> String {
        let separator = FileLinks.isWindowsAbsolutePath(cwd) ? "\\" : "/"
        var root = cwd
        while root.count > 1, root.hasSuffix("/") || root.hasSuffix("\\") { root.removeLast() }
        return root.hasSuffix(separator) ? root + relative : root + separator + relative
    }

    private static func segments(_ path: String, windows: Bool) -> [String]? {
        if path.hasPrefix("/") || FileLinks.isWindowsAbsolutePath(path) || path.range(of: "^[a-zA-Z]:", options: .regularExpression) != nil { return nil }
        // On POSIX a backslash is part of a name, but `..` is refused either way.
        if path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") { return nil }
        let parts = path.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "/" || (windows && $0 == "\\") })
            .map(String.init).filter { $0 != "." }
        return parts.isEmpty ? nil : parts
    }

    /// `repositoryRelativeWorkspaceSegments`.
    private static func workspaceSegments(_ workspaceRoot: String?, _ repositoryRoot: String?) -> [String]? {
        guard let workspaceRoot, let repositoryRoot else { return nil }
        let workspace = trimTrailing(workspaceRoot), repository = trimTrailing(repositoryRoot)
        if workspace == repository { return [] }
        let separator: Character = FileLinks.isWindowsAbsolutePath(repository) ? "\\" : "/"
        let prefix = repository.hasSuffix(String(separator)) ? repository : repository + String(separator)
        guard workspace.hasPrefix(prefix) else { return nil }
        return workspace.dropFirst(prefix.count).split(separator: separator).map(String.init)
    }

    /// `normalizeFileMetadataPath` for POSIX roots: trailing separators go, spaces stay (#48637).
    private static func trimTrailing(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") || p.hasSuffix("\\") { p.removeLast() }
        return p
    }

    /// `workspaceRelativeFilePath` (shared/path.ts:176-205) for POSIX roots.
    static func workspaceRelative(_ path: String, root: String?) -> String? {
        guard let root, !root.isEmpty else { return nil }
        var r = root
        while r.hasSuffix("/") { r.removeLast() }
        var trimmed = path
        while trimmed.hasSuffix("/"), trimmed.count > 1 { trimmed.removeLast() }
        if trimmed == r { return "." }
        guard path.hasPrefix(r + "/") else { return nil }
        let relative = String(path.dropFirst(r.count + 1).drop { $0 == "/" })
        var depth = 0
        for segment in relative.split(separator: "/", omittingEmptySubsequences: false) {
            if segment == ".." { depth -= 1 } else if !segment.isEmpty, segment != "." { depth += 1 }
            if depth < 0 { return nil }
        }
        return relative
    }
}
