import AppKit
import DesignSystem
import T3Store
import os

/// One card's lines from the sidebar row layout (6316 SidebarThreadRow.tsx:1747-1840), resolved when the row model
/// builds, so drawing reads them as they are.
public struct SidebarCardLines: Equatable, Sendable {
    /// The top line's items without a time that sits in the status slot.
    public var top: [SidebarRowToken]
    /// Nil when the line folds away.
    public var middle: [SidebarRowToken]?
    public var bottom: [SidebarRowToken]?
    public var titleLine: SidebarRowLine
    public var titleWraps: Bool
    /// No spacer shares the title's line, so the title takes the free space.
    public var titleStretches: Bool
    /// The layout ends the top line with the time, which then sits in the status slot.
    public var timeInSlot: Bool
    /// The slot shows the status: the time is there, or hidden.
    public var statusInSlot: Bool
    /// A wrapping title keeps its second line even when the text fits one.
    public var reservesWrappedTitle: Bool
    /// The card `li`'s height, `py-0.5` included (sidebarCardHeightRem, :590-603).
    public var height: CGFloat

    public static let `default` = resolve(SidebarRowLayouts.default) { _ in true }

    /// Under Fit a wrapped title off the top line grows to a second line only when it needs one (`titleGrows`,
    /// SidebarThreadRow.tsx:1751-1753); the top line and Same height always reserve it.
    public static func titleGrows(_ layout: SidebarRowLayout) -> Bool {
        let line = layout.titleLine
        return line != .top && !layout.keepsHeight && layout[line].contains { $0.id == .title && $0.form == .wrap }
    }

    /// `titleFitsOneLine`: whether a growing title fits on one line at the list's width; nil when unmeasured, which
    /// reserves the second line.
    public static func resolve(_ layout: SidebarRowLayout, titleFitsOneLine: Bool? = nil,
                               hasContent: (SidebarRowToken) -> Bool) -> SidebarCardLines {
        // The lines depend only on the layout, the title's fit and which items show, so a list of any length
        // builds a handful of them.
        var key = titleFitsOneLine == true ? 1 : 0
        for line in [layout.top, layout.middle, layout.bottom] {
            for token in line { key = key << 1 | (hasContent(token) ? 1 : 0) }
        }
        if let known = memo.withLockUnchecked({ $0.layout == layout ? $0.lines[key] : nil }) { return known }
        let built = build(layout, titleFitsOneLine: titleFitsOneLine, hasContent: hasContent)
        memo.withLockUnchecked {
            if $0.layout != layout { $0 = Memo(layout: layout) }
            $0.lines[key] = built
        }
        return built
    }

    /// The lines built so far for the last layout asked for.
    private struct Memo { var layout: SidebarRowLayout; var lines: [Int: SidebarCardLines] = [:] }
    private static let memo = OSAllocatedUnfairLock(uncheckedState: Memo(layout: SidebarRowLayouts.default))

    private static func build(_ layout: SidebarRowLayout, titleFitsOneLine: Bool?,
                              hasContent: (SidebarRowToken) -> Bool) -> SidebarCardLines {
        let lines = SidebarRowLayouts.resolveLines(layout, hasContent: hasContent)
        let titleLine = layout.titleLine
        // A growing title that fits draws as a one-line title.
        let fits = titleGrows(layout) && titleFitsOneLine == true
        let titleWraps = !fits && layout[titleLine].contains { $0.id == .title && $0.form == .wrap }
        let reserves = titleWraps
        let slotTime = layout.top.last?.id == .time ? layout.top.last : nil
        let titleStretches = !layout[titleLine].contains { $0.id == .spacer }
        let middleFolds = lines.middle == nil, bottomFolds = lines.bottom == nil
        let height = 4 + 16 + 20 + (middleFolds ? 0 : 24) + (bottomFolds ? 0 : titleLine == .bottom ? 22 : 18) + (reserves ? 20 : 0)
        return SidebarCardLines(
            top: lines.top.filter { $0 != slotTime }, middle: lines.middle, bottom: lines.bottom, titleLine: titleLine,
            titleWraps: titleWraps, titleStretches: titleStretches, timeInSlot: slotTime != nil,
            statusInSlot: slotTime != nil || layout.hidden.contains { $0.id == .time },
            reservesWrappedTitle: reserves, height: CGFloat(height))
    }

    /// Whether a row's title fits one line of a card `cardWidth` wide, beside the other items on its line. Items whose
    /// width depends on their text count as filling the line, so a doubt reserves the second line instead of clipping.
    // ponytail: badge widths are upper estimates, measure the badges if a title that fits ever takes two lines
    static func titleFitsOneLine(_ row: SidebarRowModel, layout: SidebarRowLayout, cardWidth: CGFloat) -> Bool {
        var room = cardWidth - 20 // `px-2.5`
        for token in layout[layout.titleLine] where token.id != .title && token.id != .spacer && row.hasContent(token) {
            let width: CGFloat? = switch token.id {
            case .projectIcon: 16
            case .terminals: 14
            case .agents: CGFloat(max(1, row.providers.count)) * 18
            case .pullRequest: 72
            case .issues: 56
            case .subagents: 36
            case .environment, .branch: token.form == .compact ? 14 : nil
            default: nil
            }
            guard let width else { return false }
            room -= width + SidebarCardLineLayout.gap
        }
        let font = DSFont.ui(14, weight: row.recedes ? .regular : .medium)
        return ceil((row.title as NSString).size(withAttributes: [.font: font]).width) + 1 <= room
    }

    /// A folder or outline row's lines: the items that stay on the title's line, then one line under it.
    public struct FolderLines: Equatable, Sendable {
        public var titleLine: [SidebarRowToken]
        /// Nil when the line folds away.
        public var meta: [SidebarRowToken]?
    }

    /// Folder and outline rows draw the title themselves (6316 SidebarThreadRow.tsx:1754-1797): the title's line keeps
    /// its other items and every other line joins one line under it, without the project, the title and the time. An
    /// outline row ends that line with its pull request and provider icon, and always keeps it.
    public static func folder(_ layout: SidebarRowLayout, outline: Bool,
                              hasContent: (SidebarRowToken) -> Bool) -> FolderLines {
        let visible: [SidebarRowLine] = [.top, .middle, .bottom]
        let titleLine = layout.titleLine
        func endsOutline(_ t: SidebarRowToken) -> Bool { outline && (t.id == .pullRequest || t.id == .agents) }
        func withoutFolderItems(_ tokens: [SidebarRowToken]) -> [SidebarRowToken] {
            tokens.filter { ![.projectIcon, .projectName, .title, .time].contains($0.id) && !endsOutline($0) }
        }
        let all = visible.flatMap { layout[$0] }
        let ends = [SidebarRowItemId.pullRequest, .agents].flatMap { id in all.filter { endsOutline($0) && $0.id == id } }
        var lines = SidebarRowLayout()
        lines.middle = withoutFolderItems(layout[titleLine])
        lines.bottom = withoutStraySpacers(visible.filter { $0 != titleLine }.flatMap { withoutFolderItems(layout[$0]) } + ends)
        lines.keepLines = layout.keepsHeight || outline ? [.bottom] : []
        let resolved = SidebarRowLayouts.resolveLines(lines, hasContent: hasContent)
        return FolderLines(titleLine: resolved.middle ?? [], meta: resolved.bottom)
    }

    /// `withoutStraySpacers` (SidebarThreadRow.tsx:995-1004): no spacer at either end or after another spacer.
    static func withoutStraySpacers(_ tokens: [SidebarRowToken]) -> [SidebarRowToken] {
        tokens.enumerated().filter { i, t in
            t.id != .spacer || i > 0 && i < tokens.count - 1 && tokens[i - 1].id != .spacer
                && tokens[(i + 1)...].contains { $0.id != .spacer }
        }.map(\.1)
    }

    /// The tokens of a visible line.
    public subscript(line: SidebarRowLine) -> [SidebarRowToken]? {
        switch line { case .top: top; case .middle: middle; case .bottom: bottom; case .hidden: nil }
    }

    public func shows(_ id: SidebarRowItemId) -> Bool {
        [top, middle ?? [], bottom ?? []].contains { $0.contains { $0.id == id } } || id == .time && statusInSlot
    }
}

/// Places one line's items the way the card's flex line does (`flex gap-1.5`, sidebarRowLayout.ts:12-28): fixed items
/// keep their width, text items share what is left evenly up to their own width, a title with no spacer beside it
/// takes all it can, and spacers get the rest. A spacer cancels the gap before it (`-ml-1.5`). A crowded line clips.
public enum SidebarCardLineLayout {
    public enum Item: Equatable {
        case fixed(CGFloat)
        /// Text that shares the line: grows to `natural` at most, shrinks to `min`.
        case text(natural: CGFloat, min: CGFloat)
        /// The title with nothing to share its line: as wide as the line lets it.
        case stretch(min: CGFloat)
        case spacer
    }

    static let gap: CGFloat = 6

    /// Each item's x and width within `[x0, x1]`.
    public static func place(_ items: [Item], from x0: CGFloat, to x1: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        guard !items.isEmpty else { return [] }
        var fixed: CGFloat = 0
        for (i, item) in items.enumerated() {
            if i > 0 { fixed += gap }
            if item == .spacer { fixed -= gap }
            if case .fixed(let w) = item { fixed += w }
        }
        // Flexible items start at 0 (`basis-0`): text and the title grow 100 times as fast as a spacer.
        var sizes = [CGFloat](repeating: 0, count: items.count)
        var frozen = Set<Int>()
        let flexible = items.indices.filter { if case .fixed = items[$0] { false } else { true } }
        func bounds(_ i: Int) -> (CGFloat, CGFloat) {
            switch items[i] {
            case .text(let natural, let minimum): (minimum, max(minimum, natural))
            case .stretch(let minimum): (minimum, .infinity)
            default: (0, .infinity)
            }
        }
        func grow(_ i: Int) -> CGFloat { items[i] == .spacer ? 1 : 100 }
        while true {
            let open = flexible.filter { !frozen.contains($0) }
            if open.isEmpty { break }
            let free = (x1 - x0) - fixed - frozen.reduce(0) { $0 + sizes[$1] }
            let total = open.reduce(0) { $0 + grow($1) }
            var violation: CGFloat = 0
            var clamped: [Int: CGFloat] = [:]
            for i in open {
                let target = max(0, free) * grow(i) / total
                let (lo, hi) = bounds(i)
                let size = min(hi, max(lo, target))
                sizes[i] = size
                if size != target { clamped[i] = size - target; violation += size - target }
            }
            if clamped.isEmpty { break }
            // CSS flexbox: freeze the min violations when the total is positive, the max ones when negative.
            let freeze = clamped.filter { violation > 0 ? $0.value > 0 : violation < 0 ? $0.value < 0 : true }.map(\.key)
            frozen.formUnion(freeze)
            if freeze.isEmpty { break }
        }
        var out: [(x: CGFloat, width: CGFloat)] = []
        var x = x0
        for (i, item) in items.enumerated() {
            if i > 0 { x += gap }
            if item == .spacer { x -= gap }
            let w: CGFloat = if case .fixed(let fw) = item { fw } else { sizes[i] }
            // `overflow-x-clip`: what runs past the line's end is cut.
            out.append((x, max(0, min(w, x1 - x))))
            x += w
        }
        return out
    }
}
