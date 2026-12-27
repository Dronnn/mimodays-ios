@testable import AppFeature
import Foundation
import Testing

/// §V17 LL03 / R03: What's new shows once after an update (now 1.0.10).
@MainActor
struct WhatsNewTests {
    @Test func isDueUntilSeenAndStaysSeen() throws {
        let suite = "WhatsNew-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = WhatsNewPreferences.whatsNew(defaults, seen: false)
        #expect(first.value.isDue)
        first.markSeen()
        #expect(!WhatsNewPreferences.whatsNew(defaults, seen: false).value.isDue)
    }

    @Test func anEarlierReleaseSeenIsStillDue() {
        #expect(WhatsNewSettings(seenRelease: "1.0.6").isDue)
        #expect(WhatsNewSettings(seenRelease: "1.0.9").isDue, "1.0.9's was seen: 1.0.10's still shows")
        #expect(WhatsNewSettings.release == "1.0.10")
        #expect(!WhatsNewSettings(seenRelease: WhatsNewSettings.release).isDue)
    }

    @Test func aSkippedReleaseShowsTogetherWithTheNewest() {
        let releases = WhatsNewItem.releases
        #expect(WhatsNewItem.unseen(since: "1.0.9") == [.cameraUpright])
        #expect(WhatsNewItem.unseen(since: "1.0.8") == releases[0].items + releases[1].items)
        #expect(WhatsNewItem.unseen(since: nil) == releases[0].items + releases[1].items)
    }

    @Test func uiTestsStartSeenUnlessAsked() {
        #expect(!WhatsNewPreferences.whatsNew(nil, seen: true).value.isDue)
        #expect(WhatsNewPreferences.whatsNew(nil, seen: false).value.isDue)
    }
}
