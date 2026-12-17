import AppKit
import DesignSystem

/// An OpenDocument spreadsheet (OfficeViewer.tsx at 6360, lines 290-420): Previous sheet, the sheet picker and
/// Next sheet, the "Sheet 1 of 2 · 3 rows · 2 columns · size" line, the cell-values notice, then the sheet.
/// The download and the parse run off the main thread.
final class OdsFileView: DSView {
    private let picker = SelectView(options: [], selected: nil, size: .xs)
    private let previous = ButtonView(nil, icon: .chevronLeft, variant: .ghost, size: .iconXs)
    private let next = ButtonView(nil, icon: .chevronRight, variant: .ghost, size: .iconXs)
    private let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let notice = FileNoticeView("")
    private let lines = [CALayer(), CALayer()]
    private let message = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var body: NSView?
    private(set) var workbook: Ods?
    private var sizeBytes = 0
    private(set) var sheet = 0
    private var task: Task<Void, Never>?

    init(url: URL) {
        super.init(frame: .zero)
        for l in lines { l.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(l) }
        [status, message].forEach { $0.lineHeight = 16 }
        previous.setTooltip("Previous sheet")
        next.setTooltip("Next sheet")
        previous.setAccessibilityLabel("Previous sheet")
        next.setAccessibilityLabel("Next sheet")
        picker.setAccessibilityLabel("Sheet")
        previous.action = { [weak self] in self.map { $0.select($0.sheet - 1) } }
        next.action = { [weak self] in self.map { $0.select($0.sheet + 1) } }
        picker.onChange = { [weak self] index in self?.select(index) }
        [picker, previous, next, status, notice, message].forEach { $0.isHidden = true; addSubview($0) }
        lines.forEach { $0.isHidden = true }
        load(url, allowLarge: false)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    private func load(_ url: URL, allowLarge: Bool) {
        show(Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20)))
        task?.cancel()
        task = Task { [weak self] in
            enum Outcome { case opened(Ods, Int), fetch(ArchiveFileView.FetchFailure), failed(Ods.Failure) }
            let result = await Task.detached(priority: .userInitiated) { () -> Outcome in
                switch await ArchiveFileView.fetch(url, limit: allowLarge ? Int.max : Archive.maxBytes) {
                case .failure(let failure): return .fetch(failure)
                case .success(let data):
                    do throws(Ods.Failure) { return .opened(try Ods.open(data, allowLarge: allowLarge), data.count) }
                    catch { return .failed(error) }
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .fetch(let failure):
                self.show(ArchiveFileView.fetchFailure(failure, tooLarge: Archive.Failure.tooLarge.message) { [weak self] in
                    self?.load(url, allowLarge: true)
                })
            case .failed(let failure):
                self.show(FileFailureView(message: failure.message, attemptedPath: nil, cwd: nil))
            case .opened(let workbook, let size):
                self.show(workbook: workbook, sizeBytes: size)
            }
        }
    }

    func show(workbook: Ods, sizeBytes: Int) {
        self.workbook = workbook
        self.sizeBytes = sizeBytes
        picker.options = workbook.sheets.indices.map { Self.sheetName(workbook, $0) }
        [picker, previous, next, status, notice].forEach { $0.isHidden = false }
        lines.forEach { $0.isHidden = false }
        select(0)
    }

    static func sheetName(_ workbook: Ods, _ index: Int) -> String { workbook.sheets[index].name ?? "Sheet \(index + 1)" }

    static func statusText(_ workbook: Ods, sheet index: Int, sizeBytes: Int) -> String {
        let sheet = workbook.sheets[index]
        let rows = sheet.rows.count, columns = sheet.columns
        return "Sheet \(index + 1) of \(workbook.sheets.count) · \(rows.formatted()) \(rows == 1 ? "row" : "rows") · "
            + "\(columns.formatted()) \(columns == 1 ? "column" : "columns") · \(ComposerFileRow.formatSize(sizeBytes))"
    }

    func select(_ index: Int) {
        guard let workbook, workbook.sheets.indices.contains(index) else { return }
        sheet = index
        picker.selectedIndex = index
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < workbook.sheets.count
        let current = workbook.sheets[index]
        status.text = Self.statusText(workbook, sheet: index, sizeBytes: sizeBytes)
        notice.text = current.truncated
            ? "Cell values only. Charts, images, and formatting are not shown. Limited to 500 rows and 50 columns."
            : "Cell values only. Charts, images, and formatting are not shown."
        if current.rows.isEmpty {
            show(nil)
            message.text = current.truncated ? "This sheet has values beyond the previewed columns." : "This sheet is empty."
            message.isHidden = false
        } else {
            message.isHidden = true
            // ponytail: row numbers draw as a plain first column, not T3's sticky gutter; make it sticky if wide sheets need it.
            let table = DelimitedTableView(rows: Ods.grid(current))
            // Select All then Copy takes every row as tab-separated text, also the rows off screen (#46182).
            table.source = Ods.copyText(current)
            show(table)
        }
    }

    private func show(_ view: NSView?) {
        body?.removeFromSuperview()
        body = view
        if let view { addSubview(view) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        var top: CGFloat = 0
        if workbook != nil, !picker.isHidden {
            // `flex h-10 items-center gap-2 border-b px-3`: Previous, the picker (`flex-1`), Next.
            previous.frame = NSRect(x: 12, y: 8, width: 24, height: 24)
            next.frame = NSRect(x: max(44, w - 36), y: 8, width: 24, height: 24)
            picker.frame = NSRect(x: 44, y: 8, width: max(0, w - 88), height: 24)
            lines[0].frame = CGRect(x: 0, y: 39, width: w, height: 1)
            // `min-h-10 py-2 px-3 border-b`.
            status.frame = NSRect(x: 12, y: 48, width: max(0, w - 24), height: 16)
            lines[1].frame = CGRect(x: 0, y: 72, width: w, height: 1)
            let noticeHeight = notice.height(forWidth: w)
            notice.frame = NSRect(x: 0, y: 73, width: w, height: noticeHeight)
            top = 73 + noticeHeight
        }
        message.frame = NSRect(x: 24, y: top + 24, width: max(0, w - 48), height: 16)
        body?.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
    }

    override func updateLayer() {
        super.updateLayer()
        for l in lines { l.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self) }
    }
}
