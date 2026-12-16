import Features
import T3Protocol

/// `WorkflowRunsAbout` (6316 WorkflowRunsAbout.tsx, client-runtime state/server.ts:2006-2033): an issue's or pull
/// request's view asks every connected server with workflows on for the runs about it, once when the item loads.
/// The live list holds only each subject's newest runs, so this is its own read, and nothing watches it after.
@MainActor
enum WorkflowRunsAboutReader {
    /// `useWorkflowEnvironmentIds`, and the route to `/workflows?env&run`. The app sets both once it has a window.
    // ponytail: two app-wide hooks instead of passing them to each of the four detail bindings, pass them in if a
    // second window ever needs its own.
    static var environmentIds: () -> [String] = { [] }
    static var open: (_ environmentId: String, _ runId: String) -> Void = { _, _ in }

    /// Each environment's answer in the order the environments come; one that fails shows nothing, as T3's
    /// `AsyncResult.getOrElse(..., () => null)` does.
    static func read(_ environments: Environments, input: JSONValue) async -> [WorkflowRunsAboutView.Row] {
        var answers: [(environmentId: String, about: WorkflowRunsAbout)] = []
        for env in environmentIds() {
            if let about = try? await environments.request(env, WorkflowsRPC.about, input).decode(as: WorkflowRunsAbout.self) {
                answers.append((env, about))
            }
        }
        return WorkflowRunsAboutView.rows(answers)
    }
}
