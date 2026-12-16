import Foundation
import Testing
import T3Protocol
@testable import Features

/// The composer features of the 6316 catch-up (S10).
struct Composer6316FeaturesTests {
    /// composerThreadItems.test.ts:14-42 at 6316. The caller already left out other machines.
    @Test func projectsMatchTheirTitleOrOwnFolder() {
        let common = ComposerMenus.ProjectCandidate(id: "common", title: "Common library", workspaceRoot: "/work/Shared code")
        let projects = [
            common,
            .init(id: "archived", title: "Common library", workspaceRoot: "/work/Shared code", archived: true),
            .init(id: "scratch", title: "Common library", workspaceRoot: "/work/Shared code", isScratch: true),
        ]
        let expected = [ComposerMenuItem(id: "project:common", kind: .path(path: "/work/Shared code", isDirectory: true),
                                         label: "Common library", description: "/work/Shared code")]
        #expect(ComposerMenus.projectItems(query: " COMMON ", projects: projects) == expected)
        #expect(ComposerMenus.projectItems(query: "shared", projects: projects) == expected)
        #expect(ComposerMenus.projectItems(query: "", projects: projects).isEmpty)
        #expect(ComposerMenus.projectItems(query: "missing", projects: projects).isEmpty)
        #expect(ComposerMenus.projectItems(query: "work", projects: projects).isEmpty)
        let many = (0..<8).map { ComposerMenus.ProjectCandidate(id: "p\($0)", title: "App \($0)", workspaceRoot: "/w/app\($0)") }
        #expect(ComposerMenus.projectItems(query: "app", projects: many).count == 5)
    }

    /// composerTrigger.test.ts:99-108 and 155-170 at 6316.
    @Test func colonOpensTheSkillMenu() {
        for text in ["Use :review", "Use $review"] {
            let t = ComposerTriggers.detect(text, cursor: (text as NSString).length)
            #expect(t?.kind == .skill && t?.query == "review" && t?.rangeStart == 4, "\(text)")
        }
        for text in [":", ":2fa", ":123", "请用 :审查"] {
            let t = ComposerTriggers.detect(text, cursor: (text as NSString).length)
            #expect(t?.kind == .skill, "\(text)")
        }
        for text in ["at 12:30", "smile :)", "pause :..."] {
            #expect(ComposerTriggers.detect(text, cursor: (text as NSString).length) == nil, "\(text)")
        }
    }

    /// B9, #31309: these commands rescan the composer's skills after the turn starts.
    @Test func skillReloadCommands() {
        for text in ["/reload-skills", " /RELOAD-PLUGINS \n"] { #expect(ComposerMenus.isSkillReloadCommand(text), "\(text)") }
        for text in ["/reload-skills now", "/reload", "reload-skills"] { #expect(!ComposerMenus.isSkillReloadCommand(text), "\(text)") }
    }

    /// B9: #49382 hidden skills hide Claude's skill commands; #54145 native commands win over a same-named skill;
    /// #54329 a leading space still offers the commands that only work at the message start.
    @Test func slashMenuSkillsAndCommands() {
        let commands = [ServerProviderSlashCommand(name: "review"), ServerProviderSlashCommand(name: "init")]
        let skills = [ServerProviderSkill(name: "review", path: "/s/review/SKILL.md")]
        let trigger = ComposerTrigger(kind: .slashCommand, query: "", rangeStart: 0, rangeEnd: 1)
        func ids(show: Bool, shadow: Bool, before: String? = nil, at start: Int = 0) -> [String] {
            var t = trigger; t.rangeStart = start; t.rangeEnd = start + 1
            return ComposerMenus.slashItems(trigger: t, provider: "p", commands: commands, skills: skills, showSkills: show,
                                            compactAvailable: false, textBefore: before, nativeCommandsShadowSkills: shadow).map(\.id)
        }
        #expect(!ids(show: false, shadow: false).contains("provider-slash-command:p:review"))
        #expect(ids(show: false, shadow: false).contains("provider-slash-command:p:init"))
        #expect(ids(show: true, shadow: false).contains("skill:p:review"))
        #expect(!ids(show: true, shadow: false).contains("provider-slash-command:p:review"))
        #expect(ids(show: true, shadow: true).contains("provider-slash-command:p:review"))
        #expect(!ids(show: true, shadow: true).contains("skill:p:review"))
        #expect(ids(show: false, shadow: false, before: "  ", at: 2).contains("provider-slash-command:p:init"))
        #expect(ids(show: false, shadow: false, before: "　\n", at: 2).contains("provider-slash-command:p:init"))
        #expect(!ids(show: false, shadow: false, before: "看 ", at: 2).contains("provider-slash-command:p:init"))
    }

    /// providerSkills.test.ts:45-62 at 6316.
    @Test func skillInstructionsDropFrontmatter() {
        #expect(ComposerMenus.skillInstructions(contents: "---\nname: verify\ndescription: Verification reminder\n---\nRun the relevant checks.\n", truncated: false) == "Run the relevant checks.")
        #expect(ComposerMenus.skillInstructions(contents: "\u{FEFF}---\r\nname: verify\r\n...\r\nRead the diff.\r\n", truncated: false) == "Read the diff.")
        #expect(ComposerMenus.skillInstructions(contents: "Read the diff.\n\n---\n\nRun checks.", truncated: false) == "Read the diff.\n\n---\n\nRun checks.")
        #expect(ComposerMenus.skillInstructions(contents: "---\nname: empty\n---\n", truncated: false) == nil)
        #expect(ComposerMenus.skillInstructions(contents: "partial", truncated: true) == nil)
        #expect(ComposerMenus.skillInstructions(contents: "", exists: false, truncated: false) == nil)
        #expect(ComposerMenus.skillInstructions(contents: "审查：先读差异 😀", truncated: false) == "审查：先读差异 😀")
    }
}
