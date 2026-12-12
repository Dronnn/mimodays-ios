@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// 9.12: Memories, search and On this day stay quick on a 10,000-moment archive (about 27 years of a moment a day).
/// Budgets are generous so a slow CI machine passes; a regression to per-moment faulting blows far past them.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct ArchivePerformanceTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private static let count = 10_000
    private static let places = ["Yerevan", "Lake Merritt", "Grandma's garden", "Tbilisi", "The beach", "School"]
    private static let captions = ["First snow", "Walk to school", "Pancakes", "Rainy walk, muddy boots", "Birthday", "Lena laughing"]

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Archive-\(UUID().uuidString)"))
        try seed()
    }

    private var context: ModelContext { container.mainContext }
    private var library: MediaLibrary { MediaLibrary(context: context, store: store, thumbnails: ThumbnailPipeline()) }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private static let now = utc.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 15))!

    /// One moment a day going back from today; every third has a place, every fourth a caption, every tenth a heart.
    private func seed() throws {
        for index in 0..<Self.count {
            let date = Self.now.addingTimeInterval(-Double(index) * 86_400 - 3_600)
            let moment = Moment(
                capturedAt: date, timeZoneID: "UTC", localDay: LocalDay(date, in: .gmt).key,
                origin: index % 5 == 0 ? .randomPrompt : .manual, mediaType: index % 7 == 0 ? .video : .photo
            )
            if index % 4 == 0 { moment.title = Self.captions[index / 4 % Self.captions.count] }
            if index % 10 == 0 { moment.isFavorite = true }
            context.insert(moment)
            if index % 3 == 0 {
                moment.location = MomentLocation(
                    latitude: 40.18, longitude: 44.51, precision: .city, source: .gps, placeLabel: Self.places[index / 3 % Self.places.count]
                )
            }
        }
        try context.save()
    }

    private func time(_ work: () -> Void) -> Duration {
        ContinuousClock().measure(work)
    }

    @Test func memoriesTimelineReadsTheArchive() {
        let model = MemoriesModel(context: context, store: store, thumbnails: ThumbnailPipeline(), clock: TestDateProvider(Self.now), calendar: { Self.utc })
        let elapsed = time { model.refresh() }
        #expect(model.allIDs.count == Self.count)
        #expect(elapsed < .seconds(5), "Memories refresh took \(elapsed)")
        let favorites = time { _ = model.favorites }
        #expect(favorites < .seconds(1), "Favorites took \(favorites)")
    }

    /// E.5: the Mosaic's months and every piece's place, for the whole archive; the screen only lays out the months
    /// near it, so this is far more than one frame does.
    @Test func mosaicLaysOutTheArchiveQuickly() {
        let model = MemoriesModel(context: context, store: store, thumbnails: ThumbnailPipeline(), clock: TestDateProvider(Self.now), calendar: { Self.utc })
        model.refresh()
        var pieces = 0
        var labels = 0
        let elapsed = time {
            for month in MosaicMonths.months(model.rows) {
                let moments = month.items.map { MosaicLayout.Moment(id: $0.id, prefersLarge: $0.isFavorite || $0.mediaType == .video, day: $0.localDay) }
                let chapter = MosaicLayout.chapter(moments, width: 402, labelHeight: 24)
                pieces += chapter.tiles.count
                // N28: each block's days, as the screen writes them.
                let days = Dictionary(uniqueKeysWithValues: month.items.map { ($0.id, $0.localDay) })
                for slot in chapter.blocks where !MosaicMonths.days(slot.ids.compactMap { days[$0] }).isEmpty { labels += 1 }
            }
        }
        #expect(pieces == Self.count)
        #expect(labels > Self.count / 3)
        #expect(elapsed < .seconds(3), "Mosaic layout took \(elapsed)")
    }

    @Test func searchIndexesAndAnswersQuickly() {
        let model = SearchModel(library: library, clock: TestDateProvider(Self.now), calendar: { Self.utc })
        let indexing = time { model.refresh() }
        #expect(indexing < .seconds(5), "Search indexing took \(indexing)")
        model.query = "rainy muddy"
        var hits: [SearchHit] = []
        let answering = time { hits = model.hits }
        #expect(hits.count == (0..<Self.count).count { $0 % 4 == 0 && $0 / 4 % Self.captions.count == 3 })
        #expect(answering < .seconds(1), "Search took \(answering)")
        model.query = "lake"
        let places = time { _ = model.places }
        #expect(model.places.first?.label == "Lake Merritt")
        #expect(places < .seconds(1), "Places took \(places)")
    }

    /// P15.7: read after every save and on every return to the app.
    @Test func theWidgetsAreReadQuickly() {
        let publisher = WidgetPublisher(context: context, store: store, shelf: nil, reload: {})
        var random = 0
        let reading = time { random = publisher.payload(showsPhotos: false, language: "en", now: Self.now, calendar: Self.utc).random.count }
        #expect(random == WidgetPublisher.randomPool)
        #expect(reading < .seconds(0.5), "The widgets took \(reading)")
    }

    @Test func onThisDayFindsEveryEarlierYear() async {
        let model = OnThisDayModel(library: library, clock: TestDateProvider(Self.now), calendar: Self.utc)
        let clock = ContinuousClock()
        let start = clock.now
        await model.refresh()
        let elapsed = clock.now - start
        #expect(model.years.count == 27)
        #expect(elapsed < .seconds(2), "On this day took \(elapsed)")
    }
}
