import AppKit
import DesignSystem

/// The actions over selected lines of a file (FileSelectionToolbar.tsx:246-287 at 6316, #52099): `rounded-lg border
/// bg-popover p-1 gap-0.5 shadow-lg` holding ghost `sm` buttons, Quote and, where the file takes comments, Comment.
@MainActor
public final class FileSelectionToolbar: BoxView {
    public let quote = ButtonView("Quote", icon: .quote, variant: .ghost, size: .sm)
    public let comment: ButtonView?

    public init(comments: Bool) {
        comment = comments ? ButtonView("Comment", icon: .messageCircle, variant: .ghost, size: .sm) : nil
        super.init(frame: .zero)
        quote.setAccessibilityLabel("Quote selection in composer")
        comment?.setAccessibilityLabel("Comment on selection")
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Selection actions")
        boxStyle = AssistantSelectionToolbar.card
        buttons.forEach(addSubview)
        frame.size = intrinsicContentSize
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var buttons: [ButtonView] { [quote] + [comment].compactMap { $0 } }

    public override var intrinsicContentSize: NSSize {
        let widths = buttons.map(\.intrinsicContentSize.width)
        return NSSize(width: widths.reduce(0, +) + CGFloat(widths.count - 1) * 2 + 8,
                      height: (buttons.map(\.intrinsicContentSize.height).max() ?? 32) + 8)
    }

    public override func layout() {
        super.layout()
        var x: CGFloat = 4
        for b in buttons {
            let size = b.intrinsicContentSize
            b.frame = NSRect(x: x, y: 4, width: size.width, height: size.height)
            x += size.width + 2
        }
    }
}
