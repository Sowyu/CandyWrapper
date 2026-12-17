import AppKit
import DesignSystem

/// The amber notice above a document preview (`px-3 py-1.5 text-[11px] text-warning-foreground bg-warning/10`),
/// wrapping onto more lines in a narrow panel as T3's does.
final class FileNoticeView: DSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    var text: String {
        didSet {
            guard text != oldValue else { return }
            // Styled now, so height(forWidth:) measures the new text before updateLayer runs.
            label.attributedStringValue = styled(Themed.color(\.warningForeground))
            needsDisplay = true
        }
    }

    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.attributedStringValue = styled(.labelColor)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func styled(_ color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 15
        style.maximumLineHeight = 15
        return NSAttributedString(string: text, attributes: [.font: DSFont.ui(11), .foregroundColor: color, .paragraphStyle: style])
    }

    /// 15pt lines plus 6pt above and below.
    func height(forWidth width: CGFloat) -> CGFloat {
        let bounds = NSRect(x: 0, y: 0, width: max(1, width - 24), height: .greatestFiniteMagnitude)
        return ceil(label.cell?.cellSize(forBounds: bounds).height ?? 15) + 12
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 12, y: 6, width: max(0, bounds.width - 24), height: max(0, bounds.height - 12))
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = Themed.color(\.warningSurface).cgColor(in: self)
        label.attributedStringValue = styled(Themed.color(\.warningForeground))
    }
}
