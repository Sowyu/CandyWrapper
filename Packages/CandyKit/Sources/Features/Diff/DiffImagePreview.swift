import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// A changed image in the Diff panel (DiffPanel.tsx `imagePreviewPath`/`renderImagePreview`, #44556, #46433). Git
/// sends no patch for an image, so an expanded row shows the working tree's copy, centered with 12px around it.
@MainActor
final class DiffImagePreviewView: DSView, DiffAnnotationContent {
    /// `imagePreviewPath`: only uncommitted and branch changes end at the working tree, the one version there is to
    /// show, and only for a file with no hunks that still exists.
    static func showsPreview(_ file: UnifiedDiff.File, workingTree: Bool) -> Bool {
        workingTree && file.hunks.isEmpty && file.change != .deleted && WorkLog.isWorkspaceImagePath(file.path)
    }

    private let image = AsyncImageView()
    private let source: MarkdownImageSource
    /// The natural size arrived, so the row's height changed.
    var onMeasure: (() -> Void)?

    /// `generation` follows each diff fetch, so Refresh also reads the image again.
    init(absolutePath: String, alt: String, generation: Int) {
        source = .workspaceFile(absolutePath)
        super.init(frame: .zero)
        image.cover = false
        image.skeleton = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        image.setAccessibilityLabel(alt)
        image.set(key: "\(source.key)|\(generation)", fallbackText: "Unable to load workspace image.",
                  loader: MarkdownImages.loader(source), loadingText: "")
        addSubview(image)
        NotificationCenter.default.addObserver(self, selector: #selector(measured(_:)), name: MarkdownImages.didMeasure, object: nil)
    }

    @objc private func measured(_ note: Notification) {
        if note.userInfo?["key"] as? String == source.key { onMeasure?() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func box(_ width: CGFloat) -> CGSize {
        // ponytail: a 160pt square until the server reports the pixel size; measure locally if old servers send none
        let natural = MarkdownImages.sizes[source.key] ?? CGSize(width: 160, height: 160)
        return MarkdownImages.displaySize(natural: natural, maxWidth: max(1, width - 24), border: 0)
    }

    func height(forWidth width: CGFloat) -> CGFloat { box(width).height + 24 }

    override func layout() {
        super.layout()
        let size = box(bounds.width)
        image.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: 12, width: size.width, height: size.height)
    }
}
