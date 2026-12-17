import DesignSystem
import Foundation

/// threadDetailsCardLayout.ts:20-66 and chatCanvasLayout.ts:38-60.
public enum ThreadDetailsPlacement {
    /// The card is `--thread-details-panel-width` (17.5rem) wide, so it grows with the interface font size (6347, #46641).
    public static func inlineCard(width: CGFloat, height: CGFloat, topInset: CGFloat = 0, padding: CGFloat = 48,
                                  cardWidth: CGFloat = 280 * FontRuntime.interfaceScale) -> CGRect? {
        let x = width - cardWidth - 12, y = 12 + topInset
        guard x - 32 - padding >= 640, height - y - 12 >= 160 else { return nil }
        return CGRect(x: x, y: y, width: cardWidth, height: height - y - 12)
    }
    public static func lane(width: CGFloat, maximum: CGFloat, padding: CGFloat, cardLeft: CGFloat?) -> (x: CGFloat, width: CGFloat) {
        let right = cardLeft.map { $0 - 32 } ?? width - padding
        let w = max(0, min(maximum, width - padding * 2, right - padding))
        return (max(padding, min((width - w) / 2, right - w)), w)
    }
}
