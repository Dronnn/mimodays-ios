@testable import AppFeature
import Foundation
import Testing

/// N15: the system's rating prompt at a milestone, once each, not in the first two days, once per version.
@MainActor
struct ReviewAskTests {
    private let defaults = UserDefaults(suiteName: "ReviewAskTests-\(UUID().uuidString)")!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func ask(_ version: String = "1.0.8") -> ReviewAsk { ReviewAsk(defaults: defaults, version: version) }

    @Test func notInTheFirstTwoDays() {
        let counts = ReviewAsk.Counts(surprises: 5, movies: 1, moments: 20)
        #expect(ask().due(counts, now: start) == nil, "the first look starts the two days")
        #expect(ask().due(counts, now: start.addingTimeInterval(ReviewAsk.wait - 60)) == nil)
        #expect(ask().due(counts, now: start.addingTimeInterval(ReviewAsk.wait)) == .fifthSurprise)
    }

    @Test func eachMilestoneOnceAndOnePerVersion() {
        let later = start.addingTimeInterval(ReviewAsk.wait)
        _ = ask().due(.init(), now: start)
        #expect(ask().due(.init(surprises: 4, movies: 0, moments: 19), now: later) == nil)
        #expect(ask().due(.init(surprises: 4, movies: 1, moments: 19), now: later) == .firstMovie)
        #expect(ask().claim(.firstMovie))
        #expect(ask().due(.init(surprises: 5, movies: 1, moments: 20), now: later) == nil, "this version asked already")
        #expect(ask("1.0.9").due(.init(surprises: 5, movies: 1, moments: 20), now: later) == .fifthSurprise)
        #expect(ask("1.0.9").claim(.fifthSurprise))
        #expect(ask("1.0.10").due(.init(surprises: 5, movies: 1, moments: 20), now: later) == .twentiethMoment)
        #expect(ask("1.0.10").claim(.twentiethMoment))
        #expect(ask("1.0.11").due(.init(surprises: 50, movies: 9, moments: 200), now: later) == nil, "all asked")
    }

    /// Codex review: two iPad windows due at once; the second finds it claimed and doesn't ask.
    @Test func onlyOneWindowClaimsIt() {
        _ = ask().due(.init(), now: start)
        let counts = ReviewAsk.Counts(surprises: 5, movies: 0, moments: 0)
        let later = start.addingTimeInterval(ReviewAsk.wait)
        #expect(ask().due(counts, now: later) == .fifthSurprise && ask().due(counts, now: later) == .fifthSurprise)
        #expect(ask().claim(.fifthSurprise))
        #expect(!ask().claim(.fifthSurprise))
        #expect(!ask().claim(.firstMovie), "this version asked already")
    }
}
