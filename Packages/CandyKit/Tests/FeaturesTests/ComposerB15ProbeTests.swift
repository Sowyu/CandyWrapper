import AppKit
import Testing
@testable import Features

/// Probes for the 6316 composer editor fixes (B15 in nightly-diff-6316-composer-sidebar.md): what T3 fixed in its
/// Lexical editor, checked against ours. Each case is what a user typed or restored, and what the server gets.
@MainActor
struct ComposerB15ProbeTests {
    private func makeEditor() -> ComposerEditor {
        let editor = ComposerEditor()
        editor.frame = NSRect(x: 0, y: 0, width: 560, height: 200)
        editor.chipLook = ComposerChipLook.basic
        editor.richTextEnabled = true
        return editor
    }

    private func type(_ editor: ComposerEditor, _ text: String) {
        for c in text { editor.insertText(String(c), replacementRange: editor.selectedRange()) }
    }

    private func roundTrip(_ value: String) -> String {
        let editor = makeEditor()
        editor.setText(value)
        return editor.expandedText
    }

    /// #46863, #56036: underscores typed in a name stay literal (composer-rich-text-doc.test.ts:734-742 at 6316).
    @Test func typedDunderStaysLiteral() {
        for text in ["use __dirname and __filename", "open __init__.py now", "__init__", "pkg/__init__.py", "a_b_c", "用 __init__.py 和 ＿＿名＿＿ 😀"] {
            let editor = makeEditor()
            type(editor, text)
            #expect(editor.expandedText == text, "\(text)")
        }
    }

    /// #56054, #56057: a list that reaches 10 keeps the children under its items.
    @Test func tenItemListKeepsChildren() {
        let items = (1...10).map { "\($0). item \($0)" }
        let value = items.joined(separator: "\n") + "\n    - child"
        #expect(roundTrip(value) == value)
        let nine = (1...9).map { "\($0). 第\($0)" }.joined(separator: "\n") + "\n   - 子"
        #expect(roundTrip(nine) == nine)
    }

    /// #56079: numbered items right under a text line still send as a list.
    @Test func numberedItemsUnderTextStayAList() {
        for value in ["Steps:\n1. a\n2. b", "步骤：\n1. 甲\n2. 乙"] {
            #expect(roundTrip(value) == value, "\(value)")
        }
    }

    /// #43638, #46723, #46706: a fenced example keeps file and context links literal.
    @Test func fencedExampleKeepsLinksLiteral() {
        for value in ["```\n[a.md](a.md) @src $review\n```", "```md\n[名前.md](名前.md)\n```"] {
            #expect(roundTrip(value) == value, "\(value)")
        }
    }
}
