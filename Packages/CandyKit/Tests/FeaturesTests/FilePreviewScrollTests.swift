import AppKit
import Testing
import WebKit
import T3Protocol
@testable import Features

extension WebFrameSuites {
    /// A workspace HTML file keeps its scroll position when its preview closes and opens again (T3 97aa498a25 #56230,
    /// 481184804e #55539, BrowserDocumentFrame.browser.test.tsx at 6360).
    @MainActor
    struct FilePreviewScrollTests {
        typealias F = ThreadWebFrameView

        /// `FILE_PREVIEW_SCROLL_SCRIPT` (packages/shared/src/htmlRender/filePreviewScroll.js at 6360), which the server
        /// appends to every served workspace page. A window that never shows gets no animation frames, so here the
        /// report waits on a timer instead of `requestAnimationFrame`.
        static let pageScript = #"<script>(function(){var host=window.parent;if(host!==window){var frame=0;window.addEventListener("scroll",function(){if(frame)return;frame=setTimeout(function(){frame=0;host.postMessage({jsonrpc:"2.0",method:"t3/notifications/file-preview-scroll",params:{x:scrollX,y:scrollY}},"*");});},{passive:true});window.addEventListener("message",function(e){var d=e.data;if(e.source!==host||!d||d.jsonrpc!=="2.0"||d.method!=="t3/file-preview/restore-scroll")return;var p=d.params||{};if(typeof p.x!=="number"||typeof p.y!=="number")return;window.scrollTo({left:p.x,top:p.y,behavior:"instant"});host.postMessage({jsonrpc:"2.0",method:"t3/notifications/file-preview-scroll-restored"},"*");});}})();</script>"#

        @Test func readsOnlyFiniteScrollReports() {
            func report(_ x: JSONValue, _ y: JSONValue, method: String = F.filePreviewScrollMethod) -> JSONValue {
                .object(["jsonrpc": .string("2.0"), "method": .string(method), "params": .object(["x": x, "y": y])])
            }
            #expect(F.filePreviewScroll(report(.number(0), .number(1200))) == CGPoint(x: 0, y: 1200))
            #expect(F.filePreviewScroll(report(.number(-5), .number(1e12))) == CGPoint(x: 0, y: 10_000_000))
            #expect(F.filePreviewScroll(report(.string("1"), .number(1))) == nil)
            #expect(F.filePreviewScroll(report(.number(1), .number(1), method: "t3/other")) == nil)
            #expect(F.filePreviewScroll(.object(["method": .string(F.filePreviewScrollMethod)])) == nil)
            #expect(F.scrollScript(restore: nil).contains("var last = null;"))
            #expect(F.scrollScript(restore: CGPoint(x: 0, y: 1200)).contains("var last = {x:0.0,y:1200.0};"))
        }

        /// A tall page scrolls itself to 1200 and reports it; the preview closes; the next one, whose page stays at the
        /// top on its own, scrolls back to 1200 when its frame loads.
        @Test func aReopenedPreviewScrollsBackWhereTheReaderLeftIt() async throws {
            let server = try McpAppDocumentLinkTests.Server()
            defer { server.listener.cancel() }
            let tall = #"<!doctype html><div style="height:5000px">report</div>"#
            server.pages["/first.html"] = tall + #"<script>addEventListener("load",function(){scrollTo(0,1200)})</script>"# + Self.pageScript
            server.pages["/second.html"] = tall + Self.pageScript
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
            let frame = F(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            frame.budgeted = false
            window.contentView?.addSubview(frame)
            defer { frame.release() }
            var reports: [CGPoint] = []
            frame.onMessage = { if let point = F.filePreviewScroll($0) { reports.append(point) } }

            frame.activate(.init(src: try await server.url("/first.html"), title: "report.html", dark: false, kind: .workspaceFile))
            try await wait { reports.last?.y == 1200 }
            #expect(reports.last?.y == 1200, "\(reports)")

            let saved = reports.last
            frame.release()
            reports = []
            frame.restoreScroll = saved
            frame.activate(.init(src: try await server.url("/second.html"), title: "report.html", dark: false, kind: .workspaceFile))
            try await wait { reports.last?.y == 1200 }
            #expect(reports.last?.y == 1200, "the reopened page started from the top")
        }

        private func wait(seconds: Double = 8, until done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, !done() { try await Task.sleep(for: .milliseconds(50)) }
        }
    }
}
