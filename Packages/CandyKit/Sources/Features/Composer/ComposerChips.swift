import AppKit
import DesignSystem
import T3Protocol

/// How one inline chip looks: T3's `ContextChip` (ContextChip.tsx) for a kind, with its icon and
/// label. Mentions use `FileTagChipContent`, skills lucide `package`, threads `messages-square`,
/// pull requests their state glyph, a context link without its record `circle-dashed` and a dashed
/// neutral border (`UnresolvedChip`).
public struct ComposerChipLook: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case mention(path: String)
        case skill
        case citation
        case thread
        case environment(machine: String)
        /// `open`, `draft`, `merged`, `closed`, or nil for a pull request whose state is unknown.
        case pullRequest(state: String?)
        /// A draft attachment (`ImageChipButton`, `FileChip`): label middle-truncated to 36, then the size.
        case image
        case file(name: String)
        /// A video file attachment (`FileChip` with `isVideo`): kind `video`, lucide `film`.
        case video
        /// A terminal excerpt (`TerminalContextInlineChip`).
        /// A review comment; a file quote (`quote`) draws lucide `quote` (composerContextPresentation.tsx:381-390 at 6316).
        case reviewComment(quote: Bool)
        case terminal
        /// A model reference (`ModelMentionChip`, #31207): the instance's driver picks the logo and its tint.
        case model(driver: String)
        case unresolved
    }
    public var kind: Kind
    public var label: String
    /// `text-3xs` after the label: the size, then the upload state ("42%", "upload failed").
    public var detail: String?
    /// `--context-chip-accent` from content: an image chip's average color once its thumbnail loads
    /// (contextChipParts.tsx:184-192).
    public var accentOverride: NSColor?
    public var previewSource: URL?
    /// Text and icon color from the surrounding markup: a chip rendered as a link inside chat markdown takes
    /// `.chat-markdown a { color: var(--info-foreground) }`.
    public var foregroundOverride: NSColor?
    /// ContextChip's `state` (ContextChip.tsx:50-81): `unresolved` dashes the border and takes `text-foreground`
    /// (a file that must be attached again), `invalid` the destructive colors (a failed upload).
    public enum State: Equatable, Sendable { case unresolved, invalid }
    public var state: State?
    /// A thread chip's project: `ThreadContextChip` draws its `ProjectFavicon` in place of `messages-square`
    /// once the thread's shell names a known project (ThreadContextChip.tsx:18, 32-36).
    public var project: ProjectIconSource?
    /// A thread chip's record, which its hover card reads (ThreadContextChip.tsx:83-90 at 5258, #38895).
    public var threadRecord: JSONValue?

    /// The hover card a composer thread chip shows (ThreadChipHoverCard.tsx at 5258): the app answers by the chip's
    /// record and whether this machine's agent can't read the thread, nil for a thread it cannot describe.
    @MainActor public static var threadHoverCard: ((_ record: JSONValue, _ unreadable: Bool) -> SidebarThreadHoverCardModel?)?

    /// A file mention's host path to stat and its environment (`ComposerMentionMetadata.target`), for the tooltip's size.
    public var statTarget: (environmentId: String, path: String)?
    /// Answers `filesystem.getMetadata` for a mention's tooltip: ` · 12 KB`, or nil.
    @MainActor public static var mentionSize: ((_ environmentId: String, _ path: String) async -> String?)?

    public static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.label == b.label && a.detail == b.detail && a.accentOverride == b.accentOverride
            && a.previewSource == b.previewSource && a.foregroundOverride == b.foregroundOverride && a.state == b.state
            && a.project == b.project && a.threadRecord == b.threadRecord
            && a.statTarget?.environmentId == b.statTarget?.environmentId && a.statTarget?.path == b.statTarget?.path
    }

    public init(kind: Kind, label: String, detail: String? = nil, accentOverride: NSColor? = nil, foregroundOverride: NSColor? = nil,
                state: State? = nil, project: ProjectIconSource? = nil, previewSource: URL? = nil) {
        self.kind = kind; self.label = label; self.detail = detail; self.accentOverride = accentOverride; self.foregroundOverride = foregroundOverride
        self.state = state; self.project = project; self.previewSource = previewSource
    }

    /// Mentions and skills only; every context link shows as unavailable.
    public static func basic(_ token: ComposerInlineToken) -> ComposerChipLook {
        look(for: token, skillLabel: { ProviderSkills.displayName(name: $0, displayName: nil) }, record: { _ in nil })
    }

    /// The chip for a token: a mention shows its basename, a skill its display name
    /// (`skillLabelFor`), a thread its live title, a pull request `#n` in its state's color, and a
    /// link whose record is missing the dashed `UnresolvedChip` (composerContextPresentation.tsx).
    public static func look(for token: ComposerInlineToken, skillLabel: (String) -> String,
                            record: (String) -> JSONValue?, threadTitle: (JSONValue) -> String? = { _ in nil },
                            threadProject: (JSONValue) -> ProjectIconSource? = { _ in nil },
                            threadUnreadable: (JSONValue) -> Bool = { _ in false },
                            environment: (String) -> (label: String?, machine: String?) = { _ in (nil, nil) },
                            model: (_ instanceId: String, _ model: String) -> (label: String, driver: String)? = { _, _ in nil }) -> ComposerChipLook {
        switch token.kind {
        case .model(let instance, let slug):
            let found = model(instance, slug)
            return ComposerChipLook(kind: .model(driver: found?.driver ?? ""), label: found?.label ?? slug)
        case .mention(let path):
            let base = path.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
            // Mentioned macOS paths can be NFD; the chip shows them composed (#39610).
            return ComposerChipLook(kind: .mention(path: path), label: (base.isEmpty ? path : base).precomposedStringWithCanonicalMapping)
        case .citation(let citation): return ComposerChipLook(kind: .citation, label: citation.label)
        case .skill(let name):
            return ComposerChipLook(kind: .skill, label: skillLabel(name))
        case .context(let kind, let contextId, let label):
            guard let r = record(contextId), r["kind"]?.stringValue == kind else { return ComposerChipLook(kind: .unresolved, label: label) }
            switch kind {
            case "environment":
                let live = environment(r["environmentId"]?.stringValue ?? "")
                return ComposerChipLook(kind: .environment(machine: live.machine ?? "server"), label: live.label ?? r["label"]?.stringValue ?? label)
            case "thread":
                // `ComposerThreadContextChip` (composerContextPresentation.tsx:492-505 at 5258): a thread on a machine
                // this one neither is nor links to takes the invalid state.
                var look = ComposerChipLook(kind: .thread, label: threadTitle(r) ?? r["title"]?.stringValue ?? label,
                                            state: threadUnreadable(r) ? .invalid : nil, project: threadProject(r))
                look.threadRecord = r
                return look
            case "terminal":
                return ComposerChipLook(kind: .terminal, label: r["label"]?.stringValue ?? label)
            case "review-comment":
                if let pr = ComposerContext.pullRequest(in: r) { return ComposerChipLook(kind: .pullRequest(state: pr.displayState), label: "#\(pr.number)") }
                return ComposerChipLook(kind: .reviewComment(quote: FileQuote.isFileQuote(r)), label: label)
            default:
                return ComposerChipLook(kind: .unresolved, label: label)
            }
        }
    }

    /// OKLCH chroma and hue of the logos with a color of their own (`BUNDLED_LOGO_COLOR_BY_PROVIDER`,
    /// ProviderInstanceIcon.tsx:50-53 at 4928): Claude #d97757 and Antigravity #5b87bf.
    static let logoHueChroma: [String: (CGFloat, CGFloat)] = ["claudeAgent": (0.1308, 38.76), "antigravity": (0.0984, 254.96)]

    /// T3's name for the kind's accent (`CONTEXT_CHIP_ACCENTS`, lib/contextChipAccents.ts at 4928).
    var accentName: String? {
        switch kind {
        case .mention: "mention"
        case .citation: "citation"
        case .skill: "skill"
        case .image: "image"
        case .file: "file"
        case .video: "video"
        case .environment: "environment"
        case .thread: "thread"
        case .reviewComment: "review-comment"
        case .terminal: "terminal"
        case .model: "model"
        case .pullRequest(let state): state.flatMap { ["open", "draft", "merged", "closed"].contains($0) ? "pr-" + $0 : nil } ?? "pull-request"
        case .unresolved: nil
        }
    }

    /// `--context-chip-accent` per kind. The default themes take T3's solved `--context-chip-*` colors.
    var accent: NSColor? {
        if let accentOverride, !ComposerDesign.current { return accentOverride }
        // `kind="neutral"` with the logo's hue and chroma at the model accent's solved lightness, or the text color for
        // logos that swap black and white (ModelMentionChip.tsx `logoAccent`, themePalette.ts `contextChipAccentWithHueOf`).
        if case .model(let driver) = kind {
            guard let (c, h) = Self.logoHueChroma[driver] else { return Themed.color(\.foreground) }
            return ComposerDesign.current ? Themed.pick(light: OKLab.oklch(0.4974, c, h), dark: OKLab.oklch(0.6404, c, h)) : OKLab.oklch(0.62, c, h)
        }
        if ComposerDesign.current, let name = accentName, let solved = ContextChipAccents.standard(name) { return solved }
        return switch kind {
        case .mention: OKLab.oklch(0.62, 0.11, 215)
        case .citation: OKLab.oklch(0.62, 0.16, 259)
        case .skill: OKLab.oklch(0.62, 0.16, 322)
        case .image: ComposerDesign.current ? OKLab.oklch(0.62, 0.136, 237) : OKLab.oklch(0.62, 0.16, 16)
        case .file: OKLab.oklch(0.62, 0.136, 237)
        case .video: OKLab.oklch(0.62, 0.16, 48)
        case .environment: OKLab.oklch(0.62, 0.11, 145)
        case .thread: OKLab.oklch(0.62, 0.12, 190)
        case .reviewComment: OKLab.oklch(0.62, 0.16, 292)
        case .terminal: OKLab.oklch(0.62, 0.134, 163)
        case .model: nil
        case .pullRequest(let state):
            switch state {
            case "open": OKLab.oklch(0.62, 0.134, 163)
            case "draft": OKLab.oklch(0.62, 0.02, 259)
            case "merged": OKLab.oklch(0.62, 0.16, 292)
            case "closed": OKLab.oklch(0.62, 0.16, 16)
            default: OKLab.oklch(0.62, 0.16, 277)
            }
        case .unresolved: nil
        }
    }

    @MainActor var icon: (IconDefinition, NSColor?) {
        switch kind {
        case .mention(let path):
            let meta = FileLinkMeta(filePath: path, targetPath: path, workspaceRelativePath: path,
                                    basename: (path as NSString).lastPathComponent, line: nil, column: nil)
            let (definition, color) = FileChipStyle.icon(for: meta)
            return (definition, color)
        case .citation: return (IconName.quote.definition, nil)
        case .skill: return (IconName.package.definition, nil)
        case .image: return (IconName.image.definition, nil)
        case .file(let name):
            let meta = FileLinkMeta(filePath: name, targetPath: name, workspaceRelativePath: name, basename: name, line: nil, column: nil)
            return FileChipStyle.icon(for: meta)
        case .video: return (IconName.film.definition, nil)
        case .environment(let machine): return (EnvironmentMachineIcon.definition(machine), nil)
        case .thread: return (IconName.messagesSquare.definition, nil)
        case .model(let driver):
            switch driver {
            case "claudeAgent": return (IconName.brandClaudeAI.definition, nil)
            case "codex": return (IconName.brandOpenAI.definition, nil)
            case "cursor": return (IconName.brandCursor.definition, nil)
            case "grok": return (ProviderPackageIcons.grok, nil)
            case "fx": return (ProviderPackageIcons.fx, nil)
            case "pi": return (ProviderPackageIcons.pi, nil)
            case "acpRegistry": return (IconName.brandACPRegistry.definition, nil)
            // ponytail: drivers drawn as initials or remote ACP icons in the picker get a bot glyph here; draw initials if a chip needs them
            default: return (IconName.bot.definition, nil)
            }
        case .reviewComment(let quote): return ((quote ? IconName.quote : .messageSquare).definition, nil)
        case .terminal: return (IconName.terminal.definition, nil)
        case .pullRequest(let state):
            let name: IconName = switch state {
            case "draft": .gitPullRequestDraft
            case "merged": .gitMerge
            case "closed": .gitPullRequestClosed
            default: .gitPullRequestArrow
            }
            return (name.definition, nil)
        case .unresolved: return (IconName.circleDashed.definition, nil)
        }
    }

    /// Redesign draws image and video chips neutral: the inset card's fill and rim, the text color, the size muted.
    /// The picture's average color tinted the whole chip (the user, 2026-11-27, picked option B).
    private var neutralInRedesign: Bool { state == nil && (kind == .image || kind == .video) }
    private func inRedesign(_ other: NSColor, _ redesign: @escaping @Sendable (Bool) -> NSColor) -> NSColor {
        guard neutralInRedesign else { return other }
        return NSColor(name: nil) { ThemeRuntime.isDither(dark: $0.isDark) ? redesign($0.isDark) : other }
    }
    private static func text(_ role: KeyPath<Palette, TokenColor>, dark: Bool) -> NSColor {
        let c = ThemeRuntime.palettes.palette(dark: dark, sidebar: false)[keyPath: role].srgb
        return NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(c.w))
    }

    /// The size or upload state after the label.
    var detailForeground: NSColor { inRedesign(foreground) { Self.text(\.mutedForeground, dark: $0) } }

    var foreground: NSColor { inRedesign(baseForeground) { Self.text(\.foreground, dark: $0) } }

    private var baseForeground: NSColor {
        if let foregroundOverride { return foregroundOverride }
        if state == .unresolved { return Themed.color(\.foreground) }
        if state == .invalid { return Themed.color(\.destructive) }
        guard let accent else { return Themed.color(\.foreground) }
        if ComposerDesign.current { return accent }
        return OKLab.mix(accent, 0.22, Themed.color(\.contrastForeground))
    }

    var border: NSColor { inRedesign(baseBorder) { RedesignTokens.Surface.rim(dark: $0) } }

    private var baseBorder: NSColor {
        if state == .invalid { return Themed.color(\.destructive, 0.35) }
        guard let accent else { return Themed.color(\.border, 0.7) }
        return OKLab.mix(accent, 0.34, Themed.color(\.contrastBorder))
    }

    var fill: NSColor { inRedesign(baseFill) { RedesignTokens.Surface.insetFill(dark: $0) } }

    private var baseFill: NSColor {
        if state == .invalid { return Themed.color(\.destructive, 0.08) }
        return accent?.withAlphaComponent(0.11) ?? Themed.color(\.accent, 0.4)
    }

    var dashed: Bool { kind == .unresolved || state == .unresolved }

    /// `[button:enabled&,a&]:hover`: the border at 48% and the fill at 17% on interactive chips.
    var hoverBorder: NSColor {
        guard let accent else { return border }
        return inRedesign(OKLab.mix(accent, 0.48, Themed.color(\.contrastBorder))) { RedesignTokens.Surface.rim(dark: $0) }
    }

    var hoverFill: NSColor { inRedesign(accent?.withAlphaComponent(0.17) ?? fill) { RedesignTokens.Surface.insetFill(dark: $0) } }
}

extension NSAttributedString.Key {
    /// The prompt text a chip stands for (its `source`).
    static let composerChipSource = NSAttributedString.Key("CandyComposerChipSource")
}

/// One chip in the prompt editor: a single attachment character that deletes, selects and moves
/// as one unit, drawn as T3's chip box at 14px text (`text-[0.86em]`, `h-[1.41em]`, `align-middle`).
final class ComposerChipAttachment: NSTextAttachment {
    let look: ComposerChipLook
    let source: String
    /// The label after `truncate` within the editor's width (`max-w-full`).
    private let label: String
    private let size: CGSize
    private let parentXHeight: CGFloat

    @MainActor init(look: ComposerChipLook, source: String, maxWidth: CGFloat) {
        self.look = look
        self.source = source
        (label, size) = Self.measure(look, maxWidth: maxWidth)
        parentXHeight = ComposerEditor.font.xHeight
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The label after `truncate` within `maxWidth` (`max-w-full`), and the chip's size.
    @MainActor static func measure(_ look: ComposerChipLook, maxWidth: CGFloat) -> (label: String, size: CGSize) {
        let font = chipFont
        func width(_ s: String) -> CGFloat { TextLine(NSAttributedString(string: s, attributes: [.font: font])).width }
        let detailWidth = look.detail.map { 0.33 * FileChipStyle.em(size) + TextLine(NSAttributedString(string: $0, attributes: [.font: detailFont])).width } ?? 0
        let reserve = ComposerDesign.current ? size + 0.2 * size + detailWidth : FileChipStyle.leading(size) + FileChipStyle.trailing(size) + detailWidth
        var text = look.label
        if width(text) + reserve > maxWidth {
            while !text.isEmpty, width(text + "…") + reserve > maxWidth { text.removeLast() }
            text += "…"
        }
        return (text, CGSize(width: width(text) + reserve, height: ComposerDesign.current ? 16 : FileChipStyle.height(size)))
    }

    static let size: CGFloat = 14
    @MainActor static var chipFont: NSFont { ComposerDesign.current ? DSFont.ui(size, weight: .medium) : FileChipStyle.font(size) }
    /// `text-3xs`.
    @MainActor static var detailFont: NSFont { DSFont.ui(10) }

    /// `vertical-align: middle`: the chip's center sits x-height / 2 above the baseline.
    var chipBounds: CGRect { CGRect(x: 0, y: parentXHeight / 2 - size.height / 2, width: size.width, height: size.height) }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        chipBounds
    }

    /// TextKit 2 hosts the chip as a view, which redraws itself in the editor's appearance.
    override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        ChipViewProvider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
    }

    var chipLabel: String { label }

    /// Drawing without views (offscreen snapshots): a 2x bitmap in the editor's appearance.
    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                        textContainer: NSTextContainer?) -> NSImage? {
        let look = look, label = label, size = size
        nonisolated(unsafe) let container = textContainer
        return MainActor.assumeIsolated {
            let appearance = container?.textView?.effectiveAppearance ?? NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!
            let scale = max(2, container?.textView?.window?.backingScaleFactor ?? 2)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)), pixelsHigh: Int(ceil(size.height * scale)),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let ctx = context.cgContext
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            appearance.performAsCurrentDrawingAppearance {
                let (icon, iconColor) = look.icon
                Self.draw(look: look, label: label, icon: icon, iconColor: iconColor, in: CGRect(origin: .zero, size: size), ctx: ctx)
            }
            NSGraphicsContext.restoreGraphicsState()
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            return image
        }
    }

    /// The chip box, icon and label in a flipped context. `thumbnail` replaces the icon with the
    /// picture (`size-[1.17em] rounded-sm object-cover`); `hovered` draws the interactive hover colors.
    @MainActor static func draw(look: ComposerChipLook, label: String, icon: IconDefinition, iconColor: NSColor?, in rect: CGRect, ctx: CGContext,
                                hovered: Bool = false, thumbnail: CGImage? = nil) {
        if ComposerDesign.current {
            draw3814(look: look, label: label, icon: icon, iconColor: iconColor, in: rect, ctx: ctx, hovered: hovered, thumbnail: thumbnail)
            return
        }
        let em = FileChipStyle.em(size)
        let radius = 0.5 * em
        let box = rect.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: box, cornerWidth: radius - 0.5, cornerHeight: radius - 0.5, transform: nil)
        ctx.setFillColor((hovered ? look.hoverFill : look.fill).cgColor)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor((hovered ? look.hoverBorder : look.border).cgColor)
        ctx.setLineWidth(1)
        if look.dashed { ctx.setLineDash(phase: 0, lengths: [3, 3]) }
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        let iconSize = 1.17 * em
        let iconRect = CGRect(x: rect.minX + 1 + 0.5 * em, y: rect.midY - iconSize / 2, width: iconSize, height: iconSize)
        if let thumbnail {
            ctx.saveGState()
            // `rounded-sm`: calc(var(--radius) - 4px), 6px.
            ctx.addPath(CGPath(roundedRect: iconRect, cornerWidth: min(6, iconRect.width / 2), cornerHeight: min(6, iconRect.height / 2), transform: nil))
            ctx.clip()
            // `object-cover`: the shorter side fills the square.
            let scale = max(iconRect.width / CGFloat(thumbnail.width), iconRect.height / CGFloat(thumbnail.height))
            let w = CGFloat(thumbnail.width) * scale, h = CGFloat(thumbnail.height) * scale
            ctx.translateBy(x: iconRect.midX - w / 2, y: iconRect.midY + h / 2)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(thumbnail, in: CGRect(x: 0, y: 0, width: w, height: h))
            ctx.restoreGState()
        } else if case .thread = look.kind, let project = look.project {
            // `ProjectFavicon` at `size-[1.17em] self-center`: the 16px favicon scaled into the icon box.
            ctx.saveGState()
            ctx.translateBy(x: iconRect.minX, y: iconRect.minY)
            ctx.scaleBy(x: iconSize / 16, y: iconSize / 16)
            ProjectMonogramView.draw(project, identity: ProjectMonogramView.identity(project), points: iconSize, ctx: ctx)
            ctx.restoreGState()
        } else {
            MarkdownView.drawIcon(icon, in: iconRect, color: (iconColor ?? look.foreground).cgColor, ctx: ctx)
        }
        // The label's `leading-tight` line box, centered in the chip.
        let line = TextLine(NSAttributedString(string: label, attributes: [.font: chipFont, .foregroundColor: look.foreground]))
        let lineHeight = 1.25 * em
        let baseline = line.baseline(top: rect.minY + (rect.height - lineHeight) / 2, lineHeight: lineHeight)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: iconRect.maxX + 0.33 * em, y: baseline)
        CTLineDraw(line.line, ctx)
        if let detail = look.detail {
            let d = TextLine(NSAttributedString(string: detail, attributes: [.font: detailFont, .foregroundColor: look.detailForeground]))
            ctx.textPosition = CGPoint(x: iconRect.maxX + 0.33 * em + line.width + 0.33 * em, y: d.baseline(top: rect.minY + (rect.height - 14) / 2, lineHeight: 14))
            CTLineDraw(d.line, ctx)
        }
        ctx.restoreGState()
    }
    @MainActor private static func draw3814(look: ComposerChipLook, label: String, icon: IconDefinition, iconColor: NSColor?,
                                          in rect: CGRect, ctx: CGContext, hovered: Bool, thumbnail: CGImage?) {
        // 4928's image chip is inline like the others: the bubble is gone (ContextChip.tsx:8-50, contextChipParts.tsx:173-198).
        let ink = look.foreground
        let x = rect.minX
        let iconRect = CGRect(x: x, y: rect.midY - size / 2, width: size, height: size)
        if let thumbnail {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: iconRect, cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.clip()
            let scale = max(size / CGFloat(thumbnail.width), size / CGFloat(thumbnail.height))
            let w = CGFloat(thumbnail.width) * scale, h = CGFloat(thumbnail.height) * scale
            ctx.translateBy(x: iconRect.midX - w / 2, y: iconRect.midY + h / 2); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(thumbnail, in: CGRect(x: 0, y: 0, width: w, height: h)); ctx.restoreGState()
        } else if case .thread = look.kind, let project = look.project {
            ctx.saveGState(); ctx.translateBy(x: x, y: iconRect.minY); ctx.scaleBy(x: size / 16, y: size / 16)
            ProjectMonogramView.draw(project, identity: ProjectMonogramView.identity(project), points: size, ctx: ctx); ctx.restoreGState()
        } else {
            // A file's pierre icon keeps its file-type color (`PierreEntryIcon`, contextChipParts.tsx:338 at 4928); lucide
            // glyphs take the chip's ink.
            MarkdownView.drawIcon(icon, in: iconRect, color: (iconColor ?? ink).cgColor, ctx: ctx)
        }
        let line = TextLine(NSAttributedString(string: label, attributes: [.font: chipFont, .foregroundColor: ink]))
        let baseline = line.baseline(top: rect.midY - 8, lineHeight: 16)
        let labelX = iconRect.maxX + 0.2 * size
        ctx.saveGState(); ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: labelX, y: baseline); CTLineDraw(line.line, ctx)
        if hovered {
            ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: labelX, y: baseline + 0.2 * size)); ctx.addLine(to: CGPoint(x: labelX + line.width, y: baseline + 0.2 * size)); ctx.strokePath()
        }
        if let detail = look.detail {
            let d = TextLine(NSAttributedString(string: detail, attributes: [.font: detailFont, .foregroundColor: ink]))
            ctx.textPosition = CGPoint(x: labelX + line.width + 0.33 * size, y: d.baseline(top: rect.midY - 7, lineHeight: 14)); CTLineDraw(d.line, ctx)
        }
        ctx.restoreGState()
    }

}

private final class ChipViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        guard let chip = textAttachment as? ComposerChipAttachment else { return }
        let look = chip.look, label = chip.chipLabel, size = chip.chipBounds.size
        view = MainActor.assumeIsolated { ChipView(look: look, label: label, frame: NSRect(origin: .zero, size: size)) }
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        (textAttachment as? ComposerChipAttachment)?.chipBounds ?? .zero
    }
}

/// The chip as a view: clicks fall through to the editor, which places the caret or selects.
private final class ChipView: NSView {
    let look: ComposerChipLook
    let label: String
    private var thumbnail: CGImage?
    private var load: Task<Void, Never>?
    init(look: ComposerChipLook, label: String, frame: NSRect) {
        self.look = look
        self.label = label
        super.init(frame: frame)
        setAccessibilityElement(false)
        if let record = look.threadRecord, let card = ComposerChipLook.threadHoverCard {
            // `ThreadHoverCardPopup side="top"`: the sidebar's card in place of a tooltip.
            let unreadable = look.state == .invalid
            let tip = TooltipController.attach(to: self, text: label)
            tip.content = { () -> NSView & PopupContent in
                if let model = card(record, unreadable) { return SidebarThreadHoverCardView(model) }
                return TooltipView(label)
            }
        }
        if case .mention(let path) = look.kind {
            // `WorkspaceEntryTooltip`: the path as written, then the size once the server answers for that exact file.
            let tip = TooltipController.attach(to: self, text: path)
            if let target = look.statTarget, let size = ComposerChipLook.mentionSize {
                var asked = false
                tip.textProvider = { [weak tip] in
                    if !asked {
                        asked = true
                        Task { @MainActor [weak tip] in
                            if let suffix = await size(target.environmentId, target.path) { tip?.text = path + suffix }
                        }
                    }
                    return tip?.text ?? path
                }
            }
        }
        // A fractional chip width must crop, never stretch the backing bitmap (that resample made the chip soft).
        layerContentsPlacement = .topLeft
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// TextKit places the chip at `vertical-align: middle`, usually between device pixels; snapping the origin to the
    /// nearest pixel keeps the box edges and the label sharp. Moves at most half a pixel off the text's middle.
    override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(snapped(newOrigin)) }
    override var frame: NSRect {
        get { super.frame }
        set { super.frame = NSRect(origin: snapped(newValue.origin), size: newValue.size) }
    }
    private func snapped(_ origin: NSPoint) -> NSPoint {
        guard let superview, window != nil else { return origin }
        return superview.backingAlignedRect(NSRect(origin: origin, size: .zero), options: .alignAllEdgesNearest).origin
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setFrameOrigin(frame.origin)
        load?.cancel(); load = nil
        if window == nil { thumbnail = nil }
        else if let source = look.previewSource {
            load = Task { [weak self] in
                let image = await ComposerImageIO.thumbnail(source, side: 40, cover: true)
                guard !Task.isCancelled, let self else { return }
                thumbnail = image
                needsDisplay = true
            }
        }
        needsDisplay = true
    }
    /// A move to a screen with another scale redraws at the new one.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        setFrameOrigin(frame.origin)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let (icon, iconColor) = look.icon
        ComposerChipAttachment.draw(look: look, label: label, icon: icon, iconColor: iconColor, in: bounds, ctx: ctx, thumbnail: thumbnail)
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}


/// 4928 solves each chip accent's OKLCH lightness to a 5:1 contrast on the theme's canvas, surfaces and message
/// bubble at runtime (`contextChipVariables`, apps/web/src/themePalette.ts:736-772, applied for the standard
/// themes at :1769). These are its results for the standard light and dark colors, read from T3's main chunk
/// in Chromium.
// ponytail: standard themes only; port contextChipVariables over ThemePalette when a custom T3 palette needs chips
enum ContextChipAccents {
    static let light: [String: UInt32] = [
        "citation": 0x2361be, "element": 0x8c5800, "environment": 0x327037, "file": 0x006a99, "image": 0x006a99,
        "mention": 0x006d80, "model": 0x6c6500, "pr-closed": 0xb23649, "pr-draft": 0x5d6470, "pr-merged": 0x6c51ba,
        "pr-open": 0x00724f, "pull-request": 0x5358c0, "review-comment": 0x6c51ba, "skill": 0x92439f,
        "terminal": 0x00724f, "thread": 0x006f6b, "video": 0xa54800,
    ]
    static let dark: [String: UInt32] = [
        "citation": 0x4e8cee, "element": 0xc27f19, "environment": 0x5c9b5e, "file": 0x0f96d3, "image": 0x0f96d3,
        "mention": 0x0d9ab4, "model": 0x989016, "pr-closed": 0xe46371, "pr-draft": 0x868e99, "pr-merged": 0x957bea,
        "pr-open": 0x08a170, "pull-request": 0x7983ef, "review-comment": 0x957bea, "skill": 0xbf6ecc,
        "terminal": 0x08a170, "thread": 0x009e97, "video": 0xdd6e29,
    ]
    static func standard(_ name: String) -> NSColor? {
        guard let l = light[name], let d = dark[name] else { return nil }
        return Themed.pick(light: color(l), dark: color(d))
    }
    static func color(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}
