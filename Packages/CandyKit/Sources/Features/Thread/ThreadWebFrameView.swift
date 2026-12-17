import AppKit
import DesignSystem
import T3Protocol
import T3Store
import WebKit

/// A sandboxed agent document in the timeline, the way T3 frames one (BrowserDocumentFrame.tsx `HtmlRenderDocument`,
/// McpAppFrame.tsx): an `<iframe sandbox="allow-scripts allow-forms">` (never `allow-same-origin`) inside a blank
/// host page whose own policy allows nothing but that frame. The bridge lives in an isolated script world the
/// page cannot reach, forwards only messages from the frame's own window, and posts back into it. The document
/// never navigates: each activation loads the host and its frame once; anything after that is refused.
///
/// The web view exists only while `activate` holds it. `ThreadWebFrameBudget` keeps at most a few alive across
/// the app; the timeline releases a row's view when the row scrolls away or the thread closes.
///
/// A workspace HTML file (`Kind.workspaceFile`, BrowserDocumentFrame.tsx:53-59) uses the same host page with T3's
/// file flags, `allow-scripts allow-forms allow-popups allow-downloads`, no bridge, its own data store and no budget.
@MainActor
final class ThreadWebFrameView: NSView, WKNavigationDelegate {
    #if DEBUG
    /// Only the opt-in sandbox benchmark installs this observer.
    static var benchmarkObserver: ((String, Page, ThreadWebFrameView, JSONValue?) -> Void)?
    #endif

    enum Kind: Equatable {
        /// An agent's HTML render or an MCP app: bridge on, one frame load.
        case agent
        /// A workspace HTML file preview: no bridge; links the reader clicks open in the browser.
        case workspaceFile

        /// The iframe `sandbox` attribute; never `allow-same-origin` or `allow-top-navigation`.
        var sandbox: String {
            switch self {
            case .agent: "allow-scripts allow-forms"
            case .workspaceFile: "allow-scripts allow-forms allow-popups allow-downloads"
            }
        }
    }

    struct Page: Equatable {
        var src: URL
        var title: String
        /// The iframe `allow` attribute (an MCP App's permissions).
        var allow: String = ""
        var dark: Bool
        var kind: Kind = .agent
        /// An MCP app: the bridge follows the port its document's bootstrap hands over first, and acts on a message
        /// only once that document confirms it sent it (5258 mcpAppDocumentLink.ts, #41745, #42504).
        var documentBound = false
    }

    /// Where a navigation would land.
    enum NavigationTarget { case newWindow, host, frame }

    enum NavigationDecision: Equatable {
        case allow
        case cancel
        /// Cancel here and hand the link to the system browser.
        case openExternally(URL)
    }

    /// A message the framed document posted.
    var onMessage: ((JSONValue) -> Void)?

    /// Inline in a thread under Redesign, the frame and the web content clip to the surface corner like every other
    /// card (the user, 2026-11-21: "make it so html previews get rounded ... corners"). T3 draws HTML renders square
    /// (HtmlRenderFrame.tsx:87) and the default themes keep that; dialogs and full screen keep their own chrome.
    var roundsInRedesign = false { didSet { if roundsInRedesign != oldValue { syncCorner() } } }

    private func syncCorner() {
        let radius = roundsInRedesign && ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? RedesignTokens.Radius.card : 0
        wantsLayer = true
        guard let layer, layer.cornerRadius != radius else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.masksToBounds = radius > 0
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncCorner()
    }
    /// The document tried to load a second time (an MCP App left its page).
    var onNavigatedAway: (() -> Void)?
    /// An MCP app's first message was not its document's port: the server predates the bootstrap, so the app gets
    /// no bridge (McpAppFrame.tsx:453-463 at 5258).
    var onBridgeMissing: (() -> Void)?
    /// The budget took the web view back.
    var onEvicted: (() -> Void)?
    /// Whether the frame counts against `ThreadWebFrameBudget`. The full screen dialog's doesn't: opening it would
    /// blank the oldest render on screen, and a live turn's new renders would blank the dialog.
    var budgeted = true
    private(set) var webView: ThreadWebView?
    private var page: Page?
    private var hostLoaded = false
    private(set) var hostNavigation: WKNavigation?
    private var frameLoads = 0
    /// The last time the reader clicked or typed in the frame: links open only right after that.
    private(set) var lastUserActivity = Date.distantPast
    /// An HTML render was told which app shortcuts it may pass on.
    var shortcutsPosted = false
    /// The theme the page was loaded with or last told.
    var dark = false
    /// Only HTML render rows opt in. MCP apps and file previews keep their own live state.
    var htmlCache: HtmlRenderWebCache?
    var htmlAttachmentId: String? { didSet { if oldValue != htmlAttachmentId { needsLayout = true } } }
    private var loaded = false
    private var pendingHeight: JSONValue?
    private(set) var loadToken = UUID().uuidString
    private var preview: HtmlRenderPreviewImageView?
    private var paintReady = false
    private var displayedKey: HtmlRenderWebCache.Key?

    private var previewKey: HtmlRenderWebCache.Key? {
        guard let htmlAttachmentId, bounds.width > 0, bounds.height > 0 else { return nil }
        return .init(attachmentId: htmlAttachmentId, size: bounds.size, dark: dark, scale: window?.backingScaleFactor ?? 1)
    }

    override var isFlipped: Bool { true }

    var isLive: Bool { webView != nil }
    var hasPreview: Bool { preview?.image != nil && preview?.superview != nil && !isHiddenOrHasHiddenAncestor }

    /// Creates the web view and loads `page`, unless it already shows it.
    func activate(_ page: Page) {
        if webView != nil, self.page == page { ThreadWebFrameBudget.touch(self); return }
        release()
        self.page = page
        loadToken = UUID().uuidString
        dark = page.dark
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = false
        // An HTML render's video or image viewer may take the screen (`allow="fullscreen"`,
        // BrowserDocumentFrame.tsx:323-324 at 4928, #21378).
        if page.allow.split(separator: " ").contains(where: { $0.hasPrefix("fullscreen") }) {
            config.preferences.isElementFullscreenEnabled = true
        }
        let controller = WKUserContentController()
        if page.kind == .agent {
            config.websiteDataStore = ThreadWebFrameBudget.dataStore
            let world = WKContentWorld.world(name: "t3-host")
            controller.add(ThreadWebFrameMessageProxy(self, token: loadToken), contentWorld: world, name: "t3host")
            // At document start, so the listener is there before the frame's bootstrap posts its port.
            controller.addUserScript(WKUserScript(source: Self.bridgeScript(documentBound: page.documentBound), injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: world))
        } else {
            // A file tab gets no bridge, only its scroll reports, and nothing the page stores outlives the tab.
            config.websiteDataStore = .nonPersistent()
            let world = WKContentWorld.world(name: "t3-host")
            controller.add(ThreadWebFrameMessageProxy(self, token: loadToken), contentWorld: world, name: "t3host")
            controller.addUserScript(WKUserScript(source: Self.scrollScript(restore: restoreScroll), injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: world))
        }
        config.userContentController = controller
        let web = ThreadWebView(frame: bounds, configuration: config)
        web.forwardsScroll = page.kind == .agent
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.autoresizingMask = [.width, .height]
        web.onUserActivity = { [weak self] in self?.lastUserActivity = Date() }
        web.setAccessibilityLabel(page.title)
        addSubview(web)
        webView = web
        needsLayout = true
        if let key = previewKey, htmlCache?.contains(key) == true { layoutSubtreeIfNeeded() }
        hostLoaded = false
        frameLoads = 0
        shortcutsPosted = false
        hostNavigation = web.loadHTMLString(Self.hostPage(page), baseURL: URL(string: "about:blank"))
        if page.kind == .agent { ThreadWebFrameBudget.add(self) }
        #if DEBUG
        Self.benchmarkObserver?("activate", page, self, nil)
        #endif
    }

    /// Tears the web view down; its content process goes when no other view uses it.
    func release() {
        captureDepartingPreview()
        lastUserActivity = .distantPast
        loaded = false
        pendingHeight = nil
        paintReady = false
        displayedKey = nil
        clearPreview()
        hostNavigation = nil
        guard let web = webView else { return }
        #if DEBUG
        if let page { Self.benchmarkObserver?("release", page, self, nil) }
        #endif
        web.stopLoading()
        web.navigationDelegate = nil
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.configuration.userContentController.removeAllUserScripts()
        web.onUserActivity = nil
        web.removeFromSuperview()
        webView = nil
        ThreadWebFrameBudget.remove(self)
        needsLayout = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, let navigation, navigation === hostNavigation else { return }
        loaded = true
        webView.isHidden = false
        flushHeight()
        preparePreview(webView)
    }

    private func preparePreview(_ web: WKWebView) {
        guard htmlCache != nil else { return }
        let token = loadToken, appearance = dark
        web.callAsyncJavaScript("await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame); return true;",
                                arguments: [:], in: nil, in: .world(name: "t3-host")) { [weak self, weak web] result in
            guard case .success = result, let self, let web, self.webView === web,
                  self.loadToken == token, self.dark == appearance else { return }
            self.paintReady = true
            self.needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        // A theme switch lays the timeline out again, which is when Redesign's corner comes or goes.
        syncCorner()
        guard let key = previewKey, htmlCache?.isActive == true, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        if displayedKey != key {
            clearPreview()
            displayedKey = nil
            if !paintReady, let image = htmlCache?.image(for: key) {
                displayedKey = key
                let preview = HtmlRenderPreviewImageView()
                self.preview = preview
                preview.image = image
                preview.imageScaling = .scaleAxesIndependently
                preview.frame = bounds
                preview.autoresizingMask = [.width, .height]
                addSubview(preview, positioned: .above, relativeTo: webView)
                #if DEBUG
                Self.benchmarkObserver?("preview", page ?? .init(src: URL(string: "about:blank")!, title: "Cached page", dark: dark), self, nil)
                #endif
            }
        }
        if paintReady {
            clearPreview()
        }
    }

    private func clearPreview() {
        preview?.image = nil
        preview?.removeFromSuperview()
        preview = nil
    }

    func refreshPreview() {
        displayedKey = nil
        clearPreview()
        paintReady = false
        if loaded, let webView { preparePreview(webView) }
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refreshPreview() }

    /// Capture a painted document as it leaves. The retired WebKit view lives only until this one
    /// readback completes, so active pages do not retain WebKit's snapshot buffers while scrolling.
    private func captureDepartingPreview() {
        guard paintReady, let web = webView, let cache = htmlCache, cache.isActive,
              let key = previewKey, !cache.contains(key) else { return }
        let generation = cache.generation
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        web.takeSnapshot(with: config) { [weak cache, web] image, _ in
            _ = web // Keep the retired view alive until WebKit completes its readback.
            guard let pixels = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            cache?.insert(pixels, for: key, generation: generation)
        }
    }

    /// Sees every message posted into a live page. Tests watch the transport with it.
    var onPost: ((JSONValue) -> Void)?

    /// Posts a JSON-RPC message into the framed document's window.
    func post(_ message: JSONValue) {
        guard let webView, let data = try? JSONEncoder().encode(message), let text = String(data: data, encoding: .utf8) else { return }
        onPost?(message)
        webView.callAsyncJavaScript("window.__t3post(message)", arguments: ["message": text], in: nil, in: .world(name: "t3-host"), completionHandler: nil)
    }

    func received(_ body: Any, isMainFrame: Bool, token: String) {
        // Only the host page's isolated bridge speaks here; a framed document never reaches this world.
        guard isMainFrame, webView != nil, token == loadToken else { return }
        if page?.documentBound == true, (body as? [String: Any])?["missing"] != nil {
            onBridgeMissing?()
            return
        }
        guard let text = body as? String, let json = try? JSONValue(parsing: Data(text.utf8)) else { return }
        // T3 reports at DOMContentLoaded, on resize and on load (htmlRender.ts:405). While images load,
        // keep its last report without repeatedly resizing and retiling the native timeline.
        if htmlCache != nil, !loaded, HtmlRenderTheme.contentHeight(json) != nil {
            if !shortcutsPosted { shortcutsPosted = true; post(HtmlRenderShortcuts.message()) }
            pendingHeight = json
            return
        }
        deliver(json)
    }

    private func flushHeight() {
        guard let height = pendingHeight else { return }
        pendingHeight = nil
        deliver(height)
    }

    private func deliver(_ json: JSONValue) {
        onMessage?(json)
        #if DEBUG
        if let page { Self.benchmarkObserver?("message", page, self, json) }
        #endif
    }

    /// Whether the reader is using this frame now: it holds focus and they just clicked or typed in it.
    var userIsActive: Bool {
        guard let webView, let responder = window?.firstResponder as? NSView, responder === webView || responder.isDescendant(of: webView) else { return false }
        return Date().timeIntervalSince(lastUserActivity) < 5
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard webView === self.webView, let page else { decisionHandler(.cancel); return }
        let target: NavigationTarget = action.targetFrame.map { $0.isMainFrame ? .host : .frame } ?? .newWindow
        // `window.open` from a click has no click type of its own; a frame navigation must be a link click.
        let clicked = userIsActive && (target == .newWindow || action.navigationType == .linkActivated)
        let decision = Self.decide(kind: page.kind, target: target, url: action.request.url, src: page.src, hostLoaded: hostLoaded, frameLoads: frameLoads, userClicked: clicked)
        switch target {
        case .host: hostLoaded = hostLoaded || decision == .allow
        case .frame: frameLoads += 1
        case .newWindow: break
        }
        switch decision {
        case .allow:
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
            if page.kind == .agent, target == .frame, frameLoads > 1 { onNavigatedAway?() }
        case .openExternally(let url):
            decisionHandler(.cancel)
            NSWorkspace.shared.open(url)
        }
    }

    /// The navigation policy. The host page loads once, from its string. An agent's frame loads its document once;
    /// a second load would let a page T3 never served pose as it. A workspace file's frame may reload its own
    /// document and follow its own fragment links. Anywhere else, a workspace file's link opens in the browser
    /// only when the reader clicked it and it is http or https (DesktopWindow.ts:620-637, `parseSafeExternalUrl`).
    /// Everything else is refused.
    static func decide(kind: Kind, target: NavigationTarget, url: URL?, src: URL, hostLoaded: Bool, frameLoads: Int, userClicked: Bool) -> NavigationDecision {
        var external = NavigationDecision.cancel
        if kind == .workspaceFile, userClicked, let url, SafeExternalURL.isSafe(url) { external = .openExternally(url) }
        switch target {
        case .newWindow:
            return external
        case .host:
            return !hostLoaded && url?.absoluteString == "about:blank" ? .allow : .cancel
        case .frame:
            guard sameDocument(url, src) else { return external }
            return frameLoads == 0 || kind == .workspaceFile ? .allow : .cancel
        }
    }

    static func sameDocument(_ a: URL?, _ b: URL) -> Bool {
        guard let a else { return false }
        return a.absoluteString.split(separator: "#", maxSplits: 1).first == b.absoluteString.split(separator: "#", maxSplits: 1).first
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        // The content process went away (memory pressure): drop the view; the row makes a new one when shown.
        release()
        onEvicted?()
    }

    // MARK: Host page

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }

    private static func origin(_ url: URL) -> String {
        url.scheme.map { "\($0)://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")" } ?? "'none'"
    }

    /// A blank page holding only the sandboxed frame. Its policy forbids every load but the frame's origin.
    /// The frame's name is `aria-label`, not T3's `title`: WebKit shows an iframe's title as a tooltip over the whole
    /// page wherever the pointer rests, where Chromium does not.
    static func hostPage(_ page: Page) -> String {
        var origin = Self.origin(page.src)
        // A file's link click must reach `decide` to open in the browser; a narrower frame-src would drop it in WebKit
        // first. `decide` still refuses every frame load but the file itself, so the frame never leaves it.
        if page.kind == .workspaceFile { origin += " http: https:" }
        // A file preview sits on white in T3 (`bg-white`, BrowserDocumentFrame.tsx:36) and keeps the page's own scheme.
        let look = page.kind == .workspaceFile ? "background:#fff" : "color-scheme:\(page.dark ? "dark" : "light")"
        let allow = page.allow.isEmpty ? "" : " allow=\"\(escape(page.allow))\""
        return """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; frame-src \(escape(origin))">\
        <style>html,body{margin:0;height:100%;background:transparent;overflow:hidden}\
        iframe{display:block;border:0;width:100%;height:100%;\(look)}</style></head>\
        <body><iframe id="f" aria-label="\(escape(page.title))" sandbox="\(page.kind.sandbox)"\(allow) src="\(escape(page.src.absoluteString))"></iframe></body></html>
        """
    }

    /// Where a workspace file's page scrolls when its frame loads, set before `activate`.
    var restoreScroll: CGPoint?

    /// `FILE_PREVIEW_*_METHOD` (packages/shared/src/htmlRender/protocol.ts:13-15 at 6360).
    static let filePreviewScrollMethod = "t3/notifications/file-preview-scroll"
    static let filePreviewRestoreScrollMethod = "t3/file-preview/restore-scroll"

    /// A workspace file's only bridge, in the isolated `t3-host` world. The server appends `FILE_PREVIEW_SCROLL_SCRIPT`
    /// to every served page (http.ts:328 at 6360): it reports its scroll position to the parent and scrolls where the
    /// parent says. This forwards those reports from the frame's own window and, each time the frame loads, sends the
    /// last position back (BrowserDocumentFrame.tsx:275-340), so a reload or a reopened preview keeps its place.
    static func scrollScript(restore: CGPoint?) -> String {
        let start = restore.map { "{x:\(Double($0.x)),y:\(Double($0.y))}" } ?? "null"
        return """
        (function(){
          var last = \(start);
          window.addEventListener("message", function(e){
            var f = document.getElementById("f"), d = e.data;
            if (!f || e.source === null || e.source !== f.contentWindow) return;
            if (!d || d.jsonrpc !== "2.0" || d.method !== "\(filePreviewScrollMethod)" || !d.params) return;
            var x = d.params.x, y = d.params.y;
            if (typeof x !== "number" || typeof y !== "number" || !isFinite(x) || !isFinite(y)) return;
            last = {x: x, y: y};
            try { window.webkit.messageHandlers.t3host.postMessage(JSON.stringify({jsonrpc: "2.0", method: d.method, params: last})); } catch (x) {}
          });
          document.addEventListener("load", function(e){
            var f = document.getElementById("f");
            if (!f || e.target !== f || !last || !f.contentWindow) return;
            f.contentWindow.postMessage({jsonrpc: "2.0", method: "\(filePreviewRestoreScrollMethod)", params: last}, "*");
          }, true);
        })();
        """
    }

    /// A page's scroll report (`readFilePreviewScroll`, htmlRender.ts:588 at 6360), held to a sane range.
    static func filePreviewScroll(_ json: JSONValue) -> CGPoint? {
        guard case .object(let o) = json, o["jsonrpc"] == .string("2.0"), o["method"] == .string(filePreviewScrollMethod),
              case .object(let p)? = o["params"], case .number(let x)? = p["x"], case .number(let y)? = p["y"],
              x.isFinite, y.isFinite else { return nil }
        let limit = 10_000_000.0
        return CGPoint(x: min(max(x, 0), limit), y: min(max(y, 0), limit))
    }

    /// The bootstrap's first message (`MCP_APP_DOCUMENT_MESSAGE`, packages/shared/src/mcpApp.ts:254).
    static let documentMessage = "t3-mcp-app-document"
    /// `MAX_UNCONFIRMED_MESSAGES` (mcpAppDocumentLink.ts:3).
    static let maxUnconfirmed = 256

    /// Runs in the isolated `t3-host` world: forwards the frame's messages, posts back into the frame. With
    /// `documentBound` it is `attachMcpAppDocumentLink` (5258 mcpAppDocumentLink.ts:24-70): a frame's window outlives
    /// its document, so the bridge takes the port the first document's bootstrap sends, answers only over it, and
    /// forwards a message only after that port confirms it with the probe number sent for it. A first message that
    /// is anything else gets no bridge: nothing is forwarded or posted, and the host hears `{missing: 1}`, an object
    /// where every forwarded message is a string.
    static func bridgeScript(documentBound: Bool) -> String {
        """
        (function(){
          if (window.__t3bridge) window.removeEventListener("message", window.__t3bridge);
          var bound = \(documentBound), link = null, next = 0, unconfirmed = new Map();
          function forward(data){ try { window.webkit.messageHandlers.t3host.postMessage(JSON.stringify(data)); } catch (x) {} }
          window.__t3bridge = function(e){
            var f = document.getElementById("f");
            if (!f || e.source === null || e.source !== f.contentWindow) return;
            if (!bound) { forward(e.data); return; }
            if (link === false) return;
            if (link === null) {
              var port = e.data && e.data.t3 === "\(documentMessage)" ? (e.ports[0] || null) : null;
              if (port === null) {
                link = false;
                try { window.webkit.messageHandlers.t3host.postMessage({missing: 1}); } catch (x) {}
                return;
              }
              link = port;
              port.onmessage = function(reply){
                var probe = reply.data ? reply.data.alive : undefined;
                if (typeof probe !== "number" || !unconfirmed.has(probe)) return;
                var data = unconfirmed.get(probe);
                unconfirmed.delete(probe);
                forward(data);
              };
              return;
            }
            if (unconfirmed.size >= \(maxUnconfirmed)) return;
            unconfirmed.set(next, e.data);
            link.postMessage({alive: next});
            next += 1;
          };
          window.addEventListener("message", window.__t3bridge);
          window.__t3post = function(text){
            var message = JSON.parse(text);
            if (bound) { if (link) link.postMessage({message: message, origin: window.location.origin}); return; }
            var f = document.getElementById("f");
            if (f && f.contentWindow) f.contentWindow.postMessage(message, "*");
          };
        })();
        """
    }


}

/// Cached pixels never intercept input meant for the live page underneath.
private final class HtmlRenderPreviewImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The web view: wheel events go to the timeline (a framed page fits its content and hides its scrollbar),
/// and clicks and keys mark the reader's activity for link opening.
final class ThreadWebView: WKWebView {
    var onUserActivity: (() -> Void)?
    /// A file preview scrolls its own page; a timeline frame hands the wheel to the timeline.
    var forwardsScroll = true
    override func scrollWheel(with event: NSEvent) {
        if forwardsScroll { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
    override func mouseDown(with event: NSEvent) { onUserActivity?(); super.mouseDown(with: event) }
    override func keyDown(with event: NSEvent) { onUserActivity?(); super.keyDown(with: event) }
}

/// Holds the frame weakly so the user content controller does not keep it alive.
private final class ThreadWebFrameMessageProxy: NSObject, WKScriptMessageHandler {
    weak var frame: ThreadWebFrameView?
    let token: String
    init(_ frame: ThreadWebFrameView, token: String) { self.frame = frame; self.token = token }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        let main = message.frameInfo.isMainFrame
        MainActor.assumeIsolated { frame?.received(body, isMainFrame: main, token: token) }
    }
}

/// At most `limit` inline web views, least recently shown evicted first. Expanded replies share the store
/// without taking an inline slot (HtmlRenderDialog.tsx:40-47 mounts a separate HtmlRenderDocument).
@MainActor
enum ThreadWebFrameBudget {
    static let limit = 3
    /// One non-persistent store while a frame or a shown document's HTML cache lives. Scroll transitions reuse
    /// the cached HTML; hiding the last document and releasing its frames lets the store and network process go.
    static var dataStore: WKWebsiteDataStore {
        if let store { return store }
        let made = WKWebsiteDataStore.nonPersistent()
        store = made
        return made
    }
    private static var store: WKWebsiteDataStore?
    private static var live: [ThreadWebFrameView] = []
    private struct CacheOwner { weak var cache: HtmlRenderWebCache? }
    private static var caches: [CacheOwner] = []

    static func retainCache(_ cache: HtmlRenderWebCache) {
        caches.removeAll { $0.cache == nil || $0.cache === cache }
        caches.append(CacheOwner(cache: cache))
    }

    static func releaseCache(_ cache: HtmlRenderWebCache) {
        caches.removeAll { $0.cache == nil || $0.cache === cache }
        discardUnusedStore()
    }

    private static func discardUnusedStore() {
        caches.removeAll { $0.cache == nil }
        if live.isEmpty && caches.isEmpty { store = nil }
    }

    static func add(_ frame: ThreadWebFrameView) {
        live.removeAll { $0 === frame }
        live.append(frame)
        while count > limit, let oldest = live.first(where: { $0.budgeted }) {
            oldest.release()
            oldest.onEvicted?()
        }
    }

    static func touch(_ frame: ThreadWebFrameView) {
        guard let i = live.firstIndex(where: { $0 === frame }) else { return }
        live.append(live.remove(at: i))
    }

    static func remove(_ frame: ThreadWebFrameView) {
        live.removeAll { $0 === frame }
        // Only an actual release ends the store's lifetime. Moving the first frame to the end of the
        // list in add/touch can briefly empty it while that frame still owns its web view.
        discardUnusedStore()
    }

    /// Force Reload: wipes what live frames stored (cache, cookies, web storage). A store with no frames is gone already.
    static func clearData() {
        for owner in caches { owner.cache?.clear() }
        store?.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    /// For tests and the memory report.
    static var count: Int { live.filter(\.budgeted).count }
}

/// Keyboard focus in a framed page, for the app's shortcut dispatcher.
@MainActor
public enum ThreadWebFrames {
    /// An agent page or file preview has the keyboard, as a focused iframe does.
    public static func holdKeyboard(in window: NSWindow?) -> Bool {
        var view = window?.firstResponder as? NSView
        while let v = view {
            if v is ThreadWebView { return true }
            view = v.superview
        }
        return false
    }
}
