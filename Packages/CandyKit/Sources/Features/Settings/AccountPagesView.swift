import AppKit
import DesignSystem
import Foundation
import T3Protocol

/// The account dialog's pages (6360 T3ConnectAccountPages.tsx): Mobile clients, T3 Connect and T3 Chat,
/// which T3 mounts as custom pages of Clerk's account modal.
// ponytail: a tab strip above the page stands in for Clerk's side navigation; copy Clerk's nav if the dialog grows its Account and Security pages
public enum AccountPage: Int, CaseIterable, Sendable {
    case mobileClients, t3Connect, t3Chat

    public var label: String {
        switch self {
        case .mobileClients: "Mobile clients"
        case .t3Connect: "T3 Connect"
        case .t3Chat: "T3 Chat"
        }
    }

    var icon: IconName {
        switch self {
        case .mobileClients: .smartphone
        case .t3Connect: .server
        case .t3Chat: .messageSquare
        }
    }

    /// `ClerkUserProfilePage` descriptions.
    public var description: String {
        switch self {
        case .mobileClients: "Mobile devices that get notifications from your environments."
        case .t3Connect: "Environments registered to your account. Connections on this device are managed in Settings."
        case .t3Chat: "Link a paid T3 Chat account for more T3 Connect tunnels: up to \(T3ChatAccountModel.proTunnels) with Pro, \(T3ChatAccountModel.premierTunnels) with Premier."
        }
    }
}

/// The dialog around the pages: the tabs, the signed-in identity, the page and its Refresh button.
@MainActor
public final class AccountPagesDialog {
    public let dialog: DialogView
    public let identity = AccountIdentityView()
    public let mobileClients = MobileClientsAccountView()
    public let t3Connect = T3ConnectAccountView()
    public let t3Chat = T3ChatAccountView()
    public let refresh = ButtonView("Refresh", icon: .refreshCw, variant: .outline, size: .sm)
    private let tabs = ToggleGroupView(variant: .segmented, items: AccountPage.allCases.map { ($0.label, $0.icon) })
    public private(set) var page: AccountPage = .t3Connect
    /// The shown page changed, for its first load.
    public var onPage: ((AccountPage) -> Void)?
    public var onRefresh: ((AccountPage) -> Void)?

    public init(page: AccountPage = .t3Connect) {
        dialog = DialogView(title: page.label, message: page.description)
        dialog.maxWidth = 560
        dialog.headerAccessory = tabs
        dialog.footerButtons = [refresh]
        dialog.footerLeadingCount = 1
        tabs.onChange = { [weak self] index in
            guard let self else { return }
            // A segmented tab strip always has one page shown: pressing the current tab keeps it.
            guard let index, let next = AccountPage(rawValue: index) else { self.tabs.selectedIndex = self.page.rawValue; return }
            self.show(next)
        }
        refresh.action = { [weak self] in guard let self else { return }; self.onRefresh?(self.page) }
        let relayout: () -> Void = { [weak self] in self?.dialog.superview?.needsLayout = true }
        mobileClients.onHeightChange = relayout
        t3Connect.onHeightChange = relayout
        t3Chat.onHeightChange = relayout
        show(page)
    }

    public func show(_ next: AccountPage) {
        page = next
        tabs.selectedIndex = next.rawValue
        dialog.title = next.label
        dialog.message = next.description
        let content: NSView = switch next {
        case .mobileClients: mobileClients
        case .t3Connect: t3Connect
        case .t3Chat: t3Chat
        }
        dialog.panelContent = [identity, content]
        dialog.superview?.needsLayout = true
        onPage?(next)
    }

    /// The Refresh button spins and waits while its page loads.
    public func setRefreshing(_ busy: Bool) {
        refresh.isEnabled = !busy
        refresh.title = busy ? "Refreshing…" : "Refresh"
        // The dialog sizes its buttons in its own layout, so the button would keep the longer title's width.
        dialog.needsLayout = true
    }
}

// MARK: Mobile clients

/// `MobileClientsUserProfilePage` (6360 MobileClientsUserProfilePage.tsx) and its logic file.
public struct MobileClientsAccountModel: Equatable {
    public struct Device: Equatable {
        public var id: String
        public var label: String
        /// `iOS 19 · T3 Code 0.1.17`.
        public var platform: String
        /// `Updated Dec 16, 2026 at 6:05 PM`.
        public var updated: String
        public var notifications: Bool
        public var liveActivities: Bool
        public var detail: String
        public init(id: String, label: String, platform: String, updated: String, notifications: Bool,
                    liveActivities: Bool, detail: String) {
            self.id = id; self.label = label; self.platform = platform; self.updated = updated
            self.notifications = notifications; self.liveActivities = liveActivities; self.detail = detail
        }
    }

    /// Nil until the first listing lands.
    public var devices: [Device]?
    public var error: String?

    public init(devices: [Device]? = nil, error: String? = nil) { self.devices = devices; self.error = error }

    /// `mobileClientPlatformLabel`.
    public static func platformLabel(platform: String, iosMajorVersion: Double?, appVersion: String?) -> String {
        let name: String
        if platform == "android" {
            name = "Android"
        } else if let v = iosMajorVersion, v.isFinite, v >= 0, v < 1000 {
            name = "iOS \(Int(v))"
        } else {
            name = "iOS"
        }
        guard let appVersion, !appVersion.isEmpty else { return name }
        return "\(name) · T3 Code \(appVersion)"
    }

    /// `mobileClientNotificationDetail`.
    public static func notificationDetail(enabled: Bool, approval: Bool, input: Bool, completion: Bool, failure: Bool) -> String {
        guard enabled else { return "Push notifications are disabled on this device." }
        let on = [(approval, "approvals"), (input, "input requests"), (completion, "completions"), (failure, "failures")]
            .filter(\.0).map(\.1)
        return on.isEmpty ? "Push notifications are enabled, but no alert types are selected."
            : "Alerts enabled for \(on.joined(separator: ", "))."
    }

    /// `mobileClientUpdatedAtLabel` (e4bd3fdeb9): medium date, short time, in the Time format setting's hour cycle.
    public static func updatedLabel(_ updatedAt: String, format: String) -> String {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = fractional.date(from: updatedAt) ?? ISO8601DateFormatter().date(from: updatedAt) else {
            return "Update time unavailable"
        }
        return "Updated \(AccessTime.absolute(date, format: format))"
    }
}

public final class MobileClientsAccountView: DSView {
    public private(set) var model = MobileClientsAccountModel()
    public var onRetry: (() -> Void)?
    public var onHeightChange: (() -> Void)?
    private var rows: [Row] = []
    private var skeletons: [SkeletonRow] = []
    private var empty: EmptyView?
    private let errorRule = CALayer()
    private let topRule = CALayer()
    private let errorTitle = LabelView("Could not load mobile clients", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.destructiveForeground))
    private let errorText = TextBlockView()
    private let retry = ButtonView("Try again", variant: .outline, size: .xs)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [errorRule, topRule] { l.actions = ["position": NSNull(), "bounds": NSNull()]; layer?.addSublayer(l) }
        errorTitle.lineHeight = 16
        errorText.font = DSFont.ui(12)
        errorText.lineHeight = 16
        errorText.color = Themed.color(\.mutedForeground)
        retry.action = { [weak self] in self?.onRetry?() }
        for v in [errorTitle, errorText, retry] as [NSView] { addSubview(v) }
        set(model)
    }

    private var loading: Bool { model.devices == nil && model.error == nil }

    public func set(_ next: MobileClientsAccountModel) {
        model = next
        rows.forEach { $0.removeFromSuperview() }
        skeletons.forEach { $0.removeFromSuperview() }
        empty?.removeFromSuperview()
        rows = []; skeletons = []; empty = nil
        let failed = next.error != nil
        for v in [errorTitle, errorText, retry] as [NSView] { v.isHidden = !failed }
        errorRule.isHidden = !failed
        errorText.text = next.error ?? ""
        if loading {
            skeletons = [SkeletonRow(), SkeletonRow()]
            skeletons.forEach(addSubview)
            setAccessibilityLabel("Loading mobile clients")
        } else if let devices = next.devices, devices.isEmpty {
            let view = EmptyView(title: "No mobile clients",
                                 message: "Install T3 Code on your phone and sign in to T3 Connect to get push notifications and Live Activities.",
                                 icon: .smartphone, size: .compact)
            addSubview(view)
            empty = view
        } else if let devices = next.devices {
            rows = devices.map(Row.init)
            rows.forEach(addSubview)
        }
        topRule.isHidden = next.devices == nil && failed
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    private func errorHeight(_ w: CGFloat) -> CGFloat {
        guard model.error != nil else { return 0 }
        // `mb-4 border-t py-3`, the text column beside the button.
        return 1 + 12 + 16 + 2 + errorText.height(forWidth: max(0, w - retry.intrinsicContentSize.width - 12)) + 12 + 16
    }

    private func listHeight(_ w: CGFloat) -> CGFloat {
        if loading { return 1 + CGFloat(skeletons.count) * SkeletonRow.height }
        guard let devices = model.devices else { return 0 }
        if devices.isEmpty { return 1 + (empty?.intrinsicContentSize.height ?? 160) }
        return 1 + rows.reduce(0) { $0 + $1.height(forWidth: w) }
    }

    public override var intrinsicContentSize: NSSize {
        let w = bounds.width > 0 ? bounds.width : 480
        return NSSize(width: NSView.noIntrinsicMetric, height: errorHeight(w) + listHeight(w))
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        var y: CGFloat = 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if model.error != nil {
            errorRule.frame = CGRect(x: 0, y: 0, width: w, height: 1)
            let rs = retry.intrinsicContentSize
            let tw = max(0, w - rs.width - 12)
            errorTitle.frame = NSRect(x: 0, y: 13, width: tw, height: 16)
            let th = errorText.height(forWidth: tw)
            errorText.frame = NSRect(x: 0, y: 31, width: tw, height: th)
            retry.frame = NSRect(x: w - rs.width, y: 1 + (12 + 16 + 2 + th + 12 - rs.height) / 2, width: rs.width, height: rs.height)
            y = errorHeight(w)
        }
        topRule.frame = CGRect(x: 0, y: y, width: w, height: 1)
        CATransaction.commit()
        y += 1
        if let empty { empty.frame = NSRect(x: 0, y: y, width: w, height: empty.intrinsicContentSize.height) }
        for s in skeletons { s.frame = NSRect(x: 0, y: y, width: w, height: SkeletonRow.height); y += SkeletonRow.height }
        for row in rows {
            let h = row.height(forWidth: w)
            row.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
    }

    public override func updateLayer() {
        errorRule.backgroundColor = Themed.color(\.destructive, 0.35).cgColor(in: self)
        topRule.backgroundColor = Themed.color(\.border).cgColor(in: self)
    }

    /// `MobileClientsSkeleton`: a card and three bars per row, `py-4`.
    final class SkeletonRow: DSView {
        static let height: CGFloat = 16 + 50 + 16 + 1
        private let card = SkeletonView(shape: .card)
        private let bars = [SkeletonView(), SkeletonView(), SkeletonView(), SkeletonView()]
        private let rule = CALayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            rule.actions = ["position": NSNull(), "bounds": NSNull()]
            layer?.addSublayer(rule)
            addSubview(card)
            bars.forEach(addSubview)
        }
        override func layout() {
            super.layout()
            card.frame = NSRect(x: 0, y: 16, width: 32, height: 32)
            // `space-y-2`: h-3.5 w-36, h-3 w-28, then two h-4.5 badges 8 apart.
            bars[0].frame = NSRect(x: 44, y: 16, width: 144, height: 14)
            bars[1].frame = NSRect(x: 44, y: 38, width: 112, height: 12)
            bars[2].frame = NSRect(x: 44, y: 58, width: 112, height: 18)
            bars[3].frame = NSRect(x: 164, y: 58, width: 96, height: 18)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
            CATransaction.commit()
        }
        override func updateLayer() { rule.backgroundColor = Themed.color(\.border).cgColor(in: self) }
    }

    /// `MobileClientRow` in a `ClerkUserProfileRow`.
    final class Row: DSView {
        private let iconBox = BoxDecorationLayer()
        private let icon = IconView(name: .smartphone, size: 16)
        private let title = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
        private let platform = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        private let updated = LabelView("", font: DSFont.ui(10), color: Themed.color(\.mutedForeground, 0.75))
        private let push: BadgeView
        private let live: BadgeView
        private let detail = TextBlockView()
        private let rule = CALayer()

        init(_ device: MobileClientsAccountModel.Device) {
            push = BadgeView(device.notifications ? "Push notifications: On" : "Push notifications: Off",
                             variant: device.notifications ? .success : .outline)
            live = BadgeView(device.liveActivities ? "Live Activities: On" : "Live Activities: Off",
                             variant: device.liveActivities ? .success : .outline)
            super.init(frame: .zero)
            var style = BoxStyle()
            style.radius = 8
            style.border = Themed.color(\.border)
            style.fill = Themed.color(\.muted, 0.32)
            iconBox.boxStyle = style
            iconBox.host = self
            layer?.addSublayer(iconBox)
            icon.strokeColor = Themed.color(\.mutedForeground)
            title.text = device.label
            title.lineHeight = 18
            title.truncates = true
            platform.text = device.platform
            platform.lineHeight = 18
            platform.truncates = true
            updated.text = device.updated
            updated.lineHeight = 16
            detail.font = DSFont.ui(12)
            detail.lineHeight = 18
            detail.color = Themed.color(\.mutedForeground, 0.8)
            detail.text = device.detail
            rule.actions = ["position": NSNull(), "bounds": NSNull()]
            layer?.addSublayer(rule)
            for v in [icon, title, platform, updated, push, live, detail] as [NSView] { addSubview(v) }
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel("\(device.label), \(device.platform)")
        }

        private var textX: CGFloat { 44 }
        private var badgeHeight: CGFloat { max(push.intrinsicContentSize.height, live.intrinsicContentSize.height) }

        /// `py-4`, the name and platform, `mt-2` badges, `mt-1.5` detail, a bottom rule.
        func height(forWidth w: CGFloat) -> CGFloat {
            let tw = max(0, w - textX)
            let body = 36 + 8 + badgesHeight(tw) + 6 + detail.height(forWidth: tw)
            return 16 + max(32, body) + 16 + 1
        }

        /// `flex flex-wrap gap-1.5`.
        private func badgesHeight(_ tw: CGFloat) -> CGFloat {
            push.intrinsicContentSize.width + 6 + live.intrinsicContentSize.width <= tw ? badgeHeight : 2 * badgeHeight + 6
        }

        override func layout() {
            super.layout()
            let w = bounds.width, tw = max(0, w - textX)
            iconBox.layout(boxSize: CGSize(width: 32, height: 32))
            iconBox.frame.origin = CGPoint(x: -iconBox.outset, y: 16 - iconBox.outset)
            icon.frame = NSRect(x: 8, y: 24, width: 16, height: 16)
            let us = updated.intrinsicContentSize
            updated.frame = NSRect(x: w - us.width, y: 17, width: us.width, height: 16)
            title.frame = NSRect(x: textX, y: 16, width: max(0, tw - us.width - 12), height: 18)
            platform.frame = NSRect(x: textX, y: 34, width: max(0, tw - us.width - 12), height: 18)
            var y: CGFloat = 16 + 36 + 8
            let ps = push.intrinsicContentSize, ls = live.intrinsicContentSize
            push.frame = NSRect(x: textX, y: y, width: ps.width, height: ps.height)
            if ps.width + 6 + ls.width <= tw {
                live.frame = NSRect(x: textX + ps.width + 6, y: y, width: ls.width, height: ls.height)
            } else {
                live.frame = NSRect(x: textX, y: y + badgeHeight + 6, width: ls.width, height: ls.height)
            }
            y += badgesHeight(tw) + 6
            detail.frame = NSRect(x: textX, y: y, width: tw, height: detail.height(forWidth: tw))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            rule.frame = CGRect(x: 0, y: bounds.height - 1, width: w, height: 1)
            CATransaction.commit()
        }

        override func updateLayer() { rule.backgroundColor = Themed.color(\.border).cgColor(in: self) }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); iconBox.setNeedsDisplay() }
    }
}

// MARK: T3 Chat

/// `T3ChatUserProfilePage` (6360 T3ChatUserProfilePage.tsx).
public struct T3ChatAccountModel: Equatable {
    /// `T3CHAT_PLAN_TUNNEL_LIMITS` (relay.ts:1030).
    public static let proTunnels = 10
    public static let premierTunnels = 100

    public enum Content: Equatable {
        case loading
        case failed(String)
        /// `available: false`: this relay can't link T3 Chat.
        case unavailable
        /// The linked account, or nil when none is.
        case link(Link?)
    }
    public struct Link: Equatable {
        public var email: String
        /// `free`, `pro` or `premier`.
        public var plan: String
        public init(email: String, plan: String) { self.email = email; self.plan = plan }
    }
    public enum Pending: Equatable { case link, unlink }

    public var content: Content
    public var pending: Pending?
    /// Kept after "Link T3 Chat" so the user still has the page when the browser didn't open.
    public var linkURL: URL?

    public init(content: Content = .loading, pending: Pending? = nil, linkURL: URL? = nil) {
        self.content = content; self.pending = pending; self.linkURL = linkURL
    }

    /// `planLabel`, as plain text.
    public static func planLabel(_ plan: String) -> String {
        switch plan {
        case "premier": "Premier · up to \(premierTunnels) tunnels"
        case "pro": "Pro · up to \(proTunnels) tunnels. Upgrade on T3 Chat to Premier for \(premierTunnels)."
        default: "Upgrade on T3 Chat for more tunnels"
        }
    }

    /// The row's second line when nothing is linked.
    var unlinkedDetail: String {
        linkURL == nil ? "You confirm the link on t3.chat." : "Confirm on t3.chat, then select Refresh."
    }
}

public final class T3ChatAccountView: DSView {
    public private(set) var model = T3ChatAccountModel()
    public var onLink: (() -> Void)?
    public var onUnlink: (() -> Void)?
    /// The detail's link: the pending link page, or the T3 Chat subscription page.
    public var onOpenDetail: (() -> Void)?
    public var onHeightChange: (() -> Void)?
    private let topRule = CALayer()
    private let iconBox = BoxDecorationLayer()
    private let icon = IconView(name: .messageSquare, size: 16)
    private let title = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let detail = TextBlockView()
    private let detailLink = ButtonView("", variant: .link, size: .micro)
    private let button = ButtonView("Link T3 Chat", size: .sm)
    private let errorTitle = LabelView("Could not load T3 Chat link", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.destructiveForeground))
    private let status = TextBlockView()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        topRule.actions = ["position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(topRule)
        var style = BoxStyle()
        style.radius = 8
        style.border = Themed.color(\.border)
        style.fill = Themed.color(\.muted, 0.32)
        iconBox.boxStyle = style
        iconBox.host = self
        layer?.addSublayer(iconBox)
        icon.strokeColor = Themed.color(\.mutedForeground)
        title.lineHeight = 18
        title.truncates = true
        for t in [detail, status] {
            t.font = DSFont.ui(12)
            t.lineHeight = 18
            t.color = Themed.color(\.mutedForeground)
        }
        errorTitle.lineHeight = 16
        button.action = { [weak self] in
            guard let self else { return }
            if case .link(.some) = self.model.content { self.onUnlink?() } else { self.onLink?() }
        }
        detailLink.action = { [weak self] in self?.onOpenDetail?() }
        for v in [icon, title, detail, detailLink, button, errorTitle, status] as [NSView] { addSubview(v) }
        set(model)
    }

    public func set(_ next: T3ChatAccountModel) {
        model = next
        let rowShown: Bool
        switch next.content {
        case .link(let link):
            rowShown = true
            title.text = link?.email ?? "Not linked"
            if let link {
                detail.text = T3ChatAccountModel.planLabel(link.plan)
                detailLink.isHidden = link.plan == "premier"
                detailLink.title = "Upgrade on T3 Chat"
                button.title = next.pending == .unlink ? "Unlinking…" : "Unlink"
                button.variant = .destructiveOutline
            } else {
                detail.text = next.unlinkedDetail
                detailLink.isHidden = next.linkURL == nil
                detailLink.title = "Open t3.chat"
                button.title = next.pending == .link ? "Opening…" : "Link T3 Chat"
                button.variant = .default
            }
            button.isEnabled = next.pending == nil
        default:
            rowShown = false
        }
        for v in [icon, title, detail, button] as [NSView] { v.isHidden = !rowShown }
        if !rowShown { detailLink.isHidden = true }
        iconBox.isHidden = !rowShown
        errorTitle.isHidden = true
        status.isHidden = true
        switch next.content {
        case .failed(let message):
            errorTitle.isHidden = false
            status.isHidden = false
            status.text = message
        case .unavailable:
            status.isHidden = false
            status.text = "This T3 Connect server does not support T3 Chat linking."
        default: break
        }
        topRule.isHidden = next.content == .loading
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    private func textWidth(_ w: CGFloat) -> CGFloat { max(0, w - 44 - 16 - button.intrinsicContentSize.width) }

    private func contentHeight(_ w: CGFloat) -> CGFloat {
        switch model.content {
        case .loading: return 0
        case .failed: return 1 + 12 + 16 + 2 + status.height(forWidth: w) + 12
        case .unavailable: return 1 + 16 + status.height(forWidth: w) + 16
        case .link:
            let tw = textWidth(w)
            let body = 18 + 4 + detail.height(forWidth: tw) + (detailLink.isHidden ? 0 : 18)
            return 1 + 16 + max(32, body) + 16
        }
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contentHeight(bounds.width > 0 ? bounds.width : 480))
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        CATransaction.begin(); CATransaction.setDisableActions(true)
        topRule.frame = CGRect(x: 0, y: 0, width: w, height: 1)
        CATransaction.commit()
        switch model.content {
        case .failed:
            errorTitle.frame = NSRect(x: 0, y: 13, width: w, height: 16)
            status.frame = NSRect(x: 0, y: 31, width: w, height: status.height(forWidth: w))
        case .unavailable:
            status.frame = NSRect(x: 0, y: 17, width: w, height: status.height(forWidth: w))
        case .link:
            iconBox.layout(boxSize: CGSize(width: 32, height: 32))
            iconBox.frame.origin = CGPoint(x: -iconBox.outset, y: 17 - iconBox.outset)
            icon.frame = NSRect(x: 8, y: 25, width: 16, height: 16)
            let bs = button.intrinsicContentSize
            button.frame = NSRect(x: w - bs.width, y: 17, width: bs.width, height: bs.height)
            let tw = textWidth(w)
            title.frame = NSRect(x: 44, y: 17, width: tw, height: 18)
            let dh = detail.height(forWidth: tw)
            detail.frame = NSRect(x: 44, y: 39, width: tw, height: dh)
            let ls = detailLink.intrinsicContentSize
            // The micro button's 6pt side padding would push its text past the detail line's left edge.
            detailLink.frame = NSRect(x: 38, y: 39 + dh, width: ls.width, height: 18)
        case .loading: break
        }
    }

    public override func updateLayer() { topRule.backgroundColor = Themed.color(\.border).cgColor(in: self) }
    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); iconBox.setNeedsDisplay() }
}
