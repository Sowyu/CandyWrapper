import AppKit
import Testing
@testable import Features

/// P18 of nightly-diff-6316-thread.md: Save and Send, and the discard question (AssistantCitationCommentEditor.tsx at 6316).
@MainActor
struct CitationEditor6316Tests {
    @Test func sendSavesAndSends() {
        let editor = AssistantCitationCommentEditorView(comment: nil)
        var saved: [(String, Bool)] = []
        editor.onSave = { saved.append(($0, false)) }
        editor.onSaveAndSend = { saved.append(($0, true)) }
        editor.input.text = "見て 😀"
        editor.send.action?()
        editor.save.action?()
        #expect(saved.map(\.0) == ["見て 😀", "見て 😀"])
        #expect(saved.map(\.1) == [true, false])
        #expect(!editor.send.isHidden)
    }

    @Test func escapeAndCancelAskBeforeDroppingAChangedComment() {
        let editor = AssistantCitationCommentEditorView(comment: "old")
        var cancelled = 0
        editor.onCancel = { cancelled += 1 }
        // Unchanged: Escape is Cancel, so a fresh chip goes (6316 AssistantCitationCommentEditor.tsx:164-173).
        #expect(editor.handle(.escape))
        #expect(cancelled == 1 && !editor.confirmingDiscard)
        cancelled = 0
        editor.input.text = "new 新しい"
        #expect(editor.handle(.escape))
        #expect(editor.confirmingDiscard && cancelled == 0)
        // Escape again keeps editing; the text stays.
        #expect(editor.handle(.escape))
        #expect(!editor.confirmingDiscard && editor.input.text == "new 新しい")
        editor.cancel.action?()
        #expect(editor.confirmingDiscard && cancelled == 0)
        editor.discard.action?()
        #expect(cancelled == 1)
    }

    /// P17: Cite and Ask in side chat in one card; a selection over the limit disables both.
    @Test func selectionToolbarOffersSideChat() {
        let both = AssistantSelectionToolbar(tooLong: false, sideChat: true)
        #expect(both.cite.title == "Cite" && both.askInSideChat?.title == "Ask in side chat")
        #expect(both.cite.isEnabled && both.askInSideChat?.isEnabled == true)
        let alone = AssistantSelectionToolbar(tooLong: false, sideChat: false)
        #expect(alone.askInSideChat == nil)
        #expect(alone.intrinsicContentSize.width < both.intrinsicContentSize.width)
        let long = AssistantSelectionToolbar(tooLong: true, sideChat: true)
        #expect(long.cite.title == "Shorten selection" && !long.cite.isEnabled && long.askInSideChat?.isEnabled == false)
    }

    /// "Ask in side chat" shows only while a side chat can start (6316 ChatView.tsx:3422-3440, 4169-4171).
    @Test func sideChatButtonFollowsAvailability() {
        let markdown = MarkdownView(frame: .zero)
        var available = false
        markdown.onAskInSideChat = { _ in }
        markdown.canAskInSideChat = { available }
        #expect(markdown.selectionToolbar(tooLong: false).askInSideChat == nil)
        available = true
        #expect(markdown.selectionToolbar(tooLong: false).askInSideChat != nil)
        markdown.onAskInSideChat = nil
        #expect(markdown.selectionToolbar(tooLong: false).askInSideChat == nil)
    }

    @Test func tooLongHidesSend() {
        let editor = AssistantCitationCommentEditorView(comment: nil)
        editor.input.text = String(repeating: "a", count: 8001)
        editor.input.onChange?(editor.input.text)
        #expect(editor.send.isHidden)
        #expect(editor.save.title == "Shorten comment")
    }
}
