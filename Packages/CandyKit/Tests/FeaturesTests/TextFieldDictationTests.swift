import AppKit
import Testing
import DesignSystem
@testable import Features

/// Dictation in a plain text field (useTextFieldSpeech.tsx at 6360, c85d66e709).
@MainActor
struct TextFieldDictationTests {
    @Test func transcriptLandsWhereRecordingStarted() {
        let field = TextareaView(text: "hello world")
        field.replaceText(in: NSRange(location: 0, length: 11), with: "hello world", caret: 6)
        let dictation = TextFieldDictation(field: field, ownerKey: "test-insert")
        let mark = dictation.markDictationPoint()
        // Typing at the end meanwhile leaves the point alone.
        field.replaceText(in: NSRange(location: 11, length: 0), with: "!", caret: 12)
        #expect(dictation.insertDictationTranscript("big", at: mark, locale: "en"))
        #expect(field.text == "hello big world!")
        // Only silence: nothing changes.
        #expect(!dictation.insertDictationTranscript("   ", at: dictation.markDictationPoint(), locale: "en"))
    }

    /// An empty draft is covered by the level row while it records; a draft with text keeps showing and gets the capsule.
    @Test func coverOnlyOverAnEmptyDraft() {
        let empty = TextareaView(text: "")
        let a = TextFieldDictation(field: empty, ownerKey: "test-cover-a")
        a.showDictation(.starting, pill: nil)
        a.showDictation(.recording, pill: .level(live: true))
        #expect(empty.hidesContent)
        a.showDictation(.transcribing, pill: .level(live: false))
        #expect(empty.isReadOnly)
        a.showDictation(.idle, pill: nil)
        #expect(!empty.hidesContent && !empty.isReadOnly)

        let filled = TextareaView(text: "draft")
        let b = TextFieldDictation(field: filled, ownerKey: "test-cover-b")
        b.showDictation(.starting, pill: nil)
        b.showDictation(.recording, pill: .level(live: true))
        #expect(!filled.hidesContent)
        b.showDictation(.idle, pill: nil)
    }

    @Test func aNewDraftDropsTheOldOnesRecording() {
        var cancelled: [String] = []
        let saved = (TextFieldDictation.cancel, TextFieldDictation.session)
        defer { TextFieldDictation.cancel = saved.0; TextFieldDictation.session = saved.1 }
        TextFieldDictation.cancel = { cancelled.append($0) }
        TextFieldDictation.session = { ("issue:1", .recording) }
        let d = TextFieldDictation(field: TextareaView(), ownerKey: "issue:1")
        d.ownerKey = "issue:2"
        #expect(cancelled == ["issue:1"])
    }
}
