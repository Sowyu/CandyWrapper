import Foundation
import T3Protocol

/// The composer mention tooltip's metadata (`WorkspaceEntryTooltip`, 6360 chat/WorkspaceEntryIcon.tsx:26-43): the
/// path, then ` · <size>` once `filesystem.getMetadata` answers for the exact file the mention names (fa2a49fe94).
public enum ComposerMentionMetadata {
    public static let method = "filesystem.getMetadata"
    /// `FILESYSTEM_METADATA_PATH_MAX_LENGTH` (contracts filesystem.ts:5 at 6360).
    static let maxPathLength = 4096

    /// `getFileMetadataQueryAtom(..., literal: true)` (hooks/useFileMetadata.ts:27-64 at 6360): the host path to stat,
    /// or nil when it isn't absolute, is a network path, or is too long. A POSIX name may end in `:<digits>`, so under a
    /// POSIX cwd the mention is joined as written; a Windows name can't hold `:`, so there it reads as a position.
    public static func target(path: String, cwd: String?) -> String? {
        let host: String
        if path.range(of: "^file://", options: [.regularExpression, .caseInsensitive]) != nil {
            guard let url = URL(string: path), url.isFileURL else { return nil }
            host = url.path
        } else if path.hasPrefix("~/") || cwd == nil || cwd?.isEmpty == true {
            host = path
        } else if let cwd, !FileLinks.isWindowsAbsolutePath(cwd) {
            if FileLinks.isAbsolutePath(path) {
                host = path
            } else {
                var relative = Substring(path)
                while relative.hasPrefix("./") { relative = relative.dropFirst(2) }
                host = cwd.hasSuffix("/") ? cwd + relative : cwd + "/" + relative
            }
        } else if let cwd {
            host = FileLinks.splitPosition(FileLinks.resolveAgainst(path, cwd: cwd)).path
        } else {
            host = path
        }
        let target = normalized(host)
        guard FileLinks.isAbsolutePath(target) || target.hasPrefix("~/") else { return nil }
        // Servers stat what they are asked about, and a network path leaks the Windows user's NTLM credentials to its
        // host before any chip is clicked.
        guard !isNetworkPath(target), target.utf16.count <= maxPathLength else { return nil }
        return target
    }

    /// `isNetworkPath` (shared/path.ts:14-16).
    static func isNetworkPath(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars.prefix(2))
        return scalars.count == 2 && scalars.allSatisfy { $0 == "/" || $0 == "\\" }
    }

    /// `normalizeFileMetadataPath` (shared/path.ts:77-82): trailing separators go; Windows paths keep their case here.
    static func normalized(_ value: String) -> String {
        var p = value
        while p.count > 1, p.hasSuffix("/") || p.hasSuffix("\\") { p.removeLast() }
        return p
    }

    public static func input(_ target: String) -> JSONValue {
        .object(["paths": .array([.string(target)])])
    }

    /// The tooltip's size suffix from the answer (`FilesystemGetMetadataResult`): ` · 12 KB` for a file whose
    /// `byteLength` is a whole, non-negative number, else nothing.
    public static func sizeSuffix(_ result: JSONValue?) -> String? {
        guard case .array(let entries)? = result?.objectValue?["entries"], let first = entries.first,
              case .number(let bytes)? = first.objectValue?["byteLength"],
              bytes.isFinite, bytes >= 0, bytes <= 1e15, bytes == bytes.rounded() else { return nil }
        return " · " + ComposerFileRow.formatSize(Int(bytes))
    }
}
