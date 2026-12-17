import Foundation

/// KeybindingsUpdateToast.logic.ts:3-48: successes coalesce for two seconds; errors never do.
public struct KeybindingsUpdateNotice: Sendable {
    private var lastSuccess: TimeInterval?
    private var lastInvalid: String?
    public init() {}

    /// Records the keybindings problem a config event carries, nil when there is none, and says whether a snapshot
    /// warns about it. A file already invalid when the app connects arrives in the snapshot; every reconnect sends
    /// one, so it warns once per distinct problem (KeybindingsUpdateToast.logic.ts at 6347, #47263).
    public mutating func snapshotWarns(_ problem: String?, snapshot: Bool) -> Bool {
        let warned = problem != nil && problem == lastInvalid
        lastInvalid = problem
        return snapshot && problem != nil && !warned
    }
    public mutating func shouldShowSuccess(now: TimeInterval) -> Bool {
        if let lastSuccess, now - lastSuccess < 2 { return false }
        lastSuccess = now
        return true
    }
}
