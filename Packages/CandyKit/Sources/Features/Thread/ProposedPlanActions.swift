import AppKit
import DesignSystem

/// The proposed plan's text helpers (apps/web/src/proposedPlan.ts, packages/shared/src/proposedPlanText.ts,
/// packages/shared/src/String.ts).
public enum ProposedPlanText {
    // At 6347 (shared/proposedPlanText.ts) T3 reads plan headings with remark. These line scans cover what a plan
    // holds: ATX and underlined headings outside fenced and indented code, the title decoded (#52664), underlined
    // titles and Summary headings (#45423, #45753), empty headings skipped (#43481) and CR line endings (#49249).

    struct Heading { var index: Int; var end: Int; var text: String }

    private static func lines(_ markdown: String) -> [String] {
        markdown.components(separatedBy: "\r\n").joined(separator: "\n").components(separatedBy: "\r").joined(separator: "\n")
            .components(separatedBy: "\n")
    }

    /// `headingText`: an ATX heading's text without its closing hashes, "" for a bare `#`, nil for any other line.
    static func headingText(_ line: String) -> String? {
        guard let m = line.wholeMatch(of: /^ {0,3}#{1,6}([ \t].*)?$/.dotMatchesNewlines()) else { return nil }
        return String(m.1 ?? "").replacing(/[ \t]#+[ \t]*$/, with: "").trimmingCharacters(in: .whitespaces)
    }

    /// A fence opener's character and length, or nil. Backtick fences may not hold a backtick in their info string.
    private static func fence(_ line: String) -> (Character, Int)? {
        guard let m = line.prefixMatch(of: /^ {0,3}(`{3,}|~{3,})/) else { return nil }
        let marker = m.1
        if marker.first == "`", line[m.range.upperBound...].contains("`") { return nil }
        return (marker.first!, marker.count)
    }

    /// `planHeadings`: the headings outside code, in order.
    static func headings(_ lines: [String]) -> [Heading] {
        var out: [Heading] = []
        var open: (Character, Int)?
        var paragraphStart: Int?
        for (i, line) in lines.enumerated() {
            if let o = open {
                // A closer: the same character, at least as long, nothing but spaces and tabs after it.
                if let f = line.wholeMatch(of: /^ {0,3}(`{3,}|~{3,})[ \t]*$/), f.1.first == o.0, f.1.count >= o.1 { open = nil }
                continue
            }
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank { paragraphStart = nil; continue }
            if paragraphStart == nil, line.hasPrefix("\t") || line.hasPrefix("    ") { continue }
            if let f = fence(line) { open = f; paragraphStart = nil; continue }
            if let text = headingText(line) {
                if !text.isEmpty { out.append(Heading(index: i, end: i, text: text)) }
                paragraphStart = nil
                continue
            }
            if let start = paragraphStart, line.wholeMatch(of: /^ {0,3}(?:=+|-+)[ \t]*$/) != nil {
                let text = lines[start..<i].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
                out.append(Heading(index: start, end: i, text: text))
                paragraphStart = nil
                continue
            }
            if paragraphStart == nil { paragraphStart = i }
        }
        return out
    }

    private static func withoutBOM(_ s: String) -> String { s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }

    /// `proposedPlanTitleMarkdown`: the title as authored, for rendering as Markdown.
    public static func titleMarkdown(_ markdown: String) -> String? {
        headings(lines(withoutBOM(markdown))).first?.text
    }

    /// `proposedPlanTitle`: the first heading outside code, with Markdown escapes and character references decoded
    /// outside code spans, or nil.
    public static func title(_ markdown: String) -> String? {
        guard let raw = titleMarkdown(markdown) else { return nil }
        let parts = raw.split(separator: /`+/, omittingEmptySubsequences: false)
        let ticks = raw.matches(of: /`+/).map { String($0.output) }
        var decoded = "", inCode = false, openTicks = ""
        for (i, part) in parts.enumerated() {
            decoded += inCode ? String(part)
                : DesktopUpdateReleaseNotes.decodeEntities(String(part).replacing(/\\([!-\/:-@\[-`{-~])/) { String($0.1) })
            guard i < ticks.count else { break }
            if !inCode { inCode = true; openTicks = ticks[i] } else if ticks[i] == openTicks { inCode = false }
            decoded += ticks[i]
        }
        let title = decoded.replacing(/\s*\n\s*/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    /// `displayedPlanMarkdown`: the plan without its title and a Summary heading after it, with HTML comments and
    /// text before the title kept. `separatorLine` is the line of the `[n]: <>` definition that keeps text before the
    /// title apart from the body.
    static func displayedPlan(_ markdown: String) -> (markdown: String, separatorLine: Int?) {
        let source = withoutBOM(markdown)
        let trimmed = source.replacing(/\s+$/, with: "")
        let lines = lines(trimmed)
        let found = headings(trimmed == source ? lines : self.lines(source))
        let title = found.first, nextHeading = found.count > 1 ? found[1] : nil
        var start = 0, commentStart = -1
        var preambleBlocks: [(start: Int, end: Int)] = []
        for line in lines {
            if commentStart < 0, line.contains(/^ {0,3}<!--/) { commentStart = start }
            if commentStart < 0, !line.trimmingCharacters(in: .whitespaces).isEmpty, headingText(line) != "" { break }
            if commentStart >= 0, let close = line.range(of: "-->") {
                if !preambleBlocks.isEmpty || !line[close.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty {
                    preambleBlocks.append((commentStart, start + 1))
                }
                commentStart = -1
            }
            start += 1
        }
        let firstPreamble = preambleBlocks.first
        if title == nil, let firstPreamble { return (lines[firstPreamble.start...].joined(separator: "\n"), nil) }
        let contentStart = start
        if let title { start = title.end + 1 }
        func blank(_ i: Int) -> Bool { i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).isEmpty }
        while blank(start) { start += 1 }
        if start < lines.count, headingText(lines[start])?.lowercased() == "summary" {
            start += 1
        } else if let next = nextHeading, next.index == start, next.text.lowercased() == "summary" {
            start = next.end + 1
        }
        while blank(start) { start += 1 }
        let body = start < lines.count ? lines[start...].joined(separator: "\n") : ""
        if let title, title.index > contentStart {
            var beforeLines = Array(lines[(firstPreamble?.start ?? contentStart)..<title.index])
            while beforeLines.last?.trimmingCharacters(in: .whitespaces) == "" { beforeLines.removeLast() }
            let before = beforeLines.joined(separator: "\n")
            if body.isEmpty { return (before, nil) }
            let used = Set("\(before)\n\(body)".matches(of: /\d+/).map { String($0.output) })
            var label = 0
            while used.contains(String(label)) { label += 1 }
            return ("\(before)\n\n[\(label)]: <>\n\n\(body)", before.components(separatedBy: "\n").count + 1)
        }
        guard firstPreamble != nil else { return (body, nil) }
        let preamble = preambleBlocks.map { lines[$0.start..<$0.end].joined(separator: "\n") }.joined(separator: "\n")
        return (body.isEmpty ? preamble : "\(preamble)\n\n\(body)", nil)
    }

    /// `stripDisplayedPlanMarkdown`.
    public static func displayed(_ markdown: String) -> String { displayedPlan(markdown).markdown }

    /// `planCodeFenceOpenAfterLine`: the fence that closes the code block still open after `line`, or nil. A fence
    /// opened on a list item ends with that item; its closer takes the item's indent.
    static func fenceOpenAfter(_ lines: [String], line: Int) -> String? {
        var open: (marker: String, indent: Int, prefix: String)?
        for (i, text) in lines.enumerated() where i <= line {
            if let o = open {
                let leading = text.prefix { $0 == " " }.count
                if !text.trimmingCharacters(in: .whitespaces).isEmpty, leading < o.indent { open = nil }
                else if let f = text.wholeMatch(of: /^ *(`{3,}|~{3,})[ \t]*$/), f.1.first == o.marker.first, f.1.count >= o.marker.count {
                    open = nil; continue
                } else { continue }
            }
            // The opener, after any list markers and quote markers.
            if let m = text.prefixMatch(of: /^((?:[ \t]*(?:[-*+]|\d+[.)]|>)[ \t]+)*[ \t]*)(`{3,}|~{3,})/) {
                let marker = String(m.2)
                if marker.first == "`", text[m.range.upperBound...].contains("`") { continue }
                let prefix = String(m.1)
                open = (marker, prefix.count, prefix.replacing(/[^\s>]/, with: " "))
            }
        }
        return open.map { $0.prefix + $0.marker }
    }

    /// `buildCollapsedProposedPlanPreviewMarkdown` with `maxLines: 10` (ProposedPlanCard.tsx:107 at 6347): the first
    /// visible lines (blank lines and the separator ride along without counting), then "..." when more follows, after
    /// closing a code block the cut runs through (#44169).
    public static func collapsedPreview(_ markdown: String, maxLines: Int = 10) -> String {
        let (shown, separator) = displayedPlan(markdown)
        let lines = shown.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var preview: [String] = []
        var visible = 0, more = false
        for (index, line) in lines.enumerated() {
            let isVisible = index != separator && !line.trimmingCharacters(in: .whitespaces).isEmpty
            if isVisible && visible >= maxLines { more = true; break }
            preview.append(line)
            if isVisible { visible += 1 }
        }
        while preview.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { preview.removeLast() }
        if preview.isEmpty { return titleMarkdown(markdown) ?? "Plan preview unavailable." }
        if more {
            if preview.contains(where: { $0.contains("```") || $0.contains("~~~") }),
               let closer = fenceOpenAfter(lines, line: preview.count - 1) {
                preview.append(closer)
            }
            preview += ["", "..."]
        }
        return preview.joined(separator: "\n")
    }

    /// `buildProposedPlanMarkdownFilename` (proposedPlan.ts at 6347, #53392): Latin letters lose their accents,
    /// other scripts stay, cut at 240 UTF-8 bytes, and Windows device names get "-plan".
    public static func filename(_ markdown: String) -> String {
        var s = (title(markdown) ?? "plan").lowercased().precomposedStringWithCanonicalMapping
        s = s.replacing(/\p{Script=Latin}\p{M}*/) { $0.output.folding(options: .diacriticInsensitive, locale: nil) }
        s = s.replacing(/[`'".,!?()\[\]{}\p{Cf}\p{Me}\p{Variation_Selector}]+/, with: "")
        s = s.replacing(/[^\p{L}\p{M}\p{N}]+/, with: "-")
        s = s.replacing(/^-+/, with: "")
        var bytes = 0, kept = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            bytes += scalar.utf8.count
            if bytes > 240 { break }
            kept.append(scalar)
        }
        s = String(kept).replacing(/-+$/, with: "")
        if s.wholeMatch(of: /con|prn|aux|nul|(?:com|lpt)[1-9¹²³]/) != nil { s += "-plan" }
        return (s.isEmpty ? "plan" : s) + ".md"
    }

    /// `normalizePlanMarkdownForExport`.
    public static func export(_ markdown: String) -> String { markdown.replacing(/\s+$/, with: "") + "\n" }

    /// `buildPlanImplementationPrompt`.
    public static func implementationPrompt(_ markdown: String) -> String {
        "PLEASE IMPLEMENT THIS PLAN:\n" + markdown.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `truncate(buildPlanImplementationThreadTitle(...))`: 50 characters, then "...".
    public static func implementationThreadTitle(_ markdown: String) -> String {
        let full = title(markdown).map { "Implement " + $0 } ?? "Implement plan"
        let trimmed = full.trimmingCharacters(in: .whitespacesAndNewlines)
        let utf16 = Array(trimmed.utf16)
        guard utf16.count > 50 else { return trimmed }
        return (String(utf16CodeUnits: utf16, count: 50)) + "..."
    }
}

/// The plan card's "Save plan to workspace" dialog (ProposedPlanCard.tsx:244-283): `max-w-xl`, the
/// Workspace path field seeded with the download name, Cancel and Save ("Saving..." while it writes).
@MainActor
public enum ProposedPlanSaveDialog {
    /// `save` writes the relative path and returns nil, or the error to toast; the dialog stays open on failure.
    @discardableResult
    public static func present(in window: NSWindow, workspaceRoot: String, filename: String,
                               save: @escaping @MainActor (String) async -> Bool, emptyPath: @escaping @MainActor () -> Void) -> ModalHost {
        let dialog = DialogView(title: "Save plan to workspace", message: "Enter a path relative to \(workspaceRoot).")
        dialog.maxWidth = 576
        let form = ProposedPlanSaveForm(filename: filename)
        dialog.panelContent = [form]
        let cancel = ButtonView("Cancel", variant: .outline, size: .sm)
        let commit = ButtonView("Save", size: .sm)
        dialog.footerButtons = [cancel, commit]
        let host = ModalHost.present(dialog, in: window)
        var saving = false
        func setSaving(_ on: Bool) {
            saving = on
            host.allowsUserDismissal = !on
            dialog.showsCloseButton = !on
            cancel.isEnabled = !on
            commit.isEnabled = !on
            commit.title = on ? "Saving..." : "Save"
            form.input.isEnabled = !on
        }
        cancel.action = { [weak host] in if !saving { host?.close() } }
        let submit: @MainActor () -> Void = { [weak host, weak form] in
            guard !saving, let form else { return }
            let path = form.input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { emptyPath(); return }
            setSaving(true)
            Task { @MainActor in
                let ok = await save(path)
                setSaving(false)
                if ok { host?.close() }
            }
        }
        commit.action = submit
        form.input.onSubmit = submit
        DispatchQueue.main.async { [weak form] in
            guard let form else { return }
            form.window?.makeFirstResponder(form.input)
        }
        return host
    }
}

/// `grid gap-1.5`: the `text-xs font-medium` label over the input.
final class ProposedPlanSaveForm: DSView {
    let label = LabelView("Workspace path", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.foreground))
    let input: InputView

    init(filename: String) {
        input = InputView(placeholder: filename, text: filename)
        super.init(frame: .zero)
        label.lineHeight = 16
        input.setAccessibilityLabel("Workspace path")
        addSubview(label)
        addSubview(input)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 16 + 6 + input.intrinsicContentSize.height)
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 16)
        input.frame = NSRect(x: 0, y: 22, width: bounds.width, height: input.intrinsicContentSize.height)
    }
}
