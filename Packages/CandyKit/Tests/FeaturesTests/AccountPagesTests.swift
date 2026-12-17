import AppKit
import DesignSystem
@testable import Features
import Testing

/// 6360 MobileClientsUserProfilePage.logic.ts and T3ChatUserProfilePage.tsx.
@MainActor
struct AccountPagesTests {
    @Test func platformLabels() {
        let cases: [(String, Double?, String?, String)] = [
            ("ios", 19, "0.1.17", "iOS 19 · T3 Code 0.1.17"),
            ("ios", nil, nil, "iOS"),
            ("android", nil, "1.2", "Android · T3 Code 1.2"),
            ("ios", .infinity, nil, "iOS"),
            ("ios", 1e300, "", "iOS"),
        ]
        for (platform, ios, app, expected) in cases {
            #expect(MobileClientsAccountModel.platformLabel(platform: platform, iosMajorVersion: ios, appVersion: app) == expected)
        }
    }

    @Test func notificationDetails() {
        #expect(MobileClientsAccountModel.notificationDetail(enabled: false, approval: true, input: true, completion: true, failure: true)
                == "Push notifications are disabled on this device.")
        #expect(MobileClientsAccountModel.notificationDetail(enabled: true, approval: false, input: false, completion: false, failure: false)
                == "Push notifications are enabled, but no alert types are selected.")
        #expect(MobileClientsAccountModel.notificationDetail(enabled: true, approval: true, input: false, completion: true, failure: true)
                == "Alerts enabled for approvals, completions, failures.")
    }

    /// e4bd3fdeb9: the time follows the Time format setting.
    @Test func updateTimeFollowsTheTimeFormat() {
        #expect(MobileClientsAccountModel.updatedLabel("not a date", format: "locale") == "Update time unavailable")
        let h24 = MobileClientsAccountModel.updatedLabel("2026-12-16T18:05:00.000Z", format: "24-hour")
        let h12 = MobileClientsAccountModel.updatedLabel("2026-12-16T18:05:00Z", format: "12-hour")
        #expect(h24.hasPrefix("Updated ") && !h24.contains("AM") && !h24.contains("PM"))
        #expect(h12.contains("AM") || h12.contains("PM"))
    }

    @Test func planLabels() {
        #expect(T3ChatAccountModel.planLabel("premier") == "Premier · up to 100 tunnels")
        #expect(T3ChatAccountModel.planLabel("pro") == "Pro · up to 10 tunnels. Upgrade on T3 Chat to Premier for 100.")
        #expect(T3ChatAccountModel.planLabel("free") == "Upgrade on T3 Chat for more tunnels")
    }

    @Test func tabsSwitchThePageAndKeepOneShown() {
        let pages = AccountPagesDialog(page: .t3Connect)
        var shown: [AccountPage] = []
        pages.onPage = { shown.append($0) }
        pages.show(.mobileClients)
        #expect(pages.dialog.title == "Mobile clients")
        #expect(pages.dialog.message == "Mobile devices that get notifications from your environments.")
        #expect(pages.dialog.panelContent.last === pages.mobileClients)
        pages.show(.t3Chat)
        #expect(pages.dialog.panelContent.last === pages.t3Chat)
        #expect(shown == [.mobileClients, .t3Chat])
    }

    @Test func refreshShrinksBackAfterLoading() {
        let pages = AccountPagesDialog(page: .t3Connect)
        pages.dialog.frame = NSRect(x: 0, y: 0, width: 560, height: 500)
        pages.dialog.layoutSubtreeIfNeeded()
        let resting = pages.refresh.frame.width
        pages.setRefreshing(true)
        pages.dialog.layoutSubtreeIfNeeded()
        #expect(pages.refresh.frame.width > resting)
        pages.setRefreshing(false)
        pages.dialog.layoutSubtreeIfNeeded()
        #expect(pages.refresh.frame.width == resting)
    }

    @Test func mobileClientsPageHeights() {
        let view = MobileClientsAccountView(frame: NSRect(x: 0, y: 0, width: 480, height: 10))
        let loading = view.intrinsicContentSize.height
        #expect(loading > 100)
        view.set(.init(devices: []))
        #expect(view.intrinsicContentSize.height > 100)
        view.set(.init(devices: [.init(id: "a", label: "Phone", platform: "iOS 19", updated: "Updated", notifications: true,
                                       liveActivities: false, detail: "Alerts enabled for approvals.")]))
        let one = view.intrinsicContentSize.height
        view.set(.init(devices: view.model.devices, error: "Relay timed out."))
        #expect(view.intrinsicContentSize.height > one)
        // A failed first load shows only the error.
        view.set(.init(devices: nil, error: "Relay timed out."))
        #expect(view.intrinsicContentSize.height < one)
    }
}
