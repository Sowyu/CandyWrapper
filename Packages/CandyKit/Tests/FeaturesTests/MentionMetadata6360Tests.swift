import Testing
import T3Protocol
@testable import Features

/// fa2a49fe94 (hooks/useFileMetadata.test.ts at 6360): a composer mention stats the exact file it names.
struct MentionMetadata6360Tests {
    @Test func statsTheExactFileTheMentionNames() {
        // A POSIX name may end in `:<digits>`, so it is no line number here.
        #expect(ComposerMentionMetadata.target(path: "notes:12", cwd: "/repo") == "/repo/notes:12")
        #expect(ComposerMentionMetadata.target(path: "./././src/a.ts", cwd: "/repo/") == "/repo/src/a.ts")
        #expect(ComposerMentionMetadata.target(path: "/etc/hosts:3", cwd: "/repo") == "/etc/hosts:3")
        #expect(ComposerMentionMetadata.target(path: "src/dir/", cwd: "/repo") == "/repo/src/dir")
        #expect(ComposerMentionMetadata.target(path: "~/x.md", cwd: "/repo") == "~/x.md")
        // A Windows name can't hold `:`, so there it is a position.
        #expect(ComposerMentionMetadata.target(path: "src\\a.ts:12", cwd: "C:\\repo") == "C:\\repo\\src\\a.ts")
        // Relative without a cwd, network paths and huge paths are never asked about.
        #expect(ComposerMentionMetadata.target(path: "src/a.ts", cwd: nil) == nil)
        #expect(ComposerMentionMetadata.target(path: "//host/share/a", cwd: "/repo") == nil)
        #expect(ComposerMentionMetadata.target(path: "\\\\host\\share\\a", cwd: "C:\\repo") == nil)
        #expect(ComposerMentionMetadata.target(path: String(repeating: "a", count: 5000), cwd: "/repo") == nil)
    }

    @Test func sizeReadsOnlyAWholeByteLength() {
        func reply(_ entry: JSONValue) -> JSONValue { .object(["entries": .array([entry])]) }
        #expect(ComposerMentionMetadata.sizeSuffix(reply(.object(["kind": .string("file"), "byteLength": .number(2048)]))) == " · 2 KB")
        #expect(ComposerMentionMetadata.sizeSuffix(reply(.object(["kind": .string("directory")]))) == nil)
        #expect(ComposerMentionMetadata.sizeSuffix(reply(.null)) == nil)
        #expect(ComposerMentionMetadata.sizeSuffix(reply(.object(["byteLength": .number(-1)]))) == nil)
        #expect(ComposerMentionMetadata.sizeSuffix(reply(.object(["byteLength": .number(1e300)]))) == nil)
        #expect(ComposerMentionMetadata.sizeSuffix(reply(.object(["byteLength": .number(1.5)]))) == nil)
        #expect(ComposerMentionMetadata.sizeSuffix(.object([:])) == nil)
    }
}
