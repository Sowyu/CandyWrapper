import AppKit
import Testing
@testable import Features

/// Pictures inside running text and table cells (`.chat-markdown img { display: inline-block }`, index.css:2212-2214 at 6360).
@MainActor struct MarkdownInlineImageTests {
    static func layout(_ text: String, width: CGFloat) -> MarkdownLayout { MarkdownLayout(document: MarkdownDocument(parsing: text), width: width) }
    static func pictures(_ layout: MarkdownLayout) -> [(name: String, rect: CGRect)] {
        layout.items.compactMap { if case .remoteImage(let url, _, let r) = $0 { (url.lastPathComponent, r) } else { nil } }
    }

    @Test func beforeAndAfterTableDrawsItsPictures() {
        MarkdownImages.record(CGSize(width: 1200, height: 800), for: "https://x.dev/inline/before.png")
        MarkdownImages.record(CGSize(width: 1200, height: 800), for: "https://x.dev/inline/after.png")
        let table = "| Before | After |\n| --- | --- |\n| ![b](https://x.dev/inline/before.png) | <img src=\"https://x.dev/inline/after.png\" alt=\"a\"> |"
        for width in [320.0, 700, 1200] {
            let layout = Self.layout(table, width: width), shown = Self.pictures(layout)
            #expect(shown.map(\.name) == ["before.png", "after.png"])
            guard shown.count == 2 else { continue }
            let (before, after) = (shown[0].rect, shown[1].rect)
            #expect(before.maxX <= after.minX && after.maxX <= width + 0.5, "\(width): \(before) \(after)")
            #expect(abs(before.height - before.width * 2 / 3) < 0.5 && before.width > 100, "\(width): \(before)")
            #expect(before.minY == after.minY && layout.height > before.maxY)
            #expect(layout.scrollers.allSatisfy { $0.contentWidth <= $0.viewport.width }, "shrinks instead of scrolling")
        }
    }

    /// Apple's parser keeps only the alt text of a picture inside a link.
    @Test func linksKeepTheirPictures() {
        func runs(_ text: String) -> [String] {
            func flat(_ blocks: [MarkdownBlock]) -> [InlineRun] {
                blocks.flatMap { block -> [InlineRun] in
                    switch block {
                    case .paragraph(let r): r
                    case .blockquote(let b): flat(b)
                    case .list(let l): l.items.flatMap { flat($0.blocks) }
                    case .table(let t): t.rows.joined().flatMap { $0 }
                    default: []
                    }
                }
            }
            return flat(MarkdownDocument(parsing: text).blocks).map {
                ($0.image.map { "!" + $0.lastPathComponent } ?? $0.text) + ($0.link.map { ">" + $0.lastPathComponent } ?? "") + ($0.bold ? "*" : "")
            }
        }
        let badge = "[![b](https://x.dev/b.svg)](https://ci.dev/run)"
        #expect(runs(badge) == ["!b.svg>run"])
        #expect(runs("é \(badge) \(badge) end") == ["é ", "!b.svg>run", " ", "!b.svg>run", " end"])
        #expect(runs("> - quoted [![b](https://x.dev/b.svg) text](https://ci.dev/run) tail") == ["quoted ", "!b.svg>run", " text>run", " tail"])
        #expect(runs("| A | B |\n| --- | --- |\n| a\\|b | é \(badge) |") == ["a|b", "é ", "!b.svg>run"])
        #expect(runs("[![b][img]][go]\n\n[img]: https://x.dev/r.svg\n[go]: https://ci.dev/run") == ["!r.svg>run"])
        #expect(runs("[**![b](https://x.dev/b.svg)** y](https://ci.dev/run)") == ["!b.svg>run*", " y>run"])
        #expect(runs("[plain](https://ci.dev/run) ![b](https://x.dev/b.svg)") == ["plain>run", " ", "!b.svg"])
        #expect(runs("<a href=\"https://ci.dev/run\"><img src=\"https://x.dev/b.svg\" height=\"20\"></a>") == ["!b.svg>run"])
    }

    /// A row of buttons stays a row, and wraps where the line ends.
    @Test func picturesFlowWithText() {
        for name in ["one", "two", "three"] { MarkdownImages.record(CGSize(width: 100, height: 40), for: "https://x.dev/inline/\(name).png") }
        let row = "See ![1](https://x.dev/inline/one.png)![2](https://x.dev/inline/two.png) ![3](https://x.dev/inline/three.png) end"
        let wide = Self.pictures(Self.layout(row, width: 600)).map(\.rect)
        #expect(wide.count == 3 && Set(wide.map(\.maxY)).count == 1 && wide.allSatisfy { $0.size == CGSize(width: 100, height: 40) })
        #expect(zip(wide, wide.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 0.5 })
        let narrow = Self.pictures(Self.layout(row, width: 150)).map(\.rect)
        #expect(Set(narrow.map(\.maxY)).count == 3 && narrow.allSatisfy { $0.maxX <= 150.5 }, "\(narrow)")
    }

    @Test func linkedPictureOpensItsLink() {
        MarkdownImages.record(CGSize(width: 90, height: 20), for: "https://x.dev/inline/badge.svg")
        let layout = Self.layout("CI [![build](https://x.dev/inline/badge.svg)](https://ci.dev/run) passes", width: 500)
        guard let picture = Self.pictures(layout).first else { Issue.record("no picture: \(MarkdownDocument(parsing: "CI [![build](https://x.dev/inline/badge.svg)](https://ci.dev/run) passes").blocks)"); return }
        #expect(layout.links.contains { $0.frame == picture.rect && $0.url.absoluteString == "https://ci.dev/run" })
        #expect(!layout.items.contains { if case .favicon = $0 { true } else { false } }, "a link with only a picture has no favicon")
        // Links in cells open too.
        #expect(Self.layout("| A |\n| --- |\n| [docs](https://x.dev/docs) |", width: 500).links.map(\.url.absoluteString) == ["https://x.dev/docs"])
    }

    /// A picture that can't load keeps a label with its alt text, and one still loading takes no room.
    @Test func missingPicturesSayWhich() {
        MarkdownImages.failed.insert("https://x.dev/inline/gone.png")
        defer { MarkdownImages.failed.remove("https://x.dev/inline/gone.png") }
        let gone = Self.layout("Look ![the chart](https://x.dev/inline/gone.png) here", width: 500)
        #expect(Self.pictures(gone).isEmpty)
        #expect(gone.items.contains { if case .glyphs(let s, _) = $0 { s.string == "Image unavailable · the chart" } else { false } })
        let loading = Self.pictures(Self.layout("Look ![c](https://x.dev/inline/unseen.png) here", width: 500))
        #expect(loading.map(\.rect.size) == [CGSize(width: 1, height: 1)])
        // Alone in its cell it holds the 16:9 slot, so a table barely moves when its pictures arrive.
        let cell = Self.pictures(Self.layout("| A |\n| --- |\n| ![c](https://x.dev/inline/unseen.png) |", width: 320))
        #expect(cell.map(\.rect.size) == [CGSize(width: 320, height: 180)])
    }

    /// `authoredImageSizeStyle` (ChatMarkdownMedia.tsx:108-128): a written size never grows a picture past 30rem or its own pixels.
    @Test func writtenSizesAreLimits() {
        let natural = CGSize(width: 800, height: 400)
        func box(_ w: CGFloat?, _ h: CGFloat?, _ natural: CGSize?, _ width: CGFloat = 700) -> CGSize? {
            MarkdownImages.boxSize(natural: natural, authored: (w, h), maxWidth: width, border: 0)
        }
        #expect(box(1600, 800, natural) == CGSize(width: 480, height: 240))
        #expect(box(100, 1000, nil) == CGSize(width: 48, height: 480))
        #expect(box(200, nil, natural) == CGSize(width: 200, height: 100))
        #expect(box(900, nil, CGSize(width: 60, height: 30)) == CGSize(width: 60, height: 30))
        #expect(box(nil, 100, natural) == CGSize(width: 200, height: 100))
        #expect(box(nil, nil, nil) == nil)
    }
}
