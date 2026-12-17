import AppKit
import DesignSystem
import T3Protocol

/// The forge app a host signs in to with a device code (`SourceControlAppSignIn`, source-control-github
/// shared/definition.ts:51-56 at 6360). Only GitHub has one.
struct SourceControlAppSignIn: Equatable {
    var appName: String
    var hosts: [String]
    var installUrl: String
    var revokeUrl: String

    static let github = SourceControlAppSignIn(appName: "T3 Code for GitHub", hosts: ["github.com"],
                                               installUrl: "https://github.com/apps/t3-code-for-github/installations/new",
                                               revokeUrl: "https://github.com/settings/apps/authorizations")

    /// `SourceControlSignInPrompt` (contracts sourceControl.ts:218-223): a device code to enter at `verificationUri`.
    struct Prompt: Equatable {
        var userCode: String
        var verificationUri: String
        /// Epoch milliseconds.
        var expiresAt: Double

        init?(_ json: JSONValue) {
            guard let code = json["userCode"]?.stringValue?.trimmingCharacters(in: .whitespaces), !code.isEmpty, code.count <= 64,
                  let uri = json["verificationUri"]?.stringValue?.trimmingCharacters(in: .whitespaces), !uri.isEmpty,
                  let expires = json["expiresAt"]?.doubleValue, expires.isFinite else { return nil }
            userCode = code; verificationUri = uri; expiresAt = expires
        }
    }

    /// `expiryTime`: the code's expiry as `formatShortTimestamp` in the Time format setting (#44306).
    @MainActor static func expiryTime(_ expiresAt: Double, format: String) -> String {
        TL.timeOfDay(Date(timeIntervalSince1970: expiresAt / 1000), format: format)
    }

    /// The saved session and token for `host` (`readHostCredentialSettings`): signed in while `signIns[host]` is
    /// non-empty, and a token, plain or a secret reference, overrides the sign-in.
    static func credentials(_ hostSettings: JSONValue?, host: String) -> (signIns: [String: JSONValue], signedIn: Bool, tokenOverrides: Bool) {
        let signIns = hostSettings?["signIns"]?.objectValue ?? [:]
        let token = hostSettings?["tokens"]?[host]
        let overrides = token.map { $0.stringValue.map { !$0.isEmpty } ?? ($0 != .null) } ?? false
        return (signIns, !(signIns[host]?.stringValue ?? "").isEmpty, overrides)
    }

    /// The text a failed call shows: the server's `detail` (`SourceControlSignInError.message`), else the error.
    static func failureMessage(_ error: Error) -> String {
        let typed = error as? RPCTypedError ?? (error as? TypedErrorCarrying)?.typedError
        if let text = typed?.fields["detail"]?.stringValue ?? typed?.fields["message"]?.stringValue, !text.isEmpty { return text }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

/// `SourceControlAppSignInSettings` (SourceControlAppSignInSettings.tsx at 6360): sign the server in to the forge's
/// app with a device code. Shown only when discovery reports `appSignIn: true`, which servers without the
/// `sourceControl.signIn*` methods never send.
final class SourceControlAppSignInView: DSView, SettingsGroupRow {
    enum State: Equatable {
        case idle, starting
        case waiting(SourceControlAppSignIn.Prompt)
        case failed(String)
    }

    private let context: SettingsPageContext
    let environmentId: String
    private let app: SourceControlAppSignIn
    /// The login discovery reports, the signed-in account when no token overrides it.
    var account: String?
    private let onChanged: () -> Void
    var onHeightChange: (() -> Void)?
    private var shownHeight: CGFloat = -1
    private var host: String { app.hosts.first ?? "" }
    private(set) var state = State.idle { didSet { if state != oldValue { sync() } } }
    /// Bumped by every start, cancel and sign-out, so a late reply of an older attempt changes nothing.
    private var attempt = 0
    private var copiedReset: Task<Void, Never>?

    private let decoration = BoxDecorationLayer()
    private let mark = SourceControlAppMarkView()
    private let title: LabelView
    private let subtitle = TextBlockView()
    private var accountText: UsageRedactedTextView?
    let action = ButtonView("Sign in with GitHub", size: .xs)
    // Waiting for approval.
    private let codePanel = SignInPanelView()
    private let code = DeviceCodeView()
    let copyCode = ButtonView(nil, icon: .copy, variant: .ghost, size: .iconXs)
    let openForge = ButtonView("Copy code & open GitHub", size: .sm)
    private let waitingLine = SignInWaitingLineView()
    // Signed in.
    private let footer = SignInPanelView()
    private let footerText = TextBlockView()
    private let install = CredentialsInlineLink()
    private let manage = CredentialsInlineLink()
    // Failed.
    private let alert = SignInPanelView()
    private let alertText = TextBlockView()

    init(context: SettingsPageContext, environmentId: String, app: SourceControlAppSignIn = .github, account: String?,
         onChanged: @escaping () -> Void) {
        self.context = context
        self.environmentId = environmentId
        self.app = app
        self.account = account
        self.onChanged = onChanged
        title = LabelView(app.appName, font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
        super.init(frame: .zero)
        decoration.host = self
        layer?.addSublayer(decoration)
        title.lineHeight = 20
        for t in [subtitle, footerText, alertText] {
            t.font = DSFont.ui(12)
            t.lineHeight = 16
            t.color = Themed.color(\.mutedForeground)
        }
        alertText.color = Themed.color(\.destructive)
        alertText.setAccessibilityRole(.staticText)
        footerText.text = "Reaches repositories in accounts and organizations that installed the app."
        install.title = "Install on an organization"
        manage.title = "Manage on GitHub"
        install.action = { [weak self] in self?.open(app.installUrl) }
        manage.action = { [weak self] in self?.open(app.revokeUrl) }
        copyCode.setAccessibilityLabel("Copy code")
        copyCode.action = { [weak self] in self?.copyUserCode() }
        openForge.trailingIcon = .externalLink
        openForge.action = { [weak self] in
            guard let self, case .waiting(let prompt) = self.state else { return }
            self.copyUserCode()
            self.open(prompt.verificationUri)
        }
        action.action = { [weak self] in self?.tapAction() }
        codePanel.content = [code, copyCode, openForge, waitingLine]
        footer.content = [footerText, install, manage]
        alert.content = [alertText]
        alert.isAlert = true
        for v in [mark, title, subtitle, action, codePanel, footer, alert] as [NSView] { addSubview(v) }
        sync()
    }

    isolated deinit { copiedReset?.cancel() }

    private var hostSettings: JSONValue? { context.configs[environmentId]?.settings.sourceControlHost("github") }
    private var canSignIn: Bool { context.scope.environments.first { $0.id == environmentId }?.canWrite == true }

    /// The server names the page, so only http and https open: never `file:` or an app's own scheme.
    private func open(_ link: String) { if let url = Self.openable(link) { context.openURL?(url) } }
    static func openable(_ link: String) -> URL? { SafeExternalURL.parse(link) }

    private func copyUserCode() {
        guard case .waiting(let prompt) = state else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt.userCode, forType: .string)
        // `useCopyToClipboard({timeout: 1500})`: a check for a moment, then the copy glyph again.
        copyCode.icon = .check
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.copyCode.icon = .copy
        }
    }

    private func tapAction() {
        let creds = SourceControlAppSignIn.credentials(hostSettings, host: host)
        if creds.signedIn { signOut(creds.signIns); return }
        if case .waiting = state {
            attempt += 1
            state = .idle
            send("sourceControl.signInCancel") { _ in }
            return
        }
        signIn()
    }

    private func send(_ method: String, done: @escaping @MainActor (Result<JSONValue, Error>) -> Void) {
        guard let request = context.request else { return done(.failure(CancellationError())) }
        let env = environmentId, input = JSONValue.object(["provider": .string("github"), "host": .string(host)])
        Task { @MainActor in
            do { done(.success(try await request(env, method, input))) } catch { done(.failure(error)) }
        }
    }

    func signIn() {
        attempt += 1
        let mine = attempt
        state = .starting
        send("sourceControl.signInStart") { [weak self] result in
            guard let self, self.attempt == mine else { return }
            switch result {
            case .failure(let error): self.state = .failed(SourceControlAppSignIn.failureMessage(error))
            case .success(let value):
                guard let prompt = SourceControlAppSignIn.Prompt(value) else { self.state = .failed("The server sent an invalid sign-in code."); return }
                self.state = .waiting(prompt)
                self.send("sourceControl.signInWait") { [weak self] finished in
                    // A newer attempt, a cancel, or a sign-out owns the state by now.
                    guard let self, self.attempt == mine, case .waiting(let current) = self.state, current == prompt else { return }
                    switch finished {
                    case .success: self.state = .idle; self.onChanged()
                    case .failure(let error): self.state = .failed(SourceControlAppSignIn.failureMessage(error))
                    }
                }
            }
        }
    }

    /// Sends the whole `signIns` map with this host emptied; other hosts' redaction markers keep their sessions.
    private func signOut(_ signIns: [String: JSONValue]) {
        guard let request = context.request, let settings = context.configs[environmentId]?.settings else { return }
        attempt += 1
        state = .idle
        var next = signIns
        next[host] = .string("")
        let env = environmentId, patch = settings.sourceControlHostPatch("github", ["signIns": .object(next)])
        Task { [weak self] in
            do {
                let result = try await request(env, "server.updateSettings", .object(["patch": patch]))
                self?.context.applySettings?(env, result)
                self?.onChanged()
            } catch {
                self?.context.toast?("Could not sign out of \(self?.app.appName ?? "GitHub")", "\(error)", .error)
            }
        }
    }

    /// Reads the saved session again; the page calls it when the server's settings change.
    func sync() {
        let creds = SourceControlAppSignIn.credentials(hostSettings, host: host)
        mark.signedIn = creds.signedIn
        accountText?.removeFromSuperview()
        accountText = nil
        let waiting: SourceControlAppSignIn.Prompt? = if !creds.signedIn, case .waiting(let p) = state { p } else { nil }
        let failed: String? = if !creds.signedIn, case .failed(let m) = state { m } else { nil }
        if creds.signedIn {
            if let account, !creds.tokenOverrides {
                subtitle.text = "Signed in as"
                let text = UsageRedactedTextView(account, font: DSFont.ui(12), lineHeight: 16, revealTooltip: "Show account", hideTooltip: "Hide account")
                text.setAccessibilityLabel("Signed-in GitHub account")
                accountText = text
                addSubview(text)
            } else {
                subtitle.text = creds.tokenOverrides ? "Signed in, but the token saved below is used while it can be read." : "Signed in"
            }
            action.title = "Sign out"
            action.variant = .outline
            action.isEnabled = canSignIn
        } else if waiting != nil {
            subtitle.text = "Approve the app on GitHub to finish signing in."
            action.title = "Cancel"
            action.variant = .ghost
            action.isEnabled = true
        } else {
            subtitle.text = "A far higher GitHub API rate limit than a personal token or gh login."
            action.title = failed != nil ? "Try again" : "Sign in with GitHub"
            action.variant = .default
            action.isEnabled = canSignIn && state != .starting
        }
        action.showsSpinner = state == .starting && !creds.signedIn
        codePanel.isHidden = waiting == nil
        if let waiting {
            code.code = waiting.userCode
            code.setAccessibilityLabel(waiting.userCode)
            waitingLine.text = "Waiting for approval · code expires at "
                + SourceControlAppSignIn.expiryTime(waiting.expiresAt, format: ClientSettingsStore.shared.current.string("timestampFormat"))
        }
        footer.isHidden = !creds.signedIn
        alert.isHidden = failed == nil
        alertText.text = failed ?? ""
        restyle()
        needsLayout = true
        superview?.needsLayout = true
        let h = height(forWidth: bounds.width > 0 ? bounds.width : 600)
        if h != shownHeight { shownHeight = h; onHeightChange?() }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        var box = BoxStyle()
        box.radius = 12
        box.fill = Themed.color(\.card)
        box.border = alert.isHidden ? Themed.color(\.border) : Themed.color(\.destructive, 0.4)
        decoration.boxStyle = box
    }

    // MARK: Layout

    private static let headerHeight: CGFloat = 12 + 40 + 12
    private static let codePanelHeight: CGFloat = 1 + 16 + 56 + 16
    private static let footerHeight: CGFloat = 1 + 8 + 16 + 8

    private func alertHeight(_ w: CGFloat) -> CGFloat { 1 + 8 + alertText.height(forWidth: w - 24) + 8 }

    func height(forWidth width: CGFloat) -> CGFloat {
        2 + Self.headerHeight + (codePanel.isHidden ? 0 : Self.codePanelHeight) + (footer.isHidden ? 0 : Self.footerHeight)
            + (alert.isHidden ? 0 : alertHeight(width - 2))
    }

    override func layout() {
        super.layout()
        decoration.layout(boxSize: bounds.size)
        let w = bounds.width - 2
        // `flex items-center gap-3 p-3`.
        mark.frame = NSRect(x: 13, y: 13, width: 40, height: 40)
        let aw = action.intrinsicContentSize.width
        action.frame = NSRect(x: 1 + w - 12 - aw, y: 1 + 12 + 8, width: aw, height: 24)
        let tx: CGFloat = 13 + 40 + 12, tw = max(0, action.frame.minX - 12 - tx)
        // `space-y-0.5`: the 20pt name and the 16pt line, 38pt in the 40pt row.
        title.frame = NSRect(x: tx, y: 1 + 12 + 1, width: tw, height: 20)
        // `flex items-center gap-1`: the lead words, then the account.
        let lead = ceil((subtitle.text as NSString).size(withAttributes: [.font: subtitle.font]).width) + 4
        let sw = accountText == nil ? tw : min(tw, lead)
        subtitle.frame = NSRect(x: tx, y: title.frame.maxY + 2, width: sw, height: 16)
        if let accountText {
            accountText.frame = NSRect(x: subtitle.frame.maxX, y: subtitle.frame.minY, width: min(accountText.intrinsicContentSize.width, max(0, tx + tw - subtitle.frame.maxX)), height: 16)
        }
        var y = 1 + Self.headerHeight
        if !codePanel.isHidden {
            codePanel.frame = NSRect(x: 1, y: y, width: w, height: Self.codePanelHeight)
            // `px-3 py-4 sm:grid-cols-[auto_1fr] sm:items-center sm:gap-6`.
            let cw = code.intrinsicContentSize.width
            code.frame = NSRect(x: 12, y: 1 + 16 + 8, width: cw, height: 40)
            copyCode.frame = NSRect(x: code.frame.maxX + 8, y: code.frame.midY - 12, width: 24, height: 24)
            let ow = openForge.intrinsicContentSize.width
            openForge.frame = NSRect(x: w - 12 - ow, y: 1 + 16, width: ow, height: 32)
            let lw = min(waitingLine.intrinsicContentSize.width, max(0, w - 12 - copyCode.frame.maxX - 24))
            waitingLine.frame = NSRect(x: w - 12 - lw, y: 1 + 16 + 32 + 8, width: lw, height: 16)
            y += Self.codePanelHeight
        }
        if !footer.isHidden {
            footer.frame = NSRect(x: 1, y: y, width: w, height: Self.footerHeight)
            let mw = manage.intrinsicContentSize.width, iw = install.intrinsicContentSize.width
            manage.frame = NSRect(x: w - 12 - mw, y: 1 + 8, width: mw, height: 16)
            install.frame = NSRect(x: manage.frame.minX - 12 - iw, y: 1 + 8, width: iw, height: 16)
            footerText.frame = NSRect(x: 12, y: 1 + 8, width: max(0, install.frame.minX - 12 - 12), height: 16)
            y += Self.footerHeight
        }
        if !alert.isHidden {
            let h = alertHeight(w)
            alert.frame = NSRect(x: 1, y: y, width: w, height: h)
            alertText.frame = NSRect(x: 12, y: 1 + 8, width: w - 24, height: h - 17)
        }
    }
}

/// A band under the card's header: `border-t border-border bg-muted/40`, or the alert's `border-destructive/20
/// bg-destructive/5`. Its children are laid out by the card, in the band's coordinates.
final class SignInPanelView: DSView {
    var content: [NSView] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; content.forEach(addSubview) } }
    var isAlert = false { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        (isAlert ? Themed.color(\.destructive, 0.05) : Themed.color(\.muted, 0.4)).setFill()
        bounds.fill()
        (isAlert ? Themed.color(\.destructive, 0.2) : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

/// `AppMark`: the app's 40pt tile, and a `size-4 bg-success` check at `-right-1 -bottom-1` once signed in.
// ponytail: GitHub's mark stands in for the app's own icon, which T3 draws from its logo
final class SourceControlAppMarkView: DSView {
    var signedIn = false { didSet { if signedIn != oldValue { needsDisplay = true; check.isHidden = !signedIn } } }
    private let glyph = IconView(definition: IconName.brandGitHub.definition, size: 24, color: Themed.color(\.foreground))
    private let check = IconView(name: .check, size: 10, strokeColor: .white)
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(glyph)
        addSubview(check)
        check.isHidden = true
        layer?.masksToBounds = false
    }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        Themed.color(\.muted).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        guard signedIn else { return }
        let dot = NSRect(x: bounds.width + 4 - 16, y: bounds.height + 4 - 16, width: 16, height: 16)
        Themed.color(\.card).setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -2, dy: -2)).fill()
        Themed.color(\.success).setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: 8, y: 8, width: 24, height: 24)
        check.frame = NSRect(x: bounds.width + 4 - 13, y: bounds.height + 4 - 13, width: 10, height: 10)
    }
}

/// `DeviceCode`: one `h-10 w-8 rounded-md border bg-background shadow-xs` cell per character in `font-mono text-lg
/// font-medium`, and a muted en dash for each hyphen.
final class DeviceCodeView: DSView {
    var code = "" { didSet { if code != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private static let font = DSFont.mono(18, weight: .medium)
    private static let dashWidth: CGFloat = 4 + ceil(("–" as NSString).size(withAttributes: [.font: font]).width)
    override var intrinsicContentSize: NSSize {
        let chars = Array(code)
        let width = chars.reduce(CGFloat(0)) { $0 + ($1 == "-" ? Self.dashWidth : 32) } + CGFloat(max(0, chars.count - 1)) * 4
        return NSSize(width: width, height: 40)
    }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for char in code {
            let isDash = char == "-"
            let cell = NSRect(x: x, y: 0, width: isDash ? Self.dashWidth : 32, height: 40)
            if !isDash {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.shadowBlurRadius = 1
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.05)
                shadow.set()
                Themed.color(\.background).setFill()
                NSBezierPath(roundedRect: cell, xRadius: 6, yRadius: 6).fill()
                NSGraphicsContext.restoreGraphicsState()
                Themed.color(\.border).setStroke()
                NSBezierPath(roundedRect: cell.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5).stroke()
            }
            let text = NSAttributedString(string: isDash ? "–" : String(char), attributes: [
                .font: Self.font, .foregroundColor: isDash ? Themed.color(\.mutedForeground) : Themed.color(\.foreground),
            ])
            let size = text.size()
            text.draw(at: NSPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2))
            x = cell.maxX + 4
        }
    }
}

/// "Waiting for approval · code expires at …": a `size-1.5 bg-warning` dot `gap-1.5` before the text-xs line.
final class SignInWaitingLineView: DSView {
    private let label = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    var text: String { get { label.text } set { label.text = newValue; invalidateIntrinsicContentSize(); needsLayout = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = 16
        addSubview(label)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: 6 + 6 + ceil(label.textWidth), height: 16) }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        Themed.color(\.warning).setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 5, width: 6, height: 6)).fill()
    }
    override func layout() { super.layout(); label.frame = NSRect(x: 12, y: 0, width: bounds.width - 12, height: 16) }
}
