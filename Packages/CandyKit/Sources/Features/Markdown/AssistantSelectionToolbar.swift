import AppKit
import DesignSystem

/// The actions over a selection in a reply (AssistantSelectionToolbar.tsx:252-319 at 6316, #50871, #50946): a card with
/// `rounded-lg border bg-popover p-1 gap-0.5 shadow-lg` holding ghost `sm` buttons, Cite and, where the thread offers
/// side chats, Ask in side chat. A selection over the citation limit reads "Shorten selection" and disables both.
@MainActor
public final class AssistantSelectionToolbar: BoxView {
    public let cite: ButtonView
    public let askInSideChat: ButtonView?
    /// "Read from here" (`volume-2`), only with read aloud on (6316 AssistantSelectionToolbar.tsx:247-254, 294-299).
    public let readFromHere: ButtonView?

    /// The Cite button alone, as T3 drew it before 6316; kept for the reference captures of that era.
    public static func button(tooLong: Bool) -> ButtonView {
        let button = ButtonView(tooLong ? "Shorten selection" : "Cite", icon: .quote, variant: .glass, size: .xs)
        button.iconSize = 14
        button.isEnabled = !tooLong
        button.setAccessibilityLabel(tooLong ? "Selection is too long to cite" : "Cite selection in composer")
        return button
    }

    public init(tooLong: Bool, sideChat: Bool, readFromHere readable: Bool = false) {
        readFromHere = readable ? ButtonView("Read from here", icon: .volume2, variant: .ghost, size: .sm) : nil
        cite = ButtonView(tooLong ? "Shorten selection" : "Cite", icon: .quote, variant: .ghost, size: .sm)
        cite.isEnabled = !tooLong
        cite.setAccessibilityLabel(tooLong ? "Selection is too long to cite" : "Cite selection in composer")
        askInSideChat = sideChat ? ButtonView("Ask in side chat", icon: .messagesSquare, variant: .ghost, size: .sm) : nil
        askInSideChat?.isEnabled = !tooLong
        super.init(frame: .zero)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Selection actions")
        boxStyle = Self.card
        buttons.forEach(addSubview)
        frame.size = intrinsicContentSize
    }

    /// The card every selection toolbar sits on, the file one too (FileSelectionToolbar.tsx:250-260 at 6316).
    static var card: BoxStyle {
        var box = PopupSurface.opaque.box(radius: 8)
        box.beforeShadows = []
        box.shadows = [BoxShadow(y: 10, blur: 15, spread: -3, color: PopupSurface.stockShadow(Themed.black(0.1))),
                       BoxShadow(y: 4, blur: 6, spread: -4, color: PopupSurface.stockShadow(Themed.black(0.1))),
                       PopupSurface.redesignFloating]
        return box
    }

    private var buttons: [ButtonView] { [cite] + [askInSideChat, readFromHere].compactMap { $0 } }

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
