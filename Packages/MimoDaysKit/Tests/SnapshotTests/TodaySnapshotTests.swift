@testable import AppFeature
@testable import Core
import DesignSystem
import Foundation
import Persistence
import SwiftData
import SwiftUI
import Testing
import TestSupport

/// Today (T01-T07, X01): real moments saved from the simulated camera, pictures decoded before the snapshot.
/// The system tab bar is Liquid Glass and doesn't render offscreen, so these are the tab's content (UI tests cover the bar).
@MainActor
@Suite(.tags(.snapshot))
struct TodaySnapshotTests {
    private let container = try! TestStore.container()
    private let store = try! MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "TodaySnapshots-\(UUID().uuidString)"))
    private let clock = TestDateProvider()
    private let schedule = SurpriseSchedule()

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Today's `.task` refresh can still run after a test returns; its store must outlive the test.
    private static var stores: [ModelContainer] = []

    init() {
        clock.set(Self.date(2026, 11, 11, 14, 40)) // Wednesday afternoon
        container.mainContext.insert(schedule)
        Self.stores.append(container)
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func save(at date: Date, place: String? = nil, surprise: Bool = false) async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let photo = try await engine.capturePhoto(flash: .off, silent: true)
        let capture = CaptureResult(media: .photo(photo), window: .init(), capturedAt: CaptureTime(instant: date, timeZone: .gmt))
        let window = SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536))
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        _ = try await saver.save(MomentDraft(
            capture: capture, caption: "", window: window, promptID: surprise ? UUID() : nil,
            place: place.map { ReviewPlace(label: $0, latitude: 40.18, longitude: 44.51, precision: .city, source: .gps) }
        ))
    }

    /// November so far, the latest this afternoon in Yerevan, and one from a year ago today.
    private func populate(latestIsSurprise: Bool = false) async throws {
        try await save(at: Self.date(2025, 11, 11, 9, 15))
        try await save(at: Self.date(2026, 11, 3))
        try await save(at: Self.date(2026, 11, 8))
        try await save(at: Self.date(2026, 11, 10, 18, 42))
        try await save(at: Self.date(2026, 11, 11, 14, 37), place: "Yerevan, Armenia", surprise: latestIsSurprise)
    }

    private func today(_ notifications: PermissionStatus = .granted, tipCard: TipCard? = nil) async -> TodayModel {
        let permissions = PresetPermissionService(status: notifications)
        let surprises = SurpriseCoordinator(
            context: container.mainContext, notifications: FakeNotificationScheduler(), permissions: permissions,
            clock: clock, calendar: { Self.calendar }
        )
        let model = TodayModel(
            context: container.mainContext, surprises: surprises, permissions: permissions, store: store,
            thumbnails: ThumbnailPipeline(), clock: clock, calendar: { Self.calendar }, tipCard: tipCard
        )
        await model.refresh()
        return model
    }

    private func screen(_ model: TodayModel) -> some View {
        NavigationStack { TodayView(model: model) }.environment(AppRouter())
    }

    // MARK: Screens

    @Test func empty() async {
        assertScreenSnapshots(of: screen(await today()), variants: Self.variants)
    }

    @Test func populated() async throws {
        try await populate()
        assertScreenSnapshots(of: screen(await today()), variants: Self.variants)
    }

    @Test func populatedOnDuo() async throws {
        try await populate()
        assertScreenSnapshots(of: screen(await today()).onDuo(), variants: SnapshotVariant.duo)
    }

    /// P8.11 II06: the latest moment and one in the strip written in words: paper with them.
    @Test func withWrittenMoments() async throws {
        try await populate()
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        var strip = TextMomentDraft(capturedAt: CaptureTime(instant: Self.date(2026, 11, 9, 20), timeZone: .gmt), body: "Blanket fort, three chapters, rain.")
        strip.caption = ""
        _ = try saver.saveText(strip)
        var latest = TextMomentDraft(
            capturedAt: CaptureTime(instant: Self.date(2026, 11, 11, 15, 10), timeZone: .gmt), caption: "Rain day",
            body: "Lena and I built a blanket fort and read three chapters with a flashlight. She fell asleep before the dragon came back."
        )
        latest.place = ReviewPlace(label: "Yerevan, Armenia", latitude: 40.18, longitude: 44.51, precision: .city, source: .gps)
        _ = try saver.saveText(latest)
        assertScreenSnapshots(of: screen(await today()), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// P3c: the latest moment and one in the strip are moods alone: their faces on their paper.
    @Test func withMoods() async throws {
        try await populate()
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        var strip = TextMomentDraft(capturedAt: CaptureTime(instant: Self.date(2026, 11, 9, 20), timeZone: .gmt))
        strip.mood = .heavy
        _ = try saver.saveText(strip)
        var latest = TextMomentDraft(capturedAt: CaptureTime(instant: Self.date(2026, 11, 11, 15, 10), timeZone: .gmt), caption: "Long walk by the river")
        latest.mood = .joyful
        latest.place = ReviewPlace(label: "Yerevan, Armenia", latitude: 40.18, longitude: 44.51, precision: .city, source: .gps)
        _ = try saver.saveText(latest)
        assertScreenSnapshots(of: screen(await today()), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// The standard set plus X01, iPad landscape in two columns.
    private static let variants = SnapshotVariant.standard + [SnapshotVariant(.iPadLandscape, .light), SnapshotVariant(.iPadLandscape, .dark)]

    /// T03: the prompt fired three minutes ago; the latest moment was a surprise too.
    @Test func surpriseReady() async throws {
        try await populate(latestIsSurprise: true)
        let now = clock.now()
        container.mainContext.insert(SurprisePrompt(plannedAt: now.addingTimeInterval(-180), expiresAt: now.addingTimeInterval(720), notificationRequestID: "t03"))
        assertScreenSnapshots(of: screen(await today()), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    // MARK: Pieces

    /// T02-T07 ribbons, as wide as on iPhone.
    @Test func ribbons() {
        let now = clock.now()
        let statuses: [SurpriseStatus] = [
            .onItsWay, .ready(promptID: UUID()), .passed, .paused(until: Self.date(2026, 11, 12, 0, 0)),
            .paused(until: Self.date(2026, 11, 16, 0, 0)), .paused(until: Self.date(2026, 11, 18, 0, 0)), .paused(until: nil), .off,
        ]
        let view = VStack(spacing: 14) {
            ForEach(Array(statuses.enumerated()), id: \.offset) { _, status in
                SurpriseRibbon(status: status, now: now) {}
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ColorToken.canvas.color)
        assertScreenSnapshots(of: view, variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)], fitsSmallScreens: false)
    }

    /// N14.6 FO03: a Focus with Pause surprises is on.
    @Test func focusRibbon() {
        let view = SurpriseRibbon(status: .focus, now: clock.now()) {}
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(ColorToken.canvas.color)
        assertScreenSnapshots(of: view, variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)] + SnapshotVariant.languages)
    }

    /// P8.7: after "Remind me later" - coming back, no time left, couldn't be set.
    @Test func ribbonsAfterRemindMeLater() {
        let now = clock.now()
        let statuses: [SurpriseStatus] = [.later, .retryFailed(.noTime), .retryFailed(.failed)]
        let view = VStack(spacing: 14) {
            ForEach(Array(statuses.enumerated()), id: \.offset) { _, status in
                SurpriseRibbon(status: status, now: now) {}
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ColorToken.canvas.color)
        assertScreenSnapshots(
            of: view,
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
                + SnapshotVariant.languages
        )
    }

    /// T06 with the rest of the scroll: this month, On this day, the movie card.
    @Test func onThisDay() async throws {
        try await populate()
        let model = await today()
        #expect(model.onThisDay?.yearsAgo == 1 && model.onThisDay?.count == 1)
        assertScreenSnapshots(
            of: NavigationStack { TodayView(model: model).defaultScrollAnchor(.bottom) }.environment(AppRouter()),
            variants: [SnapshotVariant(.iPhone, .light)]
        )
    }

    /// A moment written a year ago today is On this day's cover: paper with its words, not a blank card (plan-4 P0.7).
    @Test func onThisDayWrittenCover() async throws {
        try await populate()
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        // Later that day than the photo, so it's the cover.
        _ = try saver.saveText(TextMomentDraft(
            capturedAt: CaptureTime(instant: Self.date(2025, 11, 11, 18), timeZone: .gmt), caption: "First snow",
            body: "Lena ran outside in her pyjamas and caught snowflakes on her tongue until her cheeks went red."
        ))
        let model = await today()
        #expect(model.onThisDay?.cover.mediaType == .text)
        assertScreenSnapshots(
            of: NavigationStack { TodayView(model: model).defaultScrollAnchor(.bottom) }.environment(AppRouter()),
            variants: [SnapshotVariant(.iPhone, .light)]
        )
    }

    /// N16 TT01: put away in June, back on the first moment's anniversary, at the very end with Leave a tip under it.
    @Test func tipCardAtTheEnd() async throws {
        try await populate()
        let tipCard = TipCard(defaults: UserDefaults(suiteName: "TodaySnapshotTests-\(UUID().uuidString)")!)
        tipCard.putAway(now: Self.date(2026, 6, 1))
        let model = await today(tipCard: tipCard)
        #expect(model.showsTipCard)
        assertScreenSnapshots(
            of: NavigationStack { TodayView(model: model).defaultScrollAnchor(.bottom) }.environment(AppRouter()),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)] + SnapshotVariant.languages
        )
    }

    /// N17 CC01-CC04: confetti, fireworks and the message over Today, mid-way; Reduce Motion is the message alone.
    @Test(arguments: [Celebration.firstMoment, .moments365])
    func celebration(_ celebration: Celebration) async throws {
        try await populate()
        let model = await today()
        let board = ZStack {
            screen(model)
            Canvas { context, size in
                CelebrationPieces(kind: celebration.kind, size: size).draw(in: &context, at: 1.2)
            }
            .ignoresSafeArea()
            CelebrationMessage(celebration: celebration).padding(.horizontal, 36)
        }
        assertScreenSnapshots(
            of: board,
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)] + SnapshotVariant.languages,
            testName: "celebration-\(celebration)"
        )
    }
}

