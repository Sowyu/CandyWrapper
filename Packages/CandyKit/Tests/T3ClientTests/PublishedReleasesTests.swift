import Foundation
import Testing
import T3Protocol
@testable import T3Client

@Suite struct PublishedReleasesTests {
    @Test func readsTheTwoTracksAndDropsAnythingElse() throws {
        let tags = Data(#"{"latest":"0.1.16","nightly":"0.1.17-nightly.20261217.6360","preview":"0.1.17-preview.20261217.1"}"#.utf8)
        #expect(try JSONDecoder().decode(PublishedReleases.self, from: tags)
            == PublishedReleases(latest: "0.1.16", nightly: "0.1.17-nightly.20261217.6360"))
        // These values reach a command the user copies.
        let odd = Data(#"{"latest":"0.1.16; rm -rf ~","nightly":"0.1.17"}"#.utf8)
        #expect(try JSONDecoder().decode(PublishedReleases.self, from: odd) == PublishedReleases())
    }

    @Test func asksHourlyAndSoonerAfterAFailure() {
        let launch = Date(timeIntervalSince1970: 1_000)
        var schedule = ReleaseCheckSchedule(launchedAt: launch)
        #expect(!schedule.isDue(launch.addingTimeInterval(14)) && schedule.isDue(launch.addingTimeInterval(15)))
        schedule.finished(launch, succeeded: true)
        #expect(!schedule.isDue(launch.addingTimeInterval(3599)) && schedule.isDue(launch.addingTimeInterval(3600)))
        schedule.finished(launch, succeeded: false)
        #expect(!schedule.isDue(launch.addingTimeInterval(239)) && schedule.isDue(launch.addingTimeInterval(240)))
    }
}
