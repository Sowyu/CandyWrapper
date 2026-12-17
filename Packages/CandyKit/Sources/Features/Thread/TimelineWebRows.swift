import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `HtmlRenderTimelineRow` (MessagesTimeline.tsx:2957-2971, HtmlRenderFrame.tsx): the agent's page in `px-1`, on the
/// thread's own background, at the server's measured height for this width until the page reports its own.
/// Loading and failure hold the same box. "Open full screen" shows on hover (T3 3105 aba3a6ddc). 8pt under it (`pb-2`).
///
/// Off the viewport the row drops its web view. Returning rows load through WebKit's HTTP cache.
/// The cache belongs to the shown timeline and keeps no offscreen page running.
final class HtmlRenderRowView: TimelineRowView {
    let frameView = ThreadWebFrameView()
    private let failed = LabelView("", font: TL.font(12))
    private let open = ButtonView(nil, icon: .maximize2, variant: .glass, size: .iconXs)
    private var reference: HtmlRenderReference?
    /// One per loaded page, as T3 keeps one per frame.
    private var heightFollower = HtmlRenderReference.HeightFollower()
    private(set) var loading: Task<Void, Never>?
    /// The timeline's viewport overlaps the row. Off it, even inside overscan, the web view is hidden and nothing loads.
    private var contentVisible = false
    /// The row is in a shown timeline. Out of one, it holds no page.
    private var onScreen: Bool { window != nil && !isHiddenOrHasHiddenAncestor }
    private var wantsContent: Bool { contentVisible && onScreen }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(frameView)
        failed.alignment = .center
        failed.lineHeight = 16
        failed.isHidden = true
        addSubview(failed)
        open.iconSize = 14
        open.alphaValue = 0
        open.setAccessibilityLabel("Open full screen")
        _ = TooltipController.attach(to: open, text: "Open full screen", placement: PopupPlacement(side: .left, align: .center, sideOffset: 4))
        open.action = { [weak self] in self?.openFullScreen() }
        addSubview(open)
        frameView.onMessage = { [weak self] in self?.received($0) }
        frameView.roundsInRedesign = true
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .htmlRender(let ref) = item.row.kind else { return }
        if ref.attachmentId != reference?.attachmentId {
            loading?.cancel()
            loading = nil
            frameView.release()
            failed.isHidden = true
        }
        frameView.htmlCache = context.htmlCache
        frameView.htmlAttachmentId = ref.attachmentId
        frameView.dark = effectiveAppearance.isDark
        reference = ref
        failed.text = "Unable to load \(ref.title)"
        load()
        needsLayout = true
    }

    /// Asks for the page's URL, which reuses a fresh one or mints one near expiry, then frames it with the theme in its fragment.
    private func load() {
        guard let ref = reference, !frameView.isLive, loading == nil, wantsContent else { return }
        context.htmlCache.setActive(true)
        let id = ref.attachmentId
        loading = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let url = await self?.context.model?.webAssetURL?(id, ref.fileName)
            guard let self, !Task.isCancelled, self.reference?.attachmentId == id else { return }
            self.loading = nil
            guard let url else { self.failed.isHidden = false; return }
            self.show(url)
        }
    }

    private func show(_ url: URL) {
        guard let ref = reference, wantsContent else { return }
        let dark = effectiveAppearance.isDark
        let themed = URL(string: url.absoluteString.split(separator: "#", maxSplits: 1)[0] + HtmlRenderTheme(dark: dark).fragment
                         + HtmlRenderTheme.containScrollFragment) ?? url
        heightFollower = .init()
        frameView.activate(.init(src: themed, title: ref.title, allow: "fullscreen", dark: dark))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncContent()
    }

    override func setContentVisible(_ visible: Bool) {
        let retry = visible && !frameView.isLive && ThreadWebFrameBudget.count < ThreadWebFrameBudget.limit
        guard visible != contentVisible || retry else { return }
        contentVisible = visible
        syncContent()
    }

    override func viewDidHide() { super.viewDidHide(); syncContent() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncContent() }

    /// Off the viewport the page and any pending load go. A page loaded later asks `webAssetURL` again, as a kept signed URL
    /// may have expired. The height comes from the model's `htmlHeights`, so none of this moves the rows around it.
    private func syncContent() {
        if !wantsContent {
            loading?.cancel()
            loading = nil
            frameView.release()
        } else { load() }
        frameView.isHidden = !contentVisible
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        loading = nil
        frameView.release()
        frameView.htmlCache = nil
        frameView.htmlAttachmentId = nil
        reference = nil
        contentVisible = false
        frameView.isHidden = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        failed.color = TL.c(\.mutedForeground)
        if frameView.isLive {
            frameView.dark = effectiveAppearance.isDark
            frameView.post(HtmlRenderTheme(dark: frameView.dark).message)
            frameView.refreshPreview()
        }
    }

    private func received(_ data: JSONValue) {
        guard let item, let ref = reference else { return }
        if let reported = HtmlRenderTheme.contentHeight(data) {
            let h = heightFollower.follow(reported, now: ProcessInfo.processInfo.systemUptime * 1000)
            context.model?.setHtmlRenderHeight(item.id, attachmentId: ref.attachmentId, width: Double(frameView.frame.width), h)
        }
        Self.handle(data, frame: frameView, model: context.model)
    }

    /// `HtmlRenderDocument`'s messages, in the row and the full screen dialog (files/BrowserDocumentFrame.tsx in 3105).
    /// A loaded page learns the app shortcuts it may pass on. A link opens like a chat link, and a passed-on chord
    /// runs its command; both only while the frame has focus and the reader just used it, as T3 checks user activation.
    // ponytail: a live page keeps the shortcut list from its load; repost on ActiveKeymap changes if people edit keybindings with a render open
    static func handle(_ data: JSONValue, frame: ThreadWebFrameView, model: ThreadViewModel?) {
        if HtmlRenderTheme.contentHeight(data) != nil, !frame.shortcutsPosted {
            frame.shortcutsPosted = true
            frame.post(HtmlRenderShortcuts.message())
        } else if let link = HtmlRenderTheme.linkRequest(data) {
            guard frame.userIsActive, let url = SafeExternalURL.parse(link.url) else { return }
            if let open = model?.onOpenWebLink { open(url, link.modified) } else { NSWorkspace.shared.open(url) }
            frame.post(HtmlRenderTheme.result(link.id))
        } else if frame.userIsActive, let request = HtmlRenderTheme.imageRequest(data), let window = frame.window {
            let items = request.images.compactMap { image -> ExpandedImagePreviewView.Item? in
                guard let url = URL(string: image.src) else { return nil }
                return .init(key: image.src, name: image.name, load: { side in
                    if url.scheme?.lowercased() == "data" { return await MarkdownImages.decodeData(image.src, side: side)?.image }
                    return await MarkdownImages.download(url, side: side)?.image
                })
            }
            guard items.count == request.images.count else { return }
            ExpandedImagePreviewView(items: items, index: request.index).present(in: window)
        } else if frame.userIsActive, let stroke = HtmlRenderShortcuts.keyDown(data) {
            model?.onFrameShortcut?(stroke)
        }
    }

    /// "Open full screen": a fresh URL (one near expiry is minted again), else T3's "Page unavailable" toast.
    private func openFullScreen() {
        guard let ref = reference else { return }
        let id = ref.attachmentId
        Task { [weak self] in
            let url = await self?.context.model?.webAssetURL?(id, ref.fileName)
            guard let self, let window = self.window, self.reference?.attachmentId == id else { return }
            guard let url else {
                self.context.model?.showError?("Page unavailable", "Reconnect to the environment and try again.")
                return
            }
            let dark = self.effectiveAppearance.isDark
            let themed = URL(string: url.absoluteString.split(separator: "#", maxSplits: 1)[0] + HtmlRenderTheme(dark: dark).fragment) ?? url
            let model = self.context.model
            HtmlRenderDialogView(page: .init(src: themed, title: ref.title, allow: "fullscreen", dark: dark), reference: ref) { data, frame in
                Self.handle(data, frame: frame, model: model)
            }.present(in: window)
        }
    }

    /// `group/html-render` is the frame box, not the row's `pb-2` (HtmlRenderFrame.tsx:95-104).
    override var tracksPointerMoves: Bool { true }
    override func hoverChanged() {
        let inBox = pointer.map { frameView.frame.contains($0) } ?? false
        Self.reveal([open], inBox || focusWithin, duration: 0.15)
    }

    private func frameHeight(_ width: CGFloat) -> CGFloat {
        guard let ref = reference ?? item.flatMap({ if case .htmlRender(let r) = $0.row.kind { r } else { nil } }) else { return HtmlRenderReference.minHeight }
        let box = Double(max(0, width - 8))
        return ref.frameHeight(width: box, contentHeight: item?.ui.htmlHeights.height(width: box))
    }

    override func height(forWidth width: CGFloat) -> CGFloat { frameHeight(width) + 8 }

    override func layout() {
        super.layout()
        let box = NSRect(x: 4, y: 0, width: max(0, bounds.width - 8), height: frameHeight(bounds.width))
        frameView.frame = box
        failed.frame = NSRect(x: box.minX, y: box.midY - 8, width: box.width, height: 16)
        open.frame = NSRect(x: box.maxX - 8 - 24, y: 8, width: 24, height: 24)
    }
}

/// `McpAppTimelineRow` (MessagesTimeline.tsx:2973-2993, McpAppFrame.tsx:73-550): the app's captured document in an
/// opaque-origin frame speaking the MCP Apps bridge. Its tool calls and reads reach its own server through the
/// environment; non-read-only tools ask outside Full access, and chat messages ask in every mode. Starts 320 tall, then the
/// app's reported size. An app that asks to close leaves "The {server} app was closed" with Show app.
final class McpAppRowView: TimelineRowView {
    private let frameView = ThreadWebFrameView()
    private let border = FillView()
    private let note = LabelView("", font: TL.font(12))
    private let closedBox = FillView()
    private let closedLabel = LabelView("", font: TL.font(12))
    private let showApp = ButtonView("Show app", variant: .ghost, size: .xs)
    private let expand = ButtonView(nil, icon: .maximize2, variant: .glass, size: .iconXs)
    private var entry: McpAppEntry?
    private(set) var bridge: McpAppHostBridge?
    private(set) var loading: Task<Void, Never>?
    private var navigatedAway = false
    private var toolDefinition: JSONValue?
    private var fullscreen: ThreadMcpFullscreenView?
    /// Bumped whenever the page and bridge go, so an outgoing bridge can't post into the next page on this frame.
    private var activation = 0
    /// The timeline's viewport overlaps the row. Off it, even inside overscan, the row holds no web view or bridge,
    /// unless the app is full screen.
    private var contentVisible = true
    private var wantsContent: Bool { contentVisible && window != nil && !isHiddenOrHasHiddenAncestor }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        border.radius = 8
        addSubview(frameView)
        addSubview(border)
        note.alignment = .center
        note.lineHeight = 16
        note.isHidden = true
        addSubview(note)
        closedBox.radius = 8
        addSubview(closedBox)
        closedLabel.lineHeight = 16
        addSubview(closedLabel)
        showApp.action = { [weak self] in
            guard let self, let id = self.item?.id else { return }
            self.navigatedAway = false
            self.context.model?.setAppClosed(id, false)
        }
        addSubview(showApp)
        expand.iconSize = 14
        expand.isHidden = true
        expand.setAccessibilityLabel("Open app full screen")
        _ = TooltipController.attach(to: expand, text: "Open app full screen")
        expand.action = { [weak self] in _ = self?.setDisplayMode("fullscreen", userInitiated: true) }
        addSubview(expand)
        frameView.onMessage = { [weak self] in self?.bridge?.receive($0) }
        frameView.onNavigatedAway = { [weak self] in
            guard let self else { return }
            self.bridge?.dispose()
            self.bridge = nil
            self.navigatedAway = true
            self.expand.isHidden = true
            self.frameView.release()
            self.note.text = "The \(self.entry?.app.server ?? "") app left its page and was stopped"
            self.note.isHidden = false
        }
        // McpAppFrame.tsx:453-463 at 5258 (#42504): only a server that binds the app to its document gets a bridge.
        frameView.onBridgeMissing = { [weak self] in
            guard let self else { return }
            self.bridge?.dispose()
            self.bridge = nil
            self.navigatedAway = true
            self.expand.isHidden = true
            self.frameView.release()
            self.note.text = "The \(self.entry?.app.server ?? "") app needs a newer T3 Code server on this environment. Update the server to use it."
            self.note.isHidden = false
        }
        frameView.onEvicted = { [weak self] in
            _ = self?.setDisplayMode("inline")
            self?.bridge?.dispose(); self?.bridge = nil
        }
        restyle()
    }

    private var closed: Bool { item?.ui.appClosed ?? false }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .mcpApp(let e) = item.row.kind else { return }
        if e.app.attachmentId != entry?.app.attachmentId { teardown(); navigatedAway = false; toolDefinition = nil }
        entry = e
        let isClosed = item.ui.appClosed
        closedBox.isHidden = !isClosed
        closedLabel.isHidden = !isClosed
        showApp.isHidden = !isClosed
        expand.isHidden = isClosed || navigatedAway || fullscreen != nil
        closedLabel.text = "The \(e.app.server) app was closed"
        border.isHidden = isClosed || e.app.prefersBorder != true
        if isClosed { teardown() } else { load() }
        needsLayout = true
    }

    private func teardown() {
        _ = setDisplayMode("inline")
        releaseContent()
    }

    private func releaseContent() {
        loading?.cancel()
        loading = nil
        activation += 1
        if let bridge { Task { await bridge.teardown() } }
        bridge = nil
        frameView.release()
    }

    private func load() {
        guard let e = entry, !frameView.isLive, loading == nil, !navigatedAway, wantsContent, let model = context.model else { return }
        note.isHidden = true
        loading = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let url = await model.webAssetURL?(e.app.attachmentId, e.app.fileName)
            guard let self, self.entry == e, !Task.isCancelled else { return }
            self.loading = nil
            guard let url else {
                self.note.text = "Unable to load the \(e.app.server) app"
                self.note.isHidden = false
                return
            }
            self.start(e, url)
        }
    }

    private func start(_ e: McpAppEntry, _ url: URL) {
        guard wantsContent, let model = context.model, let actions = model.mcpApp else { return }
        let target: [String: JSONValue] = ["threadId": .string(e.sourceThreadId.rawValue), "itemId": .string(e.itemId.rawValue)]
        let conversation = model.projection?.thread.id ?? e.sourceThreadId
        let frame = frameView
        let live = activation
        let bridge = McpAppHostBridge(app: e.app, hostVersion: "0.1.0", callbacks: .init(
            post: { [weak self, weak frame] in if self?.activation == live { frame?.post($0) } },
            hostContext: { [weak self] in self?.hostContext() ?? .object([:]) },
            callTool: { [weak self] name, args in
                guard let self else { throw McpAppHostBridge.Refusal("The app was closed.") }
                return try await self.callTool(name, arguments: args, entry: e, conversation: conversation, actions: actions) { [weak self] title, detail in
                    await self?.ask(title, detail) ?? false
                }
            },
            readResource: { uri in
                var input = target; input["uri"] = .string(uri)
                return try await Self.unwrap { try await actions.request("mcpApps.readResource", .object(input)) }
            },
            openLink: { [weak frame, weak self] url in
                guard frame?.userIsActive == true else { throw McpAppHostBridge.Refusal("Links open only from a click in the app.") }
                // A link to a thread of this machine opens it here (McpAppFrame.tsx at 6347, #51093).
                if let link = ThreadLink(href: url), let model = self?.context.model,
                   (link.environmentId ?? model.environmentId) == model.environmentId, let open = model.onOpenThread {
                    open(ThreadId(link.threadId))
                    return
                }
                guard let u = SafeExternalURL.parse(url) else { throw McpAppHostBridge.Refusal("Only http and https links open.") }
                NSWorkspace.shared.open(u)
            },
            sendMessage: { [weak self] text in
                guard let send = actions.sendMessage else { throw McpAppHostBridge.Refusal("Messages are not available here.") }
                guard await self?.ask("Send this message from \(e.app.server)?", text) == true else { throw McpAppHostBridge.Refusal("Declined by the user.") }
                guard let self, self.window != nil, self.entry == e, self.context.model?.projection?.thread.id == conversation else {
                    throw McpAppHostBridge.Refusal("The app was closed.")
                }
                try await send(text)
            },
            updateModelContext: { content, structured in
                var input = target; input["conversationThreadId"] = .string(conversation.rawValue)
                if let content { input["content"] = content }
                if let structured { input["structuredContent"] = structured }
                _ = try await Self.unwrap { try await actions.request("mcpApps.updateModelContext", .object(input)) }
            },
            onSizeChanged: { [weak self] _, h in
                guard let self, let h, let id = self.item?.id else { return }
                self.context.model?.setWebContentHeight(id, McpAppReference.clamp(h))
            },
            onRequestTeardown: { [weak self] in
                guard let self, let bridge = self.bridge, let id = self.item?.id else { return }
                if self.fullscreen != nil { _ = self.setDisplayMode("inline"); return }
                Task { await bridge.teardown(); self.context.model?.setAppClosed(id, true) }
            }, downloadFiles: { [weak self] files in
                guard let self, await self.ask("Save " + files.map(\.name).joined(separator: ", ") + " from " + e.app.server + "?", "") else {
                    throw McpAppHostBridge.Refusal("Declined by the user.")
                }
                for file in files {
                    guard self.window != nil, self.entry == e, self.context.model?.projection?.thread.id == conversation else {
                        throw McpAppHostBridge.Refusal("The app was closed.")
                    }
                    var bytes = file.bytes
                    if let uri = file.uri {
                        var input = target; input["uri"] = .string(uri)
                        let reply = try await actions.request("mcpApps.readResource", .object(input))
                        bytes = reply["contents"]?.arrayValue?.first.flatMap(ThreadMcpAppDownload.resourceBytes)
                    }
                    guard let bytes else { throw McpAppHostBridge.Refusal(file.name + " has no contents.") }
                    guard bytes.count <= ThreadMcpAppDownload.maximumBytes else { throw McpAppHostBridge.Refusal(file.name + " is too large to save.") }
                    guard let window = self.window else { throw McpAppHostBridge.Refusal("The app was closed.") }
                    let panel = NSSavePanel(); panel.nameFieldStringValue = file.name
                    let target: URL? = await withCheckedContinuation { done in
                        panel.beginSheetModal(for: window) { done.resume(returning: $0 == .OK ? panel.url : nil) }
                    }
                    guard let target else { throw McpAppHostBridge.Refusal("Declined by the user.") }
                    try bytes.write(to: target, options: .atomic)
                }
            }, requestDisplayMode: { [weak self] mode in
                guard let self else { return "inline" }
                return self.setDisplayMode(mode, userInitiated: self.window?.isKeyWindow == true && self.frameView.userIsActive)
            }))
        self.bridge = bridge
        let dark = effectiveAppearance.isDark
        frameView.activate(.init(src: McpAppHostBridge.withColorScheme(url, dark: dark), title: "\(e.app.server) app",
                                 allow: e.app.allowAttribute, dark: dark, documentBound: true))
        // The tool's definition (for `toolInfo` at initialize) and the stored call (arguments and result).
        Task { [weak self] in
            var info = target; info["name"] = .string(e.app.tool)
            if let tool = try? await actions.request("mcpApps.toolInfo", .object(info)), let def = tool["tool"] { self?.toolDefinition = def }
            guard let item = await actions.turnItem(e.sourceThreadId, e.itemId), self?.bridge === bridge else { return }
            bridge.setToolCall(arguments: item["input"] ?? .object([:]), result: item["output"]?["result"])
        }
    }

    func callTool(_ name: String, arguments: JSONValue, entry e: McpAppEntry, conversation: ThreadId,
                  actions: McpAppActions, confirm: (String, String) async -> Bool) async throws -> JSONValue {
        let target: [String: JSONValue] = ["threadId": .string(e.sourceThreadId.rawValue), "itemId": .string(e.itemId.rawValue)]
        var info = target; info["name"] = .string(name)
        let tool = try await Self.unwrap { try await actions.request("mcpApps.toolInfo", .object(info)) }
        guard tool["callable"]?.boolValue == true else { throw McpAppHostBridge.Refusal("This app cannot call that tool.") }
        // McpAppFrame.tsx:290-305 always asks for writes. Full access already authorizes them here.
        if tool["readOnly"]?.boolValue != true, context.model?.projection?.thread.raw["runtimeMode"]?.stringValue != "full-access" {
            let pretty = String(data: (try? JSONEncoder().encode(arguments)) ?? Data(), encoding: .utf8) ?? "{}"
            guard await confirm("Allow \(e.app.server) to run \(tool["title"]?.stringValue ?? name)?", pretty) else {
                throw McpAppHostBridge.Refusal("Declined by the user.")
            }
        }
        guard window != nil, entry == e, context.model?.projection?.thread.id == conversation else {
            throw McpAppHostBridge.Refusal("The app was closed.")
        }
        var input = target; input["name"] = .string(name); input["arguments"] = arguments
        return try await Self.unwrap { try await actions.request("mcpApps.callTool", .object(input)) }
    }

    // McpAppFrame.tsx:341-353 accepts unsolicited expansion. Keep background previews inline here.
    func setDisplayMode(_ mode: String, userInitiated: Bool = false) -> String {
        if mode == "inline" {
            if let fullscreen {
                addSubview(frameView, positioned: .below, relativeTo: border)
                fullscreen.removeFromSuperview(); self.fullscreen = nil
                frameView.webView?.forwardsScroll = true
                frameView.budgeted = true
                // The row left the viewport while the app was full screen: the app goes with the overlay.
                if !wantsContent { releaseContent() } else if frameView.isLive { ThreadWebFrameBudget.add(frameView) }
                needsLayout = true
            }
        } else if mode == "fullscreen", userInitiated, frameView.isLive, fullscreen == nil, let content = window?.contentView,
                  context.model?.projection?.runtimeRequests.contains(where: { $0.status == "pending" }) != true,
                  !content.subviews.contains(where: { $0 is ModalHost || $0 is ThreadMcpFullscreenView }), window?.attachedSheet == nil {
            frameView.roundsInRedesign = false
            let host = ThreadMcpFullscreenView(content: frameView)
            host.frame = content.bounds; host.autoresizingMask = [.width, .height]
            host.onClose = { [weak self] in _ = self?.setDisplayMode("inline") }
            // A visible fullscreen app must not be evicted by new inline results.
            frameView.budgeted = false
            frameView.webView?.forwardsScroll = false
            fullscreen = host; content.addSubview(host)
        }
        expand.isHidden = closed || navigatedAway || fullscreen != nil
        bridge?.updateHostContext()
        return fullscreen == nil ? "inline" : "fullscreen"
    }

    /// The RPC's failure message reaches the app; anything else reads "Request failed.".
    static func unwrap(_ run: () async throws -> JSONValue) async throws -> JSONValue {
        do { return try await run() } catch let refusal as McpAppHostBridge.Refusal { throw refusal } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            throw McpAppHostBridge.Refusal(message.isEmpty ? "Request failed." : message)
        }
    }

    /// `requestConfirmDialog`: Cancel or Allow over the window.
    private func ask(_ title: String, _ detail: String) async -> Bool {
        guard let window else { return false }
        return await withCheckedContinuation { done in
            let dialog = DialogView(kind: .alertDialog, title: title, message: detail)
            let cancel = ButtonView("Cancel", variant: .outline)
            let ok = ButtonView("Allow", variant: .default)
            dialog.footerButtons = [cancel, ok]
            let host = ModalHost.present(dialog, in: window)
            var answered = false
            let finish: (Bool) -> Void = { value in if !answered { answered = true; done.resume(returning: value) } }
            host.onDismiss = { finish(false) }
            cancel.action = { [weak host] in finish(false); host?.close() }
            ok.action = { [weak host] in finish(true); host?.close() }
        }
    }

    /// `hostContext` (McpAppFrame.tsx:267-296).
    private func hostContext() -> JSONValue {
        let theme = HtmlRenderTheme(dark: effectiveAppearance.isDark)
        var o: [String: JSONValue] = [
            "theme": .string(theme.dark ? "dark" : "light"),
            "styles": .object(["variables": .object(McpAppHostBridge.styleVariables(theme.variables).mapValues { .string($0) })]),
            "displayMode": .string(fullscreen == nil ? "inline" : "fullscreen"),
            "availableDisplayModes": .array([.string("inline"), .string("fullscreen")]),
            "containerDimensions": .object(["width": .number(Double(fullscreen.map { max(0, $0.bounds.width - 16) } ?? max(0, bounds.width - 8)).rounded()), "maxHeight": .number(fullscreen.map { Double(max(0, $0.bounds.height - 56)) } ?? McpAppReference.maxHeight)]),
            "platform": .string("desktop"),
            "locale": .string(Locale.current.identifier.replacingOccurrences(of: "_", with: "-")),
            "timeZone": .string(TimeZone.current.identifier),
            "userAgent": .string("t3-code/0.1.0"),
            "deviceCapabilities": .object(["touch": .bool(false), "hover": .bool(true)]),
            "safeAreaInsets": .object(["top": .number(0), "right": .number(0), "bottom": .number(0), "left": .number(0)]),
        ]
        if let toolDefinition { o["toolInfo"] = .object(["tool": toolDefinition]) }
        return .object(o)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncContent()
    }

    override func setContentVisible(_ visible: Bool) {
        guard visible != contentVisible else { return }
        contentVisible = visible
        syncContent()
    }

    override func viewDidHide() { super.viewDidHide(); syncContent() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncContent() }

    /// Off screen the app and its bridge go and the next return loads it again. A full screen app stays until its
    /// overlay closes or the row leaves the window. The height is the model's `webContentHeight`, so nothing moves.
    private func syncContent() {
        if window == nil { teardown() } else if !wantsContent { if fullscreen == nil { releaseContent() } } else if !closed { load() }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        teardown()
        entry = nil
        contentVisible = true
        navigatedAway = false
        note.isHidden = true
        expand.isHidden = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
        bridge?.updateHostContext()
    }

    private func restyle() {
        border.border = TL.c(\.border)
        closedBox.border = TL.c(\.border)
        note.color = TL.c(\.mutedForeground)
        closedLabel.color = TL.c(\.mutedForeground)
    }

    private var boxHeight: CGFloat {
        closed ? 1 + 8 + 24 + 8 + 1 : CGFloat(item?.ui.webContentHeight ?? McpAppReference.defaultHeight)
    }

    /// An app that asks for a border gets it outside its reported height (`box-content`, #49006).
    private var borderWidth: CGFloat { !closed && entry?.app.prefersBorder == true ? 1 : 0 }

    override func height(forWidth width: CGFloat) -> CGFloat { boxHeight + 2 * borderWidth + 8 }

    override func layout() {
        super.layout()
        let box = NSRect(x: 4, y: 0, width: max(0, bounds.width - 8), height: boxHeight + 2 * borderWidth)
        if fullscreen == nil { frameView.frame = box.insetBy(dx: borderWidth, dy: borderWidth) }
        frameView.roundsInRedesign = fullscreen == nil
        border.frame = box
        expand.frame = NSRect(x: max(4, box.maxX - 32), y: 8, width: 24, height: 24)
        note.frame = NSRect(x: box.minX, y: box.midY - 8, width: box.width, height: 16)
        // `rounded-lg border px-3 py-2 text-xs`, Show app at the end.
        closedBox.frame = box
        let sw = showApp.intrinsicContentSize.width
        showApp.frame = NSRect(x: box.maxX - 12 - sw, y: box.midY - 12, width: sw, height: 24)
        closedLabel.frame = NSRect(x: box.minX + 13, y: box.midY - 8, width: max(0, showApp.frame.minX - box.minX - 21), height: 16)
        bridge?.updateHostContext()
    }
}

/// Full-window host keeps the same app document alive until it closes or its row is recycled.
private final class ThreadMcpFullscreenView: DSView {
    let content: NSView
    var onClose: (() -> Void)?
    private let close = ButtonView("Exit full screen", icon: .minimize2, variant: .outline, size: .sm)
    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content); addSubview(close)
        close.action = { [weak self] in self?.onClose?() }
    }
    override func updateLayer() { layer?.backgroundColor = Themed.color(\.background).cgColor(in: self) }
    override func cancelOperation(_ sender: Any?) { onClose?() }
    override func layout() {
        super.layout()
        close.frame = NSRect(x: max(8, bounds.width - 160), y: 8, width: 152, height: 32)
        content.frame = NSRect(x: 8, y: 48, width: max(0, bounds.width - 16), height: max(0, bounds.height - 56))
    }
}
