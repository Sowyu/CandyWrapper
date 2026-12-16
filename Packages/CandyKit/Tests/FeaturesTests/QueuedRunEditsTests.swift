import AppKit
import Testing
import T3Protocol
@testable import Features

struct QueuedRunEditsTests {
    @Test func editsSurviveNavigationAndSettleOnce() {
        var state = QueuedRunEdits()
        let a = ThreadId("a"), b = ThreadId("b"), run = RunId("r")
        state.begin(thread: a, run: run, text: "original")
        state.update(a, text: "changed")
        state.begin(thread: b, run: run, text: "other thread")
        #expect(state.edit(a)?.text == "changed")
        #expect(state.takeExited(a, queuedRuns: nil) == nil)
        #expect(state.takeExited(a, queuedRuns: [run]) == nil)
        #expect(state.takeExited(a, queuedRuns: [])?.text == "changed")
        #expect(state.takeExited(a, queuedRuns: []) == nil)
        #expect(state.edit(b)?.text == "other thread")
    }
    @Test func staleSaveCannotClearAReopenedEditAndKeepsItsClaim() throws {
        var state = QueuedRunEdits()
        let thread = ThreadId("t"), run = RunId("r")
        state.begin(thread: thread, run: run, text: "old")
        let saving = state.startSave(thread)
        let saved = try #require(saving)
        state.end(thread)
        state.begin(thread: thread, run: run, text: "new")
        #expect(state.isSaving(thread))
        #expect(state.startSave(thread) == nil)
        let ignored = !state.finishSave(saved, succeeded: true)
        #expect(ignored)
        #expect(state.edit(thread)?.text == "new")
        #expect(!state.isSaving(thread))
        let savingNext = state.startSave(thread)
        let next = try #require(savingNext)
        let duplicateIgnored = !state.finishSave(saved, succeeded: true)
        #expect(duplicateIgnored)
        #expect(state.isSaving(thread))
        let finished = state.finishSave(next, succeeded: true)
        #expect(finished)
        #expect(state.edit(thread) == nil)
    }
    @Test func savePausesRecoveryAndFailureResumesIt() throws {
        var state = QueuedRunEdits()
        let thread = ThreadId("t")
        state.begin(thread: thread, run: RunId("r"), text: "text")
        let saving = state.startSave(thread)
        let edit = try #require(saving)
        #expect(state.takeExited(thread, queuedRuns: []) == nil)
        let finished = state.finishSave(edit, succeeded: false)
        #expect(finished)
        #expect(state.takeExited(thread, queuedRuns: []) == edit)
    }

    /// #41814: an edit keeps its own model key and remembers the model it opened on; a changed model alone
    /// counts as an edit when the run leaves the queue (queuedMessageEdit.ts:121-126 at 5258).
    @Test func editKeepsItsModelApartFromTheThread() throws {
        var state = QueuedRunEdits()
        let thread = ThreadId("env:t"), run = RunId("r")
        let model = ModelSelection(instanceId: ProviderInstanceId("codex"), model: "gpt-5")
        let edit = state.begin(thread: thread, run: run, text: "same", originalModel: model)
        #expect(edit.pickerKey != thread.rawValue && edit.pickerKey.hasPrefix(thread.rawValue))
        #expect(edit.originalModel == model && !edit.followsThreadSelection)
        #expect(ComposerFeedback.recoverQueuedEdit(edited: "same", original: "same", threadPrompt: "", modelChanged: true) == .kept)
        #expect(ComposerFeedback.recoverQueuedEdit(edited: "same", original: "same", threadPrompt: "", modelChanged: false) == .clean)
        #expect(ComposerFeedback.recoverQueuedEdit(edited: "same", original: "same", threadPrompt: "busy", modelChanged: true) == .discarded)
    }

    /// useQueuedRunEdit.ts:296-321 and queuedMessageEdit.ts:132 at 5258: the reply rides beside the edit, and Cancel
    /// reply counts as an edit.
    @Test func aCancelledReplyCountsAsAnEdit() {
        var edits = QueuedRunEdits()
        let reply: JSONValue = .object(["kind": .string("response"), "contextId": .string("response_1")])
        let thread = ThreadId("env:t")
        let edit = edits.begin(thread: thread, run: RunId("r"), text: "hi", reply: reply)
        #expect(edit.reply == reply && !edit.replyChanged)
        edits.cancelReply(thread)
        #expect(edits.edit(thread)?.reply == nil && edits.edit(thread)?.replyChanged == true)
    }

    /// Mod+S moves an edited queued message to the stash only when the stash holds all of it (6316 #44881).
    @Test func movesToStashOnlyWhatTheStashCanHold() {
        var edits = QueuedRunEdits()
        let thread = ThreadId("t"), run = RunId("r")
        let reply: JSONValue = .object(["kind": .string("response"), "contextId": .string("response_1")])
        edits.begin(thread: thread, run: run, text: "hi", reply: reply)
        let threadRecord: JSONValue = .object(["kind": .string("thread"), "contextId": .string("thread_1")])
        edits.setAttachments(thread, [], records: [reply, threadRecord])
        #expect(edits.edit(thread)?.canMoveToStash == true)
        let other: JSONValue = .object(["kind": .string("response"), "contextId": .string("response_2")])
        edits.setAttachments(thread, [], records: [other])
        #expect(edits.edit(thread)?.canMoveToStash == false)
        let image: JSONValue = .object(["id": .string("a"), "type": .string("image"), "name": .string("a.png")])
        edits.setAttachments(thread, [image], records: [])
        #expect(edits.edit(thread)?.canMoveToStash == false)
    }

    /// Holding Return or Mod+Backspace in the stash list acts once (6316 #46493, #46506).
    @MainActor @Test func stashMenuIgnoresKeyRepeat() throws {
        let menu = ComposerStashMenuView()
        menu.entries = [PromptStashEntry(id: "1", createdAt: "", prompt: "a")]
        var restored = 0, deleted = 0
        menu.onRestore = { _ in restored += 1 }
        menu.onDelete = { _ in deleted += 1 }
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = [], repeats: Bool) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                                          context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeats, keyCode: code))
        }
        #expect(menu.handleKey(try key(36, repeats: true)))
        #expect(menu.handleKey(try key(51, .command, repeats: true)))
        #expect(restored == 0 && deleted == 0)
        _ = menu.handleKey(try key(36, repeats: false))
        _ = menu.handleKey(try key(51, .command, repeats: false))
        #expect(restored == 1 && deleted == 1)
    }
}
