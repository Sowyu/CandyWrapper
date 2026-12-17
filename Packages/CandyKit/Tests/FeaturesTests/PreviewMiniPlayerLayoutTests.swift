import CoreGraphics
import Testing
@testable import Features

/// previewMiniPlayerLayout.test.ts and chatCanvasLayout.test.ts at 6347.
@Suite struct PreviewMiniPlayerLayoutTests {
    typealias L = PreviewMiniPlayerLayout
    let container = CGSize(width: 1000, height: 700)
    let source = CGSize(width: 1600, height: 1000)
    let phone = CGSize(width: 390, height: 844)
    let gap: CGFloat = 12
    let composer = L.Composer(left: 100, right: 900, height: 150)
    var tallComposer: L.Obstacles { L.Obstacles(composer: L.Composer(left: 100, right: 900, height: 300)) }

    @Test func framesMatchT3() {
        // input width, position, source, obstacles -> frame
        let findBar = { (bottom: CGFloat) in L.Obstacles(composer: tallComposer.composer, detailsCard: L.Card(left: 100, right: 988, bottom: bottom)) }
        let cases: [(CGFloat?, CGPoint?, CGSize, L.Obstacles, CGRect)] = [
            // A portrait phone's default preview fits the default box.
            (nil, nil, phone, .none, CGRect(x: 1000 - 12 - 148, y: 12, width: 148, height: 320)),
            // Shrinks to the space above the composer without losing the stored width.
            (800, CGPoint(x: 100, y: 80), source, tallComposer, CGRect(x: 100, y: 12, width: 602, height: 376)),
            // A default-size player fits between the find bar and the composer.
            (nil, CGPoint(x: 600, y: 300), phone, findBar(100), CGRect(x: 600, y: 100 + 12, width: 128, height: 276)),
            (nil, nil, phone, findBar(100), CGRect(x: 860, y: 100 + 12, width: 128, height: 276)),
        ]
        for (width, position, source, obstacles, expected) in cases {
            #expect(L.frame(width: width, position: position, source: source, container: container, obstacles: obstacles) == expected)
        }
        let low = L.frame(width: nil, position: CGPoint(x: 600, y: 300), source: phone, container: container, obstacles: findBar(300))
        #expect(low.size == CGSize(width: 148, height: 320))
    }

    @Test func resizeMatchesT3() {
        let cases: [(CGRect, L.Direction, CGPoint, CGRect)] = [
            // Corner motion projects onto the aspect-ratio diagonal.
            (CGRect(x: 300, y: 200, width: 320, height: 200), L.Direction(south: true, east: true), CGPoint(x: 20, y: 100),
             CGRect(x: 300, y: 200, width: 379, height: 237)),
            // Stops at the container edge in the drag direction.
            (CGRect(x: 600, y: 12, width: 320, height: 200), L.Direction(east: true), CGPoint(x: 500, y: 0),
             CGRect(x: 600, y: 12, width: 388, height: 243)),
        ]
        for (start, direction, delta, expected) in cases {
            #expect(L.resize(start: start, direction: direction, delta: delta, source: source, container: container) == expected)
        }
    }

    @Test func slidesSidewaysPastTheComposer() {
        let p = L.clamp(CGPoint(x: 850, y: 500), container: container, player: CGSize(width: 60, height: 150),
                        obstacles: L.Obstacles(composer: composer))
        #expect(p == CGPoint(x: composer.right + gap, y: 500))
    }

}

/// chatCanvasLayout.test.ts at 6347.
@Suite struct ChatCanvasLayoutTests {
    typealias C = ChatCanvasLayout
    static let source = CGSize(width: 1600, height: 1000)
    static let preview = C.Preview(width: nil, position: nil, source: source)
    static func resolve(_ width: CGFloat, _ player: C.Preview? = preview, height: CGFloat = 900) -> C.Result {
        C.resolve(container: CGSize(width: width, height: height), preview: player, composerHeight: 180)
    }
    static func player(_ width: CGFloat?, _ x: CGFloat, _ y: CGFloat, source: CGSize = source) -> C.Preview {
        C.Preview(width: width, position: CGPoint(x: x, y: y), source: source)
    }
    static func clear(_ r: C.Result) -> Bool {
        let f = r.frame!
        return f.maxX <= r.chat.left - 12 || f.minX >= r.chat.left + r.chat.width + 12
    }
    static func lane(_ left: CGFloat, _ width: CGFloat, _ start: CGFloat, _ end: CGFloat) -> C.Lane {
        C.Lane(left: left, width: width, insetStart: start, insetEnd: end)
    }

    @Test func compactCanvasKeepsChatFixed() {
        let original = Self.resolve(744, nil).chat
        for x in [12, 744 / 2, 744 - 252] as [CGFloat] {
            let r = Self.resolve(744, Self.player(240, x, 200, source: CGSize(width: 390, height: 844)))
            #expect(r.chat == original)
            #expect(r.overlapsChat)
        }
    }

    @Test func reflowsOnceTheCanvasHasRoom() {
        let r = Self.resolve(953, Self.player(240, 701, 200))
        #expect(r.chat.left == 48 && r.chat.width == 641)
        #expect(Self.clear(r))
        #expect(Self.resolve(953, Self.player(240, 12, 200)).chat == Self.lane(264, 641, 216, 0))
        #expect(Self.clear(Self.resolve(953, Self.player(240, 12, 200))))
        #expect(Self.resolve(953, Self.player(240, 300, 200)).chat == Self.lane(265, 640, 217, 0))
        #expect(Self.resolve(1600, Self.player(240, 12, 200)).chat == Self.resolve(1600, nil).chat)
    }

    @Test func dragsAcrossANarrowCanvas() {
        let start = Self.resolve(900, Self.player(nil, 900 - 332, 200)).frame!
        let moved = Self.resolve(900, Self.player(nil, start.minX - 300, start.minY)).frame!
        #expect(moved == start.offsetBy(dx: -300, dy: 0))
        #expect(Self.resolve(900, Self.player(nil, start.minX, start.minY)).frame == start)
    }

    @Test func leftwardDragStopsBeforePushingChatRight() {
        let centered = Self.resolve(1344, nil).chat
        for x in [1100, 800, 700, 600, 400, 12, -100] as [CGFloat] {
            let r = Self.resolve(1344, Self.player(nil, x, 500))
            #expect(r.frame!.minX >= 700)
            #expect(r.chat.left <= centered.left)
            #expect(r.chat.insetStart == 0)
            #expect(r.chat.width >= 640)
            #expect(Self.clear(r))
        }
        #expect(Self.resolve(1344, Self.player(nil, 12, 500)).frame!.minX == 700)
    }

    @Test func draggedPlayerStaysAboveTheComposerWithNoLaneBesideIt() {
        let r = Self.resolve(1000, Self.player(nil, 12, 700))
        #expect(r.chat == Self.resolve(1000, nil).chat)
        #expect(r.frame!.minX == 12)
        #expect(r.frame!.maxY <= 708)
    }

    static func wide(_ width: CGFloat, preview: C.Preview? = nil, html: CGFloat = 1152) -> C.Result {
        C.resolve(container: CGSize(width: width, height: 900), preview: preview, maxChatWidth: 736, maxHtmlPreviewWidth: html, composerHeight: 180)
    }

    @Test func htmlPreviewLane() {
        #expect(Self.wide(1600).chat == Self.wide(1600, html: 736).chat)
        #expect(Self.wide(1600).htmlPreview == (224, 1152))
        #expect(Self.wide(1200).htmlPreview == (48, 1104))
        #expect(Self.wide(1600, html: 1600).htmlPreview == (48, 1504))
        let r = Self.wide(1600, preview: Self.player(240, 12, 200))
        #expect(r.frame!.maxX < r.chat.left)
        #expect(r.htmlPreview.width > r.chat.width)
        #expect(r.htmlPreview.left >= r.frame!.maxX + 12)
    }

    static func withCard(_ width: CGFloat, _ player: C.Preview? = nil) -> C.Result {
        C.resolve(container: CGSize(width: width, height: 900), preview: player, maxChatWidth: 736, composerHeight: 180,
                  detailsCard: .init(left: width - 292, right: width - 12, bottom: 400))
    }

    @Test func detailsCardBesideChat() {
        #expect(Self.withCard(1500).chat == Self.lane(382, 736, 0, 0))
        #expect(Self.withCard(1108).chat.left == 48 && Self.withCard(1108).chat.width == 736)
        #expect(Self.withCard(1028).chat == Self.lane(48, 656, 0, 276))
        #expect(Self.withCard(1012).chat.left == 48 && Self.withCard(1012).chat.width == 640)
        #expect(Self.withCard(1228, Self.player(240, 12, 200)).chat == Self.lane(264, 640, 216, 276))
    }
}
