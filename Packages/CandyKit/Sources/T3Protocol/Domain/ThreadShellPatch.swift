import Foundation

extension ThreadShell {
    /// The row with a 6316 `thread.patched` patch applied (`applyShellStreamThreadPatch`, client-runtime
    /// state/shellReducer.ts:125-138): each key replaces that field, `null` included. Only the patched fields decode, so a
    /// patch costs a few field decodes instead of a whole row. Keys this build doesn't model and `id` are skipped. A value
    /// that doesn't decode throws, like a row that doesn't.
    public func patched(_ patch: [String: JSONValue]) throws -> ThreadShell {
        var row = self
        for (key, value) in patch { try row.apply(patchKey: key, value) }
        return row
    }

    /// Sets the field named `key` from its wire value. False for a key this build doesn't model.
    @discardableResult
    mutating func apply(patchKey key: String, _ v: JSONValue) throws -> Bool {
        func d<T: Decodable>(_ v: JSONValue) throws -> T { try JSONValueDecoder().decode(T.self, from: v) }
        switch key {
        case "createdBy": createdBy = try d(v)
        case "creationSource": creationSource = try d(v)
        case "projectId": projectId = try d(v)
        case "title": title = try d(v)
        case "providerInstanceId": providerInstanceId = try d(v)
        case "modelSelection": modelSelection = try d(v)
        case "runtimeMode": runtimeMode = try d(v)
        case "interactionMode": interactionMode = try d(v)
        case "branch": branch = try d(v)
        case "worktreePath": worktreePath = try d(v)
        case "linkedPullRequest": linkedPullRequest = try d(v)
        case "pullRequests": pullRequests = try d(v)
        case "branchPullRequest": branchPullRequest = try d(v)
        case "lineage": lineage = try d(v)
        case "forkedFrom": forkedFrom = try d(v)
        case "activeProviderThreadId": activeProviderThreadId = try d(v)
        case "historyOrigin": historyOrigin = try d(v)
        case "latestRunId": latestRunId = try d(v)
        case "latestRunRequestedAt": latestRunRequestedAt = try d(v)
        case "latestRunStartedAt": latestRunStartedAt = try d(v)
        case "latestRunCompletedAt": latestRunCompletedAt = try d(v)
        case "latestRunStopRequested": latestRunStopRequested = try d(v)
        case "latestRunQuiet": latestRunQuiet = try d(v)
        case "latestRunBackgroundWake": latestRunBackgroundWake = try d(v)
        case "activeRunId": activeRunId = try d(v)
        case "activityRunStartedAt": activityRunStartedAt = try d(v)
        case "activityRunStatus": activityRunStatus = try d(v)
        case "blockedOnThreadWait": blockedOnThreadWait = try d(v)
        case "status": status = try d(v)
        case "lastError": lastError = try d(v)
        case "lastErrorClass": lastErrorClass = try d(v)
        case "lastErrorCode": lastErrorCode = try d(v)
        case "usageLimitResetAt": usageLimitResetAt = try d(v)
        case "pendingRuntimeRequest": pendingRuntimeRequest = try d(v)
        case "latestVisibleMessage": latestVisibleMessage = try d(v)
        case "latestUserMessageAt": latestUserMessageAt = try d(v)
        case "latestUserAuthoredMessageAt": latestUserAuthoredMessageAt = try d(v)
        case "hasActionableProposedPlan": hasActionableProposedPlan = try d(v)
        case "pendingBackgroundTasks": pendingBackgroundTasks = try d(v)
        case "providerInstanceHistory": providerInstanceHistory = try d(v)
        case "goal": goal = try d(v)
        case "itemCount": itemCount = try d(v)
        case "visibleItemCount": visibleItemCount = try d(v)
        case "createdAt": createdAt = try d(v)
        case "updatedAt": updatedAt = try d(v)
        case "archivedAt": archivedAt = try d(v)
        case "settledOverride": settledOverride = try d(v)
        case "settledAt": settledAt = try d(v)
        case "unsettledAt": unsettledAt = try d(v)
        case "snoozedUntil": snoozedUntil = try d(v)
        case "snoozedAt": snoozedAt = try d(v)
        case "limitRecovery": limitRecovery = try d(v)
        case "pinnedAt": pinnedAt = try d(v)
        case "autoSettleDisabledAt": autoSettleDisabledAt = try d(v)
        case "pinOrderKey": pinOrderKey = try d(v)
        case "activeOrderKey": activeOrderKey = try d(v)
        case "activeOrderAt": activeOrderAt = try d(v)
        case "runningSubagentCount": runningSubagentCount = try d(v)
        case "lastVisitedAt": lastVisitedAt = try d(v)
        case "opens": opens = try d(v)
        case "titleRegeneration": titleRegeneration = try d(v)
        case "tags": tags = try d(v)
        case "issues": issues = try d(v)
        case "delegatedFrom": delegatedFrom = try d(v)
        case "workflowRun": workflowRun = try d(v)
        case "lastTitleRegeneration": lastTitleRegeneration = try d(v)
        case "deletedAt": deletedAt = try d(v)
        case "group": group = try d(v)
        case "pendingGuestMessageCount": pendingGuestMessageCount = try d(v)
        case "linkOrigin": linkOrigin = try d(v)
        case "handoff": handoff = try d(v)
        default: return false
        }
        return true
    }
}
