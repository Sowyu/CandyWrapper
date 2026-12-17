import AppKit
import Testing
@testable import DesignSystem
@testable import T3Protocol
@testable import Features

/// The account pages, the Expo host editor and the ignored file search with fake data, in the default theme and in
/// Redesign, light and dark. The sandbox server has no T3 Connect account or Expo hosts to show them with, so these
/// pictures are where they get looked at; each must lay out with every part inside its frame.
@MainActor
struct SettingsGapsPicturesTests {
    static let output = FileManager.default.temporaryDirectory.appendingPathComponent("settings-gaps-pictures")

    @Test func picturesInEveryTheme() throws {
        let previous = ThemeRuntime.input, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); NSApp?.appearance = appearance }
        try FileManager.default.createDirectory(at: Self.output, withIntermediateDirectories: true)
        for redesign in [false, true] {
            for dark in [false, true] {
                var input = ThemeRuntimeInput()
                if redesign {
                    input = ThemeRuntimeInput(light: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .light)!),
                                              dark: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .dark)!))
                    input.ditherLight = true; input.ditherDark = true; input.ditherGradientAnimates = false
                }
                ThemeRuntime.apply(input)
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let suffix = "\(redesign ? "redesign" : "default").\(dark ? "dark" : "light")"
                for (name, dialog) in [("mobile-clients", mobileClients()), ("t3-chat", t3Chat()), ("expo-host", expoHost()),
                                       ("ignored-search", ignoredSearch())] {
                    let width = min(dialog.maxWidth, 600)
                    let height = dialog.height(forWidth: width)
                    #expect(height > 200 && height < 1400, "\(name) \(suffix): \(height)")
                    let image = RedesignBaselineTests.image(dialog, size: NSSize(width: width, height: height), dark: dark)
                    try Snapshot.writePNG(image, to: Self.output.appendingPathComponent("\(name).\(suffix).png"))
                }
            }
        }
    }

    private func mobileClients() -> DialogView {
        let pages = AccountPagesDialog(page: .mobileClients)
        pages.identity.set(name: "Candy Wrapper", email: "candy@example.com", image: nil, initials: "CW")
        pages.mobileClients.set(.init(devices: [
            .init(id: "a", label: "Candy's iPhone", platform: "iOS 19 · T3 Code 0.1.17", updated: "Updated Dec 16, 2026 at 18:05",
                  notifications: true, liveActivities: true, detail: "Alerts enabled for approvals, input requests, failures."),
            .init(id: "b", label: "Pixel", platform: "Android", updated: "Updated Dec 1, 2026 at 08:00", notifications: false,
                  liveActivities: false, detail: "Push notifications are disabled on this device."),
        ], error: "Relay client device listing timed out."))
        return pages.dialog
    }

    private func t3Chat() -> DialogView {
        let pages = AccountPagesDialog(page: .t3Chat)
        pages.identity.set(name: nil, email: "candy@example.com", image: nil, initials: "C")
        pages.t3Chat.set(.init(content: .link(.init(email: "candy@example.com", plan: "pro"))))
        return pages.dialog
    }

    private func expoHost() -> DialogView {
        let context = SettingsPageContext()
        let editor = EasHostEditor(context: context, original: EasHosts.new(id: "eas"), environmentId: "env")
        return editor.dialog
    }

    private func ignoredSearch() -> DialogView {
        let form = AddProjectToMachineForm(
            source: .init(label: "This Mac", machine: "mac", workspaceRoot: "/Users/candy/code/app", displayName: "candy/app",
                          remoteUrl: "git@github.com:candy/app.git"),
            targets: [.init(environmentId: "b", label: "Studio", machine: "mac-studio")], initialTargetId: "b",
            defaultDestination: { _ in "~/code/app" }, listsFiles: true, searchesFiles: true)
        form.filesLoaded((0..<200).map { .init(path: "fixtures/\($0)/.env", byteLength: 64) }, truncated: true)
        let dialog = DialogView(title: "Add to another machine", message: "Clone candy/app and bring the local files git does not track.")
        dialog.maxWidth = 576
        dialog.panelContent = [form]
        dialog.footerButtons = [ButtonView("Cancel", variant: .outline), ButtonView("Clone to Studio")]
        return dialog
    }
}
