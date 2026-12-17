import Foundation
import Testing
@testable import T3Protocol

/// The browser's wire pieces: viewer messages (serverBrowserStream.ts), close codes, the address
/// bar (packages/shared/src/preview.ts) and zoom stepping (PreviewView.tsx:357-376).
struct PreviewTests {
    func object(_ s: String) -> [String: JSONValue] {
        guard case .object(let o) = try! JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) else { return [:] }
        return o
    }

    @Test func inputEncoding() {
        let mouse = object(PreviewStream.Input.mouse(action: "down", x: 10.5, y: 20, button: .left, buttons: 1, clickCount: 2, modifiers: 8).encoded)
        #expect(mouse["type"] == .string("mouse"))
        #expect(mouse["button"] == .string("left"))
        #expect(mouse["x"] == .number(10.5))
        #expect(mouse["clickCount"] == .number(2))
        #expect(mouse["modifiers"] == .number(8))
        let key = object(PreviewStream.Input.key(action: "down", key: "Enter", code: "Enter", keyCode: 13, text: "\r", modifiers: 0).encoded)
        #expect(key["text"] == .string("\r"))
        #expect(key["keyCode"] == .number(13))
        let up = object(PreviewStream.Input.key(action: "up", key: "a", code: "KeyA", keyCode: 65, text: nil, modifiers: 0).encoded)
        #expect(up["text"] == nil)
        #expect(object(PreviewStream.Input.reload(ignoreCache: false).encoded) == ["type": .string("reload")])
        #expect(object(PreviewStream.Input.history(delta: -1).encoded)["delta"] == .number(-1))
        // serverBrowserStream.ts at 5258 (#31561): a select menu, its withdrawal and the answer.
        #expect(object(PreviewStream.Input.selectMenu(id: "s1", index: 2).encoded) == ["type": .string("selectMenu"), "id": .string("s1"), "index": .number(2)])
        #expect(PreviewStream.Message.decode(#"{"type":"selectMenu","id":"s1","options":[{"label":"A","disabled":false},{"label":"B","disabled":true}],"selectedIndex":0,"x":1,"y":2,"width":30,"height":20}"#)
            == .selectMenu(.init(id: "s1", options: [.init(label: "A", disabled: false), .init(label: "B", disabled: true)], selectedIndex: 0, x: 1, y: 2, width: 30, height: 20)))
        #expect(PreviewStream.Message.decode(#"{"type":"selectMenu","id":"s1","options":[{"label":"A"}],"selectedIndex":0,"x":1,"y":2,"width":30,"height":20}"#) == nil)
        #expect(PreviewStream.Message.decode(#"{"type":"selectMenuClosed","id":"s1"}"#) == .selectMenuClosed(id: "s1"))
        #expect(object(PreviewStream.Input.dialog(accept: true, promptText: "x").encoded)["promptText"] == .string("x"))
        #expect(object(PreviewStream.Input.takeControl.encoded) == ["type": .string("takeControl")])
    }

    @Test func messageDecoding() {
        #expect(PreviewStream.Message.decode(#"{"type":"viewport","width":800,"height":600}"#) == .viewport(width: 800, height: 600))
        let control = PreviewStream.Message.decode(#"{"type":"control","canOperate":true,"controller":"another-viewer","generation":3,"dialog":null}"#)
        #expect(control == .control(.init(canOperate: true, controller: .anotherViewer, generation: 3)))
        let dialog = PreviewStream.Message.decode(#"{"type":"control","canOperate":true,"controller":"you","generation":1,"dialog":{"type":"prompt","message":"Name?","defaultValue":"a"}}"#)
        guard case .control(let c)? = dialog else { Issue.record("no control"); return }
        #expect(c.dialog?.type == "prompt" && c.dialog?.defaultValue == "a")
        #expect(PreviewStream.Message.decode(#"{"type":"pointer","phase":"click","x":1,"y":2,"sequence":7}"#) == .pointer(phase: "click", x: 1, y: 2, sequence: 7))
        #expect(PreviewStream.Message.decode(#"{"type":"pointer","phase":"drag","x":1,"y":2,"sequence":7}"#) == nil)
        // Numbers past Int's range are refused instead of trapping.
        #expect(PreviewStream.Message.decode(#"{"type":"pointer","phase":"click","x":1,"y":2,"sequence":1e300}"#) == nil)
        #expect(PreviewStream.Message.decode(#"{"type":"control","canOperate":true,"controller":"you","generation":1e300,"dialog":null}"#) == nil)
        #expect(PreviewStream.Message.decode(#"{"type":"fileChooser","id":"c1","multiple":false,"accept":"image/*"}"#) == .fileChooser(id: "c1", multiple: false, accept: "image/*"))
        #expect(PreviewStream.Message.decode(#"{"type":"popup","tabId":"t2"}"#) == .popup(tabId: "t2"))
        #expect(PreviewStream.Message.decode(#"{"type":"control","canOperate":true,"controller":"boss","generation":1,"dialog":null}"#) == nil)
        #expect(PreviewStream.Message.decode("not json") == nil)
    }

    @Test func controlLabels() {
        #expect(PreviewStream.Control.label(nil) == "Connecting...")
        #expect(PreviewStream.Control.label(.init(canOperate: false, controller: .you)) == "Read-only")
        #expect(PreviewStream.Control.label(.init(canOperate: true, controller: .agent)) == "Agent has control")
        #expect(PreviewStream.Control.label(.init(canOperate: true, controller: .unclaimed)) == "Watching")
    }

    @Test func closeOutcomes() {
        #expect(PreviewStream.closeOutcome(code: 4404, reason: "", opened: true) == .gone)
        #expect(PreviewStream.closeOutcome(code: 1006, reason: "", opened: false) == .unauthorized)
        #expect(PreviewStream.closeOutcome(code: 1006, reason: "", opened: true) == .retry)
        #expect(PreviewStream.closeOutcome(code: 4503, reason: #"{"need":"libraries","command":"x"}"#, opened: true)
                == .hostSetup(.init(need: "libraries", command: "x")))
        #expect(PreviewStream.HostSetup.decode("junk").command == "sudo npx t3 browser setup")
        // #50651 and #52822: the reason before a 4500 close, and a server that takes `frameCap`.
        #expect(PreviewStream.closeOutcome(code: 4500, reason: "short", opened: true) == .unavailable("short"))
        #expect(PreviewStream.Message.decode(#"{"type":"unavailable","message":"Chromium is installing"}"#) == .unavailable("Chromium is installing"))
        #expect(PreviewStream.Message.decode(#"{"type":"frameCapSupported"}"#) == .frameCapSupported)
        #expect(PreviewStream.retryDelay(failures: 0) == .milliseconds(500))
        #expect(PreviewStream.retryDelay(failures: 9) == .milliseconds(10_000))
        #expect(PreviewStream.modifiers(alt: true, control: false, command: true, shift: true) == 13)
    }

    @Test func socketURL() {
        let url = PreviewStream.socketURL(base: URL(string: "http://127.0.0.1:47391")!, threadId: "th", tabId: "tab_1",
                                          maxWidth: 1080, maxHeight: 0, ticket: "tk")
        #expect(url?.absoluteString == "ws://127.0.0.1:47391/api/preview-stream/ws?threadId=th&tabId=tab_1&maxWidth=1080&maxHeight=1&wsTicket=tk")
        let https = PreviewStream.socketURL(base: URL(string: "https://host/base/")!, threadId: "a", tabId: "b", maxWidth: 1, maxHeight: 1, ticket: nil)
        #expect(https?.absoluteString.hasPrefix("wss://host/base/api/preview-stream/ws?") == true)
    }

    @Test func addressBar() {
        #expect(PreviewURL.resolveAddressBarInput("localhost:5173") == "http://localhost:5173/")
        #expect(PreviewURL.resolveAddressBarInput("example.com") == "https://example.com/")
        #expect(PreviewURL.resolveAddressBarInput("http://Example.com/a?b=1") == "http://example.com/a?b=1")
        #expect(PreviewURL.resolveAddressBarInput("devbox:8080") == "https://devbox:8080/")
        #expect(PreviewURL.resolveAddressBarInput("hello world") == "https://duckduckgo.com/?q=hello%20world")
        #expect(PreviewURL.resolveAddressBarInput("swift") == "https://duckduckgo.com/?q=swift")
        #expect(PreviewURL.resolveAddressBarInput("mailto:a@b.c") == nil)
        #expect(PreviewURL.resolveAddressBarInput("ftp://x") == nil)
        #expect(PreviewURL.resolveAddressBarInput("   ") == nil)
        // An address that contains another URL opens (#17943, preview.test.ts).
        #expect(PreviewURL.resolveAddressBarInput("localhost:3000/?next=https://example.com") == "http://localhost:3000/?next=https://example.com")
        #expect(PreviewURL.resolveAddressBarInput("example.com/https://example.org") == "https://example.com/https://example.org")
        // The engine's template (#17688, preview.ts:98-185); a bad custom template searches DuckDuckGo.
        let kagi = PreviewURL.searchTemplate(engine: "kagi", customURL: "")
        #expect(PreviewURL.resolveAddressBarInput("grüße welt", searchTemplate: kagi) == "https://kagi.com/search?q=gr%C3%BC%C3%9Fe%20welt")
        #expect(PreviewURL.searchTemplate(engine: "custom", customURL: " https://s.example/find?q=%s&x=1 ") == "https://s.example/find?q=%s&x=1")
        #expect(PreviewURL.searchTemplate(engine: "custom", customURL: "https://%s.example/") == "https://duckduckgo.com/?q=%s")
        #expect(!PreviewURL.isValidSearchTemplate("ftp://example.com/?q=%s"))
        #expect(!PreviewURL.isValidSearchTemplate("https://example.com/?q="))
        #expect(!PreviewURL.isValidSearchTemplate("https://%s@example.com/"))
        #expect(PreviewURL.normalize("127.0.0.1:3000/x") == "http://127.0.0.1:3000/x")
        // 6347 preview.test.ts: addresses users type, including spaces, protocol-relative and slashless schemes.
        let opens: [(String, String)] = [
            ("//127.0.0.1:44605/health", "http://127.0.0.1:44605/health"), ("//example.com/docs", "https://example.com/docs"),
            ("127.0.0.1:3000/path", "http://127.0.0.1:3000/path"), ("my-box.tailnet.ts.net", "https://my-box.tailnet.ts.net/"),
            (" https://example.com/a b ", "https://example.com/a%20b"), ("localhost:3000?q=a b", "http://localhost:3000/?q=a%20b"),
            ("127.0.0.1:3000#a b", "http://127.0.0.1:3000/#a%20b"), ("example.com:8080", "https://example.com:8080/"),
            ("[::1]:3000", "http://[::1]:3000/"), ("app.localhost:5173", "http://app.localhost:5173/"),
            ("app.localhost:5173/hello world", "http://app.localhost:5173/hello%20world"),
            ("api.dev.localhost:3000#my section", "http://api.dev.localhost:3000/#my%20section"),
            ("app.localhost/hello world", "http://app.localhost/hello%20world"), ("localhost?q=a b", "http://localhost/?q=a%20b"),
            ("localhost./health", "http://localhost./health"), ("localhost.?debug=1", "http://localhost./?debug=1"),
            ("192.168.1.5:3000", "https://192.168.1.5:3000/"),
            ("127.0.0.1:44605/my file?probe=1", "http://127.0.0.1:44605/my%20file?probe=1"), ("localhost:3000/a b", "http://localhost:3000/a%20b"),
            ("[::1]:3000/docs/read me.html", "http://[::1]:3000/docs/read%20me.html"),
            ("192.168.1.5:3000/search?q=a b", "https://192.168.1.5:3000/search?q=a%20b"),
            ("http:127.0.0.1:44605/health", "http://127.0.0.1:44605/health"), ("https:example.com/path", "https://example.com/path"),
            ("http:8080", "https://http:8080/"), ("https:8443/health", "https://https:8443/health"),
        ]
        for (input, expected) in opens { #expect(PreviewURL.resolveAddressBarInput(input) == expected, "\(input)") }
        let searches = ["localhost:3000 is not responding", "-a.localhost:3000/hello world", "10.0.0.0/8 vs 172.16.0.0/12",
                        "16:9/4:3 ratio", "127.0.0.0/8 loopback range", "1.1.1.1/ dns", "user@localhost:3000/a b", "localhost:3000\\a b",
                        "//eslint-disable-next-line", "what is https://example.com", "what is 10:30", "std::vector", "note: buy milk"]
        for input in searches {
            #expect(PreviewURL.resolveAddressBarInput(input) == PreviewURL.fillSearchTemplate(PreviewURL.defaultSearchTemplate, input), "\(input)")
        }
        let normalized: [(String, String)] = [
            ("127.0.0.2:3000/path", "http://127.0.0.2:3000/path"), ("127.0.0.2.example.com:3000", "https://127.0.0.2.example.com:3000/"),
            ("0.0.0.0?debug=1", "http://0.0.0.0/?debug=1"), ("[::]#health", "http://[::]/#health"),
            ("http:/127.0.0.1:44605/health?probe=1", "http://127.0.0.1:44605/health?probe=1"), ("https:/example.com/path", "https://example.com/path"),
            ("devbox:8080", "https://devbox:8080/"),
        ]
        for (input, expected) in normalized { #expect(PreviewURL.normalize(input) == expected, "\(input)") }
        #expect(PreviewURL.normalize("about:blank") == nil)
        #expect(PreviewURL.normalize("javascript:alert(1)") == nil)
        #expect(PreviewURL.host(of: "http://localhost:47420/a") == "localhost:47420")
    }

    @Test func favicons() {
        #expect(PreviewURL.faviconURL(for: "https://github.com/x")?.absoluteString == "https://www.google.com/s2/favicons?domain=github.com&sz=32")
        #expect(PreviewURL.faviconURL(for: "http://localhost:3000") == nil)
        #expect(PreviewURL.faviconURL(for: "http://10.0.0.2") == nil)
        #expect(PreviewURL.faviconURL(for: "https://grafana.internal.acme.com") == nil)
        #expect(PreviewURL.faviconURL(for: "https://app.test") == nil)
    }

    @Test func errorText() {
        #expect(PreviewURL.describeError("ERR_CONNECTION_REFUSED") == "Connection refused")
        #expect(PreviewURL.describeError("") == "Network error")
        #expect(PreviewURL.errorLabel(code: -105, description: "") == "ERR_105")
        #expect(PreviewURL.errorLabel(code: 0, description: "") == "ERR_FAILED")
    }

    @Test func zoomSteps() {
        #expect(PreviewRPC.steppedZoom(from: 1.0, direction: 1) == 1.1)
        #expect(PreviewRPC.steppedZoom(from: 0.25, direction: -1) == nil)
        #expect(PreviewRPC.steppedZoom(from: 1.5, direction: 0) == 1.0)
        #expect(PreviewRPC.steppedZoom(from: 1.0, direction: 0) == nil)
        // An unknown factor steps from 100%.
        #expect(PreviewRPC.steppedZoom(from: 1.05, direction: -1) == 0.9)
    }

    /// ea8e968024: Duplicate keeps the page, profile, viewport, zoom and appearance.
    @Test func duplicateCopiesTheTabsSettings() {
        let source = PreviewSessionSnapshot(threadId: "t", tabId: "a", navStatus: .success(url: "http://a/", title: "A"),
                                            viewport: .object(["_tag": .string("fill")]), colorScheme: "dark", zoomFactor: 1.5,
                                            profileId: "work", updatedAt: "1")
        let p = PreviewRPC.duplicatePayload(threadId: "t", source: source)
        #expect(p["url"] == .string("http://a/") && p["profileId"] == .string("work") && p["zoomFactor"] == .number(1.5))
        #expect(p["colorScheme"] == .string("dark") && p["viewport"] == .object(["_tag": .string("fill")]) && p["runtime"] == .string("server"))
        let idle = PreviewRPC.duplicatePayload(threadId: "t", source: PreviewSessionSnapshot(threadId: "t", tabId: "b", updatedAt: "1"))
        #expect(idle["url"] == nil && idle["zoomFactor"] == nil && idle["colorScheme"] == nil)
    }

    @Test func snapshotDecoding() throws {
        let json = #"{"threadId":"t","tabId":"tab_1","navStatus":{"_tag":"LoadFailed","url":"http://x/","title":"","code":-102,"description":"ERR_CONNECTION_REFUSED"},"canGoBack":false,"canGoForward":true,"runtime":"server","updatedAt":"2026"}"#
        let snapshot = try JSONDecoder().decode(PreviewSessionSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.navStatus.isFailed && snapshot.isServerTab && snapshot.tabTitle == "x")
        let idle = PreviewSessionSnapshot(threadId: "t", tabId: "a", updatedAt: "1")
        #expect(idle.tabTitle == "Browser" && !idle.hasFixedViewport)
        let titled = PreviewSessionSnapshot(threadId: "t", tabId: "a", navStatus: .success(url: "http://a/", title: "Hi"), updatedAt: "1")
        #expect(titled.tabTitle == "Hi")
    }

    @Test func contentRanges() {
        let m = ProjectContentMatch(path: "a", lineNumber: 1, lineContent: "abcdef",
                                    matchRanges: [.init(start: 3, end: 5), .init(start: 0, end: 2), .init(start: 1, end: 3), .init(start: 4, end: 99), .init(start: 2, end: 2)])
        #expect(m.normalizedRanges == [.init(start: 0, end: 6)])
        let payload = ProjectContentSearchResult.payload(cwd: "/w", query: " x ", caseSensitive: true, wholeWord: false, useRegex: false)
        #expect(payload["query"] == .string(" x ") && payload["limit"] == .number(500))
    }
}
