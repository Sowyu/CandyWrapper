import AppKit
import Testing
import T3Protocol
@testable import Features

/// The queue and keybinding changes of the 6316 catch-up: QueuedRunsControl.tsx, threadWorkflows.ts, shared
/// keybindings.ts and composer-logic.test.ts at 6316.
@MainActor
struct Composer6316KeysTests {
    @Test func queuedRunsMoveUpAndDown() {
        typealias Q = ComposerLogic.QueueState
        let items = ["a", "b", "c"].map { Q.Item(runId: RunId($0), messageId: nil, text: $0) } + [Q.Item(runId: nil, messageId: nil, text: "saving")]
        let q = Q(items: items)
        // queuedRunMoves (threadWorkflows.ts:247-261): up goes before the one above, down before the one two below or last.
        #expect(q.moves(0).map { "\($0.up)|\($0.down)" } == "\(RunId??.none)|\(RunId??.some(RunId("c")))")
        #expect(q.moves(1).map { "\($0.up)|\($0.down)" } == "\(RunId??.some(RunId("a")))|\(RunId??.some(nil))")
        #expect(q.moves(2).map { "\($0.up)|\($0.down)" } == "\(RunId??.some(RunId("b")))|\(RunId??.none)")
        #expect(q.moves(3) == nil)
        #expect(Q(items: [items[0], items[3]]).moves(0) == nil)
        let failure = ComposerFeedback.surface(for: .queueReorder("Run is no longer queued."))
        #expect(failure == .toast(.error, title: "Run is no longer queued.", description: nil))
        #expect(ComposerFeedback.surface(for: .queueReorder(nil)) == .toast(.error, title: "An error occurred.", description: nil))
    }

    @Test func stopSteerAndSendAndNextKeys() {
        let keymap = Keymap(rules: Keymap.defaultRules)
        let escape = KeyStroke(key: "escape")
        func ctx(_ v: [String: Bool]) -> KeybindingContext { KeybindingContext(v) }
        #expect(keymap.resolve(escape, context: ctx([:])) == "thread.stop")
        #expect(keymap.resolve(escape, context: ctx(["editableFocus": true, "composerFocus": true, "composerEmpty": true])) == "thread.stop")
        #expect(keymap.resolve(escape, context: ctx(["editableFocus": true, "composerFocus": true])) == nil)
        #expect(keymap.resolve(escape, context: ctx(["editableFocus": true])) == nil)
        #expect(keymap.resolve(escape, context: ctx(["terminalFocus": true])) == nil)
        #expect(keymap.resolve(escape, context: ctx(["previewFocus": true])) == nil)
        let ctrlEnter = KeyStroke(key: "enter", ctrl: true)
        #expect(keymap.resolve(ctrlEnter, context: ctx(["editableFocus": true, "composerFocus": true])) == "thread.steerQueuedMessage")
        #expect(keymap.resolve(KeyStroke(key: "enter", meta: true), context: ctx(["composerFocus": true])) == "composer.sendAndNextThread")
        #expect(keymap.resolve(KeyStroke(key: "enter", meta: true), context: ctx(["composerFocus": true, "turnRunning": true])) == "composer.sendAlternate")
        // Ctrl+Enter with nothing queued still sends (composer-logic.test.ts:187-215).
        #expect(ComposerLogic.submitIntent(.init(isReturn: true, control: true), prompt: "hello", mode: .enter, turnRunning: false) == .foreground)
        #expect(ComposerLogic.submitIntent(.init(isReturn: true, shift: true, mod: true), prompt: "hello", mode: .enter, turnRunning: false) == nil)
        // A send that needs the modifier moves send-and-next to Mod+Shift+Enter.
        #expect(ComposerLogic.submitIntent(.init(isReturn: true, mod: true), prompt: "one line", mode: .modEnter, turnRunning: false) == .foreground)
        #expect(ComposerLogic.submitIntent(.init(isReturn: true, shift: true, mod: true), prompt: "one line", mode: .modEnter, turnRunning: false) == .next)
        #expect(ComposerLogic.submitIntent(.init(isReturn: true, mod: true), prompt: "hi", mode: .enter, turnRunning: false, isDraft: true) == .background)
    }

    @Test func newDefaultKeysAndSettingsRows() {
        let keymap = Keymap(rules: Keymap.defaultRules)
        let usage = KeybindingContext(["usagePageOpen": true])
        #expect(keymap.resolve(KeyStroke(key: "3", meta: true, alt: true), context: usage) == "usage.period.month")
        #expect(keymap.resolve(KeyStroke(key: "4", meta: true, alt: true), context: usage) == "usage.period.quarter")
        #expect(keymap.resolve(KeyStroke(key: "3", meta: true, shift: true), context: usage) == nil)
        #expect(keymap.resolve(KeyStroke(key: "e", meta: true, alt: true), context: KeybindingContext()) == "rightPanel.toggleMaximized")
        #expect(keymap.resolve(KeyStroke(key: "<", physicalKey: ",", ctrl: true, shift: true), context: KeybindingContext()) == "composer.decreaseEffort")
        #expect(keymap.resolve(KeyStroke(key: ">", physicalKey: ".", ctrl: true, shift: true),
                               context: KeybindingContext(["editableFocus": true, "composerFocus": true])) == "composer.increaseEffort")
        #expect(keymap.resolve(KeyStroke(key: "1", meta: true), context: KeybindingContext(["modelPickerOpen": true])) == "modelPicker.jump.1")
        for command in ["composer.sendAndNextThread", "workspace.focusNext", "thread.stop"] {
            #expect(KeybindingsLogic.staticCommands.contains(command))
        }
        #expect(KeybindingsLogic.commandLabel("composer.sendAndNextThread") == "Composer: Send and Go to Next Thread")
        #expect(KeybindingsLogic.commandLabel("thread.copyReference") == "Copy Link: Right Panel or Thread")
    }
}
