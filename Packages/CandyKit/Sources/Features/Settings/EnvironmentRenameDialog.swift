import AppKit
import DesignSystem

/// `RenameEnvironmentDialog` (6316 web/components/settings/RenameEnvironmentDialog.tsx:34-150): renames an environment on
/// its server (`server.updateSettings {environmentName}`), so every device shows the new name. An empty name gives the
/// environment its machine's name back.
@MainActor
public enum EnvironmentRenameDialog {
    /// `ENVIRONMENT_NAME_MAX_LENGTH` (contracts/environment.ts:51).
    public static let maxLength = 64

    /// Why the name can't change here, in T3's order (RenameEnvironmentDialog.tsx:45-52), or nil.
    public static func blocked(connected: Bool, capable: Bool, canWrite: Bool) -> String? {
        !connected ? "Connect to this environment to rename it."
            : !capable ? "Update T3 Code on this environment to rename it."
            : !canWrite ? "Your session on this environment cannot change its settings." : nil
    }

    /// Save is on when nothing blocks it and the trimmed name differs from the current one and fits.
    public static func canSave(_ text: String, label: String, blocked: String?) -> Bool {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return blocked == nil && name != label && name.count <= maxLength
    }

    /// `save` gets the trimmed name and a callback to report whether the server took it. The dialog closes on success
    /// and stays open on failure, whose toast the caller shows.
    @discardableResult
    public static func present(in window: NSWindow, label: String, blocked: String?,
                               save: @escaping @MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void) -> ModalHost {
        let dialog = DialogView(title: "Rename environment", message: nil)
        dialog.maxWidth = 448 // `max-w-md`
        let body = EnvironmentRenameBody(label: label, blocked: blocked)
        dialog.panelContent = [body]
        let cancel = ButtonView("Cancel", variant: .outline)
        let submit = ButtonView("Save")
        dialog.footerButtons = [cancel, submit]
        let host = ModalHost.present(dialog, in: window)
        var finished = false, saving = false
        let finish: @MainActor () -> Void = { [weak host] in
            guard !finished else { return }
            finished = true
            host?.close()
        }
        host.onDismiss = finish
        dialog.onClose = finish
        cancel.action = finish
        let refresh: @MainActor () -> Void = { [weak body, weak submit] in
            guard let body else { return }
            submit?.isEnabled = !saving && canSave(body.field.text, label: label, blocked: blocked)
            submit?.title = saving ? "Saving…" : "Save"
            body.field.isEnabled = !saving && blocked == nil
        }
        let commit: @MainActor () -> Void = { [weak body] in
            guard let body, !saving, canSave(body.field.text, label: label, blocked: blocked) else { return }
            saving = true
            refresh()
            save(body.field.text.trimmingCharacters(in: .whitespacesAndNewlines)) { saved in
                saving = false
                if saved { finish() } else { refresh() }
            }
        }
        body.field.onChange = { [weak body] text in
            if text.count > maxLength { body?.field.text = String(text.prefix(maxLength)) }
            refresh()
        }
        body.field.onSubmit = commit
        submit.action = commit
        refresh()
        if blocked == nil { DispatchQueue.main.async { [weak body] in _ = body?.field.becomeFirstResponder() } }
        return host
    }
}

/// The dialog's `grid gap-1.5`: the `Name` label, the field, and the reason it is locked.
final class EnvironmentRenameBody: DSView {
    let name = TextBlockView()
    let field: InputView
    let note = TextBlockView()

    init(label: String, blocked: String?) {
        field = InputView(placeholder: "Machine name", text: label)
        super.init(frame: .zero)
        name.text = "Name"
        name.font = DSFont.ui(14, weight: .medium)
        name.lineHeight = 20
        note.text = blocked ?? ""
        note.font = DSFont.ui(14)
        note.lineHeight = 20
        note.color = Themed.color(\.mutedForeground)
        note.isHidden = blocked == nil
        for v in [name, field, note] as [NSView] { addSubview(v) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func height(forWidth width: CGFloat) -> CGFloat {
        20 + 6 + field.intrinsicContentSize.height + (note.isHidden ? 0 : 6 + note.height(forWidth: width))
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width)) }

    override func layout() {
        super.layout()
        let w = bounds.width
        name.frame = NSRect(x: 0, y: 0, width: w, height: 20)
        let fh = field.intrinsicContentSize.height
        field.frame = NSRect(x: 0, y: 26, width: w, height: fh)
        note.frame = NSRect(x: 0, y: 26 + fh + 6, width: w, height: note.height(forWidth: w))
    }
}
