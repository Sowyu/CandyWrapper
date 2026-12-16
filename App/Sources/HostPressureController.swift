import AppKit
import Features
import T3Protocol
import T3Store

/// Machine load warnings (Nightly 6316, SidebarHostPressureWarning.tsx:47-75): each connected machine's last
/// `hostPressureUpdated`, less the kinds hidden on this device, feeds the sidebar's warning button. Hides live in
/// UserDefaults like T3's localStorage key. Nothing ticks: a timed hide sets one timer for when it ends.
@MainActor
final class HostPressureController {
    private static let key = "hostPressureDismissals"
    private let environments: Environments
    private weak var composer: ComposerController?
    private weak var button: SidebarHostPressureButton?
    private var dismissals: [HostPressureDismissal]
    private var expiry: Timer?
    /// The rows' load icons (SidebarThreadHostPressure.tsx), whatever the warning's hides: only on a new sample.
    var onThreadNotes: (([ThreadId: String]) -> Void)? { didSet { sync() } }

    init(environments: Environments, composer: ComposerController, button: SidebarHostPressureButton) {
        self.environments = environments
        self.composer = composer
        self.button = button
        dismissals = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([HostPressureDismissal].self, from: $0) } ?? []
        composer.configObservers.append { [weak self] _ in self?.sync() }
        _ = environments.observe { [weak self] in self?.sync() }
        button.onHide = { [weak self] choice in self?.hide(choice) }
        sync()
    }

    private func strained(now: Double) -> [HostPressureWarning.Strained] {
        environments.environmentIds.compactMap { env in
            // A disconnected machine's last sample is stale, not a current warning.
            guard environments.state(env)?.phase == .connected, let pressure = composer?.config(env)?.hostPressure else { return nil }
            let kinds = HostPressureDismissal.shown(dismissals, environmentId: env, pressure: pressure, now: now)
            guard !kinds.isEmpty else { return nil }
            return HostPressureWarning.Strained(environmentId: env, label: environments.label(env) ?? env, pressure: pressure, kinds: kinds)
        }
    }

    private func sync() {
        let now = Date().timeIntervalSince1970 * 1000
        button?.update(strained(now: now))
        let connected = environments.environmentIds.compactMap { env in
            environments.state(env)?.phase == .connected ? composer?.config(env)?.hostPressure.map { (env, $0) } : nil
        }
        onThreadNotes?(HostPressureWarning.threadNotes(connected, bytes: DiagnosticsFormat.bytes))
        expiry?.invalidate()
        expiry = nil
        if let next = HostPressureDismissal.nextExpiry(dismissals, now: now) {
            expiry = Timer.scheduledTimer(withTimeInterval: max(1, (next - now) / 1000), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
    }

    private func hide(_ choice: HostPressureDismissal.Hide) {
        let now = Date().timeIntervalSince1970 * 1000
        let shown = (button?.strained ?? []).map { (environmentId: $0.environmentId, pressure: $0.pressure, kinds: $0.kinds) }
        dismissals = HostPressureDismissal.hide(dismissals, shown: shown, choice, now: now)
        UserDefaults.standard.set(try? JSONEncoder().encode(dismissals), forKey: Self.key)
        sync()
    }
}
