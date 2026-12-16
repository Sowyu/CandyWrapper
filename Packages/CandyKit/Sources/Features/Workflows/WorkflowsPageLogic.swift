import Foundation
import T3Protocol
import T3Store

/// The feed's words (5258 WorkflowRunFeed.tsx, client-runtime workflows.ts). The 5258 list rules left with its
/// two column page; the inbox's are in WorkflowInboxLogic.
public enum WorkflowsPageLogic {
    /// The meta line under a run's title (WorkflowRunFeed.tsx:487-520): "started 5m ago · took 2m 3s".
    public static func metaLine(_ run: WorkflowRun, nowMs: Int64) -> [String] {
        var parts = ["started \(TimestampFormat.formatRelativeTimeLabel(run.startedAt, nowMs: nowMs))"]
        let start = ms(run.startedAt) ?? Double(nowMs)
        if run.status != "paused" {
            if let end = run.endedAt.flatMap(ms) { parts.append("took \(formatDuration(max(0, end - start)))") }
            else { parts.append("\(formatDuration(max(1000, ((Double(nowMs) - start) / 1000).rounded() * 1000))) so far") }
        }
        if run.retired { parts.append("its version is no longer registered") }
        return parts
    }

    static func ms(_ iso: String) -> Double? { T3Timestamp.parseEpochMs(iso).map(Double.init) }

    /// A step's state as its row says it: the kind's verb and how long it took.
    public static func stepLine(_ step: WorkflowStep, nowMs: Int64) -> String {
        let start = ms(step.startedAt) ?? Double(nowMs)
        let end = step.endedAt.flatMap(ms) ?? Double(nowMs)
        var parts: [String] = []
        switch (step.kind, step.status) {
        case ("queue", "running"):
            // `queuedText` (WorkflowRunFeed.tsx:198-205), pools from 462596a0f7 #42518.
            let ahead = Int(step.ahead ?? 0)
            parts.append(ahead > 0 ? "queued, \(ahead) ahead" : "queued, next in line")
        case ("sleep", "running"): parts.append("sleeping")
        case ("ask", "running"): parts.append("waiting on you")
        case (_, "failed"): parts.append(step.attempts > 1 ? "failed after \(Int(step.attempts)) tries" : "failed")
        case (_, "running"): parts.append("running")
        default: break
        }
        parts.append(formatDuration(max(0, end - start)))
        return parts.joined(separator: " · ")
    }

    /// `workflowAnswer` (client-runtime workflows.ts:670-692): what a person answered with, and who.
    public static func answer(_ result: JSONValue?) -> (choice: String, reason: String?, answeredBy: String?, answeredBySession: String?)? {
        guard case .string(let choice)? = result?["choice"] else { return nil }
        func text(_ k: String) -> String? {
            guard case .string(let s)? = result?[k], !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        return (choice, text("reason"), text("answeredBy"), text("answeredBySession"))
    }

    /// `workflowWithdrawal` (:695-706), 3b5033a28c #42506.
    public static func withdrawal(_ result: JSONValue?) -> (by: String, reason: String?)? {
        guard case .string(let by)? = result?["withdrawn"]?["by"] else { return nil }
        guard case .string(let r)? = result?["withdrawn"]?["reason"], !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (by, nil) }
        return (by, r)
    }

    /// "You said {choice}." or "{who} said {choice}: {reason}" (WorkflowRunFeed.tsx:1561-1595), 7be3a767cc #42515.
    public static func saidLine(who: String?, choice: String, reason: String?) -> String {
        let lead = who.map { "\($0) said \(choice)" } ?? "You said \(choice)"
        return reason.map { "\(lead): \($0)" } ?? "\(lead)."
    }

    /// The first line of an agent's reply, as plain words (a simple `workflowOneLine`, :951-970).
    // ponytail: strips leading markdown marks only; port workflowOneLine's inline-markup rules when replies read wrong.
    public static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return first.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#>*- ")).replacingOccurrences(of: "`", with: "")
    }
}
