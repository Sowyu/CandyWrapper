import AppKit
import DesignSystem
import T3Protocol

extension NSAttributedString.Key {
    /// What find in thread matches in place of these characters, as T3 indexes the rendered page
    /// (packages/shared/src/threadFindText.ts): a chip's label, "" for what only draws (favicons, image
    /// alt text, code block titles), "\u{0}" where T3 starts a new text segment.
    static let markdownFindText = NSAttributedString.Key("CandyMarkdownFindText")
    /// What copying puts on the pasteboard in place of these characters: a formula's TeX (MarkdownMath.tsx `data-markdown-copy`).
    static let markdownCopyText = NSAttributedString.Key("CandyMarkdownCopyText")
    /// An element id (`user-content-…`) in raw HTML or a footnote, which a `#fragment` link scrolls to.
    static let markdownAnchor = NSAttributedString.Key("CandyMarkdownAnchor")
    /// Marks the text of one quote card, its title and comment included: a selection across them copies the card once.
    static let markdownCopyCard = NSAttributedString.Key("CandyMarkdownCopyCard")
    /// The run's inline Markdown for a copied selection: `MarkdownSelectionCopy` bits for bold, italic, strikethrough, code.
    static let markdownCopyStyle = NSAttributedString.Key("CandyMarkdownCopyStyle")
    /// The run's link, for a copied selection.
    static let markdownCopyLink = NSAttributedString.Key("CandyMarkdownCopyLink")
    /// The space a picture in running text stands on, with its height, so a text box is never reused at another height.
    static let markdownImage = NSAttributedString.Key("CandyMarkdownImage")
}

/// Runs the few main-actor lookups a layout needs (chips, image sizes, diagrams) from any thread. A layout off the main
/// thread waits for the main thread here, so the main thread must never wait for a layout.
func onMain<T>(_ body: @MainActor () -> T) -> T {
    withoutActuallyEscaping(body) { body in
        nonisolated(unsafe) let body = body
        nonisolated(unsafe) var out: T?
        let run = { MainActor.assumeIsolated { out = body() } }
        if Thread.isMainThread { run() } else { DispatchQueue.main.sync(execute: run) }
        return out!
    }
}

/// T3's `.chat-markdown` values (`apps/web/src/index.css:1759-2073`, ChatMarkdown.tsx), research note H section 4.
/// The body text a Markdown block sets everything else against: T3's `text-sm leading-relaxed` by default, or the
/// `text-xs` (12/16) a question option's preview gives its ChatMarkdown (ComposerPendingUserInputPanel.tsx:334-340 at
/// 4928, #34784). Margins and heading sizes are rem-based in T3, so they stay.
public struct MarkdownBody: Hashable, Sendable {
    public var size: CGFloat
    public var lineHeight: CGFloat
    /// `font-medium` on paragraphs, as a pull request table's header cell sets it.
    public var medium = false
    public init(size: CGFloat, lineHeight: CGFloat) { self.size = size; self.lineHeight = lineHeight }
    public static var chat: MarkdownBody { MarkdownBody(size: MarkdownStyle.fontSize, lineHeight: MarkdownStyle.lineHeight) }
    public static var xs: MarkdownBody { MarkdownBody(size: 12, lineHeight: 16 * FontRuntime.interfaceScale) }
}

enum MarkdownStyle {
    static let fontSize: CGFloat = 14
    static var lineHeight: CGFloat { 14 * 1.625 * FontRuntime.interfaceScale }
    /// `margin: 0.65rem 0` on p, ul, ol, blockquote, pre and the table container.
    static let blockMargin: CGFloat = 10.4
    static let headingMargin: (top: CGFloat, bottom: CGFloat) = (20, 8)
    static let headingSizes: [CGFloat] = [20, 18, 16, 14, 14, 14]
    static let listGutter: CGFloat = 20
    static let itemGap: CGFloat = 4
    /// Inline code: 12px mono, `padding: 0.1rem 0.35rem`, 1px border, 6px radius.
    static var chipFontSize: CGFloat { ThreadDesign.uses3814 ? 11.9 : 12 }
    /// Redesign's fill-only chip takes the 4pt grid's step, so punctuation after code doesn't drift off it.
    static var chipPaddingX: CGFloat { ThreadDesign.uses3814 ? 11.9 * 0.35 : ThreadDesign.redesign ? RedesignTokens.Space.xs : 5.6 }
    static var chipPaddingY: CGFloat { ThreadDesign.uses3814 ? 11.9 * 0.1 : 1.6 }
    static var chipRadius: CGFloat { ThreadDesign.uses3814 ? 4 : 6 }
    /// Code blocks: 13px mono at `leading-snug`, `padding: 0.8rem 0.9rem`, 30px header.
    static let codeFontSize: CGFloat = 13
    static var codeLineHeight: CGFloat { 13 * FontRuntime.codeScale * 1.375 }
    static let codePadding = (x: CGFloat(14.4), y: CGFloat(12.8))
    static let codeHeader: CGFloat = 30
    /// `.chat-markdown pre::-webkit-scrollbar { height: var(--app-scrollbar-width) }`, 6px (index.css:90, 2072-2074,
    /// T3 b5a0696a98): the lane an overflowing block adds below its padding.
    static let codeScrollbar: CGFloat = 6
    static let tableFontSize: CGFloat = 14
    static var tableLineHeight: CGFloat { tableFontSize * 1.625 }
    static let imageMaxWidth: CGFloat = 480

    static var body: NSColor { ThreadDesign.markdownBody }
    static var strong: NSColor { Themed.color(\.contrastForeground) }
    static var muted: NSColor { Themed.color(\.contrastMutedForeground) }
    /// T3's info blue; Redesign's accent, since a link is emphasis there and info is a status.
    static let link = Themed.color(redesign: \.primary, stock: \.infoForeground)
    /// An unknown TeX command: Words' fixed `#c00` in T3's themes, Redesign's own destructive ink there.
    static let mathError = NSColor(name: nil) { appearance in
        ThemeRuntime.isDither(dark: appearance.isDark) ? Themed.color(\.destructive) : NSColor(cgColor: MathLayout.wordsError)!
    }

    static func font(_ size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        let font = DSFont.ui(size, weight: weight)
        guard italic else { return font }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font
    }

    static let rule = NSColor(name: nil) { appearance in
        Themed.color(appearance.isDark && ThreadDesign.uses3814(dark: true) ? \.contrastMutedForeground : \.border)
    }

    /// CSS `font-weight: bolder` from a parent weight. 4928 draws `strong` at 700 (index.css:2175, #25694).
    static func bolder(_ weight: NSFont.Weight) -> NSFont.Weight { ThreadDesign.uses3814 ? .bold : weight.rawValue >= NSFont.Weight.semibold.rawValue ? .black : .bold }

    nonisolated(unsafe) private static var noBreakSpaceWidths: [NSFont: CGFloat] = [:]
    private static let noBreakSpaceLock = NSLock()
    /// A no-break space's advance in `font`, measured once per font.
    static func noBreakSpaceWidth(_ font: NSFont) -> CGFloat {
        if let width = noBreakSpaceLock.withLock({ noBreakSpaceWidths[font] }) { return width }
        let width = TextLine(NSAttributedString(string: "\u{00A0}", attributes: [.font: font])).width
        noBreakSpaceLock.withLock { noBreakSpaceWidths[font] = width }
        return width
    }

    /// Inline text: the attributed string, the inline code ranges and the file chips in it.
    struct Inline {
        var string: NSAttributedString
        var code: [NSRange]
        var files: [(range: NSRange, meta: FileLinkMeta, label: String)]
        /// Web links (not file links), for hit testing.
        var links: [(range: NSRange, url: URL)] = []
        /// `t3-context://` chips: a placeholder space in the text, drawn by the layout item.
        var contexts: [(range: NSRange, chip: MarkdownContextChip)] = []
        /// External link favicons: a reserved space before the link's first character.
        var favicons: [(range: NSRange, host: String)] = []
        /// Inline formulas: a kerned no-break space as wide as the formula, drawn by a `.math` item.
        var formulas: [(range: NSRange, layout: MathLayout)] = []
        /// Pictures in running text: a kerned object character as wide as the picture, drawn by `MarkdownLayout.images`.
        var images: [InlineImage] = []
    }

    /// Where the pictures of running text come from: `root` starts relative paths, `base` is the pull request's address,
    /// and `isDark` picks a `picture`'s source.
    struct ImageSources {
        var root: String?
        var base: String?
        var isDark = false
        var maxWidth: CGFloat = .greatestFiniteMagnitude

        func source(_ url: URL) -> MarkdownImageSource {
            MarkdownImageSource.classify(MarkdownImageSource.changeRequestMedia(url.absoluteString, base: base), workspaceRoot: root)
        }
    }

    struct InlineImage {
        var range = NSRange()
        let url: URL
        let alt: String
        let link: URL?
        let size: CGSize
        var framed = false
        /// It holds the loading slot, alone in its cell or link (`dataStandalone`, markdownHast.ts:84-108).
        var slot = false
        /// The picture can't load: its label on a small chip (`ChatMarkdownImageFallback`).
        var unavailable: NSAttributedString?
        /// How far it reaches from the baseline: a picture stands on it, the chip's text shares it.
        var above: CGFloat
        var below: CGFloat = 0

        /// Nil for audio, video and other files, which keep their alt text.
        init?(_ run: InlineRun, in sources: ImageSources, alone: Bool) {
            guard var url = run.image else { return nil }
            let extras = run.extras
            if let themed = sources.isDark ? extras?.darkImage : extras?.lightImage { url = themed }
            let source = sources.source(url)
            let kind = FilePreviewKind.of(url.path)
            if kind == .audio || kind == .video { return nil }
            if case .workspaceFile = source, kind != .image { return nil }
            self.url = url
            alt = run.text
            link = run.link
            let key = source.key
            let (natural, failed, detail) = onMain {
                (MarkdownImages.sizes[key], source == .blocked || MarkdownImages.failed.contains(key),
                 MarkdownImages.missingFileAccess.contains(key) ? MarkdownImages.missingFileAccessMessage : nil)
            }
            let authored = (width: extras?.imageWidth.map { CGFloat($0) }, height: extras?.imageHeight.map { CGFloat($0) })
            if alone, failed || natural == nil {
                slot = true
                size = MarkdownImages.slotSize(authored: authored, maxWidth: sources.maxWidth)
                above = size.height
                return
            }
            if failed {
                // `rounded-md border border-border/40 bg-muted/40 px-2 py-1 text-xs`, a 14px icon and a 6px gap.
                var label = String(MarkdownImages.unavailableLabel(run.text, detail: detail).prefix(200))
                func line() -> NSAttributedString {
                    NSAttributedString(string: label, attributes: [.font: DSFont.ui(12), .foregroundColor: Themed.color(\.mutedForeground)])
                }
                var text = TextLine(line())
                while text.width + 38 > sources.maxWidth, label.count > 1 {
                    label = String(label.dropLast(label.hasSuffix("…") ? 2 : 1)) + "…"
                    text = TextLine(line())
                }
                unavailable = line()
                size = CGSize(width: text.width + 38, height: 26)
                above = text.baseline(top: 5, lineHeight: 16)
                below = 26 - above
                return
            }
            framed = source.framed && natural != nil
            // Nothing shows before the size is known, as in T3, but a view needs a point to load into.
            size = MarkdownImages.boxSize(natural: natural, authored: authored, maxWidth: sources.maxWidth, border: framed ? 1 : 0) ?? CGSize(width: 1, height: 1)
            above = size.height
        }
    }

    /// Inline runs as an attributed string. Inline code reserves its padding and border with kerning
    /// on the character before it and on its own last character; the ranges come back for the chips.
    /// With `files`, path-shaped inline code and file links become file chips (`FileChipStyle`).
    static func inline(_ runs: [InlineRun], size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                       alignment: NSTextAlignment = .natural, headIndent: CGFloat = 0, firstLineIndent: CGFloat? = nil,
                       files: FileChipResolver? = nil, contexts: MarkdownContextChips? = nil,
                       images: ImageSources? = nil,
                       maxChipWidth: CGFloat = .greatestFiniteMagnitude, findable: Bool = true) -> Inline {
        let out = NSMutableAttributedString()
        var pictures: [InlineImage] = []
        var contextChips: [(range: NSRange, chip: MarkdownContextChip)] = []
        var favicons: [(range: NSRange, host: String)] = []
        var formulas: [(range: NSRange, layout: MathLayout)] = []
        var chips: [NSRange] = []
        var fileChips: [(range: NSRange, meta: FileLinkMeta, label: String)] = []
        var webLinks: [(range: NSRange, url: URL)] = []
        let pad = chipPaddingX + 1
        var leadingChip = false
        let parent = font(size, weight: weight)
        func appendFile(_ meta: FileLinkMeta) {
            let label = files!.label(meta)
            let start = out.length
            out.append(FileChipStyle.string(label: label, size: size, parent: parent, maxWidth: maxChipWidth))
            let range = NSRange(location: start, length: out.length - start)
            // Find matches the chip's whole label (threadFindText.ts `fileLinkLabel`), not its drawn characters.
            out.addAttribute(.markdownFindText, value: label, range: range)
            fileChips.append((range, meta, label))
        }
        var i = 0
        while i < runs.count {
            var run = runs[i]
            if let files, run.code, run.link == nil, let meta = files.inlineCode(run.text) {
                appendFile(meta)
                i += 1
                continue
            }
            if let files, let link = run.link, let meta = files.link(link) {
                // T3 renders the link's label as plain text followed by the chip, or only the chip when
                // the label already names the file (`isMarkdownFileLinkLabel`).
                var end = i
                while end < runs.count, runs[end].link == link { end += 1 }
                let label = runs[i..<end].map(\.text).joined()
                if !FileLinks.isFileLinkLabel(label, href: link.absoluteString) {
                    let plain = runs[i..<end].map { r -> InlineRun in var r = r; r.link = nil; return r }
                    let inner = inline(Array(plain), size: size, weight: weight, color: color)
                    // ponytail: inline code inside such a label loses its code box; keep `inner.code` if that shows up
                    out.append(inner.string)
                    out.append(NSAttributedString(string: " ", attributes: [.font: parent, .foregroundColor: color]))
                }
                appendFile(meta)
                i = end
                continue
            }
            func appendContextChip(_ chip: MarkdownContextChip) {
                var chip = chip
                let look = chip.look
                let measured = onMain { ComposerChipAttachment.measure(look, maxWidth: maxChipWidth) }
                chip.label = measured.label
                chip.frame.size = measured.size
                // One no-break space as wide as the chip: the chip never wraps and the layout item draws it.
                let space = TextLine(NSAttributedString(string: "\u{00A0}", attributes: [.font: parent])).width
                let start = out.length
                // Find skips a user message's context reference and ends the text segment there (threadFindText.ts).
                out.append(NSAttributedString(string: "\u{00A0}", attributes: [.font: parent, .foregroundColor: color,
                                                                                .kern: measured.size.width - space, .markdownFindText: "\u{0}"]))
                contextChips.append((NSRange(location: start, length: 1), chip))
            }
            if let url = run.link, let threadId = MarkdownContextChips.threadLinkId(url.absoluteString, appOrigins: contexts?.appOrigins ?? []) {
                // `parseThreadLinkHref` before every other link kind (ChatMarkdown.tsx:1067-1074): a thread chip
                // labelled with the link text, or the id when it has none.
                var end = i
                while end < runs.count, runs[end].link == url { end += 1 }
                let text = runs[i..<end].map(\.text).joined()
                i = end
                nonisolated(unsafe) let resolver = contexts ?? MarkdownContextChips()
                appendContextChip(onMain { resolver.threadLinkChip(threadId: threadId, label: text.isEmpty ? threadId : text) })
                continue
            }
            if let url = run.link, url.scheme == "t3-model", let contexts {
                nonisolated(unsafe) let resolver = contexts
                let source = run.text
                i += 1
                if let chip = onMain({ resolver.modelChip(source: source) }) {
                    appendContextChip(chip)
                    // `copyMarkdown={props.source}`: the chip copies its reference.
                    out.addAttribute(.markdownCopyText, value: source, range: NSRange(location: out.length - 1, length: 1))
                } else {
                    out.append(NSAttributedString(string: source, attributes: [.font: parent, .foregroundColor: color]))
                }
                continue
            }
            if let url = run.link, url.scheme == "t3-context", let parsed = ComposerContext.parseHref(url.absoluteString) {
                var end = i
                while end < runs.count, runs[end].link == url { end += 1 }
                let text = runs[i..<end].map(\.text).joined()
                let label = text.isEmpty ? parsed.contextId : text
                i = end
                guard let contexts else {
                    // Without a renderer the link shows its label as text (ChatMarkdown.tsx:2933-2937).
                    out.append(NSAttributedString(string: label, attributes: [.font: parent, .foregroundColor: color]))
                    continue
                }
                nonisolated(unsafe) let resolver = contexts
                appendContextChip(onMain { resolver.chip(kind: parsed.kind, contextId: parsed.contextId, label: label) })
                continue
            }
            if let math = run.math {
                if let layout = MathRenderer.layout(math.tex, display: false, textSize: size) {
                    // `inline-block whitespace-nowrap px-0.5` (MarkdownMath.tsx:25): one unbreakable box with 2px each side.
                    let start = out.length
                    out.append(NSAttributedString(string: "\u{00A0}", attributes: [
                        .font: parent, .foregroundColor: color,
                        .kern: min(layout.width + 2 * MarkdownMathStyle.padX, maxChipWidth) - noBreakSpaceWidth(parent),
                        .markdownMath: true, .markdownFindText: math.tex, .markdownCopyText: math.copySource]))
                    formulas.append((NSRange(location: start, length: 1), layout))
                    i += 1
                    continue
                }
                // Stage 1 can't typeset it: the TeX shows as inline code.
                run.text = math.copySource
                run.code = true
                run.math = nil
            }
            var findText: String?
            if let url = run.link, let citation = ThreadAssistantCitation.parse(url.absoluteString) {
                run.text = "❝ " + citation.label
                run.code = true
                findText = citation.label
            }
            let index = i
            i += 1
            if let skill = run.skill {
                appendContextChip(onMain { MarkdownContextChip(look: ComposerChipLook(kind: .skill, label: ProviderSkills.displayName(skill)),
                    action: .skill(skill), tooltip: "$" + skill.name, accessibility: "Skill, " + ProviderSkills.displayName(skill)) })
                out.addAttribute(.markdownFindText, value: ProviderSkills.displayName(skill), range: NSRange(location: out.length - 1, length: 1))
                continue
            }
            // An image's alt text is not page text; a hard break ends the find segment (threadFindText.ts).
            if run.image != nil { findText = "" }
            if run.isBreak, run.text == "\n" { findText = "\u{0}" }
            let start = out.length
            if let url = run.link, findText == nil, index == 0 || runs[index - 1].link != url, let host = MarkdownFavicons.host(url),
               runs[index...].prefix(while: { $0.link == url }).contains(where: { $0.image == nil && !$0.text.allSatisfy(\.isWhitespace) }) {
                // `MarkdownLinkFavicon`: `ms-[0.25em] me-[0.2em] size-[14px]` before the link's first character, which it never
                // wraps away from (`whitespace-nowrap`, ChatMarkdown.tsx:1880-1930). A kerned no-break space reserves it.
                let linkFont = run.code ? DSFont.mono(chipFontSize) : font(size, weight: run.bold ? bolder(weight) : weight, italic: run.italic)
                let space = noBreakSpaceWidth(linkFont)
                out.append(NSAttributedString(string: "\u{00A0}", attributes: [.font: linkFont, .kern: 0.45 * size + 14 - space, .markdownFindText: "", .markdownCopyText: ""]))
                favicons.append((NSRange(location: start, length: 1), host))
            }
            if let images, var picture = InlineImage(run, in: images, alone: runs.allSatisfy { $0.image == run.image || $0.image == nil && $0.math == nil && $0.text.allSatisfy(\.isWhitespace) }) {
                // An alt with markup arrives as several runs of one picture.
                while i < runs.count, runs[i].image == run.image, !runs[i].isBreak { i += 1 }
                // An inline-block: lines break before and after the object character, unlike a no-break space.
                let object = TextLine(NSAttributedString(string: "\u{FFFC}", attributes: [.font: parent])).width
                picture.range = NSRange(location: out.length, length: 1)
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: parent, .foregroundColor: color, .kern: picture.size.width - object, .markdownImage: picture.size.height,
                    .markdownFindText: "", .markdownCopyText: MarkdownSelectionCopy.image(run.text, run.image!)]
                if let url = run.link { attributes[.markdownCopyLink] = url }
                out.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
                pictures.append(picture)
                continue
            }
            let previousCharacter = out.length > 0 ? out.mutableString.character(at: out.length - 1) : nil
            if run.code, ThreadDesign.uses3814 {
                // Keep the leading CSS padding with the code when it wraps to the next line.
                // Kerning the preceding whitespace loses that padding when TextKit trims it.
                let codeFont = DSFont.mono(chipFontSize)
                out.append(NSAttributedString(string: "\u{00A0}", attributes: [
                    .font: codeFont, .kern: pad - noBreakSpaceWidth(codeFont), .markdownFindText: "", .markdownCopyText: ""]))
            }
            let textStart = out.length
            var attributes: [NSAttributedString.Key: Any] = [:]
            if run.code {
                // Inline code keeps `white-space: normal`: its spaces collapse to one, and a leading space after a
                // space or at the start of a line disappears (` M hello.py` after "showed ").
                // ponytail: a space after code that ends in one still shows; collapse it too if a reply needs it
                run.text = run.text.replacing(/[ \t\n]+/, with: " ")
                let previous = previousCharacter
                if previous == nil || previous == 0x20 || previous == 0x2028 { run.text = String(run.text.drop { $0 == " " }) }
                attributes[.font] = DSFont.mono(chipFontSize)
                attributes[.foregroundColor] = strong
            } else {
                attributes[.font] = font(size, weight: run.bold ? bolder(weight) : weight, italic: run.italic)
                attributes[.foregroundColor] = run.link != nil ? link : color
            }
            if run.link?.scheme == "https" || run.link?.scheme == "http" { attributes[.markdownExternalLink] = true }
            if run.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let copyStyle = MarkdownSelectionCopy.style(run)
            if copyStyle != 0 { attributes[.markdownCopyStyle] = copyStyle }
            if let url = run.link { attributes[.markdownCopyLink] = url }
            if let image = run.image { attributes[.markdownCopyText] = MarkdownSelectionCopy.image(run.text, image) }
            if let extras = run.extras {
                // A back link copies as nothing (`serializeAnchor`, markdown-clipboard.ts:440).
                if extras.footnote, !extras.sup { attributes[.markdownCopyText] = "" }
                // Preflight: `kbd, samp` in the mono font at 1em; `sub, sup` at 75% with `line-height: 0`, sup 0.5em up and sub
                // 0.25em down (in their own em); `ins` underlined. A footnote call is `text-[0.6875rem] font-semibold` (index.css:2360-2370).
                if extras.kbd, !run.code { attributes[.font] = DSFont.mono(size) }
                if extras.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if extras.sup || extras.sub, !run.code, let base = attributes[.font] as? NSFont {
                    let small = extras.footnote ? font(11, weight: .semibold) : NSFontManager.shared.convert(base, toSize: base.pointSize * 0.75)
                    attributes[.font] = small
                    attributes[.baselineOffset] = extras.sup ? 0.5 * small.pointSize : -0.25 * small.pointSize
                } else if extras.footnote {
                    attributes[.font] = font(11, weight: .semibold)
                }
                if let anchor = extras.anchor {
                    attributes[.markdownAnchor] = anchor
                    // An anchor with no text still needs a character to carry it.
                    if run.text.isEmpty { run.text = "\u{200B}"; attributes[.markdownFindText] = ""; attributes[.markdownCopyText] = "" }
                }
            }
            if let findText { attributes[.markdownFindText] = findText }
            if run.isBreak, run.text == "\n" { run.text = "\u{2028}" }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
            if let url = run.link, out.length > start {
                // Adjacent runs of one link (bold inside a link) make one target.
                if let last = webLinks.last, last.url == url, last.range.upperBound == start {
                    webLinks[webLinks.count - 1].range.length += out.length - start
                } else {
                    webLinks.append((NSRange(location: start, length: out.length - start), url))
                }
            }
            if run.code, out.length > textStart {
                chips.append(NSRange(location: textStart, length: out.length - textStart))
                if !ThreadDesign.uses3814 {
                    if textStart > 0 {
                        let previous = (out.attribute(.kern, at: textStart - 1, effectiveRange: nil) as? CGFloat) ?? 0
                        out.addAttribute(.kern, value: previous + pad, range: NSRange(location: textStart - 1, length: 1))
                    } else {
                        leadingChip = true
                    }
                }
                out.addAttribute(.kern, value: pad, range: NSRange(location: out.length - 1, length: 1))
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = [] // CSS breaks greedily; no orphan or Hangul rules
        paragraph.alignment = alignment
        paragraph.firstLineHeadIndent = (firstLineIndent ?? headIndent) + (leadingChip ? pad : 0)
        paragraph.headIndent = headIndent
        out.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: out.length))
        if !findable { out.addAttribute(.markdownFindText, value: "", range: NSRange(location: 0, length: out.length)) }
        return Inline(string: out, code: chips, files: fileChips, links: webLinks, contexts: contextChips, favicons: favicons, formulas: formulas, images: pictures)
    }
}

/// Everything a message's markdown draws at one width: positioned text, boxes, markers and the
/// frames of the code and table buttons. Built once per width and cached by `MarkdownView`.
/// Built on one thread, then only read: a large message lays out off the main thread and hands the result over.
public final class MarkdownLayout: @unchecked Sendable {
    public let width: CGFloat
    public private(set) var height: CGFloat = 0
    /// The bottom margin the last block's descendants leave inside `height` (a loose list item's `<p>`). A next
    /// sibling's own top margin collapses with it.
    public var trailingMargin: CGFloat { rootEnds.last?.innerBottom ?? 0 }

    enum Item {
        case text(MarkdownTextBox, CGPoint)
        /// A filled rounded rect, optionally with a 1px inside border (`sides` limits the border).
        case box(CGRect, fill: NSColor?, border: NSColor?, radius: CGFloat)
        case glyphs(NSAttributedString, baselineRight: CGPoint)
        /// `disc`, `circle` or `square` list markers, which Blink paints as shapes, not glyphs.
        case symbol(Int, CGRect, NSColor)
        case checkbox(CGRect, checked: Bool)
        case icon(IconName, CGRect, NSColor)
        /// A pierre file icon for a path, in its theme color (`PierreEntryIcon`).
        case fileIcon(String, CGRect)
        /// A file path chip's box and icon; its label is part of the text item drawn after it.
        case fileChip(FileChip)
        /// A `t3-context://` chip, drawn whole over its placeholder space.
        case contextChip(MarkdownContextChip)
        /// A web link's area on one line (not drawn; hit tested by `MarkdownView`).
        case link(CGRect, URL)
        /// A quote card's fill (`AssistantCitationEmbed`), darker while the pointer is over its `.link`.
        case citationCard(CGRect, URL)
        /// An external link's favicon box (14pt square) for `host`.
        case favicon(String, CGRect)
        /// A formula with its baseline's left end at the point, in the text color, clipped to the rect when it has one
        /// (an inline formula wider than the column). The clip stays in the item so it can't unbalance a table's scroll.
        case math(MathLayout, CGPoint, NSColor, clip: CGRect?)
        /// Text find counts but nothing draws: a diagram's source beside it (ChatMarkdown.tsx:1074-1079).
        case hiddenText(String, codeIndex: Int)
        /// Clips the items until the matching `.endClip` (wide tables).
        case clip(CGRect)
        /// A code block body with wrapping off (`.chat-markdown pre`, `overflow-x: auto`, index.css:1961-1985): clips
        /// the items until the matching `.endClip` and shifts them by the block's horizontal scroll offset, which
        /// `MarkdownView` keeps. `contentWidth` is the body's scroll width; past `viewport.width` the body overflows and
        /// its bottom `codeScrollbar` points hold the scrollbar.
        case scroll(codeIndex: Int, viewport: CGRect, contentWidth: CGFloat)
        case endClip
        /// A rendered Mermaid diagram's bitmap.
        case image(CGImage, CGRect)
        case remoteImage(URL, String, CGRect)
    }

    static func tableMarkdown(_ table: MarkdownTable) -> String { Builder.markdown(table) }
    static func tableCSV(_ table: MarkdownTable) -> String { Builder.csv(table) }
    static func tableHTML(_ table: MarkdownTable) -> String { Builder.html(table) }
    static func tableForChat(_ table: MarkdownTable) -> (text: String, html: String) { Builder.chat(table) }
    static func monospaceWidth(_ text: String) -> Int { Builder.monospaceWidth(text) }

    struct Control {
        enum Action { case copy(String), copyTable(MarkdownTable), toggleWrap(Int), toggleDiagram(Int), toggleMarkdown(Int), retryDiagram(String), runShell(String)
            case useTemplate(CodexDirectives.Template) }
        var frame: CGRect
        var icon: IconName?
        var variant: ButtonView.Variant
        var action: Action
        /// A text button (Retry) in place of an icon.
        var title: String? = nil
        var size: ButtonView.Size = .iconXs
    }

    /// Mermaid fences (ChatMarkdown.tsx:1013-1080): drawn as diagrams once the response settles (`enabled`),
    /// in the app's theme, except the blocks whose "Show code" toggle is on.
    public struct Diagrams: Equatable, Sendable {
        public var enabled: Bool
        /// The app's colors and font, which the diagram is drawn in.
        public var palette: MermaidDiagrams.Palette
        public var showingCode: Set<Int>
        /// The code block a streaming reply is still writing: it shows as code, without the view toggle.
        public var openIndex: Int?
        /// A settled reply's ```` ```markdown ```` fences get the "Show rendered markdown" toggle (6316 ChatMarkdown.tsx:2135-2225,
        /// #43101); `renderedMarkdown` holds the ones showing rendered.
        public var markdownFences = false
        public var renderedMarkdown: Set<Int> = []
        public init(enabled: Bool, palette: MermaidDiagrams.Palette, showingCode: Set<Int> = [], openIndex: Int? = nil,
                    markdownFences: Bool = false, renderedMarkdown: Set<Int> = []) {
            self.enabled = enabled; self.palette = palette; self.showingCode = showingCode; self.openIndex = openIndex
            self.markdownFences = markdownFences; self.renderedMarkdown = renderedMarkdown
        }
    }

    /// Code blocks in document order, nested ones included, as the layout numbers them.
    static func codeBlockCount(_ blocks: [MarkdownBlock]) -> Int {
        blocks.reduce(0) { n, b in
            switch b {
            case .code: n + 1
            case .blockquote(let c), .alert(_, let c): n + codeBlockCount(c)
            case .list(let l): n + l.items.reduce(0) { $0 + codeBlockCount($1.blocks) }
            case .container(let c): n + codeBlockCount(c.blocks)
            default: n
            }
        }
    }

    /// Whether a ```` ```markdown ```` or ```` ```md ```` fence sits anywhere in `blocks`.
    static func hasMarkdownFence(_ blocks: [MarkdownBlock]) -> Bool {
        blocks.contains { b in
            switch b {
            case .code(let language, _, _): ["markdown", "md"].contains(language.lowercased())
            case .blockquote(let c), .alert(_, let c): hasMarkdownFence(c)
            case .list(let l): l.items.contains { hasMarkdownFence($0.blocks) }
            case .container(let c): hasMarkdownFence(c.blocks)
            default: false
            }
        }
    }

    /// Whether `text` ends inside an open code fence (`isClosedCodeFence`, ChatMarkdown.tsx:474-496): a fence of
    /// three or more backticks or tildes opens, and only a line of the same character, at least as long, closes it.
    // ponytail: fences inside block quotes count as text; parse quote markers if replies stream diagrams in quotes
    public static func endsInOpenFence(_ text: String) -> Bool {
        // A megabyte answer asks on every update: one pass over the bytes, the same lines as the split below.
        text.utf8.withContiguousStorageIfAvailable(endsInOpenFence(bytes:)) ?? endsInOpenFence(characters: text)
    }

    static func endsInOpenFence(characters text: String) -> Bool {
        var open: (Character, Int)?
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard let c = trimmed.first, c == "`" || c == "~" else { continue }
            let run = trimmed.prefix { $0 == c }.count
            guard run >= 3 else { continue }
            if let (oc, ol) = open {
                if c == oc, run >= ol, trimmed.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" }) { open = nil }
            } else if c == "~" || !trimmed.dropFirst(run).contains("`") {
                open = (c, run)
            }
        }
        return open != nil
    }

    /// `endsInOpenFence` over UTF-8. Lines end at a lone `\n` or `\r`; a `\r\n` pair is one Character, which the split
    /// above doesn't treat as a separator, so neither does this. Fences, spaces and tabs are ASCII, so bytes compare as
    /// the Characters do.
    static func endsInOpenFence(bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t"), cr = UInt8(ascii: "\r"), lf = UInt8(ascii: "\n")
        let backtick = UInt8(ascii: "`"), tilde = UInt8(ascii: "~")
        var open: (UInt8, Int)?
        var start = 0
        let count = bytes.count
        while start <= count {
            var end = start
            while end < count {
                let b = bytes[end]
                if b == lf, end == 0 || bytes[end - 1] != cr { break }
                if b == cr, end + 1 >= count || bytes[end + 1] != lf { break }
                end += 1
            }
            var i = start
            while i < end, bytes[i] == space || bytes[i] == tab { i += 1 }
            if i < end, bytes[i] == backtick || bytes[i] == tilde {
                let c = bytes[i]
                var run = 0
                while i + run < end, bytes[i + run] == c { run += 1 }
                if run >= 3 {
                    let rest = (i + run)..<end
                    if let (oc, ol) = open {
                        if c == oc, run >= ol, rest.allSatisfy({ bytes[$0] == space || bytes[$0] == tab }) { open = nil }
                    } else if c == tilde || !rest.contains(where: { bytes[$0] == backtick }) {
                        open = (c, run)
                    }
                }
            }
            start = end + 1
        }
        return open != nil
    }

    private(set) var items: [Item] = []
    private(set) var controls: [Control] = []
    /// File chips in drawing order, for hit testing.
    public private(set) var fileChips: [FileChip] = []
    /// Context chips in drawing order, for hit testing.
    public private(set) var contextChips: [MarkdownContextChip] = []
    /// Web link areas, one per line a link touches.
    public private(set) var links: [(frame: CGRect, url: URL)] = []
    /// The y of each top-level block, so a streaming update can redraw from its first changed block down.
    public private(set) var blockTops: [CGFloat] = []
    /// Code block and wide table bodies that scroll sideways, in drawing order.
    private(set) var scrollers: [(index: Int, viewport: CGRect, contentWidth: CGFloat)] = []
    /// The remote images and rendered diagrams, in drawing order: the views `MarkdownView` places over them.
    private(set) var images: [Item] = []
    /// Where drawing starts for each top-level block: its first item, and the selection offset, file chip and context chip
    /// counts the items before it reach. A draw pass walks only the blocks its rect touches.
    private(set) var drawStarts: [(item: Int, selection: Int, chip: Int, context: Int)] = []

    /// What a later layout of the same message reuses: its top-level blocks, where the flow stood
    /// after each, and the inputs every block's layout depends on.
    fileprivate private(set) var rootBlocks: [MarkdownBlock] = []
    fileprivate private(set) var rootEnds: [RootEnd] = []
    private var reuseKey: ReuseKey?
    /// The root block drawn without syntax colors: the code block a streaming answer ends with.
    fileprivate var plainRoot: Int?
    fileprivate var rootBoxes: [Box] = []
    /// The text boxes this layout made or took over for the blocks it laid out itself. Only a
    /// layout that reused an earlier one keeps them: that is a streaming answer, whose next update
    /// lays out its last block again and takes the boxes whose input did not change.
    fileprivate private(set) var textBoxes: [TextBoxCache.Key: MarkdownTextBox] = [:]
    /// How many text boxes came from `reusing` instead of TextKit (tests).
    private(set) var reusedTextBoxes = 0
    /// The flow after one top-level block: the items and controls so far, the y below the block,
    /// its own bottom margin (before the root zeroes the last one) and the next code block index.
    fileprivate struct RootEnd { var items: Int; var controls: Int; var y: CGFloat; var bottom: CGFloat; var codeIndex: Int; var tableIndex: Int; var mathIndex = 0; var innerBottom: CGFloat = 0 }
    private struct ReuseKey: Equatable {
        var unwrapped: Set<Int>, wrapsCode: Bool, bodyColor: NSColor?, cwd: String?, diagrams: Diagrams?, contexts: MarkdownContextChips?, fileLabels: [String: String]
        var runsShell: Bool
        var body: MarkdownBody
        var toggledDetails: Set<Int>
        /// Only for a document with a themed `picture`, so other messages keep their layout across a theme change.
        var isDark: Bool?
    }

    /// Whether a raw `picture` with a dark or light source is anywhere in `blocks`.
    static func hasThemedImage(_ blocks: [MarkdownBlock]) -> Bool {
        func themed(_ runs: [InlineRun]) -> Bool { runs.contains { $0.extras?.darkImage != nil || $0.extras?.lightImage != nil } }
        return blocks.contains { block in
            switch block {
            case .container(let c):
                if case .image(_, _, let dark, let light) = c.kind, dark != nil || light != nil { return true }
                if case .details(let summary, _) = c.kind, themed(summary) { return true }
                return hasThemedImage(c.blocks)
            case .paragraph(let runs), .heading(_, let runs): return themed(runs)
            case .table(let t): return t.header.contains(where: themed) || t.rows.contains { $0.contains(where: themed) }
            case .blockquote(let c), .alert(_, let c): return hasThemedImage(c)
            case .list(let l): return l.items.contains { hasThemedImage($0.blocks) }
            default: return false
            }
        }
    }

    /// A `details` block's key in `toggledDetails`: its top-level block and its order among the `details` inside it.
    static func detailsKey(root: Int, ordinal: Int) -> Int { root << 16 | min(ordinal, 0xFFFF) }
    /// How many top-level blocks came from `reusing` instead of being laid out (tests).
    private(set) var reusedBlocks = 0

    /// `wrapsCode`: whether code blocks start wrapped (T3's `wordWrap` client setting, ChatMarkdown.tsx:555-557, 867).
    /// `unwrappedCode`: indices of code blocks whose wrap toggle flipped that. `bodyColor` replaces the
    /// 80% foreground of body text (user bubbles and plan cards draw at 100%). `cwd` anchors relative file
    /// paths (T3's `markdownCwd`: the thread's worktree or the project root); without it only absolute paths chip.
    /// `runsShell`: shell code blocks get "Run in terminal" (an assistant answer that finished, with a project).
    /// `reusing`: the layout of an earlier version of this message at the same width. Its leading
    /// top-level blocks that did not change keep their layout, so a streaming answer lays out only
    /// its last blocks per update.
    /// `streaming`: a code block the answer ends with may still be open, so it shows plain until text follows it or the
    /// answer settles. Coloring it again on every token cost work in proportion to the whole fence.
    /// `parallel`: off the main thread, a long message lays out its top-level blocks in chunks on every core. The result is
    /// the same layout. On the main thread it stays serial, because a chunk may wait for the main thread (`onMain`).
    static var parallelBlocksForTests: Int { Builder.parallelBlocks }

    /// An empty layout `height` tall: what a view shows while its real layout is made in the background.
    init(placeholderWidth width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }

    public init(document: MarkdownDocument, width: CGFloat, wrapsCode: Bool = true, unwrappedCode: Set<Int> = [], bodyColor: NSColor? = nil, cwd: String? = nil, windowsDrivePaths: Bool? = nil,
                home: String? = nil, diagrams: Diagrams? = nil, contexts: MarkdownContextChips? = nil, runsShell: Bool = false,
                streaming: Bool = false, reusing previous: MarkdownLayout? = nil, parallel: Bool = false,
                body: MarkdownBody = .chat, toggledDetails: Set<Int> = [], isDark: Bool = false,
                imageRoot: String? = nil, imageBase: String? = nil) {
        self.width = width
        if streaming, case .code = document.blocks.last { plainRoot = document.blocks.count - 1 }
        let files = FileChipResolver(document: document, cwd: cwd, windowsDrivePaths: windowsDrivePaths, home: home)
        var builder = Builder(unwrapped: unwrappedCode, wrapsCode: wrapsCode, files: files.isEmpty ? nil : files,
                              boxes: TextBoxCache(previous: previous?.width == width ? previous?.textBoxes : nil, records: previous != nil))
        builder.contexts = contexts
        builder.diagrams = diagrams
        builder.images = .init(root: imageRoot ?? cwd, base: imageBase, isDark: isDark)
        builder.runsShell = runsShell
        builder.plainRoot = plainRoot
        builder.body = body
        let key = ReuseKey(unwrapped: unwrappedCode, wrapsCode: wrapsCode, bodyColor: bodyColor, cwd: cwd, diagrams: diagrams, contexts: contexts, fileLabels: files.labelSuffixes,
                           runsShell: runsShell, body: body, toggledDetails: toggledDetails,
                           isDark: Self.hasThemedImage(document.blocks) ? isDark : nil)
        builder.toggledDetails = toggledDetails
        builder.isDark = isDark
        if let previous, previous.width == width, previous.reuseKey == key { builder.previous = previous }
        let color = bodyColor ?? MarkdownStyle.body
        if parallel, builder.previous == nil, !Thread.isMainThread, document.blocks.count >= Builder.parallelBlocks {
            builder.precomputed = builder.rootBoxes(document.blocks, width: width, context: .init(color: color))
        }
        let flow = builder.flow(document.blocks, width: width, context: .init(color: bodyColor ?? MarkdownStyle.body), root: true)
        builder.precomputed = nil
        reusedBlocks = builder.reusedBlocks
        rootBoxes = builder.rootBoxes
        reuseKey = key
        textBoxes = builder.boxes.made
        reusedTextBoxes = builder.boxes.hits
        rootBlocks = document.blocks
        rootEnds = builder.rootEnds
        items = MarkdownMathStyle.numberInlineScrolls(flow.items)
        controls = flow.controls
        for item in items {
            switch item {
            case .fileChip(let chip): fileChips.append(chip)
            case .contextChip(let chip): contextChips.append(chip)
            case .link(let r, let url): links.append((r, url))
            case .scroll(let index, let viewport, let width): scrollers.append((index, viewport, width))
            case .remoteImage, .image: images.append(item)
            default: break
            }
        }
        height = flow.height
        blockTops = builder.rootTops
        var selection = 0, chip = 0, context = 0, next = 0
        drawStarts.reserveCapacity(rootEnds.count)
        for end in rootEnds {
            drawStarts.append((next, selection, chip, context))
            for item in items[next..<end.items] {
                switch item {
                case .text(let box, _): selection += box.length + 1
                case .fileChip: chip += 1
                case .contextChip: context += 1
                default: break
                }
            }
            next = end.items
        }
    }

    /// The items a draw pass over `rect` needs, with the counts the items before them reach. Glyphs and rings reach 8 pt
    /// past their block.
    func drawRange(_ rect: CGRect) -> (items: Range<Int>, selection: Int, chip: Int, context: Int) {
        guard drawStarts.count == rootEnds.count, drawStarts.count == blockTops.count, !rootEnds.isEmpty else { return (items.indices, 0, 0, 0) }
        // The first block whose bottom reaches the rect, and the first after it whose top lies below it.
        var lo = 0, hi = rootEnds.count
        while lo < hi { let mid = (lo + hi) / 2; if rootEnds[mid].y + 8 < rect.minY { lo = mid + 1 } else { hi = mid } }
        let first = lo
        hi = rootEnds.count
        while lo < hi { let mid = (lo + hi) / 2; if blockTops[mid] - 8 <= rect.maxY { lo = mid + 1 } else { hi = mid } }
        let end = lo
        guard first < end else { return (0..<0, 0, 0, 0) }
        let start = drawStarts[first]
        return (start.item..<rootEnds[end - 1].items, start.selection, start.chip, start.context)
    }
}

// MARK: - Block layout

/// A laid-out block: CSS margins (to collapse with neighbours), its border-box height, and its
/// content relative to its top-left.
fileprivate struct Box {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    /// The part of `top` and `bottom` that comes from descendants (a loose list item's `<p>`), which
    /// `.chat-markdown > :first-child` and `:last-child` don't zero.
    var innerTop: CGFloat = 0
    var innerBottom: CGFloat = 0
    var height: CGFloat = 0
    var items: [MarkdownLayout.Item] = []
    var controls: [MarkdownLayout.Control] = []
    var baseline: CGFloat?

    mutating func add(_ other: Box, at p: CGPoint) {
        items += other.items.map { $0.moved(by: p) }
        controls += other.controls.map { var c = $0; c.frame = c.frame.offsetBy(dx: p.x, dy: p.y); return c }
        if baseline == nil, let b = other.baseline { baseline = b + p.y }
    }
}

private struct Context {
    var color: NSColor
    var ulDepth = 0
    var olDepth = 0
    /// A raw `align` around the block.
    var alignment: NSTextAlignment = .natural
    /// `li + li`: 0.25rem, and 0.35rem in footnotes (index.css:2356-2358).
    var itemGap = MarkdownStyle.itemGap
}

/// The code a block's Copy puts on the pasteboard: without the fence's trailing newline (MarkdownCodeBlock.tsx at
/// 4928, #37284).
enum MarkdownCodeCopy {
    static func text(_ code: String) -> String { code.hasSuffix("\n") ? String(code.utf8.dropLast()) ?? code : code }
}

private struct Builder {
    let unwrapped: Set<Int>
    let wrapsCode: Bool
    let files: FileChipResolver?
    var codeIndex = 0
    var tableIndex = 0
    /// Display formulas so far; each scrolls as `MarkdownMathStyle.scrollID(index)`.
    var mathIndex = 0
    var previous: MarkdownLayout?
    var rootBoxes: [Box] = []
    var reusedBlocks = 0
    var diagrams: MarkdownLayout.Diagrams?
    var contexts: MarkdownContextChips?
    var images = MarkdownStyle.ImageSources()
    var runsShell = false
    var plainRoot: Int?
    /// The code block being laid out is `plainRoot`.
    var drawsPlain = false
    var rootTops: [CGFloat] = []
    var rootEnds: [MarkdownLayout.RootEnd] = []
    /// The top-level block being laid out and how many `details` came before in it (`MarkdownLayout.detailsKey`).
    var rootIndex = 0
    var detailsOrdinal = 0
    /// The `details` whose open state the reader flipped from their `open` attribute.
    var toggledDetails: Set<Int> = []
    /// The view's appearance, which picks a `picture`'s dark or light source.
    var isDark = false

    var boxes: TextBoxCache
    /// Root boxes laid out ahead, with the code, table and display formula counts after each (`rootBoxes`).
    var precomputed: (boxes: [Box], ends: [(code: Int, table: Int, math: Int)])?

    /// The body text's size and line height (`text-sm leading-relaxed`, or a caller's `text-xs`).
    var body = MarkdownBody.chat

    init(unwrapped: Set<Int>, wrapsCode: Bool, files: FileChipResolver?, boxes: TextBoxCache) {
        self.unwrapped = unwrapped; self.wrapsCode = wrapsCode; self.files = files; self.boxes = boxes
    }

    /// Block children in normal flow. Margins between siblings collapse to the larger one; the first
    /// child's top and last child's bottom margin pass through to the parent (no border or padding
    /// stops them), except at the root, where T3 zeroes them (`.chat-markdown > :first-child`).
    /// Unchanged root blocks reuse their boxes.
    mutating func flow(_ blocks: [MarkdownBlock], width: CGFloat, context: Context, root: Bool = false, tight: Bool = false) -> Box {
        var out = Box()
        var y: CGFloat = 0
        var previousBottom: CGFloat?
        func canReuse(_ index: Int, _ code: Int, _ table: Int) -> Bool {
            guard root, let previous, index < previous.rootBlocks.count else { return false }
            let oldCode = index == 0 ? 0 : previous.rootEnds[index - 1].codeIndex
            let oldTable = index == 0 ? 0 : previous.rootEnds[index - 1].tableIndex
            let oldMath = index == 0 ? 0 : previous.rootEnds[index - 1].mathIndex
            guard code == oldCode, table == oldTable, mathIndex == oldMath, blocks[index] == previous.rootBlocks[index] else { return false }
            // A code block laid out plain while it was open gets its colors once text follows it.
            return !(index == previous.plainRoot && index != plainRoot)
        }
        var first = 0
        if root, let previous {
            while first < blocks.count, canReuse(first, codeIndex, tableIndex) {
                codeIndex = previous.rootEnds[first].codeIndex
                tableIndex = previous.rootEnds[first].tableIndex
                mathIndex = previous.rootEnds[first].mathIndex
                first += 1
            }
            if first > 0 {
                let end = previous.rootEnds[first - 1]
                out.items = Array(previous.items.prefix(end.items))
                out.controls = Array(previous.controls.prefix(end.controls))
                rootTops = Array(previous.blockTops.prefix(first))
                rootEnds = Array(previous.rootEnds.prefix(first))
                rootBoxes = Array(previous.rootBoxes.prefix(first))
                y = end.y
                previousBottom = end.bottom
                reusedBlocks = first
            }
        }
        for index in first..<blocks.count {
            var box: Box
            if root, let precomputed {
                box = precomputed.boxes[index]
                (codeIndex, tableIndex, mathIndex) = precomputed.ends[index]
            } else if canReuse(index, codeIndex, tableIndex), let previous {
                box = previous.rootBoxes[index]
                codeIndex = previous.rootEnds[index].codeIndex
                tableIndex = previous.rootEnds[index].tableIndex
                mathIndex = previous.rootEnds[index].mathIndex
                reusedBlocks += 1
            } else {
                drawsPlain = root && index == plainRoot
                if root { rootIndex = index; detailsOrdinal = 0 }
                box = layout(blocks[index], width: width, context: context, tight: tight)
                drawsPlain = false
            }
            if root { rootBoxes.append(box) }
            let ownBottom = box.bottom
            // The root zeroes its first and last child's own margins; a loose list item's `<p>` margin still shows.
            if root, index == 0 { y += box.innerTop; box.top = 0 }
            if root, index == blocks.count - 1 { box.bottom = 0 }
            if let previousBottom { y += max(previousBottom, box.top) } else { out.top = box.top }
            if root { rootTops.append(y) }
            out.add(box, at: CGPoint(x: 0, y: y))
            y += box.height
            previousBottom = box.bottom
            if root { rootEnds.append(.init(items: out.items.count, controls: out.controls.count, y: y, bottom: ownBottom, codeIndex: codeIndex, tableIndex: tableIndex, mathIndex: mathIndex, innerBottom: box.innerBottom)) }
        }
        out.bottom = previousBottom ?? 0
        out.height = y + (root ? rootEnds.last?.innerBottom ?? 0 : 0)
        return out
    }

    /// Messages with at least this many top-level blocks lay out in parallel chunks off the main thread.
    static let parallelBlocks = 48

    /// Lays out every root block at (0, 0) in parallel chunks. Each chunk starts from the code, table and display formula
    /// counts the blocks before it reach, which a cheap pass counts first. Nil when a chunk ends on other counts than
    /// the pass expected, and the caller lays out in series.
    func rootBoxes(_ blocks: [MarkdownBlock], width: CGFloat, context: Context) -> (boxes: [Box], ends: [(code: Int, table: Int, math: Int)])? {
        var code = 0, table = 0, math = 0
        func count(_ block: MarkdownBlock) {
            switch block {
            case .code: code += 1
            case .table: table += 1
            // Only a formula that typesets takes a scroll index (`displayMath`); this also warms the formula cache.
            case .math(let m): if MathRenderer.layout(m.tex, display: true, textSize: body.size) != nil { math += 1 }
            case .blockquote(let children), .alert(_, let children): children.forEach(count)
            case .list(let list): for item in list.items { item.blocks.forEach(count) }
            // A closed `details` counts its blocks too (`skipIndices`), so opening it moves no other block's index.
            case .container(let c): c.blocks.forEach(count)
            default: break
            }
        }
        var ends: [(code: Int, table: Int, math: Int)] = []
        ends.reserveCapacity(blocks.count)
        for block in blocks { count(block); ends.append((code, table, math)) }
        let chunks = min(blocks.count, ProcessInfo.processInfo.activeProcessorCount * 4)
        // Four workers: more of them hold the Objective-C runtime's locks often enough that the main thread's own layout
        // waits on them (a resize measured 100 to 180 ms stalls with eight on an M4).
        // ponytail: fixed at 4; tune with the large-reply stress test if layouts on many-core Macs feel slow to appear
        let workers = max(1, min(chunks, 4, ProcessInfo.processInfo.activeProcessorCount - 2))
        let template = self
        nonisolated(unsafe) var results = [[Box]?](repeating: nil, count: chunks)
        nonisolated(unsafe) var next = 0
        let lock = NSLock()
        nonisolated(unsafe) let appearance = NSAppearance.current ?? NSAppearance(named: .aqua)!
        let design = ThreadDesign.uses3814
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
          ThreadDesign.$layoutUses3814.withValue(design) {
          appearance.performAsCurrentDrawingAppearance {
          while true {
            let chunk: Int = lock.withLock { defer { next += 1 }; return next }
            guard chunk < chunks else { return }
            let range = (blocks.count * chunk / chunks)..<(blocks.count * (chunk + 1) / chunks)
            var builder = template
            builder.boxes = TextBoxCache(previous: nil, records: false)
            builder.previous = nil
            if range.lowerBound > 0 { (builder.codeIndex, builder.tableIndex, builder.mathIndex) = ends[range.lowerBound - 1] }
            var out: [Box] = []
            out.reserveCapacity(range.count)
            for index in range {
                builder.drawsPlain = index == builder.plainRoot
                builder.rootIndex = index; builder.detailsOrdinal = 0
                out.append(builder.layout(blocks[index], width: width, context: context, tight: false))
                builder.drawsPlain = false
                guard (builder.codeIndex, builder.tableIndex, builder.mathIndex) == ends[index] else { return }
            }
            lock.withLock { results[chunk] = out }
          }
          }
          }
        }
        var boxes: [Box] = []
        boxes.reserveCapacity(blocks.count)
        for chunk in results {
            guard let chunk else { return nil }
            boxes += chunk
        }
        return (boxes, ends)
    }

    /// Only the blocks that hold other blocks. A background thread has 512 KB of stack, so everything a nested block
    /// doesn't need lives in `leaf`, whose frame is gone before the next level.
    mutating func layout(_ block: MarkdownBlock, width: CGFloat, context: Context, tight: Bool) -> Box {
        switch block {
        case .list(let list): self.list(list, width: width, context: context)
        case .blockquote(let children): quote(children, width: width, context: context)
        case .alert(let kind, let children): alert(kind, children, width: width, context: context)
        case .container(let c): container(c, width: width, context: context, tight: tight)
        default: leaf(block, width: width, context: context, tight: tight)
        }
    }

    @inline(never)
    private mutating func quote(_ children: [MarkdownBlock], width: CGFloat, context: Context) -> Box {
        // 3669 keeps the quote in the surrounding text color and draws the bar in that color at 35%,
        // `color-mix(in srgb, currentcolor 35%, transparent)` (index.css:1982-1990, 1df9c32943).
        let indent: CGFloat = 2 + 12.8
        let content = flow(children, width: width - indent, context: context)
        for case .text(let t, _) in content.items {
            t.copyMarker = "> " + (t.copyMarker ?? "")
            t.copyCallout = t.copyCallout.map { "> " + $0 }
        }
        var box = Box(top: max(MarkdownStyle.blockMargin, content.top), bottom: max(MarkdownStyle.blockMargin, content.bottom), height: content.height)
        box.items.append(.box(CGRect(x: 0, y: 0, width: 2, height: content.height), fill: OKLab.mix(context.color, 0.35, .clear), border: nil, radius: 0))
        box.add(content, at: CGPoint(x: indent, y: 0))
        return box
    }

    @inline(never)
    private mutating func leaf(_ block: MarkdownBlock, width: CGFloat, context: Context, tight: Bool) -> Box {
        switch block {
        case .paragraph(let runs) where fileQuoteRecord(runs) != nil:
            var box = fileQuoteCard(fileQuoteRecord(runs)!, width: width)
            // `flex flex-col gap-2.5` around the body and each card (TimelineUserMessageRow.tsx:1444-1455).
            box.top = 10; box.bottom = 10
            return box
        case .paragraph(let runs) where runs.first?.link?.scheme == CodexDirectives.templateScheme && runs.allSatisfy({ $0.link == runs[0].link })
                                        && CodexDirectives.template(runs[0].link) != nil:
            return artifactTemplateCard(CodexDirectives.template(runs[0].link)!, width: width)
        case .paragraph(let runs) where runs.contains(where: { $0.link?.scheme == "t3-citation" || replyRecord($0.link) != nil }):
            var box = citationParagraph(runs, width: width, context: context)
            let m = tight ? 0 : MarkdownStyle.blockMargin
            box.top = m; box.bottom = m
            return box
        case .paragraph(let runs):
            var box = text(runs, width: width, size: body.size, weight: body.medium ? .medium : .regular, lineHeight: body.lineHeight,
                           color: context.color, alignment: context.alignment)
            // Tight list items hold their text inline, without a <p> and its margins.
            let m = tight ? 0 : MarkdownStyle.blockMargin
            box.top = m; box.bottom = m
            return box
        case .heading(let level, let runs):
            let size = MarkdownStyle.headingSizes[min(max(level, 1), 6) - 1]
            var box = text(runs, width: width, size: size, weight: .semibold, lineHeight: size * 1.3,
                           color: level == 6 ? MarkdownStyle.muted : MarkdownStyle.strong, alignment: context.alignment)
            box.top = MarkdownStyle.headingMargin.top
            box.bottom = MarkdownStyle.headingMargin.bottom
            for case .text(let t, _) in box.items { t.copyMarker = String(repeating: "#", count: min(max(level, 1), 6)) + " " }
            return box
        case .code(let language, let title, let code):
            let index = codeIndex
            codeIndex += 1
            // MarkdownMermaidCodeBlock.tsx:30, 42: a closed mermaid fence shows its diagram unless "Show code" is on;
            // the fence a reply is still writing shows code without the toggle.
            // An empty fence has no diagram, so it gets no toggle either (#52268).
            let mermaid = language.lowercased() == "mermaid" && diagrams?.enabled == true && diagrams?.openIndex != index
                && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if mermaid, let diagrams, !diagrams.showingCode.contains(index) {
                return diagramBlock(code: code, index: index, palette: diagrams.palette, width: width)
            }
            let markdownFence = diagrams?.markdownFences == true && ["markdown", "md"].contains(language.lowercased())
            if markdownFence, diagrams?.renderedMarkdown.contains(index) == true {
                return renderedMarkdownFence(language: language, title: title, code: code, index: index, width: width, context: context)
            }
            return codeBlock(language: language, title: title, code: code, width: width, wraps: wrapsCode != unwrapped.contains(index),
                             viewToggle: mermaid, markdownToggle: markdownFence, plain: drawsPlain,
                             textColor: Self.plainTextColor(language: language, context: context))
        case .table(let table):
            return self.table(table, width: width, context: context)
        case .rule:
            // Preflight's hr: a 1px top border in --border, no margin. Dark rules take --contrast-muted-foreground so they
            // show on dark bubbles (4928 index.css:2103-2109, #22367).
            return Box(height: 1, items: [.box(CGRect(x: 0, y: 0, width: width, height: 1), fill: MarkdownStyle.rule, border: nil, radius: 0)])
        case .image(let alt, let url):
            return image(alt: alt, url: url, width: width, context: context, tight: tight)
        case .math(let math):
            return displayMath(math, width: width, color: context.color)
        case .list, .blockquote, .alert, .container:
            return layout(block, width: width, context: context, tight: tight)
        }
    }

    /// A standalone image sits on the paragraph's baseline. Until it decodes it holds the loading slot,
    /// 16:9 and at most 30rem wide, and keeps it if it fails; once its size is known it takes its own box
    /// (ChatMarkdown.tsx:1386-1400). Workspace images keep a 1px frame (`rounded-lg border border-border/40`).
    /// `authored`: a raw `<img>`'s `width` and `height`, which size it as T3's `authoredSizeStyle` does, never past the column.
    mutating func image(alt: String, url: URL, width: CGFloat, context: Context, tight: Bool,
                        authored: (width: CGFloat?, height: CGFloat?) = (nil, nil)) -> Box {
        let strut = TextLine(NSAttributedString(string: " ", attributes: [.font: MarkdownStyle.font(body.size)]))
        let below = body.lineHeight - strut.baseline(top: 0, lineHeight: body.lineHeight)
        let source = images.source(url)
        if InlineAudioSource.isAudio(name: url.absoluteString) {
            return Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin, height: 76 + below,
                       items: [.remoteImage(url, alt, CGRect(x: 0, y: 0, width: min(576, width), height: 76))])
        }
        // T3 3814 ChatMarkdown.tsx:1408-1412: an arbitrary host-file embed is a file chip.
        if case .workspaceFile = source, ![FilePreviewKind.image, .video, .audio].contains(FilePreviewKind.of(url.path)) {
            return layout(.paragraph([InlineRun(text: url.lastPathComponent, link: url)]), width: width, context: context, tight: tight)
        }
        // An aligned `div` or `p` moves the image as it moves a line.
        func x(_ w: CGFloat) -> CGFloat {
            switch context.alignment {
            case .center: max(0, (width - w) / 2)
            case .right: max(0, width - w)
            default: 0
            }
        }
        let key = source.key
        let natural = onMain({ MarkdownImages.failed.contains(key) ? nil : MarkdownImages.sizes[key] })
        let border: CGFloat = source.framed ? 1 : 0
        if natural != nil, let size = MarkdownImages.boxSize(natural: natural, authored: authored, maxWidth: width, border: border) {
            let rect = CGRect(origin: CGPoint(x: x(size.width), y: 0), size: size)
            var items: [MarkdownLayout.Item] = []
            if source.framed { items.append(.box(rect, fill: nil, border: Themed.color(\.border, 0.4), radius: 10)) }
            items.append(.remoteImage(url, alt, rect.insetBy(dx: border, dy: border)))
            return Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin, height: size.height + below, items: items)
        }
        let slot = MarkdownImages.slotSize(authored: authored, maxWidth: width)
        let rect = CGRect(origin: CGPoint(x: x(slot.width), y: 0), size: slot)
        return Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin, height: slot.height + below,
                   items: [.box(rect, fill: Themed.color(\.muted, 0.6), border: Themed.color(\.border, 0.4), radius: 10), .remoteImage(url, alt, rect)])
    }

    /// Raw HTML's containers. A `details` is keyed by its top-level block and its order inside it, which stay put while a
    /// reply streams and in a chunked layout.
    mutating func container(_ c: MarkdownContainer, width: CGFloat, context: Context, tight: Bool) -> Box {
        switch c.kind {
        case .plain:
            var box = flow(c.blocks, width: width, context: context, tight: true)
            box.top = 0; box.bottom = 0
            return box
        case .align(let alignment):
            var inner = context
            inner.alignment = switch alignment {
            case .center: .center
            case .right: .right
            default: .left
            }
            return flow(c.blocks, width: width, context: inner, tight: tight)
        case .details(let summary, let open):
            let key = MarkdownLayout.detailsKey(root: rootIndex, ordinal: detailsOrdinal)
            detailsOrdinal += 1
            return details(summary: summary, blocks: c.blocks, open: open != toggledDetails.contains(key), key: key, width: width, context: context)
        case .footnotes:
            return footnotes(c.blocks, width: width, context: context)
        case .image(let w, let h, let dark, let light):
            guard case .image(let alt, let url)? = c.blocks.first else { return flow(c.blocks, width: width, context: context, tight: tight) }
            let themed = isDark ? dark : light
            return image(alt: alt, url: themed ?? url, width: width, context: context, tight: tight,
                         authored: (w.map { CGFloat($0) }, h.map { CGFloat($0) }))
        }
    }

    /// `MarkdownDetails` (6316 components/chat/MarkdownDetails.tsx:50-125): `my-2 border-y border-border/60`, a full-width
    /// trigger `py-2 gap-2` with a 16pt chevron in muted and the summary in `text-sm font-medium text-foreground`, and while
    /// open the content at `ps-6 pb-3` in 90% foreground. The whole trigger row toggles it.
    mutating func details(summary: [InlineRun], blocks: [MarkdownBlock], open: Bool, key: Int, width: CGFloat, context: Context) -> Box {
        let border = Themed.color(\.border, 0.6)
        let size = MarkdownStyle.fontSize, lineHeight = 20 * FontRuntime.interfaceScale
        var box = Box(top: 8, bottom: 8)
        let label = text(summary, width: max(1, width - 24), size: size, weight: .medium, lineHeight: lineHeight, color: MarkdownStyle.strong)
        let rowHeight = max(16, label.height)
        var y: CGFloat = 1
        let row = CGRect(x: 0, y: y, width: width, height: rowHeight + 16)
        box.items.append(.icon(open ? .chevronDown : .chevronRight, CGRect(x: 0, y: y + 8 + (rowHeight - 16) / 2, width: 16, height: 16), MarkdownStyle.muted))
        box.add(label, at: CGPoint(x: 24, y: y + 8 + (rowHeight - label.height) / 2))
        // `candy-details:` never leaves the view: `MarkdownView` toggles the block instead of opening it.
        box.items.append(.link(row, URL(string: "candy-details:\(key)")!))
        y = row.maxY
        if open {
            var inner = context
            inner.color = OKLab.mix(MarkdownStyle.strong, 0.9, .clear)
            let content = flow(blocks, width: max(1, width - 24), context: inner)
            y += content.top
            box.add(content, at: CGPoint(x: 24, y: y))
            y += content.height + content.bottom + 12
        } else {
            skipIndices(blocks)
        }
        box.items.insert(.box(CGRect(x: 0, y: 0, width: width, height: 1), fill: border, border: nil, radius: 0), at: 0)
        box.items.insert(.box(CGRect(x: 0, y: y, width: width, height: 1), fill: border, border: nil, radius: 0), at: 1)
        box.height = y + 1
        box.baseline = nil
        return box
    }

    /// Moves the code, table and formula counters past blocks a closed `details` hides, as `rootBoxes` counts them.
    mutating func skipIndices(_ blocks: [MarkdownBlock]) {
        for block in blocks {
            switch block {
            case .code: codeIndex += 1
            case .table: tableIndex += 1
            case .math(let m): if MathRenderer.layout(m.tex, display: true, textSize: body.size) != nil { mathIndex += 1 }
            case .blockquote(let children), .alert(_, let children): skipIndices(children)
            case .list(let list): for item in list.items { skipIndices(item.blocks) }
            case .container(let c):
                if case .details = c.kind { detailsOrdinal += 1 }
                skipIndices(c.blocks)
            default: break
            }
        }
    }

    /// `section[data-footnotes]` (index.css:2344-2358): 20pt above, a 1px `--contrast-border` rule, 12pt below it, then the
    /// list in 12pt muted text with 5.6pt between items. The "Footnotes" heading is `sr-only`, so nothing draws for it.
    mutating func footnotes(_ blocks: [MarkdownBlock], width: CGFloat, context: Context) -> Box {
        var inner = context
        inner.color = MarkdownStyle.muted
        inner.itemGap = 5.6
        let saved = body
        body = MarkdownBody(size: 12, lineHeight: 12 * 1.625 * FontRuntime.interfaceScale)
        let content = flow(blocks, width: width, context: inner)
        body = saved
        // Each note copies as its definition (markdown-clipboard.ts:611-619).
        for case .text(let t, _) in content.items {
            guard let id = t.anchors().first?.id, id.hasPrefix("user-content-user-content-fn-") else { continue }
            let label = id.dropFirst("user-content-user-content-fn-".count)
            t.copyMarker = "[^\(label.removingPercentEncoding ?? String(label))]: "
            t.copyListItem = false
        }
        var box = Box(top: 20, bottom: 0)
        box.items.append(.box(CGRect(x: 0, y: 0, width: width, height: 1), fill: Themed.color(\.contrastBorder), border: nil, radius: 0))
        // `ol { margin: 0 }`: the list's own margin is gone, so the content starts right under the padding.
        box.add(content, at: CGPoint(x: 0, y: 13))
        box.height = 13 + content.height
        return box
    }

    /// A display formula, centered, scrolling sideways when wider than `width` (MarkdownMath.tsx:20-58). A formula stage 1
    /// can't typeset shows its TeX as inline code, one chip per source line.
    mutating func displayMath(_ math: MarkdownMath, width: CGFloat, color: NSColor) -> Box {
        let size = body.size, font = MarkdownStyle.font(size)
        guard let layout = MathRenderer.layout(math.tex, display: true, textSize: size) else {
            var runs: [InlineRun] = []
            for (i, line) in math.copySource.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if i > 0 { runs.append(InlineRun(text: "\n", isBreak: true)) }
                if !line.isEmpty { runs.append(InlineRun(text: String(line), code: true)) }
            }
            var box = text(runs, width: width, size: size, lineHeight: body.lineHeight, color: color)
            box.top = MarkdownStyle.blockMargin; box.bottom = MarkdownStyle.blockMargin
            return box
        }
        let index = mathIndex
        mathIndex += 1
        // The SVG is `display:block; margin:1em auto` in its em (index.css:2352-2354), so no line box: the block is the
        // formula's own box plus an em above and below.
        let em = size * MathRenderer.scale
        let above = em + layout.height, below = layout.depth + em
        let pad = MarkdownMathStyle.padX, padY = MarkdownMathStyle.padY
        // A `\tag` sits at the right edge; the formula stays centered, so the content reserves the tag's width on both sides.
        let tagRoom = layout.tag.map { $0.width + 0.5 * size * MathRenderer.scale } ?? 0
        let contentWidth = layout.width + 2 * pad + 2 * tagRoom
        let overflows = contentWidth > width + 1.0 / 64
        let height = padY + above + below + padY + (overflows ? MarkdownMathStyle.scrollbar : 0)
        var box = Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin, height: height, baseline: padY + above)
        let x = overflows ? pad + tagRoom : (width - layout.width) / 2
        // One no-break space as wide as the formula carries selection, copy (its TeX) and find; the `.math` item draws it.
        let placeholder = NSAttributedString(string: "\u{00A0}", attributes: [
            .font: font, .kern: layout.width - MarkdownStyle.noBreakSpaceWidth(font), .markdownMath: true, .markdownFindText: math.tex, .markdownCopyText: math.copySource])
        let textBox = boxes.make(placeholder, width: max(width, contentWidth), lineHeight: above + below, strut: font, wraps: false)
        let viewport = CGRect(x: 0, y: 0, width: width, height: height)
        if overflows { box.items.append(.scroll(codeIndex: MarkdownMathStyle.scrollID(index), viewport: viewport, contentWidth: contentWidth)) }
        box.items.append(.text(textBox, CGPoint(x: x, y: padY)))
        box.items.append(.math(layout, CGPoint(x: x, y: padY + above), color, clip: nil))
        if let tag = layout.tag { box.items.append(.math(tag, CGPoint(x: max(width, contentWidth) - pad - tag.width, y: padY + above), color, clip: nil)) }
        if overflows { box.items.append(.endClip) }
        return box
    }

    func text(_ runs: [InlineRun], width: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, lineHeight: CGFloat,
              color: NSColor, alignment: NSTextAlignment = .natural, headIndent: CGFloat = 0, firstLineIndent: CGFloat? = nil,
              findable: Bool = true, cardCopy: String? = nil) -> Box {
        var images = images
        images.maxWidth = width
        let inline = MarkdownStyle.inline(runs, size: size, weight: weight, color: color, alignment: alignment,
                                          headIndent: headIndent, firstLineIndent: firstLineIndent, files: files, contexts: contexts,
                                          images: images, maxChipWidth: width, findable: findable)
        let parent = MarkdownStyle.font(size, weight: weight)
        var string = inline.string
        if let cardCopy {
            let marked = NSMutableAttributedString(attributedString: string)
            marked.addAttributes([.markdownCopyText: cardCopy, .markdownCopyCard: true], range: NSRange(location: 0, length: marked.length))
            string = marked
        }
        let textBox = boxes.make(string, width: width, lineHeight: lineHeight, strut: parent,
                                 chipRanges: inline.code, chipFont: DSFont.mono(MarkdownStyle.chipFontSize),
                                 inlineBoxes: MarkdownMathStyle.inlineBoxes(inline, parent: parent, lineHeight: lineHeight))
        var box = Box(height: textBox.height, baseline: textBox.firstBaseline)
        box.items += MarkdownMathStyle.items(inline, in: textBox, parent: parent, color: color)
        box.items += Self.images(inline, in: textBox)
        for chip in textBox.chips {
            box.items.append(.box(chip, fill: ThreadDesign.inlineCodeFill, border: nil, radius: MarkdownStyle.chipRadius))
        }
        box.items += Self.fileChips(inline, in: textBox, size: size, weight: weight)
        box.items += Self.contextChips(inline, in: textBox, size: size, weight: weight)
        box.items += Self.links(inline, in: textBox, lineHeight: lineHeight, size: size)
        box.items.append(.text(textBox, .zero))
        return box
    }

    /// Each picture of running text on its line's baseline, with its link over it.
    static func images(_ inline: MarkdownStyle.Inline, in textBox: MarkdownTextBox) -> [MarkdownLayout.Item] {
        inline.images.flatMap { image -> [MarkdownLayout.Item] in
            guard let span = textBox.spans(image.range).first else { return [] }
            let rect = CGRect(origin: CGPoint(x: span.x0, y: span.baseline - image.above), size: image.size)
            var items: [MarkdownLayout.Item] = []
            if let label = image.unavailable {
                items = [.box(rect, fill: Themed.color(\.muted, 0.4), border: Themed.color(\.border, 0.4), radius: 8),
                         .icon(.triangleAlert, CGRect(x: rect.minX + 9, y: rect.minY + 6, width: 14, height: 14), Themed.color(\.mutedForeground)),
                         .glyphs(label, baselineRight: CGPoint(x: rect.maxX - 9, y: span.baseline))]
            } else {
                if image.slot { items.append(.box(rect, fill: Themed.color(\.muted, 0.6), border: Themed.color(\.border, 0.4), radius: 10)) }
                if image.framed { items.append(.box(rect, fill: nil, border: Themed.color(\.border, 0.4), radius: 10)) }
                items.append(.remoteImage(image.url, image.alt, image.framed ? rect.insetBy(dx: 1, dy: 1) : rect))
            }
            if let link = image.link { items.append(.link(rect, link)) }
            return items
        }
    }

    /// Each favicon in its reserved space: `ms-[0.25em]`, 14px square, `vertical-align: -0.125em`.
    static func favicons(_ favicons: [(range: NSRange, host: String)], in textBox: MarkdownTextBox, size: CGFloat) -> [MarkdownLayout.Item] {
        favicons.compactMap { favicon in
            guard let span = textBox.spans(favicon.range).first else { return nil }
            return .favicon(favicon.host, CGRect(x: span.x0 + 0.25 * size, y: span.baseline + 0.125 * size - 14, width: 14, height: 14))
        }
    }

    /// Link areas, and the favicon at the start of each external link from the same spans (spans cost a CTLine per line).
    static func links(_ inline: MarkdownStyle.Inline, in textBox: MarkdownTextBox, lineHeight: CGFloat, size: CGFloat) -> [MarkdownLayout.Item] {
        // A favicon whose link opens with a picture stands apart from the link's text.
        let alone = inline.favicons.filter { f in !inline.links.contains { $0.range.location == f.range.location } }
        return favicons(alone, in: textBox, size: size) + inline.links.flatMap { link in
            let spans = textBox.spans(link.range)
            var items = spans.map { span in
                MarkdownLayout.Item.link(CGRect(x: span.x0, y: span.baseline - lineHeight * 0.75, width: span.x1 - span.x0, height: lineHeight), link.url)
            }
            if let favicon = inline.favicons.first(where: { $0.range.location == link.range.location }), let span = spans.first {
                items.append(.favicon(favicon.host, CGRect(x: span.x0 + 0.25 * size, y: span.baseline + 0.125 * size - 14, width: 14, height: 14)))
            }
            return items
        }
    }

    /// Each context chip at its placeholder; default chips share the surrounding text baseline.
    static func contextChips(_ inline: MarkdownStyle.Inline, in textBox: MarkdownTextBox, size: CGFloat, weight: NSFont.Weight) -> [MarkdownLayout.Item] {
        let top = FileChipStyle.top(parent: MarkdownStyle.font(size, weight: weight), size: size)
        return inline.contexts.compactMap { entry in
            guard let span = textBox.spans(entry.range).first else { return nil }
            var chip = entry.chip
            chip.frame.origin = CGPoint(x: span.x0, y: span.baseline + top)
            if ThreadDesign.uses3814, chip.look.kind == .image {
                // ContextChip's image variant adds a 1px border around its normal line box.
                // Keep that border above the label baseline (contextChipParts.tsx:168-176).
                let font = MarkdownStyle.font(size, weight: .medium)
                chip.frame.size.height = ceil(font.ascender - font.descender) + 2
                chip.frame.origin.y -= 1
            }
            return .contextChip(chip)
        }
    }

    static func fileChips(_ inline: MarkdownStyle.Inline, in textBox: MarkdownTextBox, size: CGFloat, weight: NSFont.Weight) -> [MarkdownLayout.Item] {
        let parent = MarkdownStyle.font(size, weight: weight)
        let top = FileChipStyle.top(parent: parent, size: size), height = FileChipStyle.height(size)
        let em = FileChipStyle.em(size), iconSize = ThreadDesign.uses3814 ? size : 1.17 * em
        return inline.files.compactMap { file in
            guard let span = textBox.spans(file.range).first else { return nil }
            let frame = CGRect(x: span.x0, y: span.baseline + top, width: span.x1 - span.x0, height: height)
            let icon = CGRect(x: frame.minX + (ThreadDesign.uses3814 ? 0 : 1 + 0.5 * em), y: frame.midY - iconSize / 2, width: iconSize, height: iconSize)
            return .fileChip(FileChip(frame: frame, icon: icon, meta: file.meta, label: file.label))
        }
    }

    // MARK: Lists

    mutating func list(_ list: MarkdownList, width: CGFloat, context: Context) -> Box {
        var inner = context
        if list.ordered { inner.olDepth += 1 } else { inner.ulDepth += 1 }
        let body = MarkdownStyle.font(self.body.size)
        // ChatMarkdown widens an ordered list's gutter to (digits + 2)ch when markers need two or more digits.
        var gutter = MarkdownStyle.listGutter
        if list.ordered {
            // `orderedListGutterStyle` over the item values (4928 ChatMarkdown.tsx, #33820).
            let digits = list.items.indices.map { String(list.items[$0].number ?? list.start + $0).count }.max() ?? String(list.start).count
            if digits > 1 { gutter = CGFloat(digits + 2) * TextLine(NSAttributedString(string: "0", attributes: [.font: body])).width }
        }
        var out = Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin)
        var y: CGFloat = 0
        var previousBottom: CGFloat?
        for (index, item) in list.items.enumerated() {
            var content: Box
            if let checked = item.task {
                content = taskItem(item, checked: checked, width: width - gutter, gutter: gutter, context: inner, tight: !list.loose)
            } else {
                // A loose list's items hold their text in a `<p>`, whose margins collapse with `li + li`.
                content = flow(item.blocks, width: width - gutter, context: inner, tight: !list.loose)
            }
            // `li + li { margin-top: 0.25rem }`, collapsing with whatever the item's first child brings.
            content.top = max(index == 0 ? 0 : context.itemGap, content.top)
            if let previousBottom { y += max(previousBottom, content.top) } else { out.top = max(out.top, content.top); out.innerTop = content.top }
            if item.task == nil, !list.ordered, let baseline = content.baseline {
                // Blink's ListMarker: a bullet (ascent * 2/3 + 1) / 2 device px wide, its top 3(ascent - ascent * 2/3) / 2
                // below the ascent line, its right edge 8px before the content (measured).
                // ponytail: device pixels at 2x, like TextLine.baseline
                let ascent = Int((body.ascender * 2).rounded())
                let size = CGFloat((ascent * 2 / 3 + 1) / 2) / 2
                let top = y + baseline - CGFloat(ascent - 3 * (ascent - ascent * 2 / 3) / 2) / 2
                out.items.append(.symbol(min(inner.ulDepth, 3) - 1, CGRect(x: gutter - 8 - size, y: top, width: size, height: size), context.color))
            } else if item.task == nil, let baseline = content.baseline {
                let marker = NSAttributedString(string: markerText(list, index: index, number: item.number, context: inner), attributes: [
                    .font: list.ordered ? NSFont.monospacedDigitSystemFont(ofSize: self.body.size, weight: .regular) : body,
                    .foregroundColor: context.color])
                out.items.append(.glyphs(marker, baselineRight: CGPoint(x: gutter, y: y + baseline)))
            }
            // A copy across items keeps each item's marker: `1. ` or `- `, then `[x] ` for a task, and nested items
            // indent after their parent's bullet (markdown-clipboard.ts:129-152, #39150).
            // CommonMark markers stop at nine digits and only the first sets the numbering, so items counted on
            // from a valid marker stay at the limit instead of turning into paragraph text (#46625).
            let counted = list.start + index
            let shown = item.number ?? counted
            let number = index > 0 && list.start <= 999_999_999 ? min(shown, 999_999_999) : shown
            let bullet = list.ordered ? "\(number). " : "- "
            var first = true
            for case .text(let box, _) in content.items {
                box.copyListItem = true
                if first {
                    box.copyMarker = bullet + (item.task.map { $0 ? "[x] " : "[ ] " } ?? "")
                    first = false
                } else {
                    // A later block of the item indents under its text (#54109, #54831).
                    box.copyMarker = String(repeating: " ", count: bullet.count) + (box.copyMarker ?? "")
                }
            }
            out.add(content, at: CGPoint(x: gutter, y: y))
            y += content.height
            previousBottom = content.bottom
        }
        out.bottom = max(out.bottom, previousBottom ?? 0)
        out.innerBottom = previousBottom ?? 0
        out.height = y
        return out
    }

    /// The marker text Chromium paints outside the item: the counter or symbol plus a space.
    func markerText(_ list: MarkdownList, index: Int, number: Int? = nil, context: Context) -> String {
        guard list.ordered else { return ["\u{2022} ", "\u{25E6} ", "\u{25AA} "][min(context.ulDepth, 3) - 1] }
        let n = number ?? list.start + index
        switch list.decimal ? 1 : context.olDepth {
        case 1: return "\(n). "
        case 2: return "\(Self.alpha(n)). "
        default: return "\(Self.roman(n)). "
        }
    }

    static func alpha(_ n: Int) -> String {
        var n = n, s = ""
        while n > 0 { n -= 1; s = String(UnicodeScalar(UInt8(97 + n % 26))) + s; n /= 26 }
        return s
    }

    static func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"),
                                      (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
        var n = n, s = ""
        for (value, numeral) in table { while n >= value { s += numeral; n -= value } }
        return s
    }

    /// A task item: the disabled checkbox sits inline where the bullet would be
    /// (`margin: 0 0.35em 0.15em calc(-1 * var(--list-gutter))`, `vertical-align: middle`), then a space.
    /// In a loose list the checkbox and text sit in a `<p>` whose margins collapse with `li + li`, as other items' do.
    mutating func taskItem(_ item: MarkdownListItem, checked: Bool, width: CGFloat, gutter: CGFloat, context: Context, tight: Bool) -> Box {
        let body = MarkdownStyle.font(self.body.size)
        let space = TextLine(NSAttributedString(string: " ", attributes: [.font: body])).width
        let lead = -gutter + 13 + 0.35 * self.body.size + space
        var blocks = item.blocks
        var box: Box
        if case .paragraph(let runs)? = blocks.first {
            blocks.removeFirst()
            // The first line starts after the box; the text box spans the full gutter so wrapped lines align.
            let first = text(runs, width: width + gutter, size: self.body.size, lineHeight: self.body.lineHeight,
                             color: context.color, headIndent: gutter, firstLineIndent: gutter + lead)
            box = Box()
            box.add(first, at: CGPoint(x: -gutter, y: 0))
            box.height = first.height
            let margin = tight ? 0 : MarkdownStyle.blockMargin
            box.top = margin; box.bottom = margin
            let rest = flow(blocks, width: width, context: context, tight: tight)
            if !blocks.isEmpty {
                let gap = max(margin, rest.top)
                box.add(rest, at: CGPoint(x: 0, y: box.height + gap)); box.height += gap + rest.height
                if !tight { box.bottom = rest.bottom }
            }
        } else {
            box = flow(blocks, width: width, context: context, tight: tight)
        }
        // vertical-align: middle puts the margin box's middle at baseline - x-height / 2.
        let baseline = box.baseline ?? TextLine(NSAttributedString(string: " ", attributes: [.font: body])).baseline(top: 0, lineHeight: self.body.lineHeight)
        let marginBox = 13 + 0.15 * self.body.size
        let top = baseline - body.xHeight / 2 - marginBox / 2
        box.items.insert(.checkbox(CGRect(x: -gutter, y: top, width: 13, height: 13), checked: checked), at: 0)
        return box
    }

    // MARK: Alerts

    mutating func alert(_ kind: MarkdownAlertKind, _ children: [MarkdownBlock], width: CGFloat, context: Context) -> Box {
        // Insight: `border-info` and `text-info`, both --info, blue-500 (4928 ChatMarkdown.tsx:374-382, index.css:1157).
        let (label, icon, border, light, dark): (String, IconName, String, String, String) = switch kind {
        case .insight: ("Insight", .star, "blue-500", "blue-500", "blue-500")
        case .note: ("Note", .info, "blue-500", "blue-600", "blue-400")
        case .tip: ("Tip", .lightbulb, "emerald-500", "emerald-600", "emerald-400")
        case .important: ("Important", .messageSquareWarning, "purple-500", "purple-600", "purple-400")
        case .warning: ("Warning", .triangleAlert, "amber-500", "amber-600", "amber-500")
        case .caution: ("Caution", .octagonAlert, "red-500", "red-600", "red-400")
        }
        let indent: CGFloat = 2 + 12
        // Redesign keeps color for the accent and the states that need the user: Note, Insight, Tip and Important
        // take the accent, Warning and Caution the warning and error colors (round-0 review, X3).
        let redesignColor: NSColor? = switch kind {
        case _ where !ThreadDesign.redesign: nil
        case .warning: Themed.color(\.warning)
        case .caution: Themed.color(\.destructive)
        default: Themed.color(\.primary)
        }
        let titleColor = redesignColor ?? Themed.base(light, dark: dark)
        // Title: a flex <p> (so 10.4px margins) with a 14px icon, a 6px gap and the medium-weight label.
        // Find skips the title (`data-thread-find-ignore`, ChatMarkdown.tsx:2837).
        var title = text([InlineRun(text: label)], width: width - indent - 14 - 6, size: body.size, weight: .medium,
                         lineHeight: body.lineHeight, color: titleColor, findable: false)
        title.items = title.items.map { $0.moved(by: CGPoint(x: 14 + 6, y: 0)) }
        title.items.append(.icon(icon, CGRect(x: 0, y: (body.lineHeight - 14) / 2, width: 14, height: 14), titleColor))
        title.top = MarkdownStyle.blockMargin
        title.bottom = MarkdownStyle.blockMargin
        var titleAndBody = Box()
        let body = flow(children, width: width - indent, context: context)
        // A copy inside the callout keeps it: its quote, and `> [!NOTE]` before the first block (markdown-clipboard.ts, #56477).
        // ponytail: an Insight copies as its quoted body; write its `★ Insight` rules if a paste needs them
        let callout = kind == .insight ? nil : "> [!\(kind.rawValue.uppercased())]"
        for case .text(let t, _) in title.items where callout != nil {
            (t.copyMarker, t.copyCallout, t.copyCalloutTitle) = ("> ", callout, true)
        }
        for case .text(let t, _) in body.items {
            t.copyMarker = "> " + (t.copyMarker ?? "")
            t.copyCallout = t.copyCallout.map { "> " + $0 } ?? callout
        }
        titleAndBody.add(title, at: .zero)
        let gap = children.isEmpty ? 0 : max(title.bottom, body.top)
        titleAndBody.add(body, at: CGPoint(x: 0, y: title.height + gap))
        titleAndBody.height = title.height + (children.isEmpty ? 0 : gap + body.height)
        // `my-1 border-l-2 pl-3`: 4px margins that collapse with the children's.
        var box = Box(top: max(4, title.top), bottom: max(4, children.isEmpty ? title.bottom : body.bottom), height: titleAndBody.height)
        // The root zeroes the alert's own margin, but its last paragraph's margin still collapses through it
        // (index.css:1869-1881). The assistant meta gap then collapses with that margin too.
        if ThreadDesign.uses3814 { box.innerBottom = children.isEmpty ? title.bottom : body.bottom }
        box.items.append(.box(CGRect(x: 0, y: 0, width: 2, height: titleAndBody.height), fill: redesignColor ?? Themed.base(border, kind == .insight ? 1 : 0.7), border: nil, radius: 0))
        box.add(titleAndBody, at: CGPoint(x: indent, y: 0))
        return box
    }

    /// A code block's text with its token colors. Neither depends on the width or the appearance (the colors are
    /// dynamic), so long blocks keep theirs: a window resize or reopening the thread lays out again without lexing
    /// again. Lexing an 18,000 line block took 0.1 s of every layout.
    /// The last 256 blocks of 2,000 UTF-16 units or more, FIFO, and at most `coloredCodeUnitLimit` units in all. 16
    /// blocks thrashed: a thread with more long blocks than that re-lexed every one on every layout and pinned the main
    /// thread. The newest block always stays, so one block over the limit still lexes once.
    // ponytail: FIFO by count and total length, LRU if a long thread's blocks evict each other in profiles
    nonisolated(unsafe) private static var coloredCodeCache: [ColoredCodeKey: NSAttributedString] = [:]
    nonisolated(unsafe) fileprivate static var coloredCodeOrder: [ColoredCodeKey] = []
    nonisolated(unsafe) fileprivate static var coloredCodeUnits = 0
    /// A cached unit holds about 3.4 bytes (the key's string, the attributed copy and its color runs; 5.6 MB for
    /// 1.67M units of Swift), so this is about 14 MB: five 18,000 line blocks, or 256 blocks of 15,000 units. By
    /// count alone, 256 such long blocks could hold 700 MB.
    static let coloredCodeUnitLimit = 4_000_000
    fileprivate static let coloredCodeLock = NSLock()
    nonisolated(unsafe) private static var italics: [NSFont: NSFont] = [:]
    struct ColoredCodeKey: Hashable { var code: String; var language: String; var font: NSFont }

    /// `plain` skips the tokens and the cache: an open code block of a streaming answer changes with every token.
    static func coloredCode(_ code: String, language: String, font: NSFont, plain: Bool = false, color: NSColor? = nil) -> NSAttributedString {
        let cached = !plain && code.utf16.count >= 2_000
        let key = ColoredCodeKey(code: code, language: language, font: font)
        if cached, let hit = coloredCodeLock.withLock({ coloredCodeCache[key] }) { return hit }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = []
        // Chromium's default tab-size is 8 spaces.
        paragraph.defaultTabInterval = 8 * TextLine(NSAttributedString(string: " ", attributes: [.font: font])).width
        paragraph.tabStops = []
        // The paragraph style goes in before the tokens split the string into runs: added after, it rebuilt
        // every run's attributes, 0.1 s for an 18,000 line block.
        let string = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: color ?? CodeTokenKind.plain.markdownColor,
                                                                          .paragraphStyle: paragraph])
        // ponytail: NSFontManager off the main thread, under a lock and once per font; fall back to descriptor traits if it ever asserts
        let italic = coloredCodeLock.withLock {
            if let hit = italics[font] { return hit }
            let made = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            italics[font] = made
            return made
        }
        for token in plain ? [] : CodeHighlighter.tokens(CodeHighlighter.highlightedPrefix(code), language: language) {
            string.addAttribute(.foregroundColor, value: token.kind.markdownColor, range: token.range)
            if token.kind == .emphasis { string.addAttribute(.font, value: italic, range: token.range) }
        }
        guard cached else { return string }
        let frozen = string.copy() as! NSAttributedString
        coloredCodeLock.withLock {
            if coloredCodeCache.updateValue(frozen, forKey: key) == nil { coloredCodeOrder.append(key); coloredCodeUnits += key.code.utf16.count }
            let drop = MarkdownLayout.coloredCodeEvictions(oldestFirst: coloredCodeOrder.lazy.map { $0.code.utf16.count }, units: coloredCodeUnits)
            for old in coloredCodeOrder.prefix(drop) {
                coloredCodeCache[old] = nil
                coloredCodeUnits -= old.code.utf16.count
            }
            coloredCodeOrder.removeFirst(drop)
        }
        return frozen
    }

    // MARK: Quote cards

    /// The `response` record a `t3-context://` link names, when the message carries it.
    func replyRecord(_ url: URL?) -> JSONValue? {
        guard let url, url.scheme == "t3-context", let contexts, let parsed = ComposerContext.parseHref(url.absoluteString),
              parsed.kind == "response", let record = contexts.records[parsed.contextId], record["kind"]?.stringValue == "response" else { return nil }
        return record
    }

    /// A paragraph holding `t3-citation://` links: each is a block card (`AssistantCitationEmbed`, 4928
    /// chat/AssistantCitationChip.tsx:60-154, ChatMarkdown.tsx `a`, #34181). A card that doesn't start or end its block
    /// keeps `0.65rem` from the text beside it.
    mutating func citationParagraph(_ runs: [InlineRun], width: CGFloat, context: Context) -> Box {
        enum Piece { case text([InlineRun]), card(ThreadAssistantCitation, URL), reply(JSONValue, ThreadAssistantCitation, URL) }
        var pieces: [Piece] = [], current: [InlineRun] = [], i = 0
        func flush() {
            var trimmed = current
            while let first = trimmed.first, first.text.allSatisfy(\.isWhitespace), first.image == nil { trimmed.removeFirst() }
            while let last = trimmed.last, last.text.allSatisfy(\.isWhitespace), last.image == nil { trimmed.removeLast() }
            if !trimmed.isEmpty { pieces.append(.text(trimmed)) }
            current = []
        }
        while i < runs.count {
            if let url = runs[i].link, let citation = ThreadAssistantCitation.parse(url.absoluteString) {
                flush()
                while i < runs.count, runs[i].link == url { i += 1 }
                pieces.append(.card(citation, url))
            } else if let url = runs[i].link, let record = replyRecord(url), let citation = ComposerReply.citation(record) {
                flush()
                while i < runs.count, runs[i].link == url { i += 1 }
                pieces.append(.reply(record, citation, url))
            } else {
                current.append(runs[i]); i += 1
            }
        }
        flush()
        var box = Box()
        var y: CGFloat = 0
        for (index, piece) in pieces.enumerated() {
            if index > 0 { y += MarkdownStyle.blockMargin }
            let part: Box
            switch piece {
            case .text(let runs):
                part = text(runs, width: width, size: body.size, lineHeight: body.lineHeight, color: context.color)
            case .card(let citation, let url):
                part = citationCard(citation, url: url, width: width, context: context)
            case .reply(let record, let citation, let reference):
                // `ResponseReplyCard` (AssistantCitationChip.tsx:156-179): the subagents it reported on over the
                // response's flat opening, unmarked; copying it copies the message's reference.
                var whole = citation
                whole.prefix = ""; whole.suffix = ""; whole.comment = nil
                let names = record["subagents"]?.arrayValue?.compactMap { $0["title"]?.stringValue } ?? []
                let copy = ComposerReply.reference(record).map(ComposerContext.reference) ?? reference.absoluteString
                part = citationCard(whole, url: URL(string: citation.href) ?? reference, width: width, context: context,
                                    title: names.isEmpty ? nil : names.joined(separator: ", "), copy: copy)
            }
            box.add(part, at: CGPoint(x: 0, y: y))
            y += part.height
        }
        box.height = y
        return box
    }

    /// `ResponseCard`: `rounded-lg bg-black/10 px-2.5 py-1.5 text-sm text-muted-foreground`, the passage clamped to two
    /// lines with the quoted part marked (`bg-foreground/12 px-0.5 text-foreground rounded-sm`), and the comment below as
    /// text (`mt-1.5 whitespace-pre-wrap`). Copying any of the card copies the quote's Markdown; find skips it.
    mutating func citationCard(_ citation: ThreadAssistantCitation, url: URL, width: CGFloat, context: Context,
                               title: String? = nil, copy: String? = nil) -> Box {
        let font = MarkdownStyle.font(14), line: CGFloat = 20
        let inner = max(1, width - 20)
        // The card and its comment are one copy boundary (AssistantCitationChip.tsx at 4928, #34181): copying any of it
        // copies the quote once, comment included.
        let copyText = copy ?? citation.markdown
        // `text.replace(/\s+/g, " ")` (AssistantCitationChip.tsx:54): runs of space become one, the edges stay.
        let flat = { (text: String) in text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }
        let whole = citation.prefix.isEmpty && citation.suffix.isEmpty
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Themed.color(\.mutedForeground),
                                                   .markdownFindText: "", .markdownCopyText: copyText, .markdownCopyCard: true]
        // Two lines hold a few hundred characters at most, so longer passages are cut before measuring.
        let passage = String(flat(citation.text).prefix(600))
        func string(_ passage: String, ellipsis: Bool) -> (NSAttributedString, NSRange?) {
            let out = NSMutableAttributedString()
            if whole {
                out.append(NSAttributedString(string: passage + (ellipsis ? "…" : ""), attributes: base))
                return (out, nil)
            }
            if !citation.prefix.isEmpty { out.append(NSAttributedString(string: "…" + flat(citation.prefix), attributes: base)) }
            var marked = base
            marked[.foregroundColor] = Themed.color(\.foreground)
            let start = out.length
            // `px-0.5`: a word joiner kerned 2px on each side of the marked text.
            var pad = marked
            pad[.kern] = 2
            out.append(NSAttributedString(string: "\u{2060}", attributes: pad))
            out.append(NSAttributedString(string: passage + (ellipsis ? "…" : ""), attributes: marked))
            out.append(NSAttributedString(string: "\u{2060}", attributes: pad))
            let mark = NSRange(location: start, length: out.length - start)
            if !citation.suffix.isEmpty, !ellipsis { out.append(NSAttributedString(string: flat(citation.suffix) + "…", attributes: base)) }
            return (out, mark)
        }
        var (text, mark) = string(passage, ellipsis: false)
        var textBox = boxes.make(text, width: inner, lineHeight: line, strut: font, wraps: true)
        if textBox.height > 2 * line + 0.5 {
            // `line-clamp-2`: the most text that fits two lines with an ellipsis. Only long quotes get here.
            var lo = 0, hi = passage.count
            var best = string("", ellipsis: true)
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                let candidate = string(String(passage.prefix(mid)), ellipsis: true)
                if boxes.make(candidate.0, width: inner, lineHeight: line, strut: font, wraps: true).height <= 2 * line + 0.5 {
                    best = candidate; lo = mid
                } else { hi = mid - 1 }
            }
            (text, mark) = best
            textBox = boxes.make(text, width: inner, lineHeight: line, strut: font, wraps: true)
        }
        // `block truncate text-xs font-medium text-foreground/80` over the preview.
        var titleBox: MarkdownTextBox?
        if let title, !title.isEmpty {
            let titleFont = MarkdownStyle.font(12, weight: .medium)
            let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: Themed.color(\.foreground, 0.8),
                                                             .markdownFindText: "", .markdownCopyText: copyText, .markdownCopyCard: true]
            let flatTitle = String(flat(title).prefix(300))
            var made = boxes.make(NSAttributedString(string: flatTitle, attributes: attributes), width: inner, lineHeight: 16, strut: titleFont, wraps: true)
            if made.height > 16.5 {
                var lo = 0, hi = flatTitle.count
                while lo < hi {
                    let mid = (lo + hi + 1) / 2
                    let candidate = boxes.make(NSAttributedString(string: String(flatTitle.prefix(mid)) + "…", attributes: attributes),
                                               width: inner, lineHeight: 16, strut: titleFont, wraps: true)
                    if candidate.height <= 16.5 { lo = mid } else { hi = mid - 1 }
                }
                made = boxes.make(NSAttributedString(string: String(flatTitle.prefix(lo)) + "…", attributes: attributes),
                                  width: inner, lineHeight: 16, strut: titleFont, wraps: true)
            }
            titleBox = made
        }
        let titleHeight = titleBox?.height ?? 0
        let cardHeight = 6 + titleHeight + textBox.height + 6
        var box = Box(height: cardHeight)
        let frame = CGRect(x: 0, y: 0, width: width, height: cardHeight)
        box.items.append(.citationCard(frame, url))
        if let titleBox { box.items.append(.text(titleBox, CGPoint(x: 10, y: 6))) }
        if let mark {
            for span in textBox.spans(mark) {
                box.items.append(.box(CGRect(x: 10 + span.x0, y: 6 + titleHeight + textBox.lineTop(baseline: span.baseline), width: span.x1 - span.x0,
                                             height: textBox.lineHeight(baseline: span.baseline)),
                                      fill: Themed.color(\.foreground, 0.12), border: nil, radius: 2))
            }
        }
        box.items.append(.text(textBox, CGPoint(x: 10, y: 6 + titleHeight)))
        box.items.append(.link(frame, url))
        box.baseline = 6 + (titleBox?.firstBaseline ?? textBox.firstBaseline)
        if let comment = citation.comment, !comment.isEmpty {
            let commentBox = self.text([InlineRun(text: comment)], width: width, size: body.size,
                                       lineHeight: body.lineHeight, color: context.color, cardCopy: copyText)
            box.add(commentBox, at: CGPoint(x: 0, y: cardHeight + 6))
            box.height = cardHeight + 6 + commentBox.height
        }
        return box
    }

    /// A paragraph that is only a file quote `FileQuote.split` moved out of the text: its record, context id and label.
    func fileQuoteRecord(_ runs: [InlineRun]) -> (record: JSONValue, source: String, label: String)? {
        guard let contexts, !contexts.fileQuoteCards.isEmpty, let url = runs.first?.link, runs.allSatisfy({ $0.link == url }),
              let parsed = ComposerContext.parseHref(url.absoluteString), let source = contexts.fileQuoteCards[parsed.contextId],
              let record = contexts.records[parsed.contextId] else { return nil }
        return (record, source, runs.map(\.text).joined())
    }

    /// `FileQuoteCard` (6316 chat/UserMessageContextChips.tsx:81-134): a `citationCardClassName` button (`rounded-lg
    /// bg-black/10 px-2.5 py-1.5`, AssistantCitationChip.tsx:61-70) with the label as its title, then `mt-0.5 font-mono
    /// text-xs` in `fileToolResultGridClassName` (`grid-cols-[auto_minmax(0,1fr)] gap-x-3`, FileToolResult.tsx:8-10):
    /// the line numbers right aligned at 80%, each line truncated, colored at 90% with `saturate-65`. Clicking opens the
    /// review comment's popover; copying it copies the reference. Redesign draws it as its card.
    mutating func fileQuoteCard(_ quote: (record: JSONValue, source: String, label: String), width: CGFloat) -> Box {
        let redesign = ThreadDesign.redesign
        let padX: CGFloat = redesign ? RedesignTokens.Space.m : 10, padY: CGFloat = redesign ? RedesignTokens.Space.s : 6
        let inner = max(1, width - 2 * padX), line: CGFloat = 16
        let label = FileQuote.label(quote.record, fallback: quote.label)
        let shared: [NSAttributedString.Key: Any] = [.markdownFindText: "", .markdownCopyText: quote.source, .markdownCopyCard: true]
        func attributes(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
            shared.merging([.font: font, .foregroundColor: color]) { $1 }
        }
        var box = Box()
        var chip = MarkdownContextChip(look: ComposerChipLook(kind: .reviewComment(quote: true), label: label), action: .reviewComment(quote.record),
                                       tooltip: nil, accessibility: "File excerpt, \(label). Show details")
        chip.card = true
        box.items.append(.contextChip(chip))
        // `CitationCardTitle`: `block truncate text-xs font-medium text-foreground/80`.
        let titleFont = MarkdownStyle.font(12, weight: .medium)
        let title = FileQuote.truncated(NSAttributedString(string: label, attributes: attributes(titleFont, Themed.color(\.foreground, 0.8))), width: inner)
        box.items.append(.text(boxes.make(title, width: inner + 20, lineHeight: line, strut: titleFont, wraps: false), CGPoint(x: padX, y: padY)))
        let font = DSFont.mono(12)
        let (lines, code) = FileQuote.preview(quote.record)
        let language = UnifiedDiff.language(forPath: quote.record["filePath"]?.stringValue ?? "")
        // The rows highlight as one text, so a comment opened on the first line colors the second.
        var colored: [NSAttributedString]?
        if let code, language != "text" {
            let plain = Themed.color(\.mutedForeground, 0.9)
            let string = NSMutableAttributedString(string: code, attributes: attributes(font, plain))
            for token in CodeHighlighter.tokens(code, language: language) {
                string.addAttribute(.foregroundColor, value: FileQuote.saturate(token.kind.markdownColor, 0.65, alpha: 0.9), range: token.range)
            }
            var location = 0
            colored = lines.map { row in
                let length = (row.text as NSString).length
                defer { location += length + 1 }
                return string.attributedSubstring(from: NSRange(location: location, length: length))
            }
        }
        let numbers = lines.map { NSAttributedString(string: "\($0.number)", attributes: attributes(font, Themed.color(\.mutedForeground, 0.8))) }
        let gutter = ceil(numbers.map { TextLine($0).width }.max() ?? 0)
        let codeX = padX + gutter + 12, codeWidth = max(1, width - padX - codeX)
        var y = padY + line + 2
        for (index, row) in lines.enumerated() {
            let numberWidth = ceil(TextLine(numbers[index]).width)
            box.items.append(.text(boxes.make(numbers[index], width: numberWidth + 1, lineHeight: line, strut: font, wraps: false),
                                   CGPoint(x: padX + gutter - numberWidth, y: y)))
            // A line past a few hundred characters is cut before measuring; only the visible start matters.
            var text = colored?[index] ?? NSAttributedString(string: row.text, attributes: attributes(font, Themed.color(\.mutedForeground, 0.9)))
            if text.length > 400 { text = text.attributedSubstring(from: NSRange(location: 0, length: 400)) }
            let shown = FileQuote.truncated(text, width: codeWidth)
            box.items.append(.text(boxes.make(shown, width: codeWidth + 20, lineHeight: line, strut: font, wraps: false), CGPoint(x: codeX, y: y)))
            y += line
        }
        box.height = y + padY
        if case .contextChip(var placed) = box.items[0] {
            placed.frame = CGRect(x: 0, y: 0, width: width, height: box.height)
            box.items[0] = .contextChip(placed)
        }
        box.baseline = padY + (TextLine(title).ascent)
        return box
    }

    /// `CodexArtifactTemplateCard` (6360 ChatMarkdown.tsx:329-373): `my-[0.65rem] flex items-center gap-3 rounded-xl border
    /// border-border/70 bg-card/60 px-3 py-2.5`, a `size-9 rounded-lg border bg-background` tile with the kind's 20pt icon,
    /// the name (`text-sm font-medium`, truncated) over the kind (`text-xs text-muted-foreground`), then an outline `sm`
    /// "Use template" button. Copying it writes its name and kind. Redesign draws its own card.
    mutating func artifactTemplateCard(_ template: CodexDirectives.Template, width: CGFloat) -> Box {
        let redesign = ThreadDesign.redesign
        let height: CGFloat = 1 + 10 + 36 + 10 + 1
        var box = Box(top: 10.4, bottom: 10.4, height: height)
        box.items.append(.box(CGRect(x: 0, y: 0, width: width, height: height),
                              fill: redesign ? RedesignTokens.Card.fill : Themed.color(\.card, 0.6),
                              border: redesign ? RedesignTokens.Card.border : Themed.color(\.border, 0.7),
                              radius: redesign ? RedesignTokens.Card.radius : 12))
        let tile = CGRect(x: 13, y: 11, width: 36, height: 36)
        box.items.append(.box(tile, fill: Themed.color(\.background), border: Themed.color(\.border, 0.7), radius: 8))
        let icon: IconName = switch template.kind {
        case "presentation", "google-slides": .presentation
        case "spreadsheet", "google-sheets": .fileSpreadsheet
        case "site": .globe
        case "image": .image
        case "email": .mail
        case "slack": .messageSquare
        default: .fileText
        }
        box.items.append(.icon(icon, tile.insetBy(dx: 8, dy: 8), Themed.color(\.mutedForeground)))
        let buttonFont = MarkdownStyle.font(14, weight: .medium)
        let buttonWidth = ceil(TextLine(NSAttributedString(string: "Use template", attributes: [.font: buttonFont])).width) + 18
        box.controls.append(.init(frame: CGRect(x: width - 13 - buttonWidth, y: (height - 28) / 2, width: buttonWidth, height: 28), icon: nil,
                                  variant: .outline, action: .useTemplate(template), title: "Use template", size: .sm))
        let textX = tile.maxX + 12, textWidth = max(1, width - 13 - buttonWidth - 12 - textX)
        let copy: [NSAttributedString.Key: Any] = [.markdownCopyText: template.copyText + "\n\n", .markdownCopyCard: true]
        let titleFont = MarkdownStyle.font(14, weight: .medium), kindFont = MarkdownStyle.font(12)
        let title = FileQuote.truncated(NSAttributedString(string: template.displayName, attributes: copy.merging([.font: titleFont, .foregroundColor: Themed.color(\.foreground)]) { $1 }), width: textWidth)
        let kind = NSAttributedString(string: template.presentationLabel, attributes: copy.merging([.font: kindFont, .foregroundColor: Themed.color(\.mutedForeground), .markdownCopyText: ""]) { $1 })
        box.items.append(.text(boxes.make(title, width: textWidth + 20, lineHeight: 20, strut: titleFont, wraps: false), CGPoint(x: textX, y: 11)))
        box.items.append(.text(boxes.make(kind, width: textWidth + 20, lineHeight: 16, strut: kindFont, wraps: false), CGPoint(x: textX, y: 31)))
        box.baseline = 11 + TextLine(title).ascent
        return box
    }

    // MARK: Code blocks

    /// Plain-text fences take the text color around them instead of the highlighter's foreground
    /// (4928 index.css:2224-2249, #27144). Sent messages ask for `--contrast-foreground`, which their body color is.
    static func plainTextColor(language: String, context: Context) -> NSColor? {
        guard ThreadDesign.uses3814, ["text", "txt", "plain", "plaintext"].contains(language.lowercased()) else { return nil }
        return context.color
    }

    /// `PreviewableMarkdownFence` shown rendered (6316 ChatMarkdown.tsx:2165-2225): the code block's card and header with
    /// the `code-2` toggle and copy, no wrap, then the code as Markdown below a 1px `border/70` rule, 12pt padding, on
    /// `background`, front matter masked. Redesign keeps its card and draws the rule in its card border.
    mutating func renderedMarkdownFence(language: String, title: String?, code: String, index: Int, width: CGFloat, context: Context) -> Box {
        // Nested code blocks and tables key their toggles and scroll offsets apart from the message's own.
        let saved = (codeIndex, tableIndex)
        codeIndex = 1_000_000 * (index + 1); tableIndex = 1_000_000 * (index + 1)
        let nested = flow(MarkdownDocument(parsing: MarkdownFrontmatter.mask(code)).blocks, width: max(1, width - 2 - 24), context: context)
        (codeIndex, tableIndex) = saved
        return codeBlock(language: language, title: title, code: code, width: width, wraps: true, markdownToggle: true, rendered: nested)
    }

    mutating func codeBlock(language: String, title: String?, code: String, width: CGFloat, wraps: Bool, viewToggle: Bool = false,
                            markdownToggle: Bool = false, rendered: Box? = nil, plain: Bool = false, textColor: NSColor? = nil) -> Box {
        // Redesign puts the code on the header's 12pt edge and 4pt under it, so a one-line command isn't a tall card.
        let redesign = ThreadDesign.redesign
        let p = redesign ? (x: RedesignTokens.Space.m, y: RedesignTokens.Space.m) : MarkdownStyle.codePadding
        let padTop = redesign ? RedesignTokens.Space.xs : p.y
        let font = DSFont.mono(MarkdownStyle.codeFontSize)
        let string = Self.coloredCode(rendered == nil ? code : "", language: language, font: font, plain: plain || textColor != nil, color: textColor)
        let inner = width - 2 - 2 * p.x
        let textBox = boxes.make(string, width: inner, lineHeight: MarkdownStyle.codeLineHeight, strut: font, wraps: wraps)
        // Chromium's scroll width counts both inline paddings; the classic scrollbar takes its 7px below them.
        let contentWidth = textBox.usedWidth + 2 * p.x
        let overflows = !wraps && contentWidth > width - 2 + 1.0 / 64
        // Rendered Markdown: `mt-1 border-t px-3 py-3` under the header.
        let renderedTop = 1 + MarkdownStyle.codeHeader + 4
        let height = rendered.map { renderedTop + 1 + 12 + $0.height + 12 + 1 }
            ?? 1 + MarkdownStyle.codeHeader + padTop + textBox.height + p.y + (overflows ? MarkdownStyle.codeScrollbar : 0) + 1
        var box = Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin, height: height)
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        // Light: 1px border at 70% on --secondary. Dark: a transparent border on --input at 32%.
        if ThreadDesign.redesign {
            box.items.append(.box(frame, fill: RedesignTokens.Card.fill, border: RedesignTokens.Card.border, radius: RedesignTokens.Card.radius))
        } else {
            box.items.append(.box(frame, fill: Themed.color(light: \.secondary, 1, dark: \.input, 0.32),
                                  border: Themed.color(light: \.border, 0.7, dark: \.border, 0),
                                  radius: ThreadDesign.uses3814 ? 8 : 10))
        }
        // Header: `pt-1.5 pr-1.5 pl-3`, the 24px buttons set its height; title 11px mono at 72% foreground.
        // `MarkdownCodeBlockTitleContent` (ChatMarkdown.tsx:801-840): a fence title shows its file icon and the title; a bare
        // language shows only the icon of a file in that language (`syntheticFileNameForLanguageId`, pierre-icons.ts:123-169),
        // or the language's name when no specific icon exists.
        // Redesign names the language beside its icon in muted 12pt, so the header row says what the block is.
        let titleFont = redesign ? DSFont.ui(12) : DSFont.mono(11)
        let iconPath = title ?? Self.syntheticFileName(language: language)
        let showsIcon = title != nil || FileTypeIcon.token(for: iconPath) != "default"
        if showsIcon { box.items.append(.fileIcon(iconPath, CGRect(x: 1 + 12, y: 1 + 6 + 5, width: 14, height: 14))) }
        let labelX: CGFloat = title != nil || (redesign && showsIcon) ? 1 + 12 + 14 + 6 : 1 + 12
        // Find skips the header (`THREAD_FIND_IGNORE_PROPS`, ChatMarkdown.tsx:746, 959).
        let label = NSAttributedString(string: title ?? (!redesign ? (showsIcon ? "" : language) : Self.languageName(language)), attributes: [
            .font: titleFont, .foregroundColor: redesign ? Themed.color(\.mutedForeground) : Themed.color(\.contrastForeground, 0.72),
            .markdownFindText: ""])
        let labelLine = redesign ? 16 : 11 * 1.375
        let command = runsShell ? Self.runnableCommand(language: language, code: code) : nil
        let actions: CGFloat = 50 + (command == nil ? 0 : 26) + (viewToggle || markdownToggle ? 26 : 0) - (rendered == nil ? 0 : 26)
        if label.length > 0 {
            let titleBox = boxes.make(label, width: width - labelX - 6 - actions - 8, lineHeight: labelLine, strut: titleFont, wraps: false)
            titleBox.unselectable = true
            box.items.append(.text(titleBox, CGPoint(x: labelX, y: 1 + 6 + (24 - labelLine) / 2)))
        }
        let copyX = width - 1 - 6 - 24
        // Wrap, "Run in terminal", the mermaid view toggle, copy (MarkdownCodeBlock.tsx:240-284), 24px buttons 2px
        // apart, so "Show diagram" sits where the diagram face has "Show code" (5a4e998053).
        var x = copyX
        if viewToggle {
            x -= 26
            box.controls.append(.init(frame: CGRect(x: x, y: 1 + 6, width: 24, height: 24), icon: .workflow, variant: .ghostMuted,
                                      action: .toggleDiagram(codeIndex - 1)))
        }
        if markdownToggle {
            x -= 26
            box.controls.append(.init(frame: CGRect(x: x, y: 1 + 6, width: 24, height: 24), icon: rendered == nil ? .eye : .code2,
                                      variant: .ghostMuted, action: .toggleMarkdown(codeIndex - 1)))
        }
        if let command {
            x -= 26
            box.controls.append(.init(frame: CGRect(x: x, y: 1 + 6, width: 24, height: 24), icon: .play, variant: .ghostMuted,
                                      action: .runShell(command)))
        }
        if rendered == nil {
            box.controls.append(.init(frame: CGRect(x: x - 26, y: 1 + 6, width: 24, height: 24), icon: .textWrap,
                                      // Redesign shows wrap's on state as a full-strength icon, without the chip copy lacks.
                                      variant: wraps ? (redesign ? .ghost : .secondary) : .ghostMuted, action: .toggleWrap(codeIndex - 1)))
        }
        box.controls.append(.init(frame: CGRect(x: copyX, y: 1 + 6, width: 24, height: 24), icon: .copy, variant: .ghostMuted, action: .copy(MarkdownCodeCopy.text(code))))
        if let rendered {
            box.items.append(.box(CGRect(x: 1, y: renderedTop, width: width - 2, height: 1),
                                  fill: redesign ? RedesignTokens.Card.border : Themed.color(\.border, 0.7), border: nil, radius: 0))
            // Redesign keeps its card fill under the rendered text; the default themes switch to `bg-background`.
            // Rounded at the card's inner radius so the fill stays inside its bottom corners; the square strip keeps the top
            // edge straight under the rule.
            if !redesign {
                let fill = Themed.color(\.background), inner: CGFloat = (ThreadDesign.uses3814 ? 8 : 10) - 1
                box.items.append(.box(CGRect(x: 1, y: renderedTop + 1, width: width - 2, height: height - renderedTop - 2),
                                      fill: fill, border: nil, radius: inner))
                box.items.append(.box(CGRect(x: 1, y: renderedTop + 1, width: width - 2, height: inner), fill: fill, border: nil, radius: 0))
            }
            box.add(rendered, at: CGPoint(x: 1 + 12, y: renderedTop + 1 + 12))
            return box
        }
        let body = CGRect(x: 1, y: 1 + MarkdownStyle.codeHeader, width: width - 2, height: height - 2 - MarkdownStyle.codeHeader)
        if !wraps { box.items.append(.scroll(codeIndex: codeIndex - 1, viewport: body, contentWidth: overflows ? contentWidth : body.width)) }
        textBox.copyFence = language
        box.items.append(.text(textBox, CGPoint(x: 1 + p.x, y: 1 + MarkdownStyle.codeHeader + padTop)))
        if !wraps { box.items.append(.endClip) }
        return box
    }

    /// The name Redesign's code header shows for a fence's language id, or the id itself.
    static func languageName(_ language: String) -> String {
        let names = ["bash": "Shell", "sh": "Shell", "zsh": "Shell", "shell": "Shell", "shellscript": "Shell", "fish": "Fish",
                     "py": "Python", "python": "Python", "ts": "TypeScript", "typescript": "TypeScript", "tsx": "TSX",
                     "js": "JavaScript", "javascript": "JavaScript", "jsx": "JSX", "swift": "Swift", "rust": "Rust", "rs": "Rust",
                     "go": "Go", "rb": "Ruby", "ruby": "Ruby", "json": "JSON", "yaml": "YAML", "yml": "YAML", "toml": "TOML",
                     "html": "HTML", "css": "CSS", "sql": "SQL", "md": "Markdown", "markdown": "Markdown", "diff": "Diff",
                     "c": "C", "cpp": "C++", "csharp": "C#", "cs": "C#", "java": "Java", "kotlin": "Kotlin", "kt": "Kotlin",
                     "text": "Text", "txt": "Text", "plaintext": "Text", "dockerfile": "Dockerfile", "powershell": "PowerShell"]
        return names[language.lowercased()] ?? language
    }

    /// `syntheticFileNameForLanguageId` (pierre-icons.ts:123-169).
    static func syntheticFileName(language: String) -> String {
        let id = language.lowercased()
        if id == "dockerfile" { return "Dockerfile" }
        let aliases = ["bash": "sh", "csharp": "cs", "elixir": "ex", "haskell": "hs", "javascript": "js", "jsx": "jsx", "kotlin": "kt",
                       "markdown": "md", "mdx": "mdx", "plaintext": "txt", "powershell": "ps1", "python": "py", "ruby": "rb", "rust": "rs",
                       "shell": "sh", "shellscript": "sh", "swift": "swift", "typescript": "ts", "tsx": "tsx", "yaml": "yml"]
        return "file." + (aliases[id] ?? id)
    }

    /// `canRun` (ChatMarkdown.tsx:872-881): a shell fence whose trimmed text is not empty, does not end in a line
    /// continuation and holds no control or invisible format characters (so one line: `\n` is a control character).
    /// `code` here has lost the fence's final newline, which T3 checks for and then leaves out of the test.
    // ponytail: T3 also requires a closed fence (isClosedCodeFence); a finished answer ending in an unclosed shell fence shows Run here
    static func runnableCommand(language: String, code: String) -> String? {
        guard ["sh", "bash", "zsh", "fish", "shell", "powershell", "pwsh"].contains(language) else { return nil }
        let command = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !command.hasSuffix("\\"),
              !code.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
        else { return nil }
        return command
    }

    /// The diagram face of `MarkdownCodeBlock` (MarkdownCodeBlock.tsx:223-232): `my-[0.65rem]` in a transparent 1px
    /// border, a `pt-1.5 pr-1.5` row with "Show code" and copy at the right, then the diagram centered at most the
    /// column's width (pele's `max-width:100%`, MermaidDiagram.tsx:271-290). While it first renders, the source holds
    /// its space as an invisible `<pre>` (MarkdownMermaidCodeBlock.tsx:64-69); a failure shows the message above the
    /// source, with Retry when the renderer failed to load (MermaidDiagram.tsx:257-269, 294-320).
    func diagramBlock(code: String, index: Int, palette: MermaidDiagrams.Palette, width: CGFloat) -> Box {
        var box = Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin)
        // Find counts the source, not the diagram's own labels.
        box.items.append(.hiddenText(code, codeIndex: index))
        let ignored: [NSAttributedString.Key: Any] = [.markdownFindText: ""]
        box.controls.append(.init(frame: CGRect(x: width - 1 - 6 - 24 - 2 - 24, y: 1 + 6, width: 24, height: 24), icon: .code,
                                  variant: .ghostMuted, action: .toggleDiagram(index)))
        box.controls.append(.init(frame: CGRect(x: width - 1 - 6 - 24, y: 1 + 6, width: 24, height: 24), icon: .copy, variant: .ghostMuted,
                                  action: .copy(MarkdownCodeCopy.text(code))))
        let top: CGFloat = 1 + 6 + 24, inner = max(0, width - 2)
        var y: CGFloat = 0
        switch onMain({ MermaidDiagrams.shared.result(code, palette: palette, width: inner) }) {
        case .rendered(let image, let size)?:
            let w = min(size.width, inner), h = size.width > 0 ? (size.height * w / size.width).rounded() : 0
            box.items.append(.image(image, CGRect(x: 1 + ((inner - w) / 2).rounded(), y: top, width: w, height: h)))
            y = h
        case .failed(let message, let retryable)?:
            let font = DSFont.ui(12)
            let line = NSAttributedString(string: "Unable to render diagram: \(message)", attributes: [.font: font, .foregroundColor: Themed.color(\.destructive)].merging(ignored) { $1 })
            let error = MarkdownTextBox(line, width: inner - (retryable ? 64 : 0), lineHeight: 16, strut: font)
            box.items.append(.text(error, CGPoint(x: 1, y: top)))
            if retryable {
                box.controls.append(.init(frame: CGRect(x: 1 + inner - 56, y: top, width: 56, height: 24), icon: nil, variant: .ghost,
                                          action: .retryDiagram(code), title: "Retry"))
            }
            let mono = DSFont.mono(12)
            let source = MarkdownTextBox(NSAttributedString(string: code, attributes: [.font: mono, .foregroundColor: MarkdownStyle.body].merging(ignored) { $1 }),
                                         width: inner, lineHeight: 16, strut: mono)
            let sourceTop = max(error.height, retryable ? 24 : 0) + 8
            box.items.append(.text(source, CGPoint(x: 1, y: top + sourceTop)))
            y = sourceTop + source.height
        case nil:
            // `.chat-markdown pre`: `0.65rem` margins, a 1px border and `0.8rem` padding around the code's lines.
            // The source shows while the diagram loads (#56497); find still counts the hidden copy above.
            let mono = DSFont.mono(MarkdownStyle.codeFontSize)
            let pre = CGRect(x: 1, y: top + MarkdownStyle.blockMargin, width: inner,
                             height: 2 + 2 * 12.8 + CGFloat(code.split(separator: "\n", omittingEmptySubsequences: false).count) * MarkdownStyle.codeLineHeight)
            box.items.append(.box(pre, fill: Themed.color(light: \.secondary, 1, dark: \.input, 0.32),
                                  border: Themed.color(light: \.border, 0.7, dark: \.border, 0), radius: ThreadDesign.uses3814 ? 8 : 10))
            let source = boxes.make(NSAttributedString(string: code, attributes: [.font: mono, .foregroundColor: MarkdownStyle.body].merging(ignored) { $1 }),
                                    width: max(0, inner - 2 - 2 * 12.8), lineHeight: MarkdownStyle.codeLineHeight, strut: mono, wraps: false)
            box.items.append(.text(source, CGPoint(x: pre.minX + 1 + 12.8, y: pre.minY + 1 + 12.8)))
            y = 2 * MarkdownStyle.blockMargin + pre.height
        }
        box.height = top + y + 1
        return box
    }

    // MARK: Tables

    /// `MarkdownTable`: 12px cells with `0.45rem 0.75rem` padding (header `0.55rem` block padding, weight 600),
    /// none before the first column or after the last since 3669 (index.css:2138-2152, 2d620f5dcc), a 1px
    /// bottom rule at 60% border under every row, then the copy button 2px below.
    mutating func table(_ table: MarkdownTable, width: CGFloat, context: Context) -> Box {
        let index = tableIndex
        tableIndex += 1
        let columns = table.alignments.count
        let size = MarkdownStyle.tableFontSize, line = MarkdownStyle.tableLineHeight
        // Columns size themselves around the pictures' own widths first, then each picture fits its column.
        var images = images
        func cellString(_ runs: [InlineRun], header: Bool, column: Int) -> MarkdownStyle.Inline {
            let alignment: NSTextAlignment = switch table.alignments[column] {
            case .center: .center
            case .right: .right
            default: .left
            }
            return MarkdownStyle.inline(runs, size: size, weight: header ? .semibold : .regular, color: context.color, alignment: alignment, files: files, contexts: contexts, images: images)
        }
        func natural(_ s: NSAttributedString) -> CGFloat {
            boxes.natural(s, lineHeight: line, strut: MarkdownStyle.font(size))
        }
        let (widths, tableWidth) = MarkdownLayout.tableWidths(([table.header] + table.rows).enumerated().map { r, row in
            row.prefix(columns).enumerated().map { c, runs in cellString(runs, header: r == 0, column: c).string }
        }, columns: columns, width: width, natural: natural)

        var box = Box(top: MarkdownStyle.blockMargin, bottom: MarkdownStyle.blockMargin)
        var y: CGFloat = 0
        let rule = Themed.color(\.contrastBorder, 0.6)
        var headerHeight = line
        let copySource = MarkdownSelectionCopy.TableSource(table)
        for (r, row) in ([table.header] + table.rows).enumerated() {
            let padY: CGFloat = r == 0 ? 8.8 : 7.2
            var x: CGFloat = 0
            var rowHeight = line
            var cells: [(Box, CGFloat)] = []
            for c in 0..<columns {
                let runs = c < row.count ? row[c] : []
                var padding = MarkdownLayout.tableCellPadding(c, of: columns)
                if r == 0, c == columns - 1 { padding.total += MarkdownLayout.tableCopyReserve }
                images.maxWidth = max(1, widths[c] - padding.total)
                let inline = cellString(runs, header: r == 0, column: c)
                let s = inline.string, chips = inline.code
                let displayed = s
                let cellFont = MarkdownStyle.font(size, weight: r == 0 ? .semibold : .regular)
                let textBox = boxes.make(displayed, width: widths[c] - padding.total, lineHeight: line, strut: MarkdownStyle.font(size),
                                         chipRanges: chips, chipFont: DSFont.mono(MarkdownStyle.chipFontSize),
                                         inlineBoxes: MarkdownMathStyle.inlineBoxes(inline, parent: cellFont, lineHeight: line))
                textBox.copyCell = .init(source: copySource, row: r, column: c)
                var cell = Box(height: textBox.height)
                cell.items += MarkdownMathStyle.items(inline, in: textBox, parent: cellFont, color: context.color)
                cell.items += Self.images(inline, in: textBox)
                for chip in textBox.chips {
                    cell.items.append(.box(chip, fill: ThreadDesign.inlineCodeFill, border: nil, radius: MarkdownStyle.chipRadius))
                }
                cell.items += Self.fileChips(inline, in: textBox, size: size, weight: r == 0 ? .semibold : .regular)
                cell.items += Self.contextChips(inline, in: textBox, size: size, weight: r == 0 ? .semibold : .regular)
                cell.items += Self.links(inline, in: textBox, lineHeight: line, size: size)
                cell.items.append(.text(textBox, .zero))
                rowHeight = max(rowHeight, textBox.height)
                cells.append((cell, x + padding.lead))
                x += widths[c]
            }
            for (cell, cx) in cells { box.add(cell, at: CGPoint(x: cx, y: y + padY)) }
            if r == 0 { headerHeight = rowHeight }
            y += padY * 2 + rowHeight
            // Redesign's card rim closes the table, so its last row draws no rule against it.
            if !(ThreadDesign.redesign && r == table.rows.count) {
                box.items.append(.box(CGRect(x: 0, y: y, width: tableWidth, height: 1), fill: rule, border: nil, radius: 0))
            }
            y += 1
        }
        // Negative scroll IDs keep table and code state separate while sharing the input and scrollbar paths.
        // Redesign: a table that scrolls stops short of Copy's column, so Copy never sits over a header cell that has
        // scrolled under it ("Resu" in a narrow thread, T4, round 2). The card keeps the full width.
        let copyColumn = ThreadDesign.redesign && tableWidth > width ? RedesignTokens.Space.m + 24 + RedesignTokens.Space.xs : 0
        let card = CGRect(x: 0, y: 0, width: width, height: y + (tableWidth > width ? MarkdownStyle.codeScrollbar : 0))
        let viewport = CGRect(x: 0, y: 0, width: width - copyColumn, height: card.height)
        box.items.insert(.scroll(codeIndex: -index - 1, viewport: viewport, contentWidth: tableWidth), at: 0)
        box.items.append(.endClip)
        if ThreadDesign.redesign {
            box.items.insert(.box(card, fill: RedesignTokens.Card.fill, border: RedesignTokens.Card.border, radius: RedesignTokens.Card.radius), at: 0)
        }
        y = viewport.maxY
        // Nightly 3824 wraps cells directly and keeps only Copy (MarkdownTable.tsx:29-34, #26449). Redesign draws it
        // inside the card at the header row's right, on the cells' edge inset. A table that scrolls keeps it there too,
        // and `MarkdownView` fades the header text out under it.
        if ThreadDesign.redesign {
            let edge = RedesignTokens.Space.m, header = 8.8 * 2 + headerHeight
            box.controls.append(.init(frame: CGRect(x: width - edge - 24, y: ((header - 24) / 2).rounded(), width: 24, height: 24), icon: .copy,
                                      variant: .ghostMuted, action: .copyTable(table)))
            box.height = y
            return box
        }
        box.controls.append(.init(frame: CGRect(x: width - 24, y: y + 2, width: 24, height: 24), icon: .copy, variant: .ghostMuted,
                                  action: .copyTable(table)))
        box.height = y + 2 + 24
        return box
    }

    static func csv(_ table: MarkdownTable) -> String {
        ([table.header] + table.rows).map { row in
            row.map { runs in
                // markdown-clipboard.ts csvCell at 6347 (#56738): prose whitespace collapses, inline code keeps its spaces,
                // and a value with edge spaces is quoted so a CSV reader keeps them.
                // A checkbox copies as its marker, apart from an empty cell (#56407).
                let joined = runs.map { $0.extras?.checkbox.map { $0 ? "[x]" : "[ ]" } ?? ($0.code ? $0.text.replacingOccurrences(of: " ", with: "\u{A0}") : $0.text) }.joined()
                let text = joined.split(omittingEmptySubsequences: true) { $0.unicodeScalars.allSatisfy { [" ", "\t", "\n", "\r", "\u{0C}"].contains($0) } }.joined(separator: " ")
                    .replacingOccurrences(of: "\u{A0}", with: " ")
                let quoted = text.contains(where: { ",\"\n\u{2028}\u{2029}".contains($0) }) || text != text.trimmingCharacters(in: .whitespaces)
                return quoted ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
            }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    /// "Copy for chat apps" (6316 markdown-clipboard.ts:828-862, #44055): columns padded to monospace width, two spaces
    /// apart, a dash line under the header, header alignment kept, trailing spaces trimmed. The plain text is a code
    /// fence longer than any backtick run inside; the HTML flavor is a `<pre>`.
    static func chat(_ table: MarkdownTable) -> (text: String, html: String) {
        let columns = max(table.alignments.count, ([table.header] + table.rows).map(\.count).max() ?? 0)
        let texts = ([table.header] + table.rows).map { row in
            (0..<columns).map { c in
                c < row.count ? row[c].map { $0.math?.copySource ?? $0.text }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ") : ""
            }
        }
        let widths = (0..<columns).map { c in texts.map { monospaceWidth($0[c]) }.max().map { max($0, 1) } ?? 1 }
        func line(_ cells: [String]) -> String {
            var parts: [String] = []
            for c in 0..<columns {
                let text = cells[c], gap = widths[c] - monospaceWidth(text)
                switch c < table.alignments.count ? table.alignments[c] : .none {
                case .right: parts.append(String(repeating: " ", count: gap) + text)
                case .center: parts.append(String(repeating: " ", count: gap / 2) + text + String(repeating: " ", count: gap - gap / 2))
                default: parts.append(text + String(repeating: " ", count: gap))
                }
            }
            var joined = parts.joined(separator: "  ")
            while joined.hasSuffix(" ") { joined.removeLast() }
            return joined
        }
        let aligned = ([line(texts[0]), widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")]
                       + texts.dropFirst().map(line)).joined(separator: "\n")
        var longestRun = 0, run = 0
        for ch in aligned { run = ch == "`" ? run + 1 : 0; if run >= 3 { longestRun = max(longestRun, run) } }
        let fence = String(repeating: "`", count: max(3, longestRun + 1))
        let escaped = aligned.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return ("\(fence)\n\(aligned)\n\(fence)", "<meta charset=\"utf-8\"><pre>\(escaped)</pre>")
    }

    /// `monospaceWidth` (markdown-clipboard.ts:747-757): a wide grapheme (CJK, Hangul, fullwidth, emoji) counts 2.
    static func monospaceWidth(_ text: String) -> Int {
        if text.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) { return text.count }
        return text.reduce(0) { $0 + ($1.unicodeScalars.contains(where: isWide) ? 2 : 1) }
    }

    private static func isWide(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if s.properties.isEmojiPresentation || v == 0xFE0F || (0x1F1E6...0x1F1FF).contains(v) || v == 0x20E3 { return true }
        let ranges: [ClosedRange<UInt32>] = [0x1100...0x115F, 0x2E80...0x3029, 0x302E...0x3098, 0x309B...0xA4CF, 0xAC00...0xD7A3,
                                             0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x16FE0...0x16FE3,
                                             0x16FF0...0x191D2, 0x1AFF0...0x1B2FB, 0x20000...0x2FFFD, 0x30000...0x3FFFD]
        return ranges.contains { $0.contains(v) }
    }

    /// "Copy as HTML" (markdown-clipboard.ts:494-677, #33286): inline-styled, theme-independent `<table>` markup,
    /// so mail and documents paste a real table. Cells are text: formulas copy as their TeX, a break as `<br>`,
    /// and inline formatting and link targets are dropped. Header cells default to the start side.
    static func html(_ table: MarkdownTable) -> String {
        let cellStyle = "border:1px solid #d0d7de;padding:6px 12px;vertical-align:top"
        let headerStyle = cellStyle + ";background-color:#f6f8fa;color:#1f2328;font-weight:600"
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func content(_ runs: [InlineRun]) -> String {
            let text = runs.map { $0.math?.copySource ?? $0.text }.joined()
            // HTML collapses spaces, tabs and newlines inside a line; an explicit break stays a `<br>`.
            return text.components(separatedBy: "\n").map { line in
                escape(line.split(whereSeparator: { " \t\r\u{0C}".contains($0) }).joined(separator: " "))
                    .replacingOccurrences(of: "\u{00A0}", with: "&nbsp;")
            }.joined(separator: "<br>")
        }
        func cell(_ runs: [InlineRun], column: Int, header: Bool) -> String {
            let align: String
            switch column < table.alignments.count ? table.alignments[column] : .none {
            case .left: align = "left"
            case .center: align = "center"
            case .right: align = "right"
            case .none: align = header ? "left" : ""
            }
            let tag = header ? "th" : "td"
            let style = (header ? headerStyle : cellStyle) + (align.isEmpty ? "" : ";text-align:" + align)
            return "<\(tag) style=\"\(style)\">\(content(runs))</\(tag)>"
        }
        func row(_ cells: [[InlineRun]], header: Bool) -> String {
            "    <tr>" + cells.enumerated().map { cell($1, column: $0, header: header) }.joined() + "</tr>"
        }
        var lines = ["<table dir=\"ltr\" style=\"border-collapse:collapse\">"]
        if !table.header.isEmpty { lines += ["  <thead>", row(table.header, header: true), "  </thead>"] }
        if table.rows.contains(where: { !$0.isEmpty }) {
            lines += ["  <tbody>"] + table.rows.map { row($0, header: false) } + ["  </tbody>"]
        }
        return lines.count > 1 ? (lines + ["</table>"]).joined(separator: "\n") : ""
    }

    /// "Copy as Markdown" for a table. GFM splits a row at every unescaped pipe, but its math-aware parse keeps a
    /// formula's pipes in the cell, so formula source stays unescaped (markdown-clipboard.ts at 4928, #22875).
    static func markdown(_ table: MarkdownTable) -> String {
        func row(_ cells: [[InlineRun]]) -> String {
            "| " + cells.map { runs in
                runs.map { run in
                    if let checked = run.extras?.checkbox { return checked ? "[x]" : "[ ]" }
                    if let math = run.math { return math.copySource.replacingOccurrences(of: "\n", with: " ") }
                    let flat = run.text.replacingOccurrences(of: "\n", with: " ")
                    var text = run.code ? MarkdownSelectionCopy.tableCode(flat) : flat.replacingOccurrences(of: "|", with: "\\|")
                    if run.bold { text = "**" + text + "**" }
                    if run.italic { text = "_" + text + "_" }
                    if run.strikethrough { text = "~~" + text + "~~" }
                    if let link = run.link { text = "[" + text + "](" + link.absoluteString + ")" }
                    return text
                }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }.joined(separator: " | ") + " |"
        }
        let rule = "| " + table.alignments.map { a -> String in
            switch a {
            case .left: ":---"
            case .center: ":---:"
            case .right: "---:"
            case .none: "---"
            }
        }.joined(separator: " | ") + " |"
        return ([row(table.header), rule] + table.rows.map(row)).joined(separator: "\n")
    }
}

extension MarkdownLayout {
    /// Column widths of an expanded table, cell padding included, and the table's width. Headers lose the 24rem cap,
    /// body cells keep it (index.css:2151-2162). Without `fitsLane` the table keeps `min-width: max-content` and
    /// scrolls. With it, a lane at least 36rem wide (index.css:2164-2178, T3 f8b06c5fd0) drops that minimum, so
    /// headers wrap and the table shrinks to the lane, each column giving up its room above its longest word in
    /// proportion, as Chromium's auto table layout does. The table only overflows when the longest words don't fit.
    /// A no-break space never breaks, so it belongs to the word: inline code's leading padding is a kerned one.
    /// A picture's object character is a word of its own.
    private static let unbroken = try! NSRegularExpression(pattern: "\\uFFFC|(?:[^\\s\\uFFFC]|\\u00A0)+")

    /// A cell's `0.75rem` side padding, without the first column's leading or the last column's trailing
    /// side (`:is(th, td):first-child` and `:last-child`, index.css:2146-2152).
    static func tableCellPadding(_ column: Int, of columns: Int) -> (lead: CGFloat, total: CGFloat) {
        // Redesign's table sits on a card, so its outer cells keep the card's inset from its edge too.
        let edge: CGFloat = ThreadDesign.redesign ? RedesignTokens.Space.m : 0
        let lead: CGFloat = column == 0 ? edge : 12, trail: CGFloat = column == columns - 1 ? edge : 12
        return (lead, lead + trail)
    }

    /// Redesign puts the table's Copy in its header row, at the right, so the last header cell keeps room for it.
    static var tableCopyReserve: CGFloat { ThreadDesign.redesign ? 24 + RedesignTokens.Space.xs : 0 }

    static func tableWidths(_ rows: [[NSAttributedString]], columns: Int, width: CGFloat,
                            natural: (NSAttributedString) -> CGFloat) -> (widths: [CGFloat], tableWidth: CGFloat) {
        var mins = [CGFloat](repeating: 0, count: columns), maxs = mins
        for (r, row) in rows.enumerated() {
            for (c, cell) in row.enumerated() where c < columns {
                var hasFormula = false
                var formulaWidth: CGFloat = 0
                cell.enumerateAttribute(.markdownMath, in: NSRange(location: 0, length: cell.length)) { value, range, _ in
                    if value != nil {
                        hasFormula = true
                        formulaWidth = max(formulaWidth, natural(cell.attributedSubstring(from: range)))
                    }
                }
                let cap: CGFloat = hasFormula ? .infinity : 384
                let padding = tableCellPadding(c, of: columns).total + (r == 0 && c == columns - 1 ? tableCopyReserve : 0)
                // A cell that opens with inline code reserves its leading padding as the first line's indent,
                // which the natural width leaves out.
                let indent = cell.length > 0 ? (cell.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent ?? 0 : 0
                maxs[c] = max(maxs[c], min(cap, natural(cell) + indent + padding))
                // ponytail: breaks only at spaces, not after hyphens, add UAX 14 opportunities if a column comes out wide
                let longest = Self.unbroken.matches(in: cell.string, range: NSRange(location: 0, length: cell.length))
                    .map { match -> CGFloat in
                        let word = cell.attributedSubstring(from: match.range)
                        // `max-width: min(100%, …)` lets a picture shrink with its column, so it asks for no minimum.
                        if word.attribute(.markdownImage, at: 0, effectiveRange: nil) != nil { return 0 }
                        if word.length > 16, word.attribute(.markdownExternalLink, at: 0, effectiveRange: nil) != nil {
                            return word.string.indices.map { index in
                                let end = word.string.index(after: index)
                                return natural(word.attributedSubstring(from: NSRange(index..<end, in: word.string)))
                            }.max() ?? 0
                        }
                        return natural(word) + (match.range.location == 0 ? indent : 0)
                    }.max() ?? 0
                // Redesign keeps a short cell whole, so `4 (0, 100, -40, 37)` never stacks one number a line.
                let whole = natural(cell) + indent
                let shortest = ThreadDesign.redesign && whole <= RedesignTokens.Table.keepWhole ? whole : longest
                mins[c] = max(mins[c], min(cap, max(shortest, formulaWidth) + padding))
            }
        }
        if ThreadDesign.redesign {
            mins = mins.map { max($0, RedesignTokens.Table.columnMin) }
            maxs = zip(mins, maxs).map { max($0, $1) }
        }
        let maxSum = maxs.reduce(0, +), minSum = mins.reduce(0, +)
        var widths = maxs
        if maxSum < width, maxSum > 0 {
            widths = maxs.map { $0 + (width - maxSum) * $0 / maxSum }
        } else if ThreadDesign.redesign, minSum >= width {
            // The table scrolls either way, so its columns keep their natural widths: squeezed, a prose cell out of
            // view wrapped and left its row taller than the rest for no visible reason (T4, Gemini, round 2).
            widths = maxs
        } else if maxSum > width {
            let room = max(0, width - minSum), spread = maxSum - minSum
            widths = zip(mins, maxs).map { lo, hi in spread > 0 ? lo + room * (hi - lo) / spread : lo }
        }
        let sum = widths.reduce(0, +)
        // Columns shrunk to fit add up to the width but for rounding, which must not make the table scroll.
        return (widths, sum - width < 0.01 ? width : sum)
    }
    /// The code of the cached colored blocks, oldest first (tests).
    static var coloredCodeKeys: [String] { Builder.coloredCodeLock.withLock { Builder.coloredCodeOrder.map(\.code) } }
    /// The UTF-16 units the colored blocks hold, and the cap on them (tests).
    static var coloredCodeUnits: Int { Builder.coloredCodeLock.withLock { Builder.coloredCodeUnits } }
    static var coloredCodeUnitLimit: Int { Builder.coloredCodeUnitLimit }

    /// How many of the oldest colored blocks go so that at most `maxCount` stay and they hold at most `maxUnits` UTF-16
    /// units, never the newest.
    static func coloredCodeEvictions<C: Collection>(oldestFirst lengths: C, units: Int, maxCount: Int = 256,
                                                    maxUnits: Int = Builder.coloredCodeUnitLimit) -> Int where C.Element == Int {
        var count = lengths.count, units = units, drop = 0
        for length in lengths where count > 1 && (count > maxCount || units > maxUnits) {
            units -= length
            count -= 1
            drop += 1
        }
        return drop
    }
}

private extension MarkdownLayout.Item {
    func moved(by p: CGPoint) -> MarkdownLayout.Item {
        switch self {
        case .text(let box, let o): .text(box, CGPoint(x: o.x + p.x, y: o.y + p.y))
        case .box(let r, let fill, let border, let radius): .box(r.offsetBy(dx: p.x, dy: p.y), fill: fill, border: border, radius: radius)
        case .glyphs(let s, let o): .glyphs(s, baselineRight: CGPoint(x: o.x + p.x, y: o.y + p.y))
        case .symbol(let kind, let r, let color): .symbol(kind, r.offsetBy(dx: p.x, dy: p.y), color)
        case .checkbox(let r, let checked): .checkbox(r.offsetBy(dx: p.x, dy: p.y), checked: checked)
        case .icon(let name, let r, let color): .icon(name, r.offsetBy(dx: p.x, dy: p.y), color)
        case .fileIcon(let path, let r): .fileIcon(path, r.offsetBy(dx: p.x, dy: p.y))
        case .fileChip(let chip):
            .fileChip(FileChip(frame: chip.frame.offsetBy(dx: p.x, dy: p.y), icon: chip.icon.offsetBy(dx: p.x, dy: p.y), meta: chip.meta, label: chip.label))
        case .contextChip(var chip): { chip.frame = chip.frame.offsetBy(dx: p.x, dy: p.y); return .contextChip(chip) }()
        case .clip(let r): .clip(r.offsetBy(dx: p.x, dy: p.y))
        case .scroll(let index, let r, let w): .scroll(codeIndex: index, viewport: r.offsetBy(dx: p.x, dy: p.y), contentWidth: w)
        case .endClip: .endClip
        case .link(let r, let url): .link(r.offsetBy(dx: p.x, dy: p.y), url)
        case .citationCard(let r, let url): .citationCard(r.offsetBy(dx: p.x, dy: p.y), url)
        case .favicon(let host, let r): .favicon(host, r.offsetBy(dx: p.x, dy: p.y))
        case .math(let layout, let o, let color, let clip): .math(layout, CGPoint(x: o.x + p.x, y: o.y + p.y), color, clip: clip?.offsetBy(dx: p.x, dy: p.y))
        case .hiddenText: self
        case .image(let image, let r): .image(image, r.offsetBy(dx: p.x, dy: p.y))
        case .remoteImage(let url, let alt, let r): .remoteImage(url, alt, r.offsetBy(dx: p.x, dy: p.y))
        }
    }
}

/// Text boxes keyed by everything that shapes them, so a streaming answer's next layout takes the
/// ones whose text did not change (table cells and list items above the growing end) instead of
/// running TextKit again. A layout that does not record makes boxes as before.
final class TextBoxCache {
    struct Key: Hashable {
        var string: NSAttributedString
        var width: CGFloat
        var lineHeight: CGFloat
        var strut: NSFont
        var chipRanges: [NSRange]
        var chipFont: NSFont?
        var wraps: Bool
    }

    private let previous: [Key: MarkdownTextBox]
    private let records: Bool
    private(set) var made: [Key: MarkdownTextBox] = [:]
    private(set) var hits = 0

    init(previous: [Key: MarkdownTextBox]?, records: Bool) {
        self.previous = previous ?? [:]
        self.records = records
    }

    /// Unwrapped widths measured during this layout. A table measures each cell for its column, then again with every
    /// word for the expanded widths, and words repeat across cells and tables: a 1 MiB reply built a TextKit stack for
    /// each. Kept with the cache, so it lives for one layout; each parallel worker has its own.
    private var naturals: [NaturalKey: CGFloat] = [:]
    private struct NaturalKey: Hashable {
        var string: NSAttributedString
        var lineHeight: CGFloat
        var strut: NSFont
    }

    /// The width `string` takes on one line: `make(width: 0, wraps: false).usedWidth`, remembered.
    func natural(_ string: NSAttributedString, lineHeight: CGFloat, strut: NSFont) -> CGFloat {
        let key = NaturalKey(string: string, lineHeight: lineHeight, strut: strut)
        if let width = naturals[key] { return width }
        let width = make(string, width: 0, lineHeight: lineHeight, strut: strut, wraps: false).usedWidth
        naturals[key] = width
        return width
    }

    /// `inlineBoxes` follow from the string (its formulas), so they stay out of the key.
    func make(_ string: NSAttributedString, width: CGFloat, lineHeight: CGFloat, strut: NSFont,
              chipRanges: [NSRange] = [], chipFont: NSFont? = nil, wraps: Bool = true,
              inlineBoxes: [(index: Int, above: CGFloat, below: CGFloat)] = []) -> MarkdownTextBox {
        guard records else {
            return MarkdownTextBox(string, width: width, lineHeight: lineHeight, strut: strut, chipRanges: chipRanges, chipFont: chipFont, wraps: wraps,
                                   inlineBoxes: inlineBoxes)
        }
        let key = Key(string: string, width: width, lineHeight: lineHeight, strut: strut, chipRanges: chipRanges, chipFont: chipFont, wraps: wraps)
        // A lazy box from an earlier layout may be laying out on the main thread right now.
        if let box = made[key] ?? previous[key], Thread.isMainThread || !box.isLazy {
            hits += 1
            made[key] = box
            return box
        }
        let box = MarkdownTextBox(string, width: width, lineHeight: lineHeight, strut: strut, chipRanges: chipRanges, chipFont: chipFont, wraps: wraps,
                                  inlineBoxes: inlineBoxes)
        made[key] = box
        return box
    }
}
