import AppKit
import AVFoundation
import DesignSystem

/// `EpubNarration` (6360 EpubNarration.tsx): Read aloud plays a chapter's media overlay, cue by cue, and outlines the
/// element each cue reads. The audio comes from the book in memory. A 50 ms check runs only while audio plays.
final class EpubNarrationView: DSView, AVAudioPlayerDelegate {
    private let button = ButtonView("Read aloud", icon: .headphones, variant: .outline, size: .sm)
    private let status = LabelView("Could not play narration.", font: DSFont.ui(12))
    private let line = CALayer()
    private let cues: [Epub.Cue]
    private let book: Epub
    /// Outlines the element with this id in the page, or clears the outline for nil.
    private let mark: (String?) -> Void
    private var player: AVAudioPlayer?
    private var source: String?
    private var active = false
    private var index = 0
    private var marked: String??
    private var timer: Timer?

    init(book: Epub, cues: [Epub.Cue], mark: @escaping (String?) -> Void) {
        self.book = book
        self.cues = cues
        self.mark = mark
        super.init(frame: .zero)
        status.lineHeight = 16
        status.isHidden = true
        button.action = { [weak self] in self?.toggle() }
        line.actions = ["frame": NSNull()]
        layer?.addSublayer(line)
        [button, status].forEach(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    isolated deinit { timer?.invalidate(); player?.stop() }

    /// Stops playback and clears the outline, as leaving the chapter does.
    func stop() {
        finish()
        status.isHidden = true
    }

    private func setPlaying(_ playing: Bool) {
        button.title = playing ? "Pause narration" : "Read aloud"
        button.icon = playing ? .pause : .headphones
        needsLayout = true
    }

    private func highlight(_ cue: Epub.Cue?) {
        let anchor = cue?.anchor
        guard marked != .some(anchor) else { return }
        marked = .some(anchor)
        mark(anchor)
    }

    private func pause() {
        active = false
        player?.pause()
        timer?.invalidate()
        timer = nil
        setPlaying(false)
    }

    private func finish() {
        pause()
        index = 0
        player?.stop()
        player = nil
        source = nil
        highlight(nil)
    }

    /// After a failure the next Read aloud starts over (#44988).
    private func fail() {
        finish()
        status.isHidden = false
        needsLayout = true
    }

    private func play(_ cue: Epub.Cue, resume: Bool) {
        let same = source == cue.audio && player != nil
        if !same {
            guard let data = try? book.resource(cue.audio), let next = try? AVAudioPlayer(data: data) else { return fail() }
            player?.stop()
            next.delegate = self
            player = next
            source = cue.audio
        }
        guard let player else { return fail() }
        if !resume || !same { player.currentTime = cue.begin }
        guard player.play() else { return fail() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.synchronize() }
        }
        synchronize()
    }

    private func advance(ended: Bool) {
        let previous = cues[index]
        index += 1
        guard index < cues.count else { return finish() }
        let next = cues[index]
        if ended || player == nil || previous.audio != next.audio || previous.end == nil || abs(next.begin - (previous.end ?? 0)) > 0.02 {
            play(next, resume: false)
        }
    }

    private func synchronize() {
        guard active, let player, index < cues.count else { return }
        if let end = cues[index].end, player.currentTime >= end { advance(ended: false) }
        if active, index < cues.count { highlight(cues[index]) }
    }

    private func toggle() {
        if active { return pause() }
        guard index < cues.count else { return }
        status.isHidden = true
        setPlaying(true)
        active = true
        play(cues[index], resume: true)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        MainActor.assumeIsolated {
            guard active, let current = self.player, ObjectIdentifier(current) == finished else { return }
            guard flag else { return fail() }
            timer?.invalidate()
            timer = nil
            advance(ended: true)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failed = ObjectIdentifier(player)
        MainActor.assumeIsolated {
            guard active, let current = self.player, ObjectIdentifier(current) == failed else { return }
            fail()
        }
    }

    // `min-h-11 flex-wrap items-center gap-2 border-b border-border/60 px-3 py-1`.
    override func layout() {
        super.layout()
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: 12, y: (44 - size.height) / 2, width: size.width, height: size.height)
        let x = button.frame.maxX + 8
        status.frame = NSRect(x: x, y: 14, width: max(0, bounds.width - x - 12), height: 16)
        line.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }

    override func updateLayer() {
        super.updateLayer()
        line.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
    }

    /// The script that moves the outline: T3's `mark`, run in the app's own content world because the page's
    /// JavaScript stays off.
    static let markScript = """
    const doc = document, old = doc.querySelector(".t3-epub-narration-active");
    const target = anchor ? doc.getElementById(anchor) : null;
    if (old !== target) {
      if (old) old.classList.remove("t3-epub-narration-active");
      if (target) {
        target.classList.add("t3-epub-narration-active");
        const rect = target.getBoundingClientRect();
        if (rect.top < 0 || rect.bottom > window.innerHeight) target.scrollIntoView({ block: "nearest", inline: "nearest" });
      }
    }
    """
}
