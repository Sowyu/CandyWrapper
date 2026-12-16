import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// 6316's Environments page: rename and pin (docs/research/nightly-diff-6316-settings-panels.md S10).
@MainActor
struct Environments6316Tests {
    /// RenameEnvironmentDialog.tsx:45-62: the reasons in T3's order, and Save only for a changed name that fits.
    @Test func renameRules() {
        #expect(EnvironmentRenameDialog.blocked(connected: false, capable: false, canWrite: false) == "Connect to this environment to rename it.")
        #expect(EnvironmentRenameDialog.blocked(connected: true, capable: false, canWrite: true) == "Update T3 Code on this environment to rename it.")
        #expect(EnvironmentRenameDialog.blocked(connected: true, capable: true, canWrite: false) == "Your session on this environment cannot change its settings.")
        #expect(EnvironmentRenameDialog.blocked(connected: true, capable: true, canWrite: true) == nil)
        #expect(!EnvironmentRenameDialog.canSave(" Studio ", label: "Studio", blocked: nil))
        #expect(EnvironmentRenameDialog.canSave("Studio 2", label: "Studio", blocked: nil))
        // An empty name gives the environment its machine's name back.
        #expect(EnvironmentRenameDialog.canSave("", label: "Studio", blocked: nil))
        #expect(!EnvironmentRenameDialog.canSave(String(repeating: "a", count: 65), label: "Studio", blocked: nil))
        #expect(!EnvironmentRenameDialog.canSave("Studio 2", label: "Studio", blocked: "Connect to this environment to rename it."))
    }

    /// Pinned rows list first under "Pinned", the rest under "Other environments"; none pinned, no headings
    /// (ConnectionsSettings.tsx:1930-1947).
    @Test func pinnedRowsListFirstUnderHeadings() {
        func env(_ id: String, _ pinned: Bool) -> ConnectionsPageModel.Environment {
            var e = ConnectionsPageModel.Environment(id: id, label: id, machine: "server", enabled: true, subtitle: "LAN · Connected",
                                                     statusIsError: false, tooltip: "", routes: [])
            e.pinned = pinned
            return e
        }
        func listed(_ envs: [ConnectionsPageModel.Environment]) -> [String] {
            let view = ConnectionsSettingsView()
            var model = ConnectionsPageModel(cloudEnabled: false)
            model.environments = envs
            view.set(model)
            view.frame = NSRect(x: 0, y: 0, width: 760, height: view.height(forWidth: 760))
            view.layoutSubtreeIfNeeded()
            var found: [(CGFloat, String)] = []
            func walk(_ v: NSView) {
                if let h = v as? EnvironmentListHeadingView { found.append((v.convert(NSPoint.zero, to: view).y, "#" + h.label.text)) }
                if let r = v as? EnvironmentRowView { found.append((v.convert(NSPoint.zero, to: view).y, r.pin.accessibilityLabel() ?? "")) }
                v.subviews.forEach(walk)
            }
            walk(view)
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        #expect(listed([env("a", false), env("b", true), env("c", false)])
                == ["#Pinned", "Unpin b", "#Other environments", "Pin a", "Pin c"])
        #expect(listed([env("a", false), env("b", false)]) == ["Pin a", "Pin b"])
        #expect(listed([env("a", true)]) == ["#Pinned", "Unpin a"])
    }

    /// The row menu leads with Pin, then Rename… (SavedEnvironmentRows.tsx:490-510).
    @Test func rowMenuOffersPinAndRename() {
        let view = ConnectionsSettingsView()
        var model = ConnectionsPageModel(cloudEnabled: false)
        var e = ConnectionsPageModel.Environment(id: "a", label: "Studio", machine: "server", enabled: true, subtitle: "",
                                                 statusIsError: false, tooltip: "", routes: [])
        e.pinned = true
        model.environments = [e]
        var pinned: (String, Bool)?
        view.actions.setPinned = { pinned = ($0, $1) }
        view.set(model)
        var row: EnvironmentRowView?
        func walk(_ v: NSView) { if let r = v as? EnvironmentRowView { row = r }; v.subviews.forEach(walk) }
        walk(view)
        let titles = row?.menuItems?().map(\.title) ?? []
        #expect(Array(titles.prefix(1)) == ["Unpin"])
        #expect(titles.contains("Rename…"))
        row?.onPin?()
        #expect(pinned?.0 == "a" && pinned?.1 == false)
    }
}
