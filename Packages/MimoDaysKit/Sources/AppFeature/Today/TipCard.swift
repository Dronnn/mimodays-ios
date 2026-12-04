import Foundation

/// N16 TT01: when Today shows "Made by one person" at its end. Once after 30 days and 15 moments; after that only
/// when a year movie is made or the first moment's anniversary comes, and at most twice a year. Never after a tip
/// (a tip unlocks nothing, 3.1.1), and never in the visit that asked for a rating.
struct TipCard {
    struct Facts: Equatable {
        /// When the first moment was taken.
        var firstMoment: Date?
        var moments = 0
        /// When the newest year movie was made.
        var yearMovie: Date?
    }

    static let shownKey = "tipCardShown"
    static let tippedKey = "tipCardTipped"
    static let firstWait: TimeInterval = 30 * 86_400
    static let firstMoments = 15
    static let year: TimeInterval = 365 * 86_400

    var defaults: UserDefaults = .standard

    func isDue(_ facts: @autoclosure () -> Facts, now: Date, calendar: Calendar) -> Bool {
        guard !defaults.bool(forKey: Self.tippedKey) else { return false }
        let facts = facts()
        guard let first = facts.firstMoment else { return false }
        let shown = defaults.array(forKey: Self.shownKey) as? [Date] ?? []
        guard let last = shown.max() else {
            return now.timeIntervalSince(first) >= Self.firstWait && facts.moments >= Self.firstMoments
        }
        guard shown.count(where: { now.timeIntervalSince($0) < Self.year }) < 2 else { return false }
        if let movie = facts.yearMovie, movie > last { return true }
        return Self.anniversary(of: first, before: now, calendar: calendar).map { $0 > last } ?? false
    }

    /// Leave a tip or Not now: put away until the next occasion.
    func putAway(now: Date) {
        let shown = defaults.array(forKey: Self.shownKey) as? [Date] ?? []
        defaults.set(shown + [now], forKey: Self.shownKey)
    }

    /// A tip went through: the card is done for good.
    static func tipped(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: tippedKey)
    }

    /// The newest anniversary of `first` up to `now`; nil within the first year.
    static func anniversary(of first: Date, before now: Date, calendar: Calendar) -> Date? {
        let years = calendar.dateComponents([.year], from: first, to: now).year ?? 0
        guard years >= 1 else { return nil }
        return calendar.date(byAdding: .year, value: years, to: first)
    }
}
