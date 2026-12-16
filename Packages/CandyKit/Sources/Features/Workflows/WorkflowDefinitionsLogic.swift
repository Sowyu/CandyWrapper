import Foundation
import T3Protocol

/// The definitions editor's rules (6316 components/workflows/WorkflowDefinitionEditor.logic.ts and the file naming
/// and new-file text in WorkflowDefinitionEditor.tsx).
public enum WorkflowDefinitions {
    /// What a new version of the file on disk means for an editor holding `baseline` (logic.ts:5-16). A change that
    /// lands while a save is out is never the save's own unless it is the saved text itself.
    public enum DiskChange: Equatable, Sendable { case follow, stale, settle, ignore }

    public static func diskChange(source: String, baseline: String, dirty: Bool, saving: String?) -> DiskChange {
        if let saving { return source == saving ? .ignore : .stale }
        if source == baseline { return dirty ? .settle : .ignore }
        return dirty ? .stale : .follow
    }

    /// One change on disk the person has not settled (logic.ts:18-21). Each change is its own, even with the same
    /// text, so it carries an id.
    public struct Stale: Equatable, Sendable {
        public var source: String
        public var id: Int
        public init(source: String, id: Int) { self.source = source; self.id = id }
    }

    /// `staleAfterSave` (logic.ts:23-25): the change the person saved over is settled, any later one stays.
    public static func staleAfterSave(_ now: Stale?, overwrote: Stale?) -> Stale? { now == overwrote ? nil : now }

    /// `normalizeLineBreaks`: an undo can restore uniform endings in a mixed-ending file.
    public static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// `begin` (WorkflowDefinitionEditor.tsx:405-410): the typed name, trimmed, with `.ts` unless it names a script.
    public static func fileName(_ typed: String) -> String? {
        let wanted = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        return wanted.range(of: #"\.(ts|mts|js|mjs)$"#, options: .regularExpression) != nil ? wanted : wanted + ".ts"
    }

    /// The workflows a file defines, without their versions (`tag.replace(/@\d+$/, "")`, :566).
    public static func workflowsLine(_ file: WorkflowDefinitionFile) -> String {
        file.workflows.isEmpty ? "Defines no workflows"
            : file.workflows.map { $0.replacingOccurrences(of: #"@\d+$"#, with: "", options: .regularExpression) }.joined(separator: ", ")
    }

    /// `NEW_FILE` (:358-368): what a file that is not on disk yet starts as.
    public static let newFile = """
    const { workflow, step, agent, ask, stop } = T3;

    workflow(
      "my-workflow",
      { version: 1, payload: Schema.Struct({}) },
      Effect.fn(function* () {
        // yield* agent("first", { project: "/path/to/project", brief: "What to do." });
      }),
    );

    """

    /// The editor's status beside Save (:301-309).
    public static func status(offline: Bool, saving: Bool, dirty: Bool, savedOnce: Bool, problems: Int, onDisk: Int, failed: Bool) -> String? {
        if offline { return "Not connected" }
        if saving { return "Checking…" }
        if dirty { return "Unsaved changes" }
        return savedOnce && problems == 0 && onDisk == 0 && !failed ? "Saved and running" : nil
    }
}
