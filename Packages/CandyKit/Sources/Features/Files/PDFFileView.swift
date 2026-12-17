import AppKit
import DesignSystem
import PDFKit

/// `pdfFindIncludes` (pdfLayout.ts at 6347): whether a page's text holds the query, case-insensitively, with any
/// whitespace run read as one space, a line-end hyphen between letters dropped, a line end between ideographs or
/// kana dropped, and typeset hyphens, quotes and fractions folded to their typed forms.
public enum PDFFind {
    /// `MAX_FIND_TEXT`: past this many characters of text, T3 stops and says so.
    static let maxText = 4 * 1024 * 1024
    static let tooMuchText = "This PDF has too much text to search. Save it to search in another app."

    private static let cjk = #"[\p{Ideographic}\x{3005}\x{303B}\x{3040}-\x{30FF}\x{31F0}-\x{31FF}\x{FF66}-\x{FF9F}]"#
    nonisolated(unsafe) private static let letterHyphen = try! Regex(#"(\p{L})-\n(?=\p{L})"#)
    nonisolated(unsafe) private static let cjkWrap = try! Regex("(\(cjk))\\n(?=\(cjk))")
    nonisolated(unsafe) private static let hyphenLine = try! Regex(#"(\S-)\n"#)
    nonisolated(unsafe) private static let spaces = try! Regex(#"\s+"#)

    static func fold(_ text: String) -> String {
        var s = text.lowercased().precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "i\u{0307}", with: "i").precomposedStringWithCanonicalMapping
        for (from, to) in [("ς", "σ"), ("\u{2010}", "-"), ("¼", "1/4"), ("½", "1/2"), ("¾", "3/4")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        for quote in ["\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}"] { s = s.replacingOccurrences(of: quote, with: "'") }
        for quote in ["\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}"] { s = s.replacingOccurrences(of: quote, with: "\"") }
        return s
    }

    public static func includes(_ text: String, _ query: String) -> Bool {
        let needle = fold(query).replacing(spaces, with: " ")
        guard !needle.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        // pdfLayout.ts: an ASCII page with no hyphen wrap skips the fold and regex passes.
        if !needle.contains(" "), text.utf8.allSatisfy({ $0 < 0x80 }), !text.contains("-\n") {
            return text.lowercased().contains(needle)
        }
        var page = fold(text)
        page = page.replacing(letterHyphen) { "\($0.output[1].substring ?? "")" }
        page = page.replacing(cjkWrap) { "\($0.output[1].substring ?? "")" }
        page = page.replacing(hyphenLine) { "\($0.output[1].substring ?? "")" }
        return page.replacing(spaces, with: " ").contains(needle)
    }

    /// Every page's text, or nil past `maxText` or once its task is cancelled.
    @concurrent nonisolated static func readTexts(_ data: Data) async -> [String]? {
        guard let document = PDFDocument(data: data) else { return [] }
        var texts: [String] = [], size = 0
        for index in 0..<document.pageCount {
            if Task.isCancelled { return nil }
            let text = document.page(at: index)?.string ?? ""
            size += text.utf16.count
            if size > maxText { return nil }
            texts.append(text)
        }
        return texts
    }

    /// The pages (0-based) whose text holds `query`, or nil when the text passes `maxText`.
    static func pages(_ texts: [String], query: String) -> [Int] {
        texts.indices.filter { includes(texts[$0], query) }
    }
}

/// A PDF (PdfViewer.tsx at 6347) with T3's Find in PDF: Mod+F opens the field over the page's top right, the count
/// is matching pages (`2/5`), Enter and the down arrow go to the next matching page, Shift+Enter and the up arrow to
/// the previous one, and Esc closes it. The page text is read once, off the main thread, from a second copy of the
/// bytes, and only while the find field is open.
public final class PDFFileView: DSView {
    let pdf = PDFView()
    let findWidget = DiffFindWidget()
    private var data: Data?
    private var texts: [String]?
    private var textTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private(set) var matches: [Int] = []
    private(set) var match = 0
    private var failure: String?
    public var isFindShown: Bool { !findWidget.isHidden }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pdf.autoScales = true
        pdf.displayMode = .singlePageContinuous
        pdf.backgroundColor = .white
        addSubview(pdf)
        findWidget.isHidden = true
        findWidget.offersToggles = false
        findWidget.field.placeholder = "Find in PDF"
        findWidget.field.setAccessibilityLabel("Find in PDF")
        findWidget.previous.action = { [weak self] in self?.step(-1) }
        findWidget.next.action = { [weak self] in self?.step(1) }
        findWidget.close.action = { [weak self] in self?.closeFind() }
        findWidget.field.onChange = { [weak self] _ in self?.queryChanged() }
        findWidget.field.onCommand = { [weak self] selector in
            guard let self else { return false }
            if selector == #selector(NSResponder.cancelOperation(_:)) { self.closeFind(); return true }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                self.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1); return true
            }
            return false
        }
        addSubview(findWidget)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    isolated deinit { textTask?.cancel(); searchTask?.cancel() }

    /// Shows the document; false when the bytes are not a PDF.
    func show(_ data: Data) -> Bool {
        guard let document = PDFDocument(data: data) else { return false }
        self.data = data
        texts = nil
        pdf.document = document
        return true
    }

    /// Mod+F: opens the field, or selects its query when it is open.
    public func showFind() {
        guard pdf.document != nil else { return }
        findWidget.isHidden = false
        needsLayout = true
        window?.makeFirstResponder(findWidget.field)
        findWidget.field.selectAll()
        refreshCount()
    }

    public func closeFind() {
        guard !findWidget.isHidden else { return }
        findWidget.isHidden = true
        findWidget.field.text = ""
        searchTask?.cancel()
        textTask?.cancel(); textTask = nil
        matches = []; match = 0; failure = nil
        // The page text goes with the field; reopening reads it again.
        texts = nil
        pdf.highlightedSelections = nil
        window?.makeFirstResponder(pdf)
    }

    override public func viewDidHide() { super.viewDidHide(); closeFind() }

    private func queryChanged() {
        matches = []; match = 0; failure = nil
        searchTask?.cancel()
        refreshCount()
        let query = findWidget.field.text
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { pdf.highlightedSelections = nil; return }
        // T3 waits 250 ms after the last key before it searches.
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            guard let texts = await self.pageTexts() else { return }
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { PDFFind.pages(texts, query: query) }.value
            guard !Task.isCancelled, self.findWidget.field.text == query else { return }
            self.matches = found
            self.match = 0
            self.refreshCount()
            self.reveal()
        }
        refreshCount(searching: true)
    }

    /// The text of every page, read once per open field, or nil past T3's limit.
    private func pageTexts() async -> [String]? {
        if let texts { return texts }
        if textTask == nil, let data {
            textTask = Task { [weak self] in
                let result = await PDFFind.readTexts(data)
                guard let self, !Task.isCancelled else { return }
                if let result { self.texts = result } else { self.failure = PDFFind.tooMuchText }
            }
        }
        await textTask?.value
        if texts == nil, failure != nil { refreshCount() }
        return texts
    }

    func step(_ direction: Int) {
        guard !matches.isEmpty else { return }
        match = (match + direction + matches.count) % matches.count
        refreshCount()
        reveal()
    }

    private func refreshCount(searching: Bool = false) {
        let query = findWidget.field.text
        findWidget.hasMatches = !matches.isEmpty
        findWidget.countText = failure ?? (query.isEmpty ? "" : searching ? "Searching…" : "\(matches.isEmpty ? 0 : match + 1)/\(matches.count)")
        needsLayout = true
    }

    /// Goes to the current matching page and marks the query's plain matches on it.
    // ponytail: marks only literal case- and accent-insensitive hits; a match across a wrapped hyphen finds the page unmarked. Port pdfFindMatchRuns if that matters.
    private func reveal() {
        guard match < matches.count, let document = pdf.document, let page = document.page(at: matches[match]) else { return }
        pdf.go(to: page)
        let text = (page.string ?? "") as NSString
        let query = findWidget.field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var selections: [PDFSelection] = []
        var range = NSRange(location: 0, length: text.length)
        while selections.count < 500 {
            let hit = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: range)
            guard hit.location != NSNotFound, hit.length > 0 else { break }
            if let selection = page.selection(for: hit) { selection.color = .systemYellow; selections.append(selection) }
            range = NSRange(location: hit.upperBound, length: text.length - hit.upperBound)
        }
        pdf.highlightedSelections = selections.isEmpty ? nil : selections
    }

    override public func layout() {
        super.layout()
        pdf.frame = bounds
        guard !findWidget.isHidden else { return }
        findWidget.availableWidth = max(0, bounds.width - 24)
        let size = findWidget.preferredSize
        // `absolute top-2 right-3` over the pages.
        findWidget.frame = NSRect(x: max(4, bounds.maxX - 12 - size.width + DiffFindWidget.overhang), y: isFlipped ? 8 - DiffFindWidget.overhang : bounds.maxY - 8 - size.height + DiffFindWidget.overhang,
                                  width: size.width, height: size.height)
    }
}
