import Foundation
import T3Protocol
@testable import T3Store
import Testing

struct ThreadGroupNewThreadTests {
    private func member(_ id: String, _ project: String, group: ThreadGroup = ThreadGroup(id: "g", name: "Old")) -> ThreadShell {
        thread(id) { $0.projectId = ProjectId(project); $0.group = group }
    }

    @Test func destinationsAreEachMembersProjectOnceAndNameMachinesOnlyWhenSeveral() {
        let members = [member("t1", "e1:p1"), member("t2", "e1:p1"), member("t3", "e1:p2"), member("t4", "e1:gone")]
        let label = { (id: ProjectId) in id.rawValue == "e1:gone" ? nil : id.rawValue }
        let one = ThreadGroupNewThread.destinations(members: members, projectLabel: label, environmentLabel: { _ in "Mac" })
        #expect(one.map(\.projectId.rawValue) == ["e1:p1", "e1:p2"])
        #expect(one.allSatisfy { $0.environmentLabel == nil })
        let two = ThreadGroupNewThread.destinations(members: members + [member("t5", "e2:p9")], projectLabel: label,
                                                    environmentLabel: { $0 == "e2" ? "Mini" : "Mac" })
        #expect(two.map(\.environmentLabel) == ["Mac", "Mac", "Mini"])
    }

    @Test func sendGroupTakesTheCurrentNameAndNeedsGroupsOn() {
        let stale = ThreadGroup(id: "g", name: "Old")
        let renamed = ThreadGroup(id: "g", name: "New", icon: .object(["type": .string("emoji"), "value": .string("x")]))
        let threads = [member("t1", "e1:p1", group: ThreadGroup(id: "g", name: "New")), member("t2", "e1:p1", group: renamed)]
        #expect(ThreadGroupNewThread.sendGroup(stale, groupsEnabled: true, threads: threads) == renamed)
        #expect(ThreadGroupNewThread.sendGroup(stale, groupsEnabled: false, threads: threads) == nil)
        #expect(ThreadGroupNewThread.sendGroup(stale, groupsEnabled: true, threads: []) == stale)
    }

    @Test func launchCarriesTheGroupOnlyWhenSet() {
        func launch(_ group: ThreadGroup?) -> JSONValue {
            OrchestrationCommands.launchThread(commandId: "c", threadId: "t", projectId: "p", title: "x", modelSelection: .null,
                                               runtimeMode: "full-access", interactionMode: "default", messageId: "m", text: "hi", group: group)
        }
        guard case .object(let plain) = launch(nil), case .object(let grouped) = launch(ThreadGroup(id: "g", name: "N")) else {
            Issue.record("not an object"); return
        }
        #expect(plain["group"] == nil)
        #expect(grouped["group"] == .object(["id": .string("g"), "name": .string("N")]))
    }
}
