import AppKit
import DesignSystem
import Quartz

/// A binary host file uses native Quick Look. The signed URL stays on the host's asset route;
/// the local preview copy and Quick Look view exist only while this pane is visible.
///
/// Word, Excel, PowerPoint and OpenDocument files keep T3's chrome around Quick Look (OfficeViewer.tsx at 6347): a
/// spinner while the file downloads, `This file is too large to preview.` with the size and Load anyway past
/// `OFFICE_PREVIEW_MAX_BYTES`, and `No preview for this file` when the download fails.
final class NativeFilePreviewView: DSView {
    /// `officePreviewKind`'s Office kinds (packages/shared/src/filePreview.ts at 6347).
    nonisolated static let officeExtensions = ["docx", "xlsx", "pptx", "odt", "ods", "odp"]
    /// macOS 27 has no Quick Look generator for ODS or ODP (`qlmanage -m plugins`): it would draw only a page icon.
    // ponytail: a fixed list; ask Quick Look for a generator if users install third-party ones.
    nonisolated static func quickLookDraws(_ name: String) -> Bool { !["ods", "odp"].contains((name as NSString).pathExtension.lowercased()) }
    nonisolated static func isOffice(_ name: String) -> Bool { officeExtensions.contains((name as NSString).pathExtension.lowercased()) }

    private let source: URL
    private let name: String
    private let office: Bool
    private let notice = LabelView("Loading file preview…", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let spinner = SpinnerView(size: .lg, tone: .muted)
    private let title = LabelView("", font: DSFont.ui(14, weight: .medium))
    private let detail = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private let loadAnyway = ButtonView("Load anyway", variant: .outline, size: .xs)
    private var preview: QLPreviewView?
    private var load: Task<Void, Never>?
    private var directory: URL?
    /// Load anyway lifts the size limit for this view.
    private var allowLarge = false

    init(source: URL, name: String) {
        self.source = source; self.name = name
        office = Self.isOffice(name)
        super.init(frame: .zero)
        for label in [notice, title, detail] { label.alignment = .center; addSubview(label) }
        detail.lineHeight = 19.5
        explanation.font = DSFont.ui(12)
        explanation.alignment = .center
        explanation.isSelectable = false
        explanation.textColor = Themed.color(\.mutedForeground)
        addSubview(explanation)
        addSubview(spinner)
        addSubview(loadAnyway)
        loadAnyway.action = { [weak self] in
            self?.allowLarge = true
            self?.close()
            self?.refresh()
        }
        showState(.loading)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }
    override func viewDidHide() { super.viewDidHide(); close() }

    enum State: Equatable { case loading, tooLarge(Int64), failed, shown }
    private(set) var state = State.loading

    private func showState(_ state: State) {
        self.state = state
        spinner.isHidden = !(office && state == .loading)
        notice.isHidden = office || (state != .loading && state != .failed)
        title.isHidden = !office || state != .failed
        loadAnyway.isHidden = true
        detail.isHidden = true
        explanation.isHidden = true
        switch state {
        case .loading:
            notice.text = "Loading file preview…"
        case .tooLarge(let size):
            // FileSurfaceFailure: the message in the destructive color, the size, then Load anyway.
            notice.isHidden = false
            notice.text = "This file is too large to preview."
            notice.color = Themed.color(\.destructive)
            detail.isHidden = size <= 0
            detail.text = ComposerFileRow.formatSize(Int(size))
            loadAnyway.isHidden = false
        case .failed:
            if office {
                title.text = "No preview for this file"
                explanation.stringValue = (Self.quickLookDraws(name) ? "Could not read this file." : "macOS can't preview OpenDocument spreadsheets or presentations.")
                    + " Save it or open it in another app."
                explanation.isHidden = false
            } else {
                notice.text = "No preview available. Save the file to open it in another app."
            }
        case .shown: break
        }
        if case .tooLarge = state {} else { notice.color = Themed.color(\.mutedForeground) }
        needsLayout = true
    }

    private func refresh() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { close(); return }
        guard load == nil, preview == nil else { return }
        guard Self.quickLookDraws(name) else { showState(.failed); return }
        if case .tooLarge = state, !allowLarge { return }
        showState(.loading)
        let source = source, limit = allowLarge ? nil : Self.limit
        // The app's own temporary folder, with the file's name and extension, so Quick Look picks its viewer.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cw-file-preview-" + UUID().uuidString, isDirectory: true)
        self.directory = directory
        let file = directory.appendingPathComponent((name as NSString).lastPathComponent.isEmpty ? "File" : (name as NSString).lastPathComponent)
        load = Task { [weak self] in
            do {
                // Not in a detached task: hiding the pane cancels this one, and with it the download.
                let tooLarge = try await Self.download(source, to: file, limit: limit)
                guard !Task.isCancelled, let self else { try? FileManager.default.removeItem(at: directory); return }
                if let tooLarge {
                    close()
                    showState(.tooLarge(tooLarge))
                    return
                }
                guard let preview = QLPreviewView(frame: bounds, style: .normal) else { throw CocoaError(.fileReadUnknown) }
                preview.autostarts = false
                preview.previewItem = file as NSURL
                self.preview = preview
                addSubview(preview)
                showState(.shown)
                load = nil
                needsLayout = true
            } catch {
                // `close` may have run before the download made the folder.
                guard !Task.isCancelled, let self else { try? FileManager.default.removeItem(at: directory); return }
                close()
                showState(.failed)
            }
        }
    }

    /// `OFFICE_PREVIEW_MAX_BYTES` (officePreviewProtocol.ts at 6347). Large binaries still have Save without an
    /// automatic full download.
    nonisolated static let limit: Int64 = 50 * 1024 * 1024

    /// Writes `source` to `file`, stopping past `limit`. Returns the size that passed the limit, else nil.
    @concurrent nonisolated static func download(_ source: URL, to file: URL, limit: Int64?) async throws -> Int64? {
        let (bytes, response) = try await URLSession.shared.bytes(from: source)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw CocoaError(.fileReadUnknown) }
        if let limit, response.expectedContentLength > limit { bytes.task.cancel(); return response.expectedContentLength }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var buffer = Data(), written: Int64 = 0
        buffer.reserveCapacity(1 << 18)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count == 1 << 18 {
                try handle.write(contentsOf: buffer); written += Int64(buffer.count); buffer.removeAll(keepingCapacity: true)
                if let limit, written > limit { bytes.task.cancel(); return max(written, response.expectedContentLength) }
            }
        }
        try handle.write(contentsOf: buffer)
        written += Int64(buffer.count)
        if let limit, written > limit { return written }
        return nil
    }
    private func close() {
        load?.cancel(); load = nil
        preview?.previewItem = nil
        preview?.removeFromSuperview(); preview = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }
    isolated deinit {
        load?.cancel()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
    override func layout() {
        super.layout()
        preview?.frame = bounds
        let width = max(0, bounds.width - 48)
        let middle = bounds.height / 2
        spinner.frame = NSRect(x: (bounds.width - 20) / 2, y: middle - 10, width: 20, height: 20)
        if office, state == .failed {
            // `max-w-sm`: the reason wraps under the title.
            let text = min(width, 384)
            explanation.preferredMaxLayoutWidth = text
            let height = explanation.sizeThatFits(NSSize(width: text, height: 200)).height
            title.frame = NSRect(x: 24, y: middle - 22, width: width, height: 20)
            explanation.frame = NSRect(x: (bounds.width - text) / 2, y: middle + 4, width: text, height: height)
            return
        }
        notice.frame = NSRect(x: 24, y: max(24, middle - 36), width: width, height: 36)
        detail.frame = NSRect(x: 24, y: notice.frame.maxY - 8, width: width, height: 20)
        let button = loadAnyway.intrinsicContentSize
        loadAnyway.frame = NSRect(x: (bounds.width - button.width) / 2, y: detail.frame.maxY + 12, width: button.width, height: 24)
    }
    override func updateLayer() {
        super.updateLayer()
        explanation.textColor = Themed.color(\.mutedForeground)
    }
}
