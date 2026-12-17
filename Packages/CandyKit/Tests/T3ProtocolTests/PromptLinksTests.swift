import Foundation
import Testing
@testable import T3Protocol

/// Cases from packages/shared/src/promptLinks.test.ts (T3 3105), on CandyWrapper's own scheme.
struct PromptLinksTests {
    @Test func removesHiddenCharacters() {
        let tagged = "rate me" + String(String.UnicodeScalarView([Unicode.Scalar(0xE0041)!, Unicode.Scalar(0xE0042)!]))
        #expect(PromptLinks.sanitize("a\u{200B}b\u{202E}c\u{FEFF}\(tagged)") == .init(text: "abcrate me", hiddenCharacters: 5))
        #expect(PromptLinks.sanitize("a\u{2028}b\u{2029}c") == .init(text: "a\nb\nc", hiddenCharacters: 0))
        // promptLinks.test.ts at 6347 (#50019): a multiline prompt keeps its first line's indentation.
        #expect(PromptLinks.sanitize("\n    if ready:\n        print(\"go\")\n") == .init(text: "    if ready:\n        print(\"go\")", hiddenCharacters: 0))
        #expect(PromptLinks.sanitize("  Rate me  ").text == "Rate me")
    }

    @Test func keepsEmojiSequences() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", heart = "\u{2764}\u{FE0F}"
        #expect(PromptLinks.sanitize("\(family) \(heart)") == .init(text: "\(family) \(heart)", hiddenCharacters: 0))
        #expect(PromptLinks.sanitize("a\u{200D}b").hiddenCharacters == 1)
        #expect(PromptLinks.sanitize("\u{1F468}\u{200D}").hiddenCharacters == 1)
        #expect(PromptLinks.sanitize("\u{20000}\u{200D}\u{20001}").hiddenCharacters == 1)
    }

    @Test func readsANewThreadLink() throws {
        let link = try PromptLinks.parseNewThread("?prompt=Rate+me&repo=https://github.com/pingdotgg/t3code.git&provider=Codex&model=gpt-5").get()
        #expect(link == .new(prompt: .init(text: "Rate me", hiddenCharacters: 0), repository: .github("pingdotgg/t3code"),
                             provider: "codex", model: "gpt-5"))
    }

    @Test func readsAPullRequestLink() throws {
        let t3code = PromptLinks.PullRequest(.github("pingdotgg/t3code"), number: 42, url: "https://github.com/pingdotgg/t3code/pull/42")
        for pr in ["pingdotgg/t3code/42", "pingdotgg/t3code%2342", "https://github.com/pingdotgg/t3code/pull/42/files"] {
            let link = try PromptLinks.parseNewThread("?pr=\(pr)").get()
            #expect(link == .pullRequest(t3code, prompt: nil), "\(pr)")
        }
        let bitbucket = PromptLinks.Repository(host: "bitbucket.org", path: "atlassian/python-bitbucket", url: "https://bitbucket.org/atlassian/python-bitbucket")
        #expect(PromptLinks.parsePullRequest("https://bitbucket.org/atlassian/python-bitbucket/pull-requests/7/overview")
                == .init(bitbucket, number: 7, url: "https://bitbucket.org/atlassian/python-bitbucket/pull-requests/7"))
        let mounted = PromptLinks.Repository(host: "forgejo.example.com", path: "a/b/src/branch/owner/repo",
                                             url: "https://forgejo.example.com/a/b/src/branch/owner/repo")
        #expect(PromptLinks.parsePullRequest("https://forgejo.example.com/a/b/src/branch/owner/repo/pulls/1")
                == .init(mounted, number: 1, url: "https://forgejo.example.com/a/b/src/branch/owner/repo/pulls/1"))
        for pr in ["a/b", "https://example.test/a/b/pull/1", "https://github.com/a/b/pull/0"] {
            #expect(PromptLinks.parsePullRequest(pr) == nil, "\(pr)")
        }
    }

    /// client-runtime promptLinks.test.ts:38-200 at 6347, short of TanStack Source and Cursor Origin.
    @Test func readsRepositoriesOnEveryKnownHost() {
        let hello = PromptLinks.Repository.github("octocat/Hello-World")
        let gitlab = PromptLinks.Repository(host: "gitlab.com", path: "group/sub/project", url: "https://gitlab.com/group/sub/project")
        let tanstack = PromptLinks.Repository(host: "source.tanstack.com", path: "@TanStack/router", url: "https://source.tanstack.com/@TanStack/router")
        let origin = PromptLinks.Repository(host: "origin.cursor.com", path: "acme/app", url: "https://origin.cursor.com/acme/app")
        #expect(PromptLinks.readPullRequest("https://source.tanstack.com/TanStack/router/pull/42")?.url
                == "https://source.tanstack.com/@TanStack/router/pull/42")
        #expect(PromptLinks.readPullRequest("https://source.tanstack.com/TanStack/router/pull/42")?.number == 42)
        for value in ["https://source.tanstack.com/@TanStack/router/settings", "https://source.tanstack.com/@TanStack/router.private",
                      "https://cursor.com/codebase/acme/app/settings", "https://cursor.com/codebase/../app"] {
            #expect(PromptLinks.parseRepository(value) == nil, "\(value)")
        }
        let cases: [(String, PromptLinks.Repository)] = [
            ("octocat/Hello-World", hello),
            ("http://github.com/octocat/Hello-World", hello),
            ("https://www.github.com/octocat/Hello-World", hello),
            ("https://github.com/octocat/Hello-World?tab=readme-ov-file", hello),
            ("https://github.com/octocat/Hello-World/#readme", hello),
            ("https://github.com/octocat/Hello-World/tree/main", hello),
            ("https://github.com/octocat/Hello-World/pull/3/files", hello),
            ("https://github.com/octocat/Hello-World/commit/0123456789abcdef0123456789abcdef01234567", hello),
            ("https://bitbucket.org/atlassian/radar/pull-requests/92",
             .init(host: "bitbucket.org", path: "atlassian/radar", url: "https://bitbucket.org/atlassian/radar")),
            ("https://gitlab.com/group/sub/project/-/merge_requests/4", gitlab),
            ("https://gitlab.com/group/sub/project", gitlab),
            ("https://bitbucket.org/atlassian/python-bitbucket/src/main/README.md",
             .init(host: "bitbucket.org", path: "atlassian/python-bitbucket", url: "https://bitbucket.org/atlassian/python-bitbucket")),
            ("https://dev.azure.com/org/project/_git/web.git",
             .init(host: "dev.azure.com", path: "org/project/_git/web.git", url: "https://dev.azure.com/org/project/_git/web.git")),
            ("https://forgejo.example.com/a/b/src/branch/owner/repo/commit/0123456789abcdef0123456789abcdef01234567",
             .init(host: "forgejo.example.com", path: "a/b/src/branch/owner/repo", url: "https://forgejo.example.com/a/b/src/branch/owner/repo")),
            ("https://git.cafe/owner/repo", .init(host: "git.cafe", path: "owner/repo", url: "https://git.cafe/owner/repo")),
            // 6360 promptLinks.test.ts (27a4a4c80b, 90d52b9829).
            ("https://source.tanstack.com/@TanStack/router", tanstack),
            ("https://source.tanstack.com/@TanStack/router/tree/main", tanstack),
            ("https://source.tanstack.com/TanStack/router/pull/42", tanstack),
            ("https://cursor.com/codebase/acme/app", origin),
            ("https://cursor.com/codebase/acme/app/tree/main", origin),
            ("https://cursor.com/codebase/acme/app/pull/42", origin),
        ]
        for (value, repository) in cases { #expect(PromptLinks.parseRepository(value) == repository, "\(value)") }
        for value in ["../etc", "https://example.test/a/b", "file:///etc/passwd", "a", "https://github.com/a/b/issues/9",
                      "https://gitlab.com/group/project/-/issues/9", "https://github.com/a/b/c", "https://bitbucket.org/ws/web/downloads",
                      "https://git.cafe/owner/repo/settings", "https://git.cafe/owner/repo/commit/0123456",
                      "https://bitbucket.example.test/projects/PROJ/repos/web/browse", "https://bitbucket.example.test/scm/proj/web.git"] {
            #expect(PromptLinks.parseRepository(value) == nil, "\(value)")
        }
        #expect(PromptLinks.Repository(host: "bitbucket.org", path: "a/b", url: "https://bitbucket.org/a/b").displayName == "bitbucket.org/a/b")
        #expect(PromptLinks.Repository.github("a/b").displayName == "a/b")
    }

    @Test func refusesUnsafeLinks() {
        #expect((try? PromptLinks.parseNewThread("?repo=a/b").get()) == nil)
        #expect((try? PromptLinks.parseNewThread("?prompt=%E2%80%8B").get()) == nil)
        #expect((try? PromptLinks.parseThreadPrompt("?prompt=%E2%80%8B").get()) == nil)
        #expect((try? PromptLinks.parseNewThread("?prompt=x&repo=../etc").get()) == nil)
        #expect((try? PromptLinks.parseNewThread("?prompt=\(String(repeating: "x", count: 8_001))").get()) == nil)
        if case .failure(let f) = PromptLinks.parseNewThread("?prompt=%E2%80%8B") { #expect(!f.message.contains("T3")) }
    }

    @Test func readsAThreadLinkPrompt() throws {
        #expect(try PromptLinks.parseThreadPrompt("?prompt=Fix+it").get() == .init(text: "Fix it", hiddenCharacters: 0))
        #expect(try PromptLinks.parseThreadPrompt("?panel=diff").get() == nil)
    }

    @Test func readsOnlyTheAppsOwnScheme() {
        #expect(PromptLinks.read("candywrapper-x://new?prompt=hi", scheme: "candywrapper-x")
                == .newThread(.success(.new(prompt: .init(text: "hi", hiddenCharacters: 0), repository: nil, provider: nil, model: nil))))
        #expect(PromptLinks.read("t3code://threads/env-1/thread-1?prompt=go", scheme: "t3code")
                == .thread(environmentId: "env-1", threadId: "thread-1", prompt: .success(.init(text: "go", hiddenCharacters: 0))))
        #expect(PromptLinks.read("t3code://threads/env-1/thread-1/", scheme: "t3code") == .thread(environmentId: "env-1", threadId: "thread-1", prompt: .success(nil)))
        #expect(PromptLinks.read("t3code://new?prompt=hi", scheme: "candywrapper-x") == nil)
        #expect(PromptLinks.read("t3code://app/index.html", scheme: "t3code") == nil)
        #expect(PromptLinks.read("t3code://threads/env-1", scheme: "t3code") == nil)
        #expect(PromptLinks.read("https://app.t3.codes/new?prompt=hi", scheme: "t3code") == nil)
    }

    /// promptLinks.test.ts:43-54 at 3814: a checkout of the GitCafe mirror counts as the GitHub repository.
    @Test func matchesGitCafeCheckouts() throws {
        func project(_ id: String, _ key: String) throws -> ProjectShell {
            try JSONDecoder().decode(ProjectShell.self, from: Data("""
                {"id":"\(id)","title":"t","workspaceRoot":"/w","scripts":[],"createdAt":"2026-10-25T00:00:00.000Z",
                 "updatedAt":"2026-10-25T00:00:00.000Z","repositoryIdentity":{"canonicalKey":"\(key)","locator":{"source":"git-remote","remoteName":"origin","remoteUrl":"https://\(key).git"}}}
                """.utf8))
        }
        let projects = [try project("gitlab", "gitlab.com/pingdotgg/t3code"), try project("staging", "staging.git.cafe/pingdotgg/t3code"),
                        try project("gitcafe", "git.cafe/pingdotgg/t3code")]
        #expect(PromptLinks.project(in: projects, for: .github("pingdotgg/t3code"))?.id.rawValue == "staging")
        #expect(PromptLinks.project(in: Array(projects.prefix(1)), for: .github("pingdotgg/t3code")) == nil)
        let onGitLab = PromptLinks.Repository(host: "gitlab.com", path: "PingDotGG/t3code", url: "https://gitlab.com/PingDotGG/t3code")
        #expect(PromptLinks.project(in: projects, for: onGitLab)?.id.rawValue == "gitlab")
    }

    /// client-runtime promptLinks.test.ts:263-321 at 6347: ports tell Forgejo pull requests apart, and a side chat that
    /// inherited the link never opens.
    @Test func findsThePullRequestThreadOnItsPort() throws {
        func thread(_ id: String, _ day: Int, _ origin: String, sideChat: Bool = false) throws -> ThreadShell {
            try JSONDecoder().decode(ThreadShell.self, from: Data("""
                {"id":"\(id)","projectId":"p","title":"t","providerInstanceId":"codex","modelSelection":{"instanceId":"codex","model":"m"},
                 "runtimeMode":"full-access","interactionMode":"default","branch":null,"worktreePath":null,"activeProviderThreadId":null,
                 "lineage":{"rootThreadId":"\(id)","parentThreadId":null,"relationshipToParent":null,"sideChat":\(sideChat)},
                 "forkedFrom":null,"createdBy":"user","creationSource":"web","latestRunId":null,"activeRunId":null,"status":"idle",
                 "pendingRuntimeRequest":null,"latestVisibleMessage":null,"latestUserMessageAt":null,"hasActionableProposedPlan":false,
                 "itemCount":0,"visibleItemCount":0,"createdAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-0\(day)T00:00:00.000Z",
                 "archivedAt":null,"settledOverride":null,"settledAt":null,"lastVisitedAt":null,"deletedAt":null,
                 "pullRequests":[{"host":"forgejo.example.com","repository":"owner/repo","number":1,"url":"\(origin)/owner/repo/pulls/1",
                                  "source":"manual","linkedAt":"2026-01-01T00:00:00.000Z"}]}
                """.utf8))
        }
        let threads = [try thread("port-3000", 1, "https://forgejo.example.com:3000"), try thread("port-3001", 2, "https://forgejo.example.com:3001"),
                       try thread("default-port", 3, "https://forgejo.example.com"),
                       try thread("side-chat", 4, "https://forgejo.example.com:3000", sideChat: true)]
        let pr = try #require(PromptLinks.parsePullRequest("https://forgejo.example.com:3000/owner/repo/pulls/1"))
        #expect(PromptLinks.thread(in: threads, for: pr)?.id.rawValue == "port-3000")
        let onDefault = try #require(PromptLinks.parsePullRequest("https://forgejo.example.com/owner/repo/pulls/1"))
        #expect(PromptLinks.thread(in: threads, for: onDefault)?.id.rawValue == "default-port")
    }

    /// `buildNewThreadLink` writes what `parseNewThreadLink` reads, encoded as `URLSearchParams` would.
    @Test func writesLinksItReads() throws {
        let repo = try #require(PromptLinks.repositoryParameter(groupingKey: "github.com/pingdotgg/t3code"))
        let link = try #require(PromptLinks.newThreadLink(prompt: "Swear count & rating?\nüber 100%", repository: repo,
                                                          provider: "claudeAgent", model: "opus"))
        #expect(link == "https://app.t3.codes/new?prompt=Swear+count+%26+rating%3F%0A%C3%BCber+100%25&repo=pingdotgg%2Ft3code&provider=claudeAgent&model=opus")
        let query = String(link.dropFirst("https://app.t3.codes/new?".count))
        #expect(PromptLinks.parseNewThread(query) == .success(.new(prompt: .init(text: "Swear count & rating?\nüber 100%", hiddenCharacters: 0),
                                                                   repository: .github("pingdotgg/t3code"),
                                                                   provider: "claudeagent", model: "opus")))
        #expect(PromptLinks.newThreadLink(prompt: "hi", model: "opus") == "https://app.t3.codes/new?prompt=hi")
        #expect(PromptLinks.repositoryParameter(groupingKey: "bitbucket.org/pingdotgg/t3code") == "https://bitbucket.org/pingdotgg/t3code")
        #expect(PromptLinks.newThreadLink(prompt: "\u{200B}") == nil)
        #expect(PromptLinks.newThreadLink(prompt: String(repeating: "a", count: 8_001)) == nil)
    }
}
