import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// A whole thread inside another view: its chat, a second `ComposerController` on the main composer's shared drafts,
/// and its own thread subscription. A side chat's pane (SideChatPane.tsx:178-190) and an agent's thread beside its
/// workflow run (6316 WorkflowThreadPane.tsx:79-89) both render T3's full `ChatView` this way. `end()` releases all of
/// it, so nothing of a hidden one stays subscribed.
@MainActor
final class EmbeddedThreadChat {
    let id: ThreadId
    let chat: ThreadPanelView
    let composer: ComposerController
    let session: ThreadSession
    /// The projection changed, not only a streaming reply's text.
    var onProjection: ((ThreadProjection?) -> Void)?
    var onStatus: ((ThreadSyncStatus) -> Void)?
    private let environments: Environments

    /// `chat` is already in its view, as the composer expects. `focuses` puts the keyboard in the composer as it loads.
    init(id: ThreadId, chat: ThreadPanelView, sidebar: SidebarContentView, environments: Environments,
         mainComposer: ComposerController, focuses: Bool = true) {
        self.id = id
        self.chat = chat
        self.environments = environments
        chat.isEmbedded = true
        chat.model.environmentId = id.environmentId
        let chatComposer = ComposerController(panel: chat, sidebar: sidebar, environments: environments, embeddedIn: mainComposer)
        composer = chatComposer
        chatComposer.focusesOnLoad = focuses
        chatComposer.showThread(id)
        session = ThreadSession(threadId: id, panel: chat, sidebar: nil, cache: environments.threadCache)
        session.onProjection = { [weak self, weak chatComposer] projection, onlyStreamingText in
            if onlyStreamingText {
                chatComposer?.projectionTextChanged(projection, threadId: id)
                return
            }
            chatComposer?.projectionChanged(projection, threadId: id)
            self?.onProjection?(projection)
        }
        session.onStatus = { [weak self, weak chatComposer] status in
            chatComposer?.threadStatusChanged(status, threadId: id)
            self?.onStatus?(status)
        }
    }

    /// Subscribes once the environment's session is up; a no-op while the stream runs. Call it after setting the
    /// callbacks, since a cached thread paints at once.
    func attach() {
        if let env = id.environmentId, let shellSession = environments.session(env) { session.attach(shellSession) }
    }

    func end() {
        session.end()
        composer.tearDown()
        chat.removeFromSuperview()
    }
}
