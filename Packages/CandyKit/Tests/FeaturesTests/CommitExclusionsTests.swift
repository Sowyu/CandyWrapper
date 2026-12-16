import Foundation
import Testing
import T3Protocol
@testable import Features

/// B1: a commit that wasn't created keeps the excluded files (GitActionsControl.tsx:1353-1356).
@MainActor
struct CommitExclusionsTests {
    @Test func resultDecodesCommitStatus() throws {
        var fields: [String: JSONValue] = [
            "action": .string("commit"), "branch": .object(["status": .string("unchanged")]),
            "toast": .object(["title": .string("t"), "cta": .object(["kind": .string("none")])])
        ]
        #expect(try JSONValue.object(fields).decode(as: GitRunStackedActionResult.self).commit == nil)
        fields["commit"] = .object(["status": .string("created"), "commitSha": .string("abc")])
        #expect(try JSONValue.object(fields).decode(as: GitRunStackedActionResult.self).commit?.status == "created")
    }

    @Test func restoredExclusionsDropPathsNoLongerChanged() {
        let files = [VcsStatus.File(path: "a.swift", insertions: 1, deletions: 0),
                     VcsStatus.File(path: "b.swift", insertions: 2, deletions: 0)]
        let dialog = CommitDialog(branch: "main", isDefaultRef: false, files: files, canChangeBranch: true, canWrite: true)
        dialog.restoreExcluded(["b.swift", "gone.swift"])
        #expect(dialog.selection.excluded == ["b.swift"])
        #expect(dialog.selection.filePaths == ["a.swift"])
        dialog.restoreExcluded(["gone.swift"])
        #expect(dialog.selection.allSelected)
        #expect(dialog.commit.isEnabled)
    }
}
