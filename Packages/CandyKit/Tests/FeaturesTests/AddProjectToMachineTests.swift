import Foundation
import Testing
import T3Protocol
@testable import Features

/// Add to another machine (T3 #22180, #22254): addProjectToMachine.test.ts, useAddProjectTargets.ts and the dialog's
/// selection rules.
struct AddProjectToMachineTests {
    typealias A = AddProjectToMachine

    @Test func cloneUrlProtocols() {
        // addProjectToMachine.test.ts: GitHub in both forms, ssh:// and a custom port.
        #expect(A.cloneUrlProtocol("git@github.com:pingdotgg/t3code.git") == .ssh)
        #expect(A.cloneUrlProtocol("https://github.com/pingdotgg/t3code.git") == .https)
        #expect(A.cloneUrlProtocol("ssh://git@host.example/team/repo.git") == .ssh)
        #expect(A.cloneUrlProtocol("/Users/me/repo") == nil)
        #expect(A.cloneUrl("git@github.com:pingdotgg/t3code.git", for: .https) == "https://github.com/pingdotgg/t3code.git")
        #expect(A.cloneUrl("https://github.com/pingdotgg/t3code.git", for: .ssh) == "git@github.com:pingdotgg/t3code.git")
        #expect(A.cloneUrl("https://user@github.com/a/b.git", for: .ssh) == "git@github.com:a/b.git")
        #expect(A.cloneUrl(" https://github.com/a/b.git ", for: .https) == "https://github.com/a/b.git")
        #expect(A.cloneUrl("ssh://git@host.example:2222/team/repo.git", for: .https) == nil)
        #expect(A.cloneUrl("http://127.0.0.1:8080/demo.git", for: .ssh) == nil)
        #expect(A.cloneUrl("ssh://git@host.example/team/repo.git", for: .https) == "https://host.example/team/repo.git")
        #expect(A.remoteUrl(source: "git@github.com:a/b.git", protocol: .https) == "https://github.com/a/b.git")
    }

    /// The `cloneUrlForProtocol` table of 6360 shared/src/cloneUrl.test.ts (#57994 for visualstudio.com).
    @Test func cloneUrlForProtocolTable() {
        let cases: [(String, A.CloneProtocol, String?)] = [
            ("git@ssh.dev.azure.com:v3/Fabrikam/Project1/fab_repo", .https, "https://dev.azure.com/Fabrikam/Project1/_git/fab_repo"),
            ("https://dev.azure.com/Fabrikam/Project1/_git/fab_repo", .ssh, "git@ssh.dev.azure.com:v3/Fabrikam/Project1/fab_repo"),
            ("https://Fabrikam@dev.azure.com/Fabrikam/Project1/_git/fab_repo", .ssh, "git@ssh.dev.azure.com:v3/Fabrikam/Project1/fab_repo"),
            ("https://Fabrikam.visualstudio.com/Project1/_git/fab_repo", .ssh, "Fabrikam@vs-ssh.visualstudio.com:v3/Fabrikam/Project1/fab_repo"),
            ("https://Fabrikam.visualstudio.com/DefaultCollection/Project1/_git/fab_repo", .ssh,
             "Fabrikam@vs-ssh.visualstudio.com:v3/Fabrikam/Project1/fab_repo"),
            ("Fabrikam@vs-ssh.visualstudio.com:v3/Fabrikam/Project1/fab_repo", .https, "https://Fabrikam.visualstudio.com/Project1/_git/fab_repo"),
            ("https://bitbucket.org/workspace/repo.git", .ssh, "git@ssh.bitbucket.org:workspace/repo.git"),
            ("git@ssh.bitbucket.org:workspace/repo.git", .https, "https://bitbucket.org/workspace/repo.git"),
            ("ssh://git@gitlab.com/group/sub/repo.git", .https, "https://gitlab.com/group/sub/repo.git"),
            ("git@[2001:db8::1]:org/repo.git", .https, "https://[2001:db8::1]/org/repo.git"),
            ("[2001:db8::1]:org/repo.git", .https, "https://[2001:db8::1]/org/repo.git"),
            ("ssh://git@[2001:db8::1]/org/repo.git", .https, "https://[2001:db8::1]/org/repo.git"),
            ("https://[2001:db8::1]/org/repo.git", .ssh, "git@[2001:db8::1]:org/repo.git"),
            ("ssh://git@host.example/team/repo%20name#1?.git", .https, "https://host.example/team/repo%20name%231%3F.git"),
            ("ssh://git@host.example/team/my spec#100%.git", .https, "https://host.example/team/my%20spec%23100%25.git"),
            ("https://token@github.com/a/b.git", .https, "https://token@github.com/a/b.git"),
            ("https://token@github.com/a/b.git", .ssh, "git@github.com:a/b.git"),
            ("C:/repos/app", .https, nil),
        ]
        for (url, proto, expected) in cases { #expect(A.cloneUrl(url, for: proto) == expected, "\(url)") }
        for (literal, encoded) in [("my repo.git", "my%20repo.git"), ("repo%20name.git", "repo%2520name.git"), ("repo#1?.git", "repo%231%3F.git")] {
            let scp = "git@host.example:team/\(literal)", https = "https://host.example/team/\(encoded)"
            #expect(A.cloneUrl(https, for: .ssh) == scp)
            #expect(A.cloneUrl(scp, for: .https) == https)
            #expect(A.cloneUrl("ssh://git@host.example/team/\(encoded)", for: .https) == https)
        }
        #expect(A.remoteUrl(source: "http://127.0.0.1:8080/demo.git", protocol: .ssh) == "http://127.0.0.1:8080/demo.git")
        #expect(A.remoteUrl(source: "/local/repo", protocol: nil) == "/local/repo")
    }

    @Test func defaultCopiedFiles() {
        for path in [".env", ".env.local", "apps/web/.env.production", ".envrc", "worker/.dev.vars"] {
            #expect(A.isDefaultCopiedFile(path), "\(path)")
        }
        for path in [".env.", "env", ".environment", "notes.env", "dist/app.js", ".dev.vars.bak"] {
            #expect(!A.isDefaultCopiedFile(path), "\(path)")
        }
    }

    @Test func ignoredFileSelection() {
        let files = [
            A.IgnoredFile(path: ".env", byteLength: 120),
            A.IgnoredFile(path: "apps/web/.env.local", byteLength: 2048),
            A.IgnoredFile(path: ".env.huge", byteLength: A.copyableFileMaxBytes + 1),
            A.IgnoredFile(path: "notes.txt", byteLength: 10),
        ]
        let picked = A.defaultSelection(files)
        #expect(picked == [".env", "apps/web/.env.local"])
        #expect(files[2].tooLarge && !files[0].tooLarge)
        #expect(A.IgnoredFile(path: "x", byteLength: A.copyableFileMaxBytes).tooLarge == false)
        let keyed = Dictionary(uniqueKeysWithValues: files.filter { picked.contains($0.path) }.map { ($0.path, $0) })
        // All picks every shown copyable file, then None clears them.
        let all = A.toggleShown(files, selected: keyed)
        #expect(Set(all.keys) == [".env", "apps/web/.env.local", "notes.txt"])
        #expect(A.toggleShown(files, selected: all).isEmpty)
        // A pick from another search stays when the shown files are toggled (98f2a92fc1's search).
        let other = A.IgnoredFile(path: "far/.env", byteLength: 1)
        #expect(Set(A.toggleShown([files[3]], selected: [other.path: other]).keys) == ["far/.env", "notes.txt"])
        #expect(A.toggleShown([files[3]], selected: [other.path: other, "notes.txt": files[3]]).keys.sorted() == ["far/.env"])
        #expect(A.selectionSummary(keyed, total: 4) == "2 of 4 \u{00B7} 2.12 KB")
        #expect(A.selectionSummary([:], total: 4) == "0 of 4")
        // The cap of 200 picks.
        let many = (0..<250).map { A.IgnoredFile(path: "f\($0)", byteLength: 1) }
        #expect(A.toggleShown(many, selected: [:]).count == A.copiedFilesMaxCount)
        #expect(A.filesCaption(0) == "no files")
        #expect(A.filesCaption(1) == "+ 1 file")
        #expect(A.filesCaption(3) == "+ 3 files")
    }

    @Test func decodesTheIgnoredFileList() {
        let reply: JSONValue = .object([
            "files": .array([
                .object(["path": .string(".env"), "byteLength": .number(42)]),
                .object(["path": .string(""), "byteLength": .number(1)]),
                .object(["path": .string("b"), "byteLength": .string("x")]),
            ]),
            "truncated": .bool(true),
        ])
        let (files, truncated) = A.ignoredFiles(reply)
        #expect(files == [A.IgnoredFile(path: ".env", byteLength: 42)])
        #expect(truncated)
        #expect(A.ignoredFiles(nil).files.isEmpty)
    }

    @Test func targets() {
        func candidate(_ id: String, _ label: String, connected: Bool = true, canClone: Bool = true, tracks: Bool = true) -> A.Candidate {
            .init(target: .init(environmentId: id, label: label, machine: "server"), connected: connected, canClone: canClone, tracksClones: tracks)
        }
        let candidates = [
            candidate("local", "This Mac"), candidate("b", "Studio"), candidate("a", "Air"),
            candidate("off", "Offline", connected: false), candidate("ro", "Read only", canClone: false),
            candidate("old", "Old server", tracks: false), candidate("member", "Has it"),
        ]
        let out = A.targets(remoteUrl: "git@github.com:a/b.git", sourceEnvironmentId: "local", projectEnvironmentIds: ["member"], candidates: candidates)
        #expect(out.map(\.environmentId) == ["a", "b"])
        #expect(A.targets(remoteUrl: nil, sourceEnvironmentId: "local", projectEnvironmentIds: [], candidates: candidates).isEmpty)
        #expect(A.targets(remoteUrl: "", sourceEnvironmentId: "local", projectEnvironmentIds: [], candidates: candidates).isEmpty)
    }

    @Test func subdirectoryAndDestination() {
        #expect(A.projectSubdirectory(repositoryRoot: "/r/repo", workspaceRoot: "/r/repo/apps/web") == "apps/web")
        #expect(A.projectSubdirectory(repositoryRoot: "/r/repo/", workspaceRoot: "/r/repo/apps") == "apps")
        #expect(A.projectSubdirectory(repositoryRoot: "/r/repo", workspaceRoot: "/r/repo") == "")
        #expect(A.projectSubdirectory(repositoryRoot: "/r/repo", workspaceRoot: "/r/repository") == "")
        #expect(A.projectSubdirectory(repositoryRoot: nil, workspaceRoot: "/r/repo/x") == "")
        #expect(A.projectSubdirectory(repositoryRoot: "C:\\r", workspaceRoot: "C:\\r\\a\\b") == "a/b")
        #expect(A.defaultDestination(baseDirectory: nil, remoteUrl: "git@github.com:a/demo.git") == "~/demo")
        #expect(A.defaultDestination(baseDirectory: " ~/code ", remoteUrl: "https://github.com/a/demo") == "~/code/demo")
        #expect(A.defaultDestination(baseDirectory: "/srv/", remoteUrl: "http://127.0.0.1:47398/demo.git") == "/srv/demo")
    }

    @Test func requestPayloads() {
        #expect(A.listIgnoredFilesPayload(cwd: "/r/repo") == .object(["cwd": .string("/r/repo")]))
        #expect(A.listIgnoredFilesPayload(cwd: "/r/repo", query: "  ") == .object(["cwd": .string("/r/repo")]))
        #expect(A.listIgnoredFilesPayload(cwd: "/r/repo", query: " .env ") == .object(["cwd": .string("/r/repo"), "query": .string(".env")]))
        #expect(A.listIgnoredFilesPayload(cwd: "/r", query: String(repeating: "a", count: 300))["query"]?.stringValue?.count == 256)
        // An unchecked byte length never traps.
        #expect(A.ignoredFiles(.object(["files": .array([.object(["path": .string("x"), "byteLength": .number(1e300)])])])).files.isEmpty)
        #expect(A.readFilePayload(cwd: "/r/repo", relativePath: ".env") == .object(["cwd": .string("/r/repo"), "relativePath": .string(".env")]))
        #expect(A.cloneStartPayload(projectId: "p1", title: "Demo", createdAt: "2026-10-22T00:00:00.000Z",
                                    remoteUrl: "git@github.com:a/b.git", destinationPath: "~/b") == .object([
            "projectId": .string("p1"), "title": .string("Demo"), "createdAt": .string("2026-10-22T00:00:00.000Z"),
            "remoteUrl": .string("git@github.com:a/b.git"), "destinationPath": .string("~/b"),
        ]))
        #expect(A.writeFilePayload(cwd: "/c/b", subdirectory: "", relativePath: ".env", contents: "A=1") == .object([
            "cwd": .string("/c/b"), "relativePath": .string(".env"), "contents": .string("A=1"),
        ]))
        #expect(A.writeFilePayload(cwd: "/c/b", subdirectory: "apps/web", relativePath: ".env", contents: "")["relativePath"] == .string("apps/web/.env"))
        #expect(A.copyFailureTitle(count: 1, machine: "Studio") == "Could not copy 1 file to Studio")
        #expect(A.copyFailureTitle(count: 2, machine: "Studio") == "Could not copy 2 files to Studio")
    }

    @Test func copyingFilesHoldsSends() {
        #expect(ComposerLogic.projectCloneSendBlockReason(running: false, done: true, copyingFiles: true) == "Copying files")
        #expect(ComposerLogic.projectCloneSendBlockReason(running: nil, done: false, copyingFiles: true) == "Copying files")
        #expect(ComposerLogic.projectCloneSendBlockReason(running: true, done: false, copyingFiles: true) == "Cloning repository")
        #expect(ComposerLogic.projectCloneSendBlockReason(running: false, done: false, copyingFiles: true) == "Repository not cloned")
    }

    @MainActor @Test func runOnListOffersTheDialog() {
        let runOn = RunOnControl()
        runOn.options = [RunOnOption(environmentId: "local", label: "This Mac", machine: "laptop")]
        runOn.selectedId = "local"
        #expect(!runOn.interactive)
        #expect(runOn.addToMachineMenuItem() == nil)
        var opened: [String?] = []
        runOn.onAddToMachine = { opened.append($0) }
        runOn.addTargets = [.init(environmentId: "b", label: "Studio", machine: "server")]
        #expect(runOn.interactive)
        let items = runOn.listItems()
        #expect(items.last?.title == "Add to another machine")
        #expect(items.last?.mutedUntilHighlighted == true)
        items.last?.action?()
        guard let sub = runOn.addToMachineMenuItem(), case .submenu(let children) = sub.kind else { Issue.record("no submenu"); return }
        #expect(children.map(\.title) == ["Studio"])
        children[0].action?()
        #expect(opened == [nil, "b"])
    }

    /// 0f74ff8e3a: a fork clones its own remote, not the upstream the identity groups under.
    @Test func forkClonesItsOwnRemote() throws {
        func project(_ identity: String) throws -> ProjectShell {
            try JSONDecoder().decode(ProjectShell.self, from: Data("""
                {"id":"p","title":"t","workspaceRoot":"/w","scripts":[],"createdAt":"2026-10-25T00:00:00.000Z",
                 "updatedAt":"2026-10-25T00:00:00.000Z","repositoryIdentity":\(identity)}
                """.utf8))
        }
        let upstream = #"{"canonicalKey":"github.com/up/r","locator":{"source":"git-remote","remoteName":"upstream","remoteUrl":"https://github.com/up/r.git"}"#
        #expect(A.remoteUrl(try project(upstream + "}")) == "https://github.com/up/r.git")
        let fork = upstream + #","origin":{"canonicalKey":"github.com/me/r","remoteUrl":"https://github.com/me/r.git"}}"#
        #expect(A.remoteUrl(try project(fork)) == "https://github.com/me/r.git")
    }

    /// #41756: a login in an HTTP(S) remote never reaches the clone; an SSH user stays.
    @Test func remoteUrlDropsCredentials() {
        #expect(AddProjectToMachine.withoutCredentials("https://user:tok@github.com/a/b.git?x=1#f") == "https://github.com/a/b.git#f")
        #expect(AddProjectToMachine.withoutCredentials("HTTP://tok@host/r") == "HTTP://host/r")
        #expect(AddProjectToMachine.withoutCredentials("git@github.com:a/b.git") == "git@github.com:a/b.git")
        #expect(AddProjectToMachine.withoutCredentials("ssh://git@host/r?x") == "ssh://git@host/r?x")
    }

    /// cloneUrl.test.ts at 6347 (32fd940de5).
    @Test(arguments: [
        ("https://user:pa@ss@git.example.com/repo.git?token=1", "https://git.example.com/repo.git"),
        ("ssh://git@git.example.com/repo.git", "ssh://git@git.example.com/repo.git"),
        ("ssh://git:pa@ss@git.example.com:2222/repo.git", "ssh://git@git.example.com:2222/repo.git"),
        ("git+ssh://git:secret@git.example.com/repo.git", "git+ssh://git@git.example.com/repo.git"),
        ("ssh+git://git:secret@git.example.com/repo.git", "ssh+git://git@git.example.com/repo.git"),
        ("notssh://token@git.example.com/repo.git", "notssh://git.example.com/repo.git"),
        ("sshx://token@git.example.com/repo.git", "sshx://git.example.com/repo.git"),
        ("ftp://user:secret@git.example.com/repo.git", "ftp://git.example.com/repo.git"),
        ("ftps://user:secret@git.example.com/repo.git", "ftps://git.example.com/repo.git"),
        ("git://git.example.com/repo.git", "git://git.example.com/repo.git"),
        ("ftp://git.example.com/repo.git?token=1", "ftp://git.example.com/repo.git"),
        ("ssh://git:secret@git.example.com/repo.git?token=1", "ssh://git@git.example.com/repo.git?token=1"),
        ("ftp://user:pa#ss@git.example.com/repo.git", "ftp://git.example.com/repo.git"),
        ("ftp://user:pa?ss@git.example.com/repo.git", "ftp://git.example.com/repo.git"),
        ("https://user:pa#ss@git.example.com/repo.git", "https://git.example.com/repo.git"),
        ("ssh://git:pa#ss@git.example.com/repo.git", "ssh://git@git.example.com/repo.git"),
        ("ssh://git:pa?ss@git.example.com/repo.git", "ssh://git@git.example.com/repo.git"),
        ("ssh://git@git.example.com/repo.git?x=1", "ssh://git@git.example.com/repo.git?x=1"),
        ("  https://user:secret@git.example.com/repo.git", "https://git.example.com/repo.git"),
        ("git@git.example.com:team/repo.git", "git@git.example.com:team/repo.git"),
        ("helper::https://user:secret@git.example.com/repo.git", "helper::https://git.example.com/repo.git"),
        ("helper::ftp://user:secret@git.example.com/repo.git", "helper::ftp://git.example.com/repo.git"),
    ])
    func remoteLoginsAreDropped(remote: String, expected: String) {
        #expect(AddProjectToMachine.withoutCredentials(remote) == expected)
    }

    /// `withDecodedBom` (6479125b87): only a read exactly 3 bytes longer than its text gets the BOM back.
    @Test(arguments: [("a=1\n", 7.0, "\u{FEFF}a=1\n"), ("a=1\n", 4.0, "a=1\n"), ("é", 5.0, "\u{FEFF}é"), ("é", 4.0, "é")])
    func byteOrderMarkSurvivesTheCopy(contents: String, byteLength: Double, expected: String) {
        #expect(AddProjectToMachine.withDecodedBom(contents, byteLength: .number(byteLength)) == expected)
        #expect(AddProjectToMachine.withDecodedBom(contents, byteLength: nil) == contents)
    }
}
