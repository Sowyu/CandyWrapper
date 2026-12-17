import AppKit
import AVKit
import DesignSystem

/// MediaVideoPlayer.tsx:31-125. The row hosts native playback controls;
/// re-signing the same attachment does not replace the active player item.
// Audio players belong to the thread while playing, so recycling the row keeps playback.
final class ThreadMediaAttachmentView: DSView {
    let id: String
    let name: String
    let audio: Bool
    private let loader: (@Sendable (String) async -> URL?)?
    private var load: Task<Void, Never>?
    private var player: AVPlayerView?
    private var url: URL?
    private var temporary: URL?
    private var itemStatus: NSKeyValueObservation?
    /// Pauses Read Aloud when this starts playing.
    private var pausesReading: NSKeyValueObservation?
    private let open = ButtonView("Play", icon: .play, variant: .outline, size: .sm)
    private let save = ButtonView("Save", variant: .ghost, size: .xs)
    private var active = false
    private var geometryVisible = false
    private weak var playback: InlineAudioPlayback?
    private let viewer = UUID()
    private var onOpen: (() -> Void)?
    private var windowObserver: NSObjectProtocol?
    /// A video's first frame behind its play control, as `<video preload="metadata">` shows (MediaVideoPlayer.tsx).
    private var poster: AsyncImageView?
    init(id: String, name: String, audio: Bool, loader: (@Sendable (String) async -> URL?)?, playback: InlineAudioPlayback? = nil,
         frame: (@Sendable (String, Int) async -> CGImage?)? = nil, onOpen: (() -> Void)? = nil) {
        self.id = id; self.name = name; self.audio = audio; self.loader = loader; self.playback = playback; self.onOpen = onOpen
        super.init(frame: .zero)
        if !audio, let frame {
            let poster = AsyncImageView()
            poster.cover = false
            poster.cacheable = true
            poster.wantsLayer = true
            poster.layer?.backgroundColor = NSColor.black.cgColor
            poster.layer?.cornerRadius = 8
            poster.layer?.masksToBounds = true
            let id = id
            poster.set(key: "video-frame:" + id, fallbackText: "") { side in await frame(id, side) }
            // With a frame to show, the control is the play glyph over it instead of the name.
            poster.onLoad = { [weak self] in
                guard let self, self.poster?.image != nil else { return }
                open.title = nil
                open.variant = .overlay
                open.setAccessibilityLabel("Play \(name)")
                needsLayout = true
            }
            addSubview(poster)
            self.poster = poster
        }
        addSubview(open); addSubview(save)
        open.title = name
        open.action = { [weak self] in self?.begin() }
        save.action = { [weak self] in
            guard let self else { return }
            if let onOpen { onOpen() } else { saveMedia() }
        }
        save.title = onOpen != nil ? "Open in file viewer" : (audio ? "Save audio" : "Save video")
    }
    func setVisible(_ visible: Bool) {
        geometryVisible = visible
        updateVisibility()
    }
    private func updateVisibility() {
        let visible = geometryVisible && window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        guard visible != active else { return }; active = visible
        if !visible { releasePlayer() }
        else if let kept = playback?.attach(id, viewer: viewer) { show(kept) }
    }
    private func begin() {
        guard active, player == nil, load == nil, let loader else { return }
        open.isEnabled = false
        let playbackGeneration = playback?.generation
        load = Task { [weak self] in
            guard let self else { return }
            let source = await loader(id)
            guard !Task.isCancelled, active, playback?.generation == playbackGeneration else { return }
            guard let source else { load = nil; open.isEnabled = true; open.title = "Retry"; return }
            guard let playable = await InlineAudioSource.playable(source) else { load = nil; open.isEnabled = true; open.title = "Retry"; return }
            guard !Task.isCancelled, active, playback?.generation == playbackGeneration else {
                if let temporary = playable.temporary { try? FileManager.default.removeItem(at: temporary) }
                return
            }
            load = nil; open.isEnabled = true
            url = playable.url
            if playback == nil { temporary = playable.temporary }
            let native = playback?.start(id, url: playable.url, viewer: viewer, temporary: playable.temporary) ?? AVPlayer(url: playable.url)
            show(native)
            native.play()
        }
    }
    private func show(_ native: AVPlayer) {
        guard player == nil else { return }
        let view = AVPlayerView(); view.controlsStyle = .inline
        view.player = native
        pausesReading = ReadAloudController.pausesReading(native)
        itemStatus = native.currentItem?.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let identity = ObjectIdentifier(item)
            Task { @MainActor [weak self] in
                guard let self, let current = player?.player?.currentItem, ObjectIdentifier(current) == identity else { return }
                releasePlayer()
                open.title = "Retry"
                open.setTooltip("Unable to load audio. Retry playback.")
            }
        }
        view.setAccessibilityLabel(name)
        player = view; addSubview(view); needsLayout = true
        open.isHidden = true
    }
    func releasePlayer() {
        load?.cancel(); load = nil
        itemStatus = nil
        pausesReading = nil
        if let native = player?.player, let playback {
            playback.detach(id, viewer: viewer, continuing: native.currentItem?.status != .failed && native.timeControlStatus != .paused)
        } else { player?.player?.pause() }
        player?.player = nil
        player?.removeFromSuperview(); player = nil
        open.isHidden = false; open.isEnabled = true; url = nil
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = nil
        if let window {
            windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }
        updateVisibility()
    }
    isolated deinit { releasePlayer(); if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) } }
    private func saveMedia() {
        guard let window, let loader else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = name
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let target = panel.url, let self else { return }
            Task {
                guard let source = await loader(id) else { return }
                do {
                    let (temp, response) = try await URLSession.shared.download(from: source)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
                    if FileManager.default.fileExists(atPath: target.path) { _ = try FileManager.default.replaceItemAt(target, withItemAt: temp) }
                    else { try FileManager.default.moveItem(at: temp, to: target) }
                } catch { save.title = "Retry save"; save.setTooltip(error.localizedDescription) }

            }
        }
    }
    override func layout() {
        super.layout()
        let media = NSRect(x: 0, y: 0, width: bounds.width, height: max(32, bounds.height - 28))
        poster?.frame = media
        if poster?.image != nil {
            open.frame = NSRect(x: (media.midX - 20).rounded(), y: (media.midY - 20).rounded(), width: 40, height: 40)
        } else {
            open.frame = media
        }
        player?.frame = media
        save.frame = NSRect(x: 0, y: bounds.height - 24, width: min(bounds.width, save.intrinsicContentSize.width), height: 24)
    }
}
