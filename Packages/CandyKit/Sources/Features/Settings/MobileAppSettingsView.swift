import AppKit
import DesignSystem

/// About's Mobile app control (6316 MobileAppSettingsRow.tsx:10-72): a button per store, each opening a popover with the
/// store's QR code and an Open button. QR images exist only while their popover is open.
public final class MobileAppSettingsView: DSView {
    public struct Store: Sendable {
        public let label: String
        public let store: String
        public let url: String
        let icon: IconDefinition
    }

    public static let stores = [
        Store(label: "iPhone and iPad", store: "App Store", url: "https://apps.apple.com/us/app/t3-code-remote-claude-more/id6787819824", icon: .appleLogo),
        Store(label: "Android", store: "Google Play", url: "https://play.google.com/store/apps/details?id=com.t3tools.t3code", icon: .androidLogo),
    ]

    private let buttons: [ButtonView]

    public override init(frame: NSRect = .zero) {
        buttons = Self.stores.map { store in
            let button = ButtonView(store.label, variant: .outline, size: .sm)
            button.iconDefinition = store.icon
            return button
        }
        super.init(frame: frame)
        for (button, store) in zip(buttons, Self.stores) {
            addSubview(button)
            // `PopoverPopup align="end"`.
            button.action = { [weak button] in
                guard let button else { return }
                PopoverView(content: MobileAppStorePopup(store))
                    .show(from: button, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .end))
            }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Redesign keeps the small buttons' own height, as View policy and View licenses in the same card have; T3 draws 32.
    private var buttonHeight: CGFloat {
        ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? buttons[0].intrinsicContentSize.height : 32
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: buttons.map(\.intrinsicContentSize.width).reduce(0, +) + 8 * CGFloat(buttons.count - 1), height: buttonHeight)
    }

    public override func layout() {
        super.layout()
        var x: CGFloat = 0
        for button in buttons {
            button.frame = NSRect(x: x, y: 0, width: button.intrinsicContentSize.width, height: buttonHeight)
            x = button.frame.maxX + 8
        }
    }
}

/// The store popover: title, "Scan with your phone camera.", the QR code on a white `rounded-lg p-1.5` tile and
/// `Open <store>`, centered in a column with `gap-3`.
final class MobileAppStorePopup: DSView {
    private let title: LabelView
    private let detail = LabelView("Scan with your phone camera.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let tile = DSView()
    private let code: QRCodeView
    private let open: ButtonView

    init(_ store: MobileAppSettingsView.Store) {
        title = LabelView(store.store, font: DSFont.ui(14, weight: .semibold))
        code = QRCodeView(value: store.url, size: 128, level: .medium, marginSize: 1, title: "\(store.store) link")
        open = ButtonView("Open \(store.store)", variant: .outline, size: .sm)
        super.init(frame: .zero)
        tile.wantsLayer = true
        tile.layer?.backgroundColor = NSColor.white.cgColor
        tile.layer?.cornerRadius = 8
        tile.addSubview(code)
        [title, detail, tile, open].forEach(addSubview)
        open.action = { if let url = URL(string: store.url) { NSWorkspace.shared.open(url) } }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(140, ceil(detail.textWidth), open.intrinsicContentSize.width), height: 14 + 12 + 16 + 12 + 140 + 12 + 32)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        func center(_ v: NSView, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            v.frame = NSRect(x: ((w - width) / 2).rounded(), y: y, width: width, height: height)
        }
        center(title, 0, ceil(title.textWidth) + 1, 14)
        center(detail, 26, ceil(detail.textWidth) + 1, 16)
        center(tile, 54, 140, 140)
        code.frame = NSRect(x: 6, y: 6, width: 128, height: 128)
        center(open, 206, open.intrinsicContentSize.width, 32)
    }
}
