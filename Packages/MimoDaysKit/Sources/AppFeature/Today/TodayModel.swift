import Core
import Foundation
import Observation
import os
import Persistence
import SwiftData
import SwiftUI

/// One saved moment as Today shows it.
struct MomentSummary: Equatable, Identifiable {
    var id: UUID
    var captured: CaptureTime
    var mediaType: MediaType
    var origin: MomentOrigin
    var place: String?
    /// The full-frame stream and the one in the selfie window; a video gives a frame of each.
    var mainPath: String?
    var selfiePath: String?
    /// The composed thumbnail grids and strips show.
    var thumbnailPath: String?
    /// H.8: the two cameras share the frame in halves, so tiles show the composed picture with no window.
    var isHalves = false
    /// What a tile shows full size: the main stream, or for halves the composed picture.
    var picture: TilePicture?
    /// What a tile shows in its selfie window; nil for halves.
    var window: TilePicture?
    /// The one-line caption, if any.
    var title: String?
    /// Videos: the clip's length.
    var duration: Double?
    var hasVoiceNote = false
    /// P8.11: a written moment's first words; a mood alone's few words (P3c).
    var excerpt: String?
    /// P3c: a mood alone shows its face.
    var paperFace: PaperFace?
    /// N27: locked on its own or with its day (set where the day locks are read).
    var isLocked = false

    init(_ moment: Moment) {
        id = moment.id
        captured = CaptureTime(instant: moment.capturedAt, timeZoneID: moment.timeZoneID)
        mediaType = moment.mediaType
        origin = moment.origin
        place = moment.location?.placeLabel
        let windowRole = moment.pipLayout?.source
        let sources = moment.media.filter { $0.role == .rearSource || $0.role == .frontSource }
        selfiePath = windowRole.flatMap { role in sources.first { $0.role == role } }?.relativePath
        mainPath = sources.first { $0.role != windowRole }?.relativePath
        thumbnailPath = moment.media.first { $0.role == .thumbnail }?.relativePath
        isHalves = selfiePath != nil && moment.pipLayout?.isHalves == true && moment.captureFormat != .square
        if isHalves {
            picture = (moment.media.first { $0.role == .composedPreview }?.relativePath ?? thumbnailPath ?? mainPath).map { TilePicture(path: $0) }
        } else {
            // N25, TX04: a look and pieces aren't in the camera's files; the window keeps its own place on the tile.
            let edits = moment.edits
            let look = edits.look.flatMap { $0.isNone ? nil : $0 }
            let start = edits.trim?.start ?? 0
            picture = mainPath.map { TilePicture(path: $0, look: look, pieces: moment.pieces, format: moment.captureFormat, start: start) }
            let offset = sources.first { $0.relativePath == selfiePath }?.startOffset ?? 0
            window = selfiePath.map { TilePicture(path: $0, look: look, start: start == 0 ? 0 : max(0, start - offset)) }
        }
        title = moment.title
        duration = moment.mediaType == .video ? moment.media.compactMap(\.duration).max() : nil
        hasVoiceNote = !moment.voiceNotes.isEmpty
        excerpt = moment.paperExcerpt()
        paperFace = moment.paperFace
        isLocked = moment.isLocked
    }

    init(_ moment: Moment, locks: MomentLocks) {
        self.init(moment)
        isLocked = locks.isLocked(moment)
    }
}

/// T06: the same day in an earlier year.
struct OnThisDay: Equatable {
    var yearsAgo: Int
    var count: Int
    var cover: MomentSummary
}

/// Today (T01-T07): the latest moment, the surprise ribbon, this month's strip, On this day and the movie entry.
/// Reads the store again whenever it saves, so a new moment, an edit or a delete shows without a relaunch.
@MainActor
@Observable
final class TodayModel {
    private(set) var latest: MomentSummary?
    /// This calendar month, newest first.
    private(set) var month: [MomentSummary] = []
    private(set) var count = 0
    /// P8.5: today, yyyymmdd, and whether it has no moment yet (Find moments in Photos).
    private(set) var todayKey = 0
    private(set) var isTodayEmpty = false
    private(set) var onThisDay: OnThisDay?
    private(set) var surprise = SurpriseStatus.onItsWay
    /// When the ribbon may change by itself; Today refreshes then.
    private(set) var surpriseChangesAt: Date?
    /// N15: a milestone to ask for a rating at, once Today is in front.
    private(set) var reviewDue: ReviewAsk.Milestone?
    /// N17: a milestone to celebrate, once Today is in front.
    private(set) var celebrationDue: Celebration?
    private var celebrationCounts = Celebration.Counts()
    /// N16 TT01: "Made by one person" at the end of Today.
    private(set) var showsTipCard = false
    /// The rating was asked in this visit: no tip card with it.
    private var reviewAskedThisVisit = false
    /// Decoded pictures by stored path and size.
    private(set) var images: [ImageKey: UIImage] = [:]
    /// The newest image load: an older one finishing later doesn't put back what it saw.
    private var imageLoad = 0

    struct ImageKey: Hashable {
        var picture: TilePicture
        var maxPixelSize: Int
    }

    static let monthLimit = 12
    static let heroPixels = 1200
    static let selfiePixels = 400
    static let tilePixels = 300

    private let context: ModelContext
    private let surprises: SurpriseCoordinator
    private let permissions: any PermissionService
    private let store: MediaStore
    private let thumbnails: ThumbnailPipeline
    private let clock: any DateProvider
    private let calendar: () -> Calendar
    /// Nil never asks (tests).
    private let reviewAsk: ReviewAsk?
    /// Nil never shows the tip card (tests).
    private let tipCard: TipCard?
    /// Nil never celebrates (tests).
    private let celebrations: CelebrationLog?
    private let logger = Logger(subsystem: "MimoDays", category: "Today")

    init(
        context: ModelContext, surprises: SurpriseCoordinator, permissions: any PermissionService, store: MediaStore,
        thumbnails: ThumbnailPipeline, clock: any DateProvider = SystemDateProvider(), calendar: @escaping () -> Calendar = { .current },
        reviewAsk: ReviewAsk? = nil, tipCard: TipCard? = nil, celebrations: CelebrationLog? = nil
    ) {
        self.reviewAsk = reviewAsk
        self.tipCard = tipCard
        self.celebrations = celebrations
        self.context = context
        self.surprises = surprises
        self.permissions = permissions
        self.store = store
        self.thumbnails = thumbnails
        self.clock = clock
        self.calendar = calendar
    }

    var isEmpty: Bool { latest == nil }

    /// Today's date line and "Your November" follow this clock, so tests see a fixed day. Read through `day`, so the
    /// screen draws again when a refresh finds a new day (rev-app 17).
    var now: Date {
        _ = day
        return clock.now()
    }

    /// The day the last refresh found, yyyymmdd.
    private(set) var day = 0

    /// "Today, 2:37 PM", "Yesterday, 6:42 PM", "Wed, Nov 11 · 6:42 PM": in the moment's own time zone (§H20).
    func timeText(_ time: CaptureTime) -> Text {
        var calendar = calendar()
        calendar.timeZone = time.timeZone
        var clock = Date.FormatStyle(date: .omitted, time: .shortened)
        clock.timeZone = time.timeZone
        if calendar.isDate(time.instant, inSameDayAs: now) {
            return Text("Today, \(Text(time.instant, format: clock))", bundle: .module)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(time.instant, inSameDayAs: yesterday) {
            return Text("Yesterday, \(Text(time.instant, format: clock))", bundle: .module)
        }
        var day = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        day.timeZone = time.timeZone
        return Text("Day and time: \(Text(time.instant, format: day)) · \(Text(time.instant, format: clock))", bundle: .module)
    }

    /// The latest moment, then this month's: what Today shows, to swipe through.
    func pager(from id: UUID) -> MomentPager {
        var ids = latest.map { [$0.id] } ?? []
        ids += month.map(\.id).filter { !ids.contains($0) }
        return MomentPager(ids: ids, start: id, origin: .today)
    }

    func image(_ path: String?, _ maxPixelSize: Int) -> UIImage? {
        image(path.map { TilePicture(path: $0) }, maxPixelSize)
    }

    func image(_ picture: TilePicture?, _ maxPixelSize: Int) -> UIImage? {
        picture.flatMap { images[ImageKey(picture: $0, maxPixelSize: maxPixelSize)] }
    }

    func refresh() async {
        let now = clock.now()
        let calendar = calendar()
        let today = LocalDay(now, in: calendar.timeZone)
        if day != today.key { day = today.key }
        let locks = MomentLocks(context: context)
        latest = fetch(Self.alive, sort: [SortDescriptor(\.capturedAt, order: .reverse)], limit: 1).first.map { MomentSummary($0, locks: locks) }
        count = (try? context.fetchCount(FetchDescriptor<Moment>(predicate: Self.alive))) ?? 0
        let key = today.key
        todayKey = key
        isTodayEmpty = (try? context.fetchCount(FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault && $0.localDay == key }))) == 0

        let first = today.year * 10_000 + today.month * 100
        let last = first + 99
        month = fetch(
            #Predicate { $0.deletedAt == nil && !$0.isInVault && $0.localDay > first && $0.localDay <= last },
            sort: [SortDescriptor(\.capturedAt, order: .reverse)], limit: Self.monthLimit
        ).map { MomentSummary($0, locks: locks) }
        onThisDay = fetchOnThisDay(today)

        let status = await surprises.todayStatus(latestCapture: latest?.captured.instant)
        surprise = status.status
        surpriseChangesAt = status.changesAt
        let surprisesCaught = (try? context.fetchCount(FetchDescriptor<SurprisePrompt>(predicate: #Predicate { $0.capturedMomentID != nil }))) ?? 0
        // A render is stored inside the project, not as a relationship: counted here, there are few projects.
        let made = ((try? context.fetch(FetchDescriptor<MovieProject>())) ?? []).filter { $0.render != nil }
        let firstMoment = fetch(Self.alive, sort: [SortDescriptor(\.capturedAt)], limit: 1).first?.capturedAt
        reviewDue = reviewAsk?.due(ReviewAsk.Counts(surprises: surprisesCaught, movies: made.count, moments: count), now: now)
        celebrationCounts = Celebration.Counts(
            moments: count, surprises: surprisesCaught, movies: made.count, yearMovies: made.count(where: \.isYearMovie), firstMoment: firstMoment
        )
        celebrationDue = celebrations?.due(among: Celebration.today, celebrationCounts, now: now, calendar: calendar)
        let yearMovie = made.filter(\.isYearMovie).compactMap(\.render?.renderedAt).max()
        showsTipCard = celebrationDue == nil && reviewDue == nil && !reviewAskedThisVisit
            && tipCard?.isDue(TipCard.Facts(firstMoment: firstMoment, moments: count, yearMovie: yearMovie), now: now, calendar: calendar) == true
        await loadImages()
    }

    /// Celebrated: that one, and the rest reached with it. False when another window celebrated it first.
    func celebrated(_ celebration: Celebration) -> Bool {
        celebrationDue = nil
        return celebrations?.claim(celebration, among: Celebration.today, celebrationCounts, now: clock.now(), calendar: calendar()) ?? false
    }

    /// Leave a tip or Not now on the tip card.
    func putAwayTipCard() {
        showsTipCard = false
        tipCard?.putAway(now: clock.now())
    }

    /// The system was asked: that milestone, and this version, are done.
    /// True when this call claimed it; false when it was asked already (another window, another version).
    func reviewAsked(_ milestone: ReviewAsk.Milestone) -> Bool {
        reviewDue = nil
        reviewAskedThisVisit = true
        showsTipCard = false
        return reviewAsk?.claim(milestone) ?? false
    }

    /// Capture from Today. While a surprise is ready the camera answers it (T03).
    func captureRequest() -> UUID? {
        guard case let .ready(promptID) = surprise, surprises.open(promptID: promptID) else { return nil }
        return promptID
    }

    func resume() async {
        await surprises.resume()
        await refresh()
    }

    /// T07 "Turn on". False when only Settings can allow notifications again. A "Don't Allow" given just now
    /// to the system prompt (after the explainer `request` shows) stands: no jump to Settings.
    func turnOn(request: ((Permission) async -> PermissionStatus)? = nil) async -> Bool {
        let status = await permissions.status(of: .notifications)
        if status == .notDetermined {
            let answer = if let request { await request(.notifications) } else { await permissions.request(.notifications) }
            guard answer.isUsable else { return true }
        } else if !status.isUsable {
            return !status.needsSettings
        }
        await surprises.turnOn()
        await refresh()
        return true
    }

    // MARK: Store

    private static let alive = #Predicate<Moment> { $0.deletedAt == nil && !$0.isInVault }

    /// The nearest earlier year with moments on today's month and day.
    private func fetchOnThisDay(_ today: LocalDay) -> OnThisDay? {
        let monthDay = today.month * 100 + today.day
        let keys = (1...100).map { (today.year - $0) * 10_000 + monthDay }
        let moments = fetch(
            #Predicate { $0.deletedAt == nil && !$0.isInVault && keys.contains($0.localDay) },
            sort: [SortDescriptor(\.localDay, order: .reverse), SortDescriptor(\.capturedAt, order: .reverse)], limit: nil
        )
        // P8.3: hidden moments and days don't come back here.
        let shown = MemoryVisibility(context: context).visible(moments)
        guard let cover = shown.first else { return nil }
        let sameYear = shown.filter { $0.localDay == cover.localDay }
        return OnThisDay(yearsAgo: today.year - cover.localDay / 10_000, count: sameYear.count, cover: MomentSummary(cover))
    }

    private func fetch(_ predicate: Predicate<Moment>, sort: [SortDescriptor<Moment>], limit: Int?) -> [Moment] {
        var descriptor = FetchDescriptor<Moment>(predicate: predicate, sortBy: sort)
        descriptor.fetchLimit = limit
        do {
            return try context.fetch(descriptor)
        } catch {
            logger.error("Reading moments failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: Images

    /// Everything Today shows, decoded small; pictures no longer shown are dropped.
    private func loadImages() async {
        imageLoad += 1
        let load = imageLoad
        var wanted: [ImageKey] = []
        if let latest {
            wanted += [
                latest.picture.map { ImageKey(picture: $0, maxPixelSize: Self.heroPixels) }, latest.window.map { ImageKey(picture: $0, maxPixelSize: Self.selfiePixels) },
            ].compactMap(\.self)
        }
        wanted += month.compactMap { $0.thumbnailPath.map { ImageKey(picture: TilePicture(path: $0), maxPixelSize: Self.tilePixels) } }
        if let cover = onThisDay?.cover.picture { wanted.append(ImageKey(picture: cover, maxPixelSize: Self.heroPixels)) }

        var loaded: [ImageKey: UIImage] = [:]
        for key in wanted {
            if let image = images[key] {
                loaded[key] = image
                continue
            }
            loaded[key] = try? await key.picture.load(store, thumbnails, maxPixelSize: key.maxPixelSize)
        }
        guard load == imageLoad else { return }
        images = loaded
    }
}
