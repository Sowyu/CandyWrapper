import AppKit
import DesignSystem
import Foundation
import Testing
import T3Protocol
import T3Store
@testable import Features

/// `ModelSwitchRow` (V2LifecycleRow.tsx:640-662 at 4928) and `resolveModelSwitchChange` (client-runtime handoff.ts):
/// only what changed shows, and a switch that changed nothing shows no row.
@MainActor
struct ModelSwitchRowTests {
    static func item(_ modelSwitch: String?) -> ProjectedTurnItem {
        var json = #"{"id":"u1","threadId":"t","type":"user_message","runId":null,"nodeId":null,"providerTurnId":null,"parentItemId":null,"ordinal":0,"status":"completed","title":null,"startedAt":null,"completedAt":null,"updatedAt":"2026-01-01T00:00:00Z","text":"hi""#
        if let modelSwitch { json += #","modelSwitch":"# + modelSwitch }
        json += "}"
        return ProjectedTurnItem(local: try! JSONDecoder().decode(TurnItem.self, from: Data(json.utf8)))
    }

    static func selection(_ model: String, effort: String?) -> String {
        let options = effort.map { #","options":[{"id":"effort","value":"\#($0)"}]"# } ?? ""
        return #"{"instanceId":"claudeAgent","model":"\#(model)"\#(options)}"#
    }

    static func label(_ from: String, _ to: String) -> String? {
        guard let s = ModelSwitchPresentation.modelSwitch(item(#"{"from":\#(from),"to":\#(to)}"#)) else { return "no switch" }
        return ModelSwitchPresentation.label(from: s.from, to: s.to, providers: [])
    }

    @Test func labelsOnlyWhatChanged() {
        #expect(ModelSwitchPresentation.modelSwitch(Self.item(nil)) == nil)
        // Without a catalog the slugs and stated efforts stand in for the names and labels.
        #expect(Self.label(Self.selection("opus", effort: "high"), Self.selection("sonnet", effort: "high")) == "opus → sonnet")
        #expect(Self.label(Self.selection("opus", effort: "high"), Self.selection("opus", effort: "low")) == "high → low")
        #expect(Self.label(Self.selection("opus", effort: "high"), Self.selection("sonnet", effort: "low")) == "opus high → sonnet low")
        #expect(Self.label(Self.selection("opus", effort: "high"), Self.selection("opus", effort: "high")) == nil)
        // An unstated effort on one side is no effort change.
        #expect(Self.label(Self.selection("opus", effort: nil), Self.selection("opus", effort: "low")) == nil)
        // OpenCode's no-variant choice reads Default (#51278).
        #expect(Self.label(Self.selection("opus", effort: "t3:default"), Self.selection("opus", effort: "high")) == "Default → high")
    }

    /// The note shares the hover line under the bubble (TimelineUserMessageRow.tsx:1320-1326 at 6316): the row keeps its
    /// height, and nothing sits above the bubble.
    @Test func theNoteSitsOnTheFooterLine() throws {
        func row(_ modelSwitch: String?) -> (CGFloat, NSView?) {
            let message = ChatMessage(id: MessageId("u1"), role: .user, text: "hi", createdAt: T3Timestamp("2026-01-01T00:00:00Z"))
            let item = TimelineItem(row: TimelineRow(id: "u1", createdAt: message.createdAt,
                kind: .message(message, projectedItem: Self.item(modelSwitch), showAssistantMeta: false,
                               showAssistantCopyButton: false, assistantCopyStreaming: false)))
            let view = UserMessageRowView()
            view.context = TimelineContext()
            view.configure(item)
            let h = view.height(forWidth: 600)
            view.frame = NSRect(x: 0, y: 0, width: 600, height: h)
            view.layoutSubtreeIfNeeded()
            let note = view.subviews.first { ($0 as? LabelView)?.text == "opus → sonnet" }
            return (h, note)
        }
        let plain = row(nil)
        let switched = #"{"from":\#(Self.selection("opus", effort: nil)),"to":\#(Self.selection("sonnet", effort: nil))}"#
        let (height, note) = row(switched)
        #expect(height == plain.0)
        let frame = try #require(note).frame
        // Right aligned with `pe-1`, under the bubble.
        #expect(abs(frame.maxX - (600 - 4)) < 0.5)
        #expect(frame.minY > 20)
    }
}
