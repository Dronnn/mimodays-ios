import Foundation
import Persistence
import SwiftData
import SwiftUI

/// N17 CC05: a milestone, celebrated once over the screen it happened on: Today after saving, Export ready.
/// Only what was done, never what was missed.
enum Celebration: String, CaseIterable, Sendable {
    case firstMoment, firstSurprise, moments10, moments50, moments100, moments365, firstYear
    case firstMovie, firstYearMovie

    enum Kind { case confetti, fireworks }

    var kind: Kind {
        switch self {
        case .moments365, .firstYear, .firstYearMovie: .fireworks
        default: .confetti
        }
    }

    /// Today's, by which wins when several come at once; the rest are Export ready's, the year movie first.
    static let today: [Celebration] = [.firstYear, .moments365, .moments100, .moments50, .moments10, .firstMoment, .firstSurprise]
    static let movies: [Celebration] = [.firstYearMovie, .firstMovie]

    struct Counts: Equatable, Sendable {
        var moments = 0
        var surprises = 0
        var movies = 0
        /// Year movies made (One second per day over a whole year).
        var yearMovies = 0
        var firstMoment: Date?
    }

    func isReached(_ counts: Counts, now: Date, calendar: Calendar) -> Bool {
        switch self {
        case .firstMoment: counts.moments >= 1
        case .firstSurprise: counts.surprises >= 1
        case .moments10: counts.moments >= 10
        case .moments50: counts.moments >= 50
        case .moments100: counts.moments >= 100
        case .moments365: counts.moments >= 365
        case .firstYear: counts.firstMoment.map { TipCard.anniversary(of: $0, before: now, calendar: calendar) != nil } ?? false
        case .firstMovie: counts.movies >= 1
        case .firstYearMovie: counts.yearMovies >= 1
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .firstMoment, .firstMovie: Self.words("Hooray!", comment: "N17 celebration title")
        case .firstSurprise: Self.words("Caught it!", comment: "N17 celebration title: the first surprise answered")
        case .moments10: Self.words("10 moments!", comment: "N17 celebration title")
        case .moments50: Self.words("50 moments!", comment: "N17 celebration title")
        case .moments100: Self.words("100 moments!", comment: "N17 celebration title")
        case .moments365: Self.words("365 moments!", comment: "N17 celebration title")
        case .firstYear: Self.words("One year together!", comment: "N17 celebration title: a year since the first moment")
        case .firstYearMovie: Self.words("Your year, in one movie!", comment: "N17 celebration title: the first year movie is ready")
        }
    }

    var line: LocalizedStringResource {
        switch self {
        case .firstMoment: Self.words("Your first moment is here.", comment: "N17 celebration line")
        case .firstSurprise: Self.words("Your first surprise is saved.", comment: "N17 celebration line")
        case .moments10: Self.words("Your story is taking shape.", comment: "N17 celebration line, 10 moments")
        case .moments50: Self.words("Look how much you've kept.", comment: "N17 celebration line, 50 moments")
        case .moments100: Self.words("A hundred little pieces of your life.", comment: "N17 celebration line, 100 moments")
        case .moments365: Self.words("A whole year of little pieces.", comment: "N17 celebration line, 365 moments")
        case .firstYear: Self.words("A year since your first moment.", comment: "N17 celebration line")
        case .firstMovie: Self.words("Your first movie is ready.", comment: "N17 celebration line")
        case .firstYearMovie: Self.words("Every day you kept, together.", comment: "N17 celebration line, the first year movie")
        }
    }
}

extension Celebration {
    fileprivate static func words(_ key: String.LocalizationValue, comment: StaticString) -> LocalizedStringResource {
        LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL), comment: comment)
    }

    /// For VoiceOver: "Hooray! Your first moment is here."
    var announcement: String { "\(String(appLocalized: title)) \(String(appLocalized: line))" }
}

/// Which celebrations were had. The first look marks everything already reached as had, so an update doesn't
/// celebrate someone's first moment a year late.
struct CelebrationLog {
    static let doneKey = "celebrationsDone"
    static let startedKey = "celebrationsStarted"

    var defaults: UserDefaults = .standard

    /// The one to have now from `among`, if any; the first look only starts the log.
    func due(among: [Celebration], _ counts: Celebration.Counts, now: Date, calendar: Calendar) -> Celebration? {
        guard defaults.bool(forKey: Self.startedKey) else {
            mark(Celebration.allCases.filter { $0.isReached(counts, now: now, calendar: calendar) })
            defaults.set(true, forKey: Self.startedKey)
            return nil
        }
        let done = Set(defaults.stringArray(forKey: Self.doneKey) ?? [])
        return among.first { !done.contains($0.rawValue) && $0.isReached(counts, now: now, calendar: calendar) }
    }

    /// Had: it, and everything else from `among` reached by now, so one save never celebrates twice. False when it
    /// was had already (another iPad window got there first). Main actor only.
    @MainActor
    func claim(_ celebration: Celebration, among: [Celebration], _ counts: Celebration.Counts, now: Date, calendar: Calendar) -> Bool {
        guard !(defaults.stringArray(forKey: Self.doneKey) ?? []).contains(celebration.rawValue) else { return false }
        mark([celebration] + among.filter { $0.isReached(counts, now: now, calendar: calendar) })
        return true
    }

    /// Had elsewhere (O10's first moment): never celebrated on its own.
    func had(_ celebration: Celebration) {
        mark([celebration])
    }

    private func mark(_ celebrations: [Celebration]) {
        let done = defaults.stringArray(forKey: Self.doneKey) ?? []
        defaults.set(Array(Set(done + celebrations.map(\.rawValue))).sorted(), forKey: Self.doneKey)
    }
}

extension EnvironmentValues {
    /// N17: nil celebrates nothing (UI tests, snapshots).
    @Entry var celebrations: CelebrationLog?
}

extension MovieProject {
    /// A year movie: One second per day over a whole year.
    var isYearMovie: Bool {
        guard sourceRule.kind == .oneSecondPerDay, let start = sourceRule.start, let end = sourceRule.end else { return false }
        return end.timeIntervalSince(start) > 300 * 86_400
    }
}

extension Celebration.Counts {
    /// The movie side of the counts, read from the archive; there are few projects.
    init(movies context: ModelContext) {
        let made = ((try? context.fetch(FetchDescriptor<MovieProject>())) ?? []).filter { $0.render != nil }
        self.init(movies: made.count, yearMovies: made.count(where: \.isYearMovie))
    }
}
