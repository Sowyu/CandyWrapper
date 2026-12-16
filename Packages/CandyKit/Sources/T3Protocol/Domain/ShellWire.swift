import Foundation

/// The compact shell wire of 6316 (`compactShell`, `compactIds`; 005e265698 #48467), expanded back to full rows before the
/// typed decode. Port of the decode half of `withCompactShellWire` (packages/contracts/src/orchestrationV2ShellWire.ts:581-617):
/// first `ids` (lines 509-569), then the defaults (lines 54-147, 203-356). A body without `ids` and without
/// `compactShell: true` is a full body and stays untouched, so a 5258 server and the disk cache decode as before.
public enum ShellWire {
    /// Where the rows sit in one body (`ShellWireTarget`, lines 41-48).
    enum Target {
        /// A snapshot container: the body itself (`key` nil) or one of its keys. `emptyArrays` are the arrays the
        /// compact form leaves out when empty.
        case snapshot(key: String?, emptyArrays: [String])
        case thread(key: String)
        case project(key: String)
    }

    private enum MarkerKeys: String, CodingKey { case ids, compactShell }

    /// Whether the body behind `decoder` is compact. Reads two keys, so a full body costs nothing more.
    static func isCompact(_ decoder: Decoder) -> Bool {
        guard let c = try? decoder.container(keyedBy: MarkerKeys.self) else { return false }
        return c.contains(.ids) || c.contains(.compactShell)
    }

    /// The body behind `decoder` expanded, as a decoder for the full form.
    static func expanded(_ decoder: Decoder, _ target: (JSONValue) -> Target?) throws -> Decoder {
        var raw = try JSONValue(from: decoder)
        expand(&raw, target(raw))
        return TreeDecoder(raw, parent: nil, key: nil)
    }

    /// The decode transform of `withCompactShellWire` (lines 589-617).
    static func expand(_ raw: inout JSONValue, _ target: Target?) {
        guard case .object(var body) = raw else { return }
        raw = .null
        defer { raw = .object(body) }
        var ids: [JSONValue]?
        if case .array(let a)? = body["ids"] { ids = a; body["ids"] = nil }
        let compact = body["compactShell"] == .bool(true)
        if compact { body["compactShell"] = nil }
        switch target {
        case .snapshot(let key, let emptyArrays):
            let fill: (inout [String: JSONValue]) -> Void = { container in
                if let ids { expandStrings(&container, ids) }
                if compact { expandSnapshotContainer(&container, emptyArrays) }
            }
            if let key { mutateObject(&body, key, fill) } else { fill(&body) }
        case .thread(let key):
            if compact { mutateObject(&body, key, expandThread) }
        case .project(let key):
            if compact { mutateObject(&body, key, expandProject) }
        case nil:
            break
        }
    }

    // MARK: Defaults (lines 54-147)

    /// `THREAD_SHELL_WIRE_POLICY` entries of kind "null".
    static let threadNullKeys = [
        "branch", "worktreePath", "forkedFrom", "activeProviderThreadId", "latestRunId", "latestRunRequestedAt",
        "latestRunStartedAt", "latestRunCompletedAt", "activeRunId", "activityRunStartedAt", "activityRunStatus",
        "lastError", "lastErrorClass", "lastErrorCode", "usageLimitResetAt", "pendingRuntimeRequest",
        "latestVisibleMessage", "latestUserMessageAt", "latestUserAuthoredMessageAt", "goal", "archivedAt",
        "settledOverride", "settledAt", "unsettledAt", "snoozedUntil", "snoozedAt", "limitRecovery", "pinnedAt",
        "autoSettleDisabledAt", "pinOrderKey", "lastVisitedAt", "opens", "titleRegeneration", "lastTitleRegeneration",
        "deletedAt",
    ]
    /// The null keys `ThreadShell` reads as `Tristate`, where a missing key and `null` differ. Every other null key decodes
    /// to the same nil either way, so expansion skips it: 35 dictionary inserts a row made the compact shell slower to
    /// decode than the full one. `ShellWireTests.skippedNullKeysDecodeAlike` fails when a field changes that.
    static let threadTristateNullKeys = ["latestRunCompletedAt", "activityRunStartedAt", "lastVisitedAt", "opens"]
    /// `THREAD_SHELL_WIRE_POLICY` entries with a `default`.
    static let threadValueDefaults: [(String, JSONValue)] = [
        ("createdBy", .string("user")), ("creationSource", .string("web")), ("runtimeMode", .string("full-access")),
        ("interactionMode", .string("default")), ("latestRunStopRequested", .bool(false)),
        ("latestRunBackgroundWake", .bool(false)), ("latestRunQuiet", .bool(false)), ("blockedOnThreadWait", .bool(false)),
        ("status", .string("idle")), ("pendingGuestMessageCount", .number(0)), ("hasActionableProposedPlan", .bool(false)),
        ("itemCount", .number(0)),
    ]
    static let threadEmptyArrayKeys = ["pendingBackgroundTasks", "providerInstanceHistory"]

    /// `expandThreadShell` (lines 255-287), less the null keys the decode can't tell from missing (`threadTristateNullKeys`).
    /// `allNullKeys` writes every one, as T3 does.
    static func expandThread(_ row: inout [String: JSONValue]) { expandThread(&row, allNullKeys: false) }

    static func expandThread(_ row: inout [String: JSONValue], allNullKeys: Bool) {
        for key in allNullKeys ? threadNullKeys : threadTristateNullKeys where row[key] == nil { row[key] = .null }
        for (key, value) in threadValueDefaults where row[key] == nil { row[key] = value }
        for key in threadEmptyArrayKeys where row[key] == nil { row[key] = .array([]) }
        if row["providerInstanceId"] == nil, case .string(let instance)? = row["modelSelection"]?["instanceId"] {
            row["providerInstanceId"] = .string(instance)
        }
        if row["visibleItemCount"] == nil, case .number(let count)? = row["itemCount"] {
            row["visibleItemCount"] = .number(count)
        }
        if row["updatedAt"] == nil {
            if case .string(let settled)? = row["settledAt"] {
                row["updatedAt"] = .string(settled)
            } else if case .string(let created)? = row["createdAt"] {
                row["updatedAt"] = .string(created)
            }
        }
        switch row["lineage"] {
        case nil:
            if case .string(let id)? = row["id"] {
                row["lineage"] = .object(["parentThreadId": .null, "relationshipToParent": .null, "rootThreadId": .string(id)])
            }
        case .object(var lineage)?:
            row["lineage"] = .null
            if lineage["parentThreadId"] == nil { lineage["parentThreadId"] = .null }
            if lineage["relationshipToParent"] == nil { lineage["relationshipToParent"] = .null }
            if lineage["rootThreadId"] == nil, case .string(let id)? = row["id"] { lineage["rootThreadId"] = .string(id) }
            row["lineage"] = .object(lineage)
        default:
            break
        }
    }

    /// `expandProjectShell` (lines 303-308).
    static func expandProject(_ row: inout [String: JSONValue]) {
        if row["defaultModelSelection"] == nil { row["defaultModelSelection"] = .null }
        if row["scripts"] == nil { row["scripts"] = .array([]) }
        if row["updatedAt"] == nil, case .string(let created)? = row["createdAt"] { row["updatedAt"] = .string(created) }
    }

    /// `expandSnapshotContainer` (lines 337-356).
    static func expandSnapshotContainer(_ container: inout [String: JSONValue], _ emptyArrays: [String]) {
        for key in emptyArrays where container[key] == nil { container[key] = .array([]) }
        mutateRows(&container, "projects", expandProject)
        mutateRows(&container, "threads", expandThread)
        mutateRows(&container, "archivedThreads", expandThread)
    }

    // MARK: Interned strings (lines 358-371, 509-569)

    static let projectInternKeys = ["id", "workspaceRoot"]
    static let threadInternKeys = [
        "id", "projectId", "providerInstanceId", "branch", "worktreePath", "activeProviderThreadId", "latestRunId", "activeRunId",
    ]

    /// `expandSnapshotStrings`: an integer that indexes a string of `ids` becomes that string; anything else stays.
    static func expandStrings(_ container: inout [String: JSONValue], _ ids: [JSONValue]) {
        func resolve(_ value: inout JSONValue) {
            guard case .number(let n) = value, n >= 0, n < Double(ids.count), n.rounded() == n,
                  case .string = ids[Int(n)] else { return }
            value = ids[Int(n)]
        }
        func resolve(_ object: inout [String: JSONValue], _ key: String) {
            guard var value = object[key], case .number = value else { return }
            resolve(&value)
            object[key] = value
        }
        func modelSelection(_ object: inout [String: JSONValue], _ key: String) {
            mutateObject(&object, key) { selection in
                resolve(&selection, "instanceId")
                resolve(&selection, "model")
            }
        }
        mutateRows(&container, "projects") { project in
            for key in projectInternKeys { resolve(&project, key) }
            modelSelection(&project, "defaultModelSelection")
        }
        let thread: (inout [String: JSONValue]) -> Void = { thread in
            for key in threadInternKeys { resolve(&thread, key) }
            modelSelection(&thread, "modelSelection")
            mutateObject(&thread, "lineage") { lineage in
                resolve(&lineage, "parentThreadId")
                resolve(&lineage, "rootThreadId")
            }
            if case .array(var history)? = thread["providerInstanceHistory"] {
                thread["providerInstanceHistory"] = .null
                for i in history.indices { resolve(&history[i]) }
                thread["providerInstanceHistory"] = .array(history)
            }
        }
        mutateRows(&container, "threads", thread)
        mutateRows(&container, "archivedThreads", thread)
        let counts: (inout [String: JSONValue]) -> Void = { resolve(&$0, "projectId") }
        mutateObject(&container, "olderSettled") { mutateRows(&$0, "counts", counts) }
        mutateRows(&container, "counts", counts)
    }

    // MARK: In-place edits

    /// Edits `object[key]` when it is an object, without copying it: the slot is emptied first so the
    /// dictionary has one owner.
    static func mutateObject(_ object: inout [String: JSONValue], _ key: String, _ body: (inout [String: JSONValue]) -> Void) {
        guard case .object(var inner)? = object[key] else { return }
        object[key] = .null
        body(&inner)
        object[key] = .object(inner)
    }

    /// Edits each object of the array at `object[key]` in place.
    static func mutateRows(_ object: inout [String: JSONValue], _ key: String, _ body: (inout [String: JSONValue]) -> Void) {
        guard case .array(var rows)? = object[key] else { return }
        object[key] = .null
        for i in rows.indices {
            guard case .object(var row) = rows[i] else { continue }
            rows[i] = .null
            body(&row)
            rows[i] = .object(row)
        }
        object[key] = .array(rows)
    }
}
