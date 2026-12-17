import CoreGraphics

/// previewMiniPlayerLayout.ts and chatCanvasLayout.ts at 6347 (#25029 #46229 #51879 #52861): where a floating
/// preview sits in the chat canvas and where the chat column goes beside it. Coordinates run from the canvas's
/// top-left corner, y down, as CSS does.
public enum PreviewMiniPlayerLayout {
    public static let edgeGap: CGFloat = 12
    public static let minSize = CGSize(width: 240, height: 150)
    static let defaultBox = CGSize(width: 320, height: 320)

    public struct Composer: Equatable, Sendable {
        public var left: CGFloat, right: CGFloat, height: CGFloat
        public init(left: CGFloat, right: CGFloat, height: CGFloat) { self.left = left; self.right = right; self.height = height }
    }

    /// The details card, or the find bar, hanging from the top of the canvas.
    public struct Card: Equatable, Sendable {
        public var left: CGFloat, right: CGFloat, bottom: CGFloat
        public init(left: CGFloat, right: CGFloat, bottom: CGFloat) { self.left = left; self.right = right; self.bottom = bottom }
    }

    public struct Obstacles: Equatable, Sendable {
        public var composer: Composer?
        public var detailsCard: Card?
        public init(composer: Composer? = nil, detailsCard: Card? = nil) { self.composer = composer; self.detailsCard = detailsCard }
        public static let none = Obstacles()
    }

    private struct Span { var left: CGFloat, right: CGFloat }
    private static func span(_ x: CGFloat, _ width: CGFloat) -> Span { Span(left: x, right: x + width) }
    private static func overlaps(_ a: Span, _ left: CGFloat, _ right: CGFloat) -> Bool { a.left < right && a.right > left }

    private static func floor(_ s: Span, _ container: CGSize, _ o: Obstacles) -> CGFloat {
        guard let c = o.composer, overlaps(s, c.left, c.right) else { return container.height }
        return container.height - max(0, c.height)
    }

    private static func ceiling(_ s: Span, _ o: Obstacles) -> CGFloat {
        guard let d = o.detailsCard, overlaps(s, d.left, d.right) else { return 0 }
        return max(0, d.bottom)
    }

    private static func availableArea(_ container: CGSize, _ o: Obstacles, _ s: Span?) -> CGSize {
        let height = s.map { floor($0, container, o) - ceiling($0, o) } ?? container.height - max(0, o.composer?.height ?? 0)
        return CGSize(width: container.width - edgeGap * 2, height: height - edgeGap * 2)
    }

    private static func minimumWidth(_ source: CGSize) -> CGFloat { minSize.height * source.width / source.height }

    private static func fitWidth(_ desired: CGFloat, _ source: CGSize, _ max: CGSize, minimum: CGFloat? = nil) -> CGSize {
        let aspect = source.width / source.height
        let width = Swift.min(Swift.max(desired, minimum ?? minimumWidth(source)), Swift.max(1, max.width), Swift.max(1, max.height * aspect))
        return CGSize(width: width.rounded(), height: (width / aspect).rounded())
    }

    private static func defaultWidth(_ source: CGSize) -> CGFloat {
        min(defaultBox.width, defaultBox.height * source.width / source.height)
    }

    private static func clampToContainer(_ p: CGPoint, _ container: CGSize, _ player: CGSize, minimumX: CGFloat = edgeGap) -> CGPoint {
        CGPoint(x: min(max(p.x, minimumX, edgeGap), max(edgeGap, container.width - player.width - edgeGap)),
                y: min(max(p.y, edgeGap), max(edgeGap, container.height - player.height - edgeGap)))
    }

    private static func overlapsObstacle(_ p: CGPoint, _ player: CGSize, _ container: CGSize, _ o: Obstacles) -> Bool {
        let s = span(p.x, player.width)
        return p.y + player.height > floor(s, container, o) || p.y < ceiling(s, o)
    }

    /// `clampPreviewMiniPlayerPosition`: inside the canvas, below the card and above the composer, or beside
    /// them when that is the shorter move.
    public static func clamp(_ position: CGPoint, container: CGSize, player: CGSize, obstacles o: Obstacles = .none,
                             minimumX: CGFloat = edgeGap) -> CGPoint {
        let inside = clampToContainer(position, container, player, minimumX: minimumX)
        if !overlapsObstacle(inside, player, container, o) { return inside }
        let gap = edgeGap
        func fitRows(_ x: CGFloat) -> CGPoint {
            let s = span(x, player.width)
            return CGPoint(x: x, y: min(container.height - gap - player.height,
                                        max(min(inside.y, floor(s, container, o) - gap - player.height), ceiling(s, o) + gap, gap)))
        }
        let fallback = fitRows(inside.x)
        let s = span(inside.x, player.width)
        var beside: [CGFloat] = []
        if let c = o.composer, overlaps(s, c.left, c.right) { beside += [c.left - gap - player.width, c.right + gap] }
        if let d = o.detailsCard, overlaps(s, d.left, d.right) { beside += [d.left - gap - player.width, d.right + gap] }
        var best = fallback
        var bestDistance = overlapsObstacle(fallback, player, container, o) ? CGFloat.infinity : abs(fallback.y - inside.y)
        for x in beside {
            let candidate = fitRows(x)
            if clampToContainer(candidate, container, player, minimumX: minimumX).x != x || overlapsObstacle(candidate, player, container, o) { continue }
            let distance = abs(x - inside.x) + abs(candidate.y - inside.y)
            if distance < bestDistance { best = candidate; bestDistance = distance }
        }
        return best
    }

    /// `resolvePreviewMiniPlayerFrame`: clamped per layout without storing it, so a narrow canvas keeps the
    /// chosen width for when it widens again.
    public static func frame(width: CGFloat?, position: CGPoint?, source: CGSize, container: CGSize,
                             obstacles o: Obstacles = .none) -> CGRect {
        let stored = position != nil && width != nil
        let size = fitWidth(width ?? defaultWidth(source), source,
                            availableArea(container, stored ? Obstacles(composer: o.composer) : o,
                                          stored ? span(clampToContainer(position!, container, CGSize(width: width!, height: 0)).x, width!) : nil),
                            minimum: width)
        func anchor(_ w: CGFloat) -> CGPoint {
            position ?? (o.detailsCard.map { CGPoint(x: $0.right - w, y: $0.bottom + edgeGap) }
                         ?? CGPoint(x: container.width - edgeGap - w, y: edgeGap))
        }
        func place(_ player: CGSize) -> CGRect {
            CGRect(origin: clamp(anchor(player.width), container: container, player: player, obstacles: o), size: player)
        }
        let placed = place(size)
        if width != nil || !overlapsObstacle(placed.origin, size, container, o) { return placed }
        // A stored width keeps its size on purpose.
        let area = availableArea(container, o, span(placed.minX, size.width))
        return area.height < minSize.height ? placed : place(fitWidth(size.width, source, area))
    }

    public struct Direction: Equatable, Sendable {
        public var north = false, south = false, east = false, west = false
        public init(north: Bool = false, south: Bool = false, east: Bool = false, west: Bool = false) {
            self.north = north; self.south = south; self.east = east; self.west = west
        }
    }

    /// `resizePreviewMiniPlayer`: a corner projects its motion onto the aspect-ratio diagonal.
    public static func resize(start: CGRect, direction d: Direction, delta: CGPoint, source: CGSize, container: CGSize,
                              obstacles o: Obstacles = .none) -> CGRect {
        let right = start.minX + start.width, bottom = start.minY + start.height
        let s = span(start.minX, start.width)
        let fl = floor(s, container, o), ce = ceiling(s, o)
        let max = CGSize(width: d.west ? right - edgeGap : d.east ? container.width - edgeGap - start.minX : container.width - edgeGap * 2,
                         height: d.north ? bottom - ce - edgeGap : d.south ? fl - edgeGap - start.minY : fl - ce - edgeGap * 2)
        let desiredWidth = start.width + (d.east ? delta.x : d.west ? -delta.x : 0)
        let desiredHeight = start.height + (d.south ? delta.y : d.north ? -delta.y : 0)
        let horizontal = d.east || d.west, vertical = d.north || d.south
        let aspect = source.width / source.height
        let desired = horizontal && vertical ? (desiredWidth + desiredHeight / aspect) / (1 + 1 / (aspect * aspect))
            : horizontal ? desiredWidth : desiredHeight * aspect
        let size = fitWidth(desired, source, max, minimum: min(start.width, minimumWidth(source)))
        let position = clamp(CGPoint(x: d.west ? right - size.width : start.minX, y: d.north ? bottom - size.height : start.minY),
                             container: container, player: size, obstacles: o)
        return CGRect(origin: position, size: size)
    }
}

/// `resolveChatCanvasLayout` (chatCanvasLayout.ts at 6347): the chat column moves beside a floating preview
/// when the canvas has room, and the preview keeps clear of the details card, the find bar and the composer.
public enum ChatCanvasLayout {
    static let gap: CGFloat = 12
    public static let detailsCardClearance: CGFloat = 32
    public typealias P = PreviewMiniPlayerLayout

    public struct Preview: Equatable, Sendable {
        public var width: CGFloat?
        public var position: CGPoint?
        public var source: CGSize
        public init(width: CGFloat?, position: CGPoint?, source: CGSize) { self.width = width; self.position = position; self.source = source }
    }

    public struct Lane: Equatable, Sendable {
        public var left: CGFloat, width: CGFloat, insetStart: CGFloat, insetEnd: CGFloat
        public init(left: CGFloat, width: CGFloat, insetStart: CGFloat, insetEnd: CGFloat) {
            self.left = left; self.width = width; self.insetStart = insetStart; self.insetEnd = insetEnd
        }
    }

    public struct Result: Equatable, Sendable {
        public var chat: Lane
        public var htmlPreview: (left: CGFloat, width: CGFloat)
        public var frame: CGRect?
        public var overlapsChat: Bool
        public var overlapsDetailsCard: Bool
        public static func == (a: Result, b: Result) -> Bool {
            a.chat == b.chat && a.htmlPreview == b.htmlPreview && a.frame == b.frame && a.overlapsChat == b.overlapsChat
                && a.overlapsDetailsCard == b.overlapsDetailsCard
        }
    }

    public static func resolve(container: CGSize, preview: Preview?, padding: CGFloat = 48, maxChatWidth: CGFloat = 768,
                               maxHtmlPreviewWidth: CGFloat? = nil, minChatWidth: CGFloat = 640, composerHeight: CGFloat = 0,
                               detailsCard: P.Card? = nil, findBar: P.Card? = nil) -> Result {
        let maxHtml = maxHtmlPreviewWidth ?? maxChatWidth
        let centeredWidth = max(0, min(maxChatWidth, container.width - padding * 2))
        let laneRight = detailsCard.map { $0.left - detailsCardClearance } ?? container.width - padding
        let normalWidth = max(0, min(centeredWidth, laneRight - padding))
        let normalLeft = max(padding, min((container.width - normalWidth) / 2, laneRight - normalWidth))
        var chat = Lane(left: normalLeft, width: normalWidth, insetStart: 0, insetEnd: max(0, container.width - normalLeft * 2 - normalWidth))
        var frame: CGRect?
        var overlapsChat = false
        if let preview, container.width > 0, container.height > 0 {
            let explicitlySized = preview.width != nil
            let canReflowChat = normalWidth == centeredWidth
                && container.width > padding + minChatWidth + P.minSize.width + gap * 2
            var f = P.frame(width: preview.width, position: preview.position, source: preview.source, container: container)
            // Reserve a chat lane only if the preview still has room to drag.
            let minimumX = explicitlySized || !canReflowChat || container.width <= padding + minChatWidth + f.width + gap * 2
                ? gap : padding + minChatWidth + gap
            if preview.position == nil { f.origin.y = container.height - f.height - gap }
            if explicitlySized, composerHeight > 0 {
                let laneWidth = min(normalWidth, minChatWidth)
                let transitionWidth = max(gap, normalWidth - laneWidth)
                let lift = min(1, max(0, (padding + normalWidth + gap - f.minX) / transitionWidth))
                if lift > 0 {
                    f = P.frame(width: f.width, position: f.origin, source: preview.source,
                                container: CGSize(width: container.width, height: max(gap * 2 + 1, container.height - composerHeight * lift)))
                }
            }
            let findObstacles = findBar.map { P.Obstacles(detailsCard: $0) } ?? .none
            let preferred = CGRect(origin: P.clamp(f.origin, container: container, player: f.size, obstacles: findObstacles, minimumX: minimumX), size: f.size)
            let dragObstacle: P.Card? = if let detailsCard, let findBar {
                P.Card(left: min(detailsCard.left, findBar.left), right: max(detailsCard.right, findBar.right),
                       bottom: max(detailsCard.bottom, findBar.bottom))
            } else { detailsCard ?? findBar }
            let cardObstacle = preview.position == nil ? dragObstacle : findBar
            f.origin = P.clamp(f.origin, container: container, player: f.size, obstacles: P.Obstacles(detailsCard: cardObstacle), minimumX: minimumX)
            func laneAt(_ left: CGFloat, _ width: CGFloat) -> Lane {
                Lane(left: left, width: width, insetStart: left - padding, insetEnd: max(0, container.width - padding - left - width))
            }
            func chatBeside(_ player: CGRect) -> Lane? {
                if player.minX >= normalLeft + normalWidth + gap { return chat }
                guard canReflowChat else { return nil }
                let width = min(maxChatWidth, player.minX - gap - padding)
                if width < minChatWidth {
                    let start = player.maxX + gap
                    if start <= normalLeft { return chat }
                    let endWidth = min(maxChatWidth, laneRight - start)
                    return endWidth >= minChatWidth ? laneAt(start, endWidth) : nil
                }
                let left = min(normalLeft, player.minX - gap - width)
                return Lane(left: left, width: width, insetStart: 0, insetEnd: max(0, container.width - left * 2 - width))
            }
            var next = chatBeside(f)
            if next == nil, detailsCard != nil {
                next = chatBeside(preferred)
                if next != nil { f = preferred }
            }
            if let next { chat = next } else { overlapsChat = true }
            if overlapsChat, explicitlySized, canReflowChat {
                let width = min(normalWidth, minChatWidth)
                let previewOnLeft = f.minX + f.width / 2 < (padding + laneRight) / 2
                chat = laneAt(previewOnLeft ? laneRight - width : padding, width)
            } else if overlapsChat {
                let composer = P.Composer(left: chat.left, right: chat.left + chat.width, height: composerHeight)
                let obstacles = P.Obstacles(composer: composer, detailsCard: cardObstacle)
                f = P.frame(width: preview.width, position: preview.position, source: preview.source, container: container, obstacles: obstacles)
                f.origin = P.clamp(preview.position ?? CGPoint(x: f.minX, y: container.height - f.height - gap),
                                   container: container, player: f.size, obstacles: obstacles, minimumX: minimumX)
                if f.minX < composer.right, f.maxX > composer.left, f.maxY > container.height - composerHeight {
                    f.origin = P.clamp(f.origin, container: container, player: f.size,
                                       obstacles: P.Obstacles(composer: composer, detailsCard: findBar), minimumX: minimumX)
                }
            }
            frame = f
        }
        let overlapsDetailsCard = frame.map { f in detailsCard.map { f.minX < $0.right && f.maxX > $0.left && f.minY < $0.bottom } ?? false } ?? false
        // A wider HTML preview stays centered on the chat column while that fits, clear of the card and the player.
        let playerOnLeft = frame.map { $0.maxX + gap <= chat.left } ?? false
        let laneStart = frame.map { playerOnLeft ? $0.maxX + gap : padding } ?? padding
        let laneEnd = frame.map { !playerOnLeft ? min(laneRight, $0.minX - gap) : laneRight } ?? laneRight
        let htmlWidth = overlapsChat ? 0 : min(maxHtml, laneEnd - laneStart)
        let html = htmlWidth > chat.width
            ? (left: max(laneStart, min(chat.left + (chat.width - htmlWidth) / 2, laneEnd - htmlWidth)), width: htmlWidth)
            : (left: chat.left, width: chat.width)
        return Result(chat: chat, htmlPreview: html, frame: frame, overlapsChat: overlapsChat, overlapsDetailsCard: overlapsDetailsCard)
    }
}
