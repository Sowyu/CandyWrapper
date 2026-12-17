import AppKit
import DesignSystem

/// A SQLite database (BinaryViewer.tsx at 6347): the table picker with Previous and Next rows, the row, column and
/// size line, the read-only notice, then 50 rows of the table. The download, the open and every page run off the
/// main thread.
final class SQLiteFileView: DSView {
    private let picker = SelectView(options: [], selected: nil, size: .xs)
    private let previous = ButtonView(nil, icon: .chevronLeft, variant: .ghost, size: .iconXs)
    private let next = ButtonView(nil, icon: .chevronRight, variant: .ghost, size: .iconXs)
    private let range = LabelView("", font: DSFont.ui(12))
    private let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let notice = FileNoticeView("Read-only. Up to 50 columns and 1,024 characters per cell. Blob contents are omitted.")
    private let lines = [CALayer(), CALayer()]
    private let message = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var body: NSView?
    private var database: SQLitePreview?
    private var sizeBytes = 0
    private var table = 0
    private var pageIndex = 0
    private var busy = false
    private var tasks: [Task<Void, Never>] = []

    init(url: URL) {
        super.init(frame: .zero)
        for l in lines { l.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(l) }
        [range, status, message].forEach { $0.lineHeight = 16 }
        previous.setTooltip("Previous rows")
        next.setTooltip("Next rows")
        previous.setAccessibilityLabel("Previous rows")
        next.setAccessibilityLabel("Next rows")
        picker.setAccessibilityLabel("Table")
        previous.action = { [weak self] in self.map { $0.select(table: $0.table, page: $0.pageIndex - 1) } }
        next.action = { [weak self] in self.map { $0.select(table: $0.table, page: $0.pageIndex + 1) } }
        picker.onChange = { [weak self] index in self?.select(table: index, page: 0) }
        [picker, previous, next, range, status, notice, message].forEach { $0.isHidden = true; addSubview($0) }
        lines.forEach { $0.isHidden = true }
        load(url, allowLarge: false)
    }

    private func load(_ url: URL, allowLarge: Bool) {
        show(Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20)))
        tasks.append(Task { [weak self] in
            enum Outcome { case opened(SQLitePreview, Int), fetch(ArchiveFileView.FetchFailure), database(SQLitePreview.Failure) }
            let result = await Task.detached(priority: .userInitiated) { () -> Outcome in
                switch await ArchiveFileView.fetch(url, limit: allowLarge ? Int.max : SQLitePreview.maxBytes) {
                case .failure(let failure): return .fetch(failure)
                case .success(let data):
                    do throws(SQLitePreview.Failure) { return .opened(try SQLitePreview(data, allowLarge: allowLarge), data.count) }
                    catch { return .database(error) }
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .fetch(let failure):
                self.show(ArchiveFileView.fetchFailure(failure, tooLarge: SQLitePreview.Failure.tooLarge.message) { [weak self] in
                    self?.load(url, allowLarge: true)
                })
            case .opened(let database, let size):
                self.database = database
                self.sizeBytes = size
                if database.tables.isEmpty {
                    self.show(nil)
                    self.message.text = "This database has no readable tables."
                    self.message.isHidden = false
                    return
                }
                self.picker.options = database.tables.map { "\($0.name) (\(Self.rows($0.count)))" }
                [self.picker, self.previous, self.next, self.range, self.status, self.notice].forEach { $0.isHidden = false }
                self.lines.forEach { $0.isHidden = false }
                self.select(table: 0, page: 0)
            case .database(let failure):
                self.show(FileFailureView(message: failure.message, attemptedPath: nil, cwd: nil))
            }
        })
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { tasks.forEach { $0.cancel() } }

    static func rows(_ n: Int) -> String { "\(n.formatted()) \(n == 1 ? "row" : "rows")" }

    /// "1–50 of 120", or "0 rows".
    static func rangeText(count: Int, page: Int) -> String {
        count == 0 ? "0 rows"
            : "\((page * SQLitePreview.pageSize + 1).formatted())–\(min(count, (page + 1) * SQLitePreview.pageSize).formatted()) of \(count.formatted())"
    }

    private func select(table index: Int, page: Int) {
        guard let database, !busy, database.tables.indices.contains(index), page >= 0 else { return }
        let table = database.tables[index]
        self.table = index
        pageIndex = page
        picker.selectedIndex = index
        busy = true
        range.text = Self.rangeText(count: table.count, page: page)
        updateButtons()
        status.text = "\(Self.rows(table.count)) · … columns · \(ComposerFileRow.formatSize(sizeBytes))"
        message.isHidden = true
        show(Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20)))
        tasks.append(Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<SQLitePreview.Page, SQLitePreview.Failure> in
                do throws(SQLitePreview.Failure) { return .success(try database.page(table.name, page)) } catch { return .failure(error) }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.busy = false
            self.updateButtons()
            switch result {
            case .success(let rows):
                let columns = rows.columns.count
                self.status.text = "\(Self.rows(table.count)) · \(columns.formatted()) \(columns == 1 ? "column" : "columns") · \(ComposerFileRow.formatSize(self.sizeBytes))"
                if rows.rows.isEmpty {
                    self.show(nil)
                    self.message.text = "This table is empty."
                    self.message.isHidden = false
                } else {
                    let table = DelimitedTableView(rows: [rows.columns] + rows.rows)
                    table.minColumnWidth = 128
                    self.show(table)
                }
            case .failure(let failure):
                self.show(FileFailureView(message: failure.message, attemptedPath: nil, cwd: nil))
            }
        })
    }

    private func updateButtons() {
        let count = database.map { $0.tables[table].count } ?? 0
        previous.isEnabled = !busy && pageIndex > 0
        next.isEnabled = !busy && (pageIndex + 1) * SQLitePreview.pageSize < count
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
        if database != nil, !picker.isHidden {
            // `flex flex-wrap min-h-10 px-3 py-1 gap-2`: the picker (`min-w-32 flex-1`), Previous, the range and
            // Next, wrapping onto 28pt rows when the panel is narrow; the picker grows to fill its row.
            let items: [(NSView, CGFloat)] = [(picker, 128), (previous, 24), (range, ceil(range.textWidth)), (next, 24)]
            var rows: [[(NSView, CGFloat)]] = [[]]
            var used: CGFloat = 0
            for item in items {
                let need = (rows[rows.count - 1].isEmpty ? 0 : 8) + item.1
                if !rows[rows.count - 1].isEmpty, used + need > w - 24 { rows.append([item]); used = item.1 } else { rows[rows.count - 1].append(item); used += need }
            }
            let toolbar = max(40, 8 + CGFloat(rows.count) * 28 + CGFloat(rows.count - 1) * 8)
            var y = (toolbar - (CGFloat(rows.count) * 28 + CGFloat(rows.count - 1) * 8)) / 2
            for row in rows {
                let fixed = row.reduce(0) { $0 + $1.1 } + CGFloat(row.count - 1) * 8
                var x: CGFloat = 12
                for (view, width) in row {
                    let grown = view === picker ? width + max(0, w - 24 - fixed) : width
                    let height: CGFloat = view === range ? 16 : 24
                    view.frame = NSRect(x: x, y: y + (28 - height) / 2, width: grown, height: height)
                    x += grown + 8
                }
                y += 36
            }
            lines[0].frame = CGRect(x: 0, y: toolbar - 1, width: w, height: 1)
            status.frame = NSRect(x: 12, y: toolbar + 8, width: max(0, w - 24), height: 16)
            lines[1].frame = CGRect(x: 0, y: toolbar + 32, width: w, height: 1)
            let noticeHeight = notice.height(forWidth: w)
            notice.frame = NSRect(x: 0, y: toolbar + 33, width: w, height: noticeHeight)
            top = toolbar + 33 + noticeHeight
        }
        message.frame = NSRect(x: 24, y: top + 24, width: max(0, w - 48), height: 16)
        body?.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
    }

    override func updateLayer() {
        super.updateLayer()
        for l in lines { l.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self) }
    }
}
