@testable import AppFeature
import Foundation
import Testing

/// N16 TT01: the tip card once after 30 days and 15 moments; again after a year movie or on the first moment's
/// anniversary, at most twice a year; never after a tip.
struct TipCardTests {
    private let defaults = UserDefaults(suiteName: "TipCardTests-\(UUID().uuidString)")!
    private let first = Date(timeIntervalSince1970: 1_800_000_000)
    private let calendar = Calendar(identifier: .gregorian)
    private var card: TipCard { TipCard(defaults: defaults) }

    private func days(_ count: Double) -> Date { first.addingTimeInterval(count * 86_400) }

    @Test func firstAfterAMonthAndFifteenMoments() {
        #expect(!card.isDue(.init(firstMoment: nil, moments: 0), now: days(40), calendar: calendar))
        #expect(!card.isDue(.init(firstMoment: first, moments: 30), now: days(29), calendar: calendar))
        #expect(!card.isDue(.init(firstMoment: first, moments: 14), now: days(40), calendar: calendar))
        #expect(card.isDue(.init(firstMoment: first, moments: 15), now: days(30), calendar: calendar))
    }

    @Test func putAwayUntilAYearMovieOrTheAnniversary() {
        let facts = TipCard.Facts(firstMoment: first, moments: 50)
        card.putAway(now: days(31))
        #expect(!card.isDue(facts, now: days(200), calendar: calendar))
        var withMovie = facts
        withMovie.yearMovie = days(20)
        #expect(!card.isDue(withMovie, now: days(200), calendar: calendar), "a year movie from before it was put away")
        withMovie.yearMovie = days(150)
        #expect(card.isDue(withMovie, now: days(200), calendar: calendar))
        let anniversary = calendar.date(byAdding: .year, value: 1, to: first)!
        #expect(!card.isDue(facts, now: anniversary.addingTimeInterval(-60), calendar: calendar))
        #expect(card.isDue(facts, now: anniversary, calendar: calendar))
    }

    @Test func atMostTwiceAYear() {
        let facts = TipCard.Facts(firstMoment: first, moments: 50, yearMovie: days(300))
        card.putAway(now: days(31))
        card.putAway(now: days(200))
        #expect(!card.isDue(facts, now: days(310), calendar: calendar), "two in the last year")
        #expect(card.isDue(facts, now: days(31 + 366), calendar: calendar), "the first one is a year old")
    }

    @Test func neverAfterATip() {
        TipCard.tipped(in: defaults)
        #expect(!card.isDue(.init(firstMoment: first, moments: 50), now: days(40), calendar: calendar))
    }
}
