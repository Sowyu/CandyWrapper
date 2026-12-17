import AppKit
import DesignSystem

/// `FilePasswordPrompt` (6360 apps/web/src/components/files/FilePasswordPrompt.tsx): "This file requires a password."
/// or "Incorrect password. Try again.", then a password field and Unlock in a row at most 320pt wide, centered. The
/// field clears on submit and the password goes straight to `onSubmit`; the view keeps no copy.
final class FilePasswordPromptView: DSView {
    private let status: LabelView
    private let field = SecureInputView()
    private let unlock = ButtonView("Unlock", variant: .default, size: .default)
    var onSubmit: ((String) -> Void)?

    init(incorrect: Bool) {
        status = LabelView(incorrect ? "Incorrect password. Try again." : "This file requires a password.", font: DSFont.ui(14))
        super.init(frame: .zero)
        status.lineHeight = 20
        status.alignment = .center
        field.setAccessibilityLabel("File password")
        field.onSubmit = { [weak self] in self?.submit() }
        unlock.action = { [weak self] in self?.submit() }
        [status, field, unlock].forEach(addSubview)
        if incorrect { NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [.announcement: status.text]) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func submit() {
        let password = field.text
        field.text = ""
        guard !password.isEmpty else { return }
        onSubmit?(password)
    }

    override func layout() {
        super.layout()
        // `flex flex-1 flex-col items-center justify-center gap-3 p-4`, the row `w-full max-w-xs gap-2`.
        let rowWidth = min(320, max(0, bounds.width - 32))
        let button = unlock.intrinsicContentSize
        let height: CGFloat = 20 + 12 + 32
        let top = ((bounds.height - height) / 2).rounded()
        status.frame = NSRect(x: 16, y: top, width: max(0, bounds.width - 32), height: 20)
        let x = ((bounds.width - rowWidth) / 2).rounded()
        field.frame = NSRect(x: x, y: top + 32, width: max(0, rowWidth - button.width - 8), height: 32)
        unlock.frame = NSRect(x: x + rowWidth - button.width, y: top + 32, width: button.width, height: 32)
    }
}
