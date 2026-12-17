import Foundation
import T3Protocol

/// "Add to another machine" (T3 #22180 and #22254): the rules behind the Run on entry and its dialog.
/// Clone URL rewriting, ignored file picks and the request payloads come from apps/web/src/lib/addProjectToMachine.ts,
/// the target list from hooks/useAddProjectTargets.ts and the rest from components/AddProjectToMachineDialog.tsx.
public enum AddProjectToMachine {
    /// A machine the project can be cloned onto (`AddProjectTarget`).
    public struct Target: Equatable, Sendable {
        public var environmentId: String
        public var label: String
        public var machine: String
        public init(environmentId: String, label: String, machine: String) {
            self.environmentId = environmentId; self.label = label; self.machine = machine
        }
    }

    /// What `useAddProjectTargets` reads about each connected environment.
    public struct Candidate: Equatable, Sendable {
        public var target: Target
        /// `canCreateProjectInEnvironment`: the connection phase is "connected".
        public var connected: Bool
        /// The session grants `source-control:write`.
        public var canClone: Bool
        /// The server config advertises `projectCloneTracking`.
        public var tracksClones: Bool
        public init(target: Target, connected: Bool, canClone: Bool, tracksClones: Bool) {
            self.target = target; self.connected = connected; self.canClone = canClone; self.tracksClones = tracksClones
        }
    }

    /// `useAddProjectTargets` (useAddProjectTargets.ts:16-41): connected machines that do not have the project
    /// yet and can clone it, by label. A project without a git remote gets none.
    public static func targets(remoteUrl: String?, sourceEnvironmentId: String?, projectEnvironmentIds: [String],
                               candidates: [Candidate]) -> [Target] {
        guard let remoteUrl, !remoteUrl.isEmpty else { return [] }
        let has = Set(projectEnvironmentIds + [sourceEnvironmentId].compactMap { $0 })
        return candidates
            .filter { !has.contains($0.target.environmentId) && $0.canClone && $0.connected && $0.tracksClones }
            .map(\.target)
            .sorted { $0.label.localizedCompare($1.label) == .orderedAscending }
    }

    /// The repository's remote URL from a project's repository identity: a fork's own remote first, so the copy
    /// clones the fork and not its upstream (AddProjectToMachineDialog.tsx:87-90, T3 0f74ff8e3a).
    public static func remoteUrl(_ project: ProjectShell?) -> String? {
        // An older server reports the remote as configured, login included (#41756, AddProjectToMachineDialog.tsx:111-116).
        (project?.repositoryIdentity?.origin?.remoteUrl ?? project?.repositoryIdentity?.locator["remoteUrl"]?.stringValue)
            .map(withoutCredentials)
    }

    /// `withoutRemoteUrlCredentials` (shared/cloneUrl.ts at 6347, 32fd940de5): a URL loses its password, and every
    /// scheme git does not reach over SSH also loses its user and query. SSH URLs keep the user and query, which git
    /// sends as part of the address. Git's `<helper>::<address>` form is cleaned inside its address.
    public static func withoutCredentials(_ url: String) -> String {
        let trimmed = String(url.drop { $0.isWhitespace })
        if let helper = groups(remoteHelper, trimmed), let name = helper[0], let address = helper[1] {
            return name + withoutCredentials(address)
        }
        guard let parts = groups(schemeUrl, trimmed), let scheme = parts[0] else { return trimmed }
        let authority = parts[1] ?? "", path = parts[2] ?? ""
        // Userinfo may hold `@`, `#` and `?`: the last `@` before the first slash ends it.
        let at = authority.range(of: "@", options: .backwards)
        let login = at.map { String(authority[..<$0.lowerBound]) }
        let address = (at.map { String(authority[$0.upperBound...]) } ?? authority) + path
        // Git reaches these schemes over SSH (`get_protocol` in connect.c compares them exactly).
        guard ["ssh://", "git+ssh://", "ssh+git://"].contains(scheme) else {
            return scheme + address.replacingOccurrences(of: "\\?[^#]*", with: "", options: .regularExpression)
        }
        let user = login.flatMap { $0.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) } ?? ""
        return scheme + (user.isEmpty ? "" : user + "@") + address
    }

    private static let remoteHelper = try! NSRegularExpression(pattern: #"^([a-z][a-z0-9+.-]*::)([\s\S]*)$"#, options: .caseInsensitive)
    private static let schemeUrl = try! NSRegularExpression(pattern: #"^([a-z][a-z0-9+.-]*://)([^/]*)([\s\S]*)$"#, options: .caseInsensitive)

    // MARK: Clone URLs (addProjectToMachine.ts:20-59)

    public enum CloneProtocol: String, Sendable { case ssh, https }

    private struct ParsedUrl { var proto: CloneProtocol; var host: String; var path: String; var customPort: Bool; var scp = false }

    // shared/src/cloneUrl.ts:5-8 at 6360. Userinfo may contain `@`; the last one before the first slash separates the host.
    private static let scpLike = try! NSRegularExpression(pattern: #"^(?:[^@/\s]+@)?(\[[^\]@/\s]+\]|[^:/\s\[\]]+):(?!//)(.+)$"#)
    private static let sshUrl = try! NSRegularExpression(pattern: #"^ssh://(?:[^/\s]*@)?(\[[^\]@/\s]+\]|[^@:/\s]+)(:\d+)?/(.+)$"#)
    private static let httpsUrl = try! NSRegularExpression(pattern: #"^https?://(?:[^/\s]*@)?(\[[^\]@/\s]+\]|[^@:/\s]+)(:\d+)?/(.+)$"#)
    private static let windowsDrive = try! NSRegularExpression(pattern: #"^[a-zA-Z]:(?:[/\\]|$)"#)
    private static let azureSshPath = try! NSRegularExpression(pattern: #"^v3/([^/?#]+)/([^/?#]+)/([^/?#]+)$"#)
    private static let azureHttpsPath = try! NSRegularExpression(pattern: #"^([^/?#]+)/([^/?#]+)/_git/([^/?#]+)$"#)
    private static let legacyAzureHost = try! NSRegularExpression(pattern: #"^([^.]+)\.visualstudio\.com$"#, options: .caseInsensitive)
    private static let legacyAzurePath = try! NSRegularExpression(pattern: #"^(?:DefaultCollection/)?([^/?#]+)/_git/([^/?#]+)$"#,
                                                                  options: .caseInsensitive)
    private static let bitbucketHost = try! NSRegularExpression(pattern: #"^(?:(?:alt)?ssh\.)?bitbucket\.org$"#, options: .caseInsensitive)
    /// `encodeURIComponent`'s unreserved set.
    private static let uriComponent = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    private static func groups(_ regex: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }

    private static func parse(_ url: String) -> ParsedUrl? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if groups(windowsDrive, trimmed) != nil { return nil }
        if let g = groups(sshUrl, trimmed) { return ParsedUrl(proto: .ssh, host: g[0]!, path: g[2]!, customPort: g[1] != nil) }
        if let g = groups(httpsUrl, trimmed) { return ParsedUrl(proto: .https, host: g[0]!, path: g[2]!, customPort: g[1] != nil) }
        if let g = groups(scpLike, trimmed) { return ParsedUrl(proto: .ssh, host: g[0]!, path: g[1]!, customPort: false, scp: true) }
        return nil
    }

    /// `cloneUrlProtocol`.
    public static func cloneUrlProtocol(_ url: String) -> CloneProtocol? { parse(url)?.proto }

    /// `cloneUrlForProtocol`: the URL rewritten to the other protocol, since the other machine may only have SSH
    /// keys or only an HTTPS credential helper. Nil when it cannot be rewritten safely, such as a custom port
    /// (shared/src/cloneUrl.ts:76-123 at 6360).
    public static func cloneUrl(_ url: String, for proto: CloneProtocol) -> String? {
        guard let parsed = parse(url) else { return nil }
        if parsed.proto == proto { return url.trimmingCharacters(in: .whitespacesAndNewlines) }
        if parsed.customPort || (parsed.scp && parsed.path.hasPrefix("/")) { return nil }
        // SCP treats a raw URL query or fragment as part of the host or repository path.
        if parsed.proto == .https, url.contains(where: { $0 == "?" || $0 == "#" }) { return nil }
        // Azure's transports use different hosts and put the repository marker in different places.
        let host = parsed.host.lowercased()
        if parsed.proto == .ssh, host == "ssh.dev.azure.com" {
            return groups(azureSshPath, parsed.path).map { "https://dev.azure.com/\($0[0]!)/\($0[1]!)/_git/\($0[2]!)" }
        }
        if parsed.proto == .https, host == "dev.azure.com" {
            return groups(azureHttpsPath, parsed.path).map { "git@ssh.dev.azure.com:v3/\($0[0]!)/\($0[1]!)/\($0[2]!)" }
        }
        // Legacy organizations: `{org}@vs-ssh.visualstudio.com:v3/{org}/{project}/{repo}` over SSH,
        // `https://{org}.visualstudio.com/[DefaultCollection/]{project}/_git/{repo}` over HTTPS (#57994).
        if parsed.proto == .ssh, host == "vs-ssh.visualstudio.com" {
            return groups(azureSshPath, parsed.path).map { "https://\($0[0]!).visualstudio.com/\($0[1]!)/_git/\($0[2]!)" }
        }
        if parsed.proto == .https, let org = groups(legacyAzureHost, parsed.host)?[0] {
            return groups(legacyAzurePath, parsed.path).map { "\(org)@vs-ssh.visualstudio.com:v3/\(org)/\($0[0]!)/\($0[1]!)" }
        }
        // Bitbucket Cloud serves SSH only from `ssh.bitbucket.org` and HTTPS only from `bitbucket.org`.
        let target = groups(bitbucketHost, parsed.host) != nil ? (proto == .ssh ? "ssh.bitbucket.org" : "bitbucket.org") : parsed.host
        // SCP paths are literal; URI paths use percent escapes.
        if proto == .ssh { return parsed.path.removingPercentEncoding.map { "git@\(target):\($0)" } }
        let path: String
        if parsed.scp {
            let segments = parsed.path.split(separator: "/", omittingEmptySubsequences: false)
                .map { $0.addingPercentEncoding(withAllowedCharacters: uriComponent) }
            guard !segments.contains(nil) else { return nil }
            path = segments.map { $0! }.joined(separator: "/")
        } else {
            // Git sends an ssh:// path's space, `#`, `?` and lone `%` as typed.
            path = parsed.path.replacingOccurrences(of: #"%(?![\da-fA-F]{2})"#, with: "%25", options: .regularExpression)
                .replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "?", with: "%3F").replacingOccurrences(of: " ", with: "%20")
        }
        return "https://\(target)/\(path)"
    }

    /// The URL the clone uses (AddProjectToMachineDialog.tsx:86-90): the picked protocol's form, else the source's.
    public static func remoteUrl(source: String, protocol proto: CloneProtocol?) -> String {
        proto.flatMap { cloneUrl(source, for: $0) } ?? source
    }

    // MARK: Ignored files

    /// `COPYABLE_FILE_MAX_BYTES`: the server's read cap; a larger file would arrive truncated.
    public static let copyableFileMaxBytes = 1024 * 1024

    /// `ProjectIgnoredFile` (packages/contracts/src/project.ts:314-318).
    public struct IgnoredFile: Equatable, Sendable {
        public var path: String
        public var byteLength: Int
        public init(path: String, byteLength: Int) { self.path = path; self.byteLength = byteLength }
        public var tooLarge: Bool { byteLength > AddProjectToMachine.copyableFileMaxBytes }
    }

    /// `ProjectListIgnoredFilesResult`: the files and whether the server stopped at its limit of 200.
    public static func ignoredFiles(_ json: JSONValue?) -> (files: [IgnoredFile], truncated: Bool) {
        let files = (json?["files"]?.arrayValue ?? []).compactMap { entry -> IgnoredFile? in
            guard let path = entry["path"]?.stringValue, !path.isEmpty, let bytes = entry["byteLength"]?.doubleValue,
                  bytes.isFinite, bytes >= 0, bytes < 1e15 else { return nil }
            return IgnoredFile(path: path, byteLength: Int(bytes))
        }
        // The server caps a listing at 200; a larger answer is cut here too.
        return (Array(files.prefix(1000)), json?["truncated"]?.boolValue ?? false)
    }

    private static let defaultCopiedName = try! NSRegularExpression(pattern: #"^(?:\.env(?:\..+)?|\.envrc|\.dev\.vars)$"#)

    /// `withDecodedBom` (addProjectToMachine.ts, 6479125b87): a complete read decodes a leading UTF-8 BOM away, the only
    /// way the text comes out exactly 3 bytes shorter than the bytes read, so the copy puts it back.
    public static func withDecodedBom(_ contents: String, byteLength: JSONValue?) -> String {
        guard case .number(let n)? = byteLength, n - Double(contents.utf8.count) == 3 else { return contents }
        return "\u{FEFF}" + contents
    }

    /// `isDefaultCopiedFile`: env files are the ignored files people almost always want on a new machine.
    public static func isDefaultCopiedFile(_ path: String) -> Bool {
        let name = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
        return groups(defaultCopiedName, name) != nil
    }

    /// `defaultSelection` (AddProjectToMachineDialog.tsx:397-405): the env files small enough to copy.
    public static func defaultSelection(_ files: [IgnoredFile]) -> Set<String> {
        Set(files.filter { !$0.tooLarge && isDefaultCopiedFile($0.path) }.map(\.path))
    }

    /// `COPIED_FILES_MAX_COUNT` (6360 addProjectToMachine.ts:27).
    public static let copiedFilesMaxCount = 200

    /// The All and None button (6360 `toggleShownFiles`): every shown copyable file up to the cap, or none of them once
    /// all are picked. Picks made under another search stay.
    public static func toggleShown(_ shown: [IgnoredFile], selected: [String: IgnoredFile]) -> [String: IgnoredFile] {
        let copyable = shown.filter { !$0.tooLarge }
        let allPicked = copyable.allSatisfy { selected[$0.path] != nil }
        var next = selected
        for file in copyable {
            if allPicked { next[file.path] = nil } else if next.count < copiedFilesMaxCount { next[file.path] = file }
        }
        return next
    }

    /// "N of M · size" beside "Copy ignored files", M counting every ignored file whatever the search shows.
    public static func selectionSummary(_ selected: [String: IgnoredFile], total: Int) -> String {
        let bytes = selected.values.reduce(0) { $0 + $1.byteLength }
        return "\(selected.count) of \(total)" + (bytes > 0 ? " \u{00B7} \(StorageCleanupReport.formatBytes(Double(bytes)))" : "")
    }

    /// The arrow's caption (AddProjectToMachineDialog.tsx:234-238).
    public static func filesCaption(_ count: Int) -> String {
        count == 0 ? "no files" : "+ \(count) \(count == 1 ? "file" : "files")"
    }

    /// `projectSubdirectory` (AddProjectToMachineDialog.tsx:388-395): where a project sits below its repository's top
    /// folder. The clone lands at the top, so copied files keep the same path below it.
    public static func projectSubdirectory(repositoryRoot: String?, workspaceRoot: String) -> String {
        guard let repositoryRoot, !repositoryRoot.isEmpty else { return "" }
        var prefix = repositoryRoot
        while let last = prefix.last, last == "/" || last == "\\" { prefix.removeLast() }
        guard workspaceRoot.hasPrefix(prefix) else { return "" }
        let rest = workspaceRoot.dropFirst(prefix.count)
        guard let first = rest.first, first == "/" || first == "\\" else { return "" }
        return String(rest.dropFirst()).replacingOccurrences(of: "\\", with: "/")
    }

    /// The default folder on the other machine (AddProjectToMachineDialog.tsx:93-96): its add-project base directory
    /// (else `~/`) plus the repository's folder name.
    public static func defaultDestination(baseDirectory: String?, remoteUrl: String) -> String {
        let base = baseDirectory?.trimmingCharacters(in: .whitespaces) ?? ""
        let directory = base.isEmpty ? "~/" : PaletteAddProjectPaths.ensureDirectoryPath(base)
        return PaletteAddProjectPaths.cloneDestinationPath(directory, PaletteAddProjectPaths.cloneDirectoryName(remoteUrl))
    }

    // MARK: Requests

    /// `projects.listIgnoredFiles` (contracts/src/project.ts:309-311).
    /// A query is a case-insensitive path substring the server applies before its cap, at most 256 characters.
    public static func listIgnoredFilesPayload(cwd: String, query: String? = nil) -> JSONValue {
        guard let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return .object(["cwd": .string(cwd)]) }
        return .object(["cwd": .string(cwd), "query": .string(String(q.prefix(256)))])
    }

    /// `projects.readFile` for one file to copy (addProjectToMachine.ts:146-152).
    public static func readFilePayload(cwd: String, relativePath: String) -> JSONValue {
        .object(["cwd": .string(cwd), "relativePath": .string(relativePath)])
    }

    /// `projectClone.start` on the other machine (addProjectToMachine.ts:165-179).
    public static func cloneStartPayload(projectId: String, title: String, createdAt: String, remoteUrl: String, destinationPath: String) -> JSONValue {
        .object([
            "projectId": .string(projectId), "title": .string(title), "createdAt": .string(createdAt),
            "remoteUrl": .string(remoteUrl), "destinationPath": .string(destinationPath),
        ])
    }

    /// `projects.writeFile` into the clone (addProjectToMachine.ts:198-212), under the project's subdirectory.
    public static func writeFilePayload(cwd: String, subdirectory: String, relativePath: String, contents: String) -> JSONValue {
        .object([
            "cwd": .string(cwd), "relativePath": .string(subdirectory.isEmpty ? relativePath : "\(subdirectory)/\(relativePath)"),
            "contents": .string(contents),
        ])
    }

    /// The failed copy banner's title (addProjectToMachine.ts:222).
    public static func copyFailureTitle(count: Int, machine: String) -> String {
        "Could not copy \(count) \(count == 1 ? "file" : "files") to \(machine)"
    }
}
