import Core
import Foundation
import OSLog
import Persistence
import SwiftData

/// The wizard (F02-F05, F16): what it's about, how long and what shape, which moments; then a draft.
@MainActor
@Observable
final class NewMovieModel {
    enum Source: Hashable {
        case lastMonth
        case thisYear
        case lastYear
        case dates
        case collection(UUID)
        case place(String)
        case moments
        /// P8.9 HH01: one second for each day of a month or a year.
        case oneSecond
    }

    /// HH02: the month (yyyymm) or the year a One second per day movie covers.
    enum OneSecondPeriod: Hashable {
        case month(Int)
        case year(Int)

        var days: ClosedRange<Int> {
            switch self {
            case let .month(month): OneSecondPerDay.days(ofMonth: month)
            case let .year(year): OneSecondPerDay.days(ofYear: year)
            }
        }

        /// "October 2026", "2026".
        @MainActor var name: String {
            switch self {
            case let .month(month): MoviesModel.monthTitle(month)
            case let .year(year): String(year)
            }
        }

        /// The month or year before (-1) or after (1).
        func shifted(by offset: Int) -> OneSecondPeriod {
            switch self {
            case let .month(month):
                let index = (month / 100) * 12 + (month % 100 - 1) + offset
                return .month((index / 12) * 100 + index % 12 + 1)
            case let .year(year): return .year(year + offset)
            }
        }
    }

    /// One of F02's rows, with how many moments it holds.
    struct Choice: Identifiable {
        let id: UUID
        let title: String
        let count: Int
    }

    var source: Source = .lastMonth
    /// F03, yyyymmdd; nil until picked.
    var from: Int?
    var to: Int?
    var length: MovieLength = .quick
    /// F04's Custom, in minutes.
    var customMinutes = 2
    var aspectRatio: MovieAspectRatio = .portrait9x16
    var fit: MovieFit = .fill
    /// F05: the moments in the movie.
    var picked: Set<UUID> = []
    /// The source's moments, read when step 3 opens.
    private(set) var candidates: [MovieSelection.Candidate] = []
    /// The same moments as F05's tiles, in the order they happened.
    private(set) var items: [MemoryItem] = []
    private(set) var seed: UInt64
    /// Moments chosen before the wizard opened (a selection in Memories).
    private(set) var presetIDs: [UUID] = []
    /// The chosen place's moments and name: apart from `presetIDs`, so going back from a place to choose moments by
    /// hand offers all of them.
    private(set) var placeIDs: [UUID] = []
    private(set) var placeName: String?
    /// What the automatic pick was made from: Next again with the same source and length keeps the hand-made changes.
    private var pickedFor: PickInputs?
    private struct PickInputs: Equatable {
        let source: Source
        let target: Double?
        let candidates: [UUID]
    }
    /// The draft Build made; a second Build (two taps) makes no other.
    private var builtID: UUID?
    private(set) var collections: [Choice] = []
    private(set) var places: [MapPlace] = []
    /// HH02; the last full month until another is chosen.
    var oneSecondPeriod: OneSecondPeriod = .month(0)
    /// HH04: the period's days, each with its moment.
    private(set) var oneSecondDays: [OneSecondPerDay.Day] = []
    /// HH05: the days whose moment was changed by hand.
    private(set) var changedDays: Set<Int> = []
    let tiles: MemoriesModel
    private let defaults: MovieDefaults
    private let library: MediaLibrary
    private let clock: any DateProvider
    private let calendar: () -> Calendar
    private let logger = Logger(subsystem: "MimoDays", category: "Movies")

    init(
        library: MediaLibrary, source rule: MovieSourceRule? = nil, clock: any DateProvider = SystemDateProvider(),
        calendar: @escaping () -> Calendar = { .current }, seed: UInt64 = .random(in: 0...UInt64(Int.max)),
        defaults: MovieDefaults = MovieDefaults()
    ) {
        self.library = library
        self.defaults = defaults
        length = defaults.length
        aspectRatio = defaults.aspectRatio
        self.clock = clock
        self.calendar = calendar
        self.seed = seed
        tiles = MemoriesModel(context: library.context, store: library.store, thumbnails: library.thumbnails, clock: clock, calendar: calendar)
        oneSecondPeriod = .month(lastMonth)
        if let rule { apply(rule) }
    }

    // MARK: Step 1 (F02, F03, F16)

    var today: Int { LocalDay(clock.now(), in: calendar().timeZone).key }
    var thisYear: Int { today / 10_000 }
    var lastMonth: Int {
        let month = today / 100
        return month % 100 == 1 ? (month / 100 - 1) * 100 + 12 : month - 1
    }

    /// The days a source covers, inclusive (yyyymmdd); nil for sources that aren't a period.
    func days(of source: Source) -> ClosedRange<Int>? {
        switch source {
        case .lastMonth: lastMonth * 100 + 1...lastMonth * 100 + 31
        case .thisYear: thisYear * 10_000 + 101...thisYear * 10_000 + 1231
        case .lastYear: (thisYear - 1) * 10_000 + 101...(thisYear - 1) * 10_000 + 1231
        case .dates: from.flatMap { from in to.map { from...max(from, $0) } }
        case .oneSecond: oneSecondPeriod.days
        case .collection, .place, .moments: nil
        }
    }

    /// Moments a period holds (F02's details).
    func count(of source: Source) -> Int {
        guard let days = days(of: source) else { return 0 }
        return (try? MoviesModel.candidates(in: library.context, from: days.lowerBound, through: days.upperBound).count) ?? 0
    }

    /// F03's error: the end is before the start.
    var datesAreReversed: Bool {
        guard let from, let to else { return false }
        return to < from
    }

    var datesArePicked: Bool { from != nil && to != nil && !datesAreReversed }

    /// Whether Next can go on: a source that can be read (F02's Next; F03 disables it while reversed).
    var canContinue: Bool {
        switch source {
        case .dates: datesArePicked
        default: true
        }
    }

    func loadChoices() {
        do {
            let visibility = MemoryVisibility(context: library.context)
            let all = try library.context.fetch(FetchDescriptor<MomentCollection>(sortBy: [SortDescriptor(\.sortOrder)]))
            collections = all.map { collection in
                // Each moment once, as the wizard takes them.
                Choice(id: collection.id, title: collection.title, count: Set(visibility.visible(collection.orderedMoments.filter { $0.deletedAt == nil }).map(\.id)).count)
            }
        } catch {
            logger.error("Reading collections failed: \(error.localizedDescription, privacy: .public)")
        }
        let map = MapModel(library: library)
        map.refresh()
        places = map.places
    }

    // MARK: One second per day (HH01-HH05)

    /// The days of a period with a moment to show; throws when the archive can't be read ("Try again").
    func oneSecondDays(of period: OneSecondPeriod) throws -> [OneSecondPerDay.Day] {
        try MoviesModel.oneSecondDays(in: library.context, store: library.store, days: period.days)
    }

    /// Reads the chosen period's days and their moments, keeping the picks made by hand that still fit.
    private func loadOneSecond() throws {
        var days = try oneSecondDays(of: oneSecondPeriod)
        let kept = Set(oneSecondDays.filter { changedDays.contains($0.day) }.map(\.picked) + presetIDs)
        changedDays = []
        for index in days.indices {
            guard let pick = days[index].choices.first(where: kept.contains), pick != days[index].picked else { continue }
            days[index].picked = pick
            changedDays.insert(days[index].day)
        }
        oneSecondDays = days
        let ids = days.flatMap(\.choices)
        let moments = try library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { ids.contains($0.id) }))
        items = moments.sorted { $0.capturedAt < $1.capturedAt }.map {
            MemoryItem(
                id: $0.id, localDay: $0.localDay, capturedAt: $0.capturedAt, timeZoneID: $0.timeZoneID,
                mediaType: $0.mediaType, origin: $0.origin, isFavorite: $0.isFavorite, paperFace: $0.paperFace
            )
        }
    }

    /// HH05: another of the day's moments takes its second.
    func choose(_ id: UUID, forDay day: Int) {
        guard let index = oneSecondDays.firstIndex(where: { $0.day == day }), oneSecondDays[index].choices.contains(id) else { return }
        oneSecondDays[index].picked = id
        if id == oneSecondDays[index].choices.first { changedDays.remove(day) } else { changedDays.insert(day) }
    }

    /// The movie's length: a second a day.
    var oneSecondLength: Double { Double(oneSecondDays.count) * OneSecondPerDay.seconds }

    /// Reads the source's moments; false when there are too few for a movie (F16).
    func loadCandidates() -> Bool {
        if source == .oneSecond {
            // One day is enough here (HH06).
            do { try loadOneSecond() } catch {
                logger.error("Reading the days failed: \(error.localizedDescription, privacy: .public)")
                oneSecondDays = []
            }
            candidates = []
            return !oneSecondDays.isEmpty
        }
        do {
            candidates = try readCandidates()
            let ids = candidates.map(\.id)
            let moments = try library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { ids.contains($0.id) }))
            let order = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            items = moments.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }.map {
                MemoryItem(
                    id: $0.id, localDay: $0.localDay, capturedAt: $0.capturedAt, timeZoneID: $0.timeZoneID,
                    mediaType: $0.mediaType, origin: $0.origin, isFavorite: $0.isFavorite, paperFace: $0.paperFace
                )
            }
        } catch {
            logger.error("Reading the movie's moments failed: \(error.localizedDescription, privacy: .public)")
            candidates = []
        }
        return candidates.count >= MovieSelection.minimumMoments || (source == .moments && presetIDs.isEmpty)
    }

    private func readCandidates() throws -> [MovieSelection.Candidate] {
        switch source {
        case .oneSecond: return []
        case .lastMonth, .thisYear, .lastYear, .dates:
            guard let days = days(of: source) else { return [] }
            return try MoviesModel.candidates(in: library.context, from: days.lowerBound, through: days.upperBound)
        case let .collection(id):
            let collection = try library.context.fetch(FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.id == id })).first
            return Self.candidates(MemoryVisibility(context: library.context).visible(collection?.orderedMoments ?? []))
        case .place:
            let ids = placeIDs
            let moments = try library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { ids.contains($0.id) }))
            return Self.candidates(MemoryVisibility(context: library.context).visible(moments))
        case .moments:
            // Chosen by hand, so hidden moments count too (P8.3).
            if presetIDs.isEmpty {
                // Choose moments from everything: none picked until tapped (F05).
                return try MoviesModel.candidates(in: library.context, from: 0, through: 99_999_999, includingHidden: true)
            }
            let ids = presetIDs
            return Self.candidates(try library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { ids.contains($0.id) })))
        }
    }

    private static func candidates(_ moments: [Moment]) -> [MovieSelection.Candidate] {
        // Once each: a collection restored by an older build can list a moment twice.
        var seen = Set<UUID>()
        return moments.filter { $0.deletedAt == nil && seen.insert($0.id).inserted }
            .sorted { $0.capturedAt < $1.capturedAt }
            .map { moment in
                MovieSelection.Candidate(
                    id: moment.id, capturedAt: moment.capturedAt, day: moment.localDay,
                    videoDuration: moment.movieVideoDuration, isPicked: !moment.isVoiceOnly
                )
            }
    }

    func choosePlace(_ place: MapPlace) {
        source = .place(place.id)
        placeName = place.label
        placeIDs = place.moments.map(\.id)
    }

    // MARK: Step 2 (F04)

    /// Seconds the length aims at; nil for Full.
    var target: Double? {
        switch length {
        case .quick: MoviesModel.quickSeconds
        case .short: 240
        case .full: nil
        case .custom: Double(customMinutes) * 60
        }
    }

    /// Full plays every moment this long (F04: "every moment · 2:40").
    var fullSeconds: Double { MovieSelection.seconds(of: candidates.filter(\.isPicked)) }

    // MARK: Step 3 (F05)

    /// The automatic pick for the chosen length; choosing moments by hand starts with none.
    func pickAutomatically() {
        guard source != .oneSecond else { return }
        let inputs = PickInputs(source: source, target: target, candidates: candidates.map(\.id))
        guard inputs != pickedFor else { return }
        pickedFor = inputs
        if source == .moments, presetIDs.isEmpty {
            picked = []
        } else {
            picked = Set(MovieSelection.pick(candidates, target: target, seed: seed))
        }
    }

    func toggle(_ id: UUID) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    var canBuild: Bool { source == .oneSecond ? !oneSecondDays.isEmpty : picked.count >= MovieSelection.minimumMoments }

    /// The draft, its moments in the order they happened.
    func build() -> UUID? {
        guard builtID == nil else { return nil }
        let ordered = candidates.filter { picked.contains($0.id) }.map(\.id)
        do {
            if source == .oneSecond {
                let project = try MovieStore(context: library.context, store: library.store, now: { [clock] in clock.now() }).createOneSecond(
                    title: title, period: oneSecondPeriod.days, days: oneSecondDays, aspectRatio: aspectRatio, fit: fit, defaults: defaults
                )
                builtID = project.id
                return project.id
            }
            let project = try MovieStore(context: library.context, store: library.store, now: { [clock] in clock.now() }).create(
                title: title, source: rule, length: length, aspectRatio: aspectRatio, fit: fit, momentIDs: ordered,
                seed: Int(truncatingIfNeeded: seed), defaults: defaults
            )
            if length == .custom { project.customLength = Double(customMinutes) * 60 }
            try library.context.save()
            builtID = project.id
            return project.id
        } catch {
            logger.error("Building the movie failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Naming

    /// What the movie is called at first: "October 2026", "2025, the whole year", a collection's or place's name.
    var title: String {
        switch source {
        case .lastMonth: return MoviesModel.monthTitle(lastMonth)
        case .thisYear: return String(thisYear)
        case .lastYear: return String(appLocalized: "\(String(thisYear - 1)), the whole year", bundle: .module)
        case .dates, .moments:
            let days = candidates.filter { picked.contains($0.id) }.map(\.day)
            guard let first = days.min(), let last = days.max() else { return String(appLocalized: "New movie", bundle: .module) }
            return Self.span(first, last)
        case let .collection(id): return collections.first { $0.id == id }?.title ?? String(appLocalized: "New movie", bundle: .module)
        case .place: return placeName ?? String(appLocalized: "Unnamed place", bundle: .module)
        case .oneSecond:
            return String(appLocalized: "\(oneSecondPeriod.name), one second a day", bundle: .module, comment: "P8.9: a One second per day movie's first title; the month or the year")
        }
    }

    /// F16's first sentence, "Last month has 3 moments.": one whole sentence per source, so each language can make
    /// its subject and verb agree (a source name put into one shared sentence couldn't).
    var notEnoughCount: String {
        let count = candidates.count
        return switch source {
        case .lastMonth: String(appLocalized: "Last month has \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet")
        case .thisYear: String(appLocalized: "This year has \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet")
        case .lastYear: String(appLocalized: "Last year has \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet")
        case .dates: String(appLocalized: "These dates have \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet; the dates chosen in the wizard")
        case .collection: String(appLocalized: "This collection has \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet")
        case .place: String(appLocalized: "This place has \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet")
        case .moments: String(appLocalized: "Your choice has \(count) moments.", bundle: .module, comment: "New movie (F16): why there's no movie yet; the moments picked one by one")
        case .oneSecond: String(appLocalized: "No moments to use in this period", bundle: .module)
        }
    }

    /// F05: "spread evenly across October".
    var periodName: String {
        switch source {
        case .lastMonth: MoviesModel.monthName(lastMonth)
        case .thisYear: String(thisYear)
        case .lastYear: String(thisYear - 1)
        case let .collection(id): collections.first { $0.id == id }?.title ?? String(appLocalized: "Movie period: this collection", bundle: .module)
        case .place: placeName ?? String(appLocalized: "Movie period: this place", bundle: .module)
        case .dates, .moments: String(appLocalized: "Movie period: these dates", bundle: .module)
        case .oneSecond: oneSecondPeriod.name
        }
    }

    /// "Jun 1 – 30, 2026".
    static func span(_ first: Int, _ last: Int) -> String {
        let start = MemoriesView.dayDate(first)
        guard first != last else { return start.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt).locale(AppLanguage.shared.locale)) }
        return (start..<MemoriesView.dayDate(last)).formatted(Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt).locale(AppLanguage.shared.locale))
    }

    /// What the project remembers it was made from.
    var rule: MovieSourceRule {
        switch source {
        case .lastMonth: return MoviesModel.monthRule(lastMonth)
        case .thisYear, .lastYear, .dates:
            let days = days(of: source) ?? today...today
            return MovieSourceRule(kind: .dateRange, start: MemoriesView.dayDate(days.lowerBound), end: MemoriesView.dayDate(days.upperBound))
        case let .collection(id): return MovieSourceRule(kind: .collection, collectionID: id)
        case .place: return MovieSourceRule(kind: .place, momentIDs: placeIDs)
        case .moments: return MovieSourceRule(kind: .selection, momentIDs: Array(picked))
        case .oneSecond:
            let days = oneSecondPeriod.days
            return MovieSourceRule(
                kind: .oneSecondPerDay, start: MemoriesView.dayDate(days.lowerBound), end: MemoriesView.dayDate(days.upperBound),
                momentIDs: oneSecondDays.map(\.picked)
            )
        }
    }

    /// A source chosen before the wizard opened.
    private func apply(_ rule: MovieSourceRule) {
        switch rule.kind {
        case .dateRange:
            source = .dates
            from = rule.start.map { LocalDay($0, in: .gmt).key }
            to = rule.end.map { LocalDay($0, in: .gmt).key }
        case .collection:
            if let id = rule.collectionID { source = .collection(id) }
        case .place:
            source = .place(rule.momentIDs.first?.uuidString ?? "")
            placeIDs = rule.momentIDs
            placeName = placeLabel(of: rule.momentIDs)
        case .selection, .onThisDay:
            source = .moments
            presetIDs = rule.momentIDs
        case .oneSecondPerDay:
            source = .oneSecond
            // The picks it was made with come back when its days are read.
            presetIDs = rule.momentIDs
            if let start = rule.start.map({ LocalDay($0, in: .gmt).key }), let end = rule.end.map({ LocalDay($0, in: .gmt).key }) {
                oneSecondPeriod = start % 10_000 == 101 && end % 10_000 == 1231 ? .year(start / 10_000) : .month(start / 100)
            }
        }
    }

    private func placeLabel(of ids: [UUID]) -> String? {
        guard let id = ids.first else { return nil }
        let moment = try? library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first
        return moment?.location?.placeLabel
    }
}
