import Core
import Foundation
import OSLog
import Persistence
import SwiftData

/// A project as F01 shows it: a draft card, or a rendered movie's row.
struct MovieCard: Identifiable, Equatable {
    let id: UUID
    let title: String
    /// The first moment still in it: the draft's cover, the movie's poster.
    let coverID: UUID?
    let updatedAt: Date
    let aspectRatio: MovieAspectRatio
    let render: MovieRender?
}

/// Last month, once it has enough moments and no movie yet (F01's "October is ready").
struct MovieSuggestion: Equatable {
    /// yyyymm.
    let month: Int
    let candidates: [MovieSelection.Candidate]
    let days: Int
    /// How long the Quick pick of it plays.
    let seconds: Double
}

/// N7: the year as One second per day, offered from Dec 31 (that year) through January (the year before).
struct YearSuggestion: Equatable {
    let year: Int
    let days: [OneSecondPerDay.Day]
}

/// F01: drafts, rendered movies, and last month when it's ready to be one.
@MainActor
@Observable
final class MoviesModel {
    private(set) var drafts: [MovieCard] = []
    private(set) var movies: [MovieCard] = []
    private(set) var suggestion: MovieSuggestion?
    private(set) var yearSuggestion: YearSuggestion?
    private(set) var isLoaded = false
    /// Rendered files' own shapes, by path, once read.
    private(set) var renderedShapes: [String: MovieAspectRatio] = [:]
    let tiles: MemoriesModel
    private let library: MediaLibrary
    var locks: MomentLocks { MomentLocks(context: library.context) }
    private let clock: any DateProvider
    private let calendar: () -> Calendar
    private let defaults: UserDefaults
    /// S06: what the suggested movie starts with, read when it is made (Settings can change while Movies stays open).
    private let movieDefaults: () -> MovieDefaults
    private let logger = Logger(subsystem: "MimoDays", category: "Movies")
    /// The month whose suggestion was put away with Not now.
    static let dismissedKey = "movies.dismissedSuggestion"
    /// The year whose suggestion was put away with Not now.
    static let dismissedYearKey = "movies.dismissedYear"
    /// About a minute (F01: "About 1 minute"; F04's Quick).
    static let quickSeconds = 60.0

    init(
        library: MediaLibrary, clock: any DateProvider = SystemDateProvider(), calendar: @escaping () -> Calendar = { .current },
        defaults: UserDefaults = .standard, movieDefaults: @escaping @autoclosure () -> MovieDefaults = MovieDefaults()
    ) {
        self.library = library
        self.movieDefaults = movieDefaults
        self.clock = clock
        self.calendar = calendar
        self.defaults = defaults
        tiles = MemoriesModel(context: library.context, store: library.store, thumbnails: library.thumbnails, clock: clock, calendar: calendar)
    }

    private var store: MovieStore { MovieStore(context: library.context, store: library.store, now: { [clock] in clock.now() }) }

    var isEmpty: Bool { isLoaded && drafts.isEmpty && movies.isEmpty }

    /// The shape the movie's file was made in, the draft's until the file is read.
    func shape(of movie: MovieCard) -> MovieAspectRatio {
        movie.render.flatMap { renderedShapes[$0.relativePath] } ?? movie.aspectRatio
    }

    func loadShape(of movie: MovieCard) async {
        guard let path = movie.render?.relativePath, renderedShapes[path] == nil,
              let url = try? library.store.url(for: path), let shape = await MovieFiles.shape(of: url) else { return }
        renderedShapes[path] = shape
    }

    /// "Edited 2 days ago" counts from here.
    var now: Date { clock.now() }

    func refresh() {
        do {
            try store.forgetMissingRenders()
            let locks = MomentLocks(context: library.context)
            drafts = try store.drafts().map { Self.card($0, locks: locks) }
            movies = try store.movies().map { Self.card($0, locks: locks) }
            suggestion = try findSuggestion()
            yearSuggestion = try findYearSuggestion()
        } catch {
            logger.error("Reading movies failed: \(error.localizedDescription, privacy: .public)")
        }
        isLoaded = true
    }

    /// Not now: this month isn't offered again; next month will be.
    func dismissSuggestion() {
        guard let suggestion else { return }
        defaults.set(suggestion.month, forKey: Self.dismissedKey)
        self.suggestion = nil
    }

    /// Make it: a Quick 9:16 draft of the suggested month, picked automatically.
    @discardableResult
    func makeSuggestion(seed: UInt64 = .random(in: 0...UInt64(Int.max))) -> UUID? {
        guard let suggestion else { return nil }
        do {
            let picked = MovieSelection.pick(suggestion.candidates, target: Self.quickSeconds, seed: seed)
            let project = try store.create(
                title: Self.monthTitle(suggestion.month), source: Self.monthRule(suggestion.month), length: .quick,
                aspectRatio: .portrait9x16, fit: .fill, momentIDs: picked, seed: Int(seed), defaults: movieDefaults()
            )
            refresh()
            return project.id
        } catch {
            logger.error("Making the suggested movie failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Not now: this year isn't offered again.
    func dismissYearSuggestion() {
        guard let yearSuggestion else { return }
        defaults.set(yearSuggestion.year, forKey: Self.dismissedYearKey)
        self.yearSuggestion = nil
    }

    /// Make it: the year's One second per day draft, 9:16, a second from every day with a moment.
    @discardableResult
    func makeYearSuggestion() -> UUID? {
        guard let yearSuggestion else { return nil }
        do {
            let project = try store.createOneSecond(
                title: String(appLocalized: "\(String(yearSuggestion.year)), one second a day", bundle: .module, comment: "P8.9: a One second per day movie's first title; the month or the year"),
                period: OneSecondPerDay.days(ofYear: yearSuggestion.year), days: yearSuggestion.days, aspectRatio: .portrait9x16, fit: .fill,
                defaults: movieDefaults()
            )
            refresh()
            return project.id
        } catch {
            logger.error("Making the year movie failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Suggestion

    private func findYearSuggestion() throws -> YearSuggestion? {
        let today = LocalDay(clock.now(), in: calendar().timeZone).key
        let year = today / 10_000
        let target: Int
        switch (today / 100 % 100, today % 100) {
        case (12, 31): target = year
        case (1, _): target = year - 1
        default: return nil
        }
        guard defaults.integer(forKey: Self.dismissedYearKey) != target else { return nil }
        let period = OneSecondPerDay.days(ofYear: target)
        let start = MemoriesView.dayDate(period.lowerBound)
        let end = MemoriesView.dayDate(period.upperBound)
        let made = try library.context.fetch(FetchDescriptor<MovieProject>()).contains {
            $0.sourceRule.kind == .oneSecondPerDay && $0.sourceRule.start == start && $0.sourceRule.end == end
        }
        guard !made else { return nil }
        let days = try Self.oneSecondDays(in: library.context, store: library.store, days: period)
        guard days.count >= MovieSelection.minimumSuggested else { return nil }
        return YearSuggestion(year: target, days: days)
    }

    private func findSuggestion() throws -> MovieSuggestion? {
        let today = LocalDay(clock.now(), in: calendar().timeZone).key
        let thisMonth = today / 100
        let month = thisMonth % 100 == 1 ? (thisMonth / 100 - 1) * 100 + 12 : thisMonth - 1
        guard defaults.integer(forKey: Self.dismissedKey) != month else { return nil }
        let rule = Self.monthRule(month)
        let made = try library.context.fetch(FetchDescriptor<MovieProject>()).contains { $0.sourceRule == rule }
        guard !made else { return nil }
        // A suggested movie is picked automatically: only what the pick may take counts.
        let candidates = try Self.candidates(in: library.context, from: month * 100 + 1, through: month * 100 + 31).filter(\.isPicked)
        guard candidates.count >= MovieSelection.minimumSuggested else { return nil }
        let quick = MovieSelection.pick(candidates, target: Self.quickSeconds, seed: 0)
        let seconds = MovieSelection.seconds(of: candidates.filter { quick.contains($0.id) })
        return MovieSuggestion(month: month, candidates: candidates, days: Set(candidates.map(\.day)).count, seconds: seconds)
    }

    /// Alive moments on these local days, ready for MovieSelection. An automatic pick leaves out moments hidden from
    /// memories (P8.3); choosing by hand offers them too.
    static func candidates(
        in context: ModelContext, from first: Int, through last: Int, includingHidden: Bool = false
    ) throws -> [MovieSelection.Candidate] {
        var descriptor = FetchDescriptor<Moment>(
            predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault && $0.localDay >= first && $0.localDay <= last },
            sortBy: [SortDescriptor(\.capturedAt)]
        )
        descriptor.relationshipKeyPathsForPrefetching = [\.media]
        let moments = try context.fetch(descriptor)
        let visibility = MemoryVisibility(context: context)
        // N27: "with hidden" still leaves locked moments out.
        return (includingHidden ? moments.filter { !visibility.locks.isLocked($0) } : visibility.visible(moments)).map { moment in
            MovieSelection.Candidate(
                id: moment.id, capturedAt: moment.capturedAt, day: moment.localDay,
                videoDuration: moment.movieVideoDuration, isPicked: !moment.isVoiceOnly
            )
        }
    }

    /// P8.9: the days of `days` with a moment to show, hidden ones left out (P8.3); a moment whose main file is gone
    /// gives way to the day's next.
    static func oneSecondDays(in context: ModelContext, store: MediaStore, days: ClosedRange<Int>) throws -> [OneSecondPerDay.Day] {
        let first = days.lowerBound
        let last = days.upperBound
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault && $0.localDay >= first && $0.localDay <= last })
        descriptor.relationshipKeyPathsForPrefetching = [\.media]
        let moments = MemoryVisibility(context: context).visible(try context.fetch(descriptor))
        return OneSecondPerDay.days(moments.map { moment in
            let main = moment.media.first { $0.role == .rearSource || $0.role == .frontSource }
            return OneSecondPerDay.Candidate(
                id: moment.id, capturedAt: moment.capturedAt, day: moment.localDay, isSurprise: moment.origin == .randomPrompt,
                isPlayable: moment.mediaType == .text ? !(moment.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || moment.isMoodOnly : main.map { store.fileExists($0.relativePath) } ?? false
            )
        })
    }

    /// A whole month as a date range, its days as noon UTC like every day key.
    static func monthRule(_ month: Int) -> MovieSourceRule {
        MovieSourceRule(kind: .dateRange, start: MemoriesView.dayDate(month * 100 + 1), end: MemoriesView.dayDate(month * 100 + lastDay(of: month)))
    }

    static func monthTitle(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).year().locale(AppLanguage.shared.locale))
    }

    static func monthName(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).locale(AppLanguage.shared.locale))
    }

    private static func lastDay(of month: Int) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.range(of: .day, in: .month, for: MemoriesView.monthDate(month))?.count ?? 31
    }

    private static func card(_ project: MovieProject, locks: MomentLocks) -> MovieCard {
        MovieCard(
            id: project.id, title: project.title, coverID: MovieStore.coverID(of: project, locks: locks),
            updatedAt: project.updatedAt, aspectRatio: project.aspectRatio, render: project.render
        )
    }
}
