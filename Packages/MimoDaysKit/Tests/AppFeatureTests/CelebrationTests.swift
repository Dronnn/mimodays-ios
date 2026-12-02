@testable import AppFeature
import CoreHaptics
import Foundation
import Core
import Testing

/// N17 CC05: each milestone once, on its own screen; an update doesn't celebrate what was reached before it.
@MainActor
struct CelebrationTests {
    private let defaults = UserDefaults(suiteName: "CelebrationTests-\(UUID().uuidString)")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let calendar = Calendar(identifier: .gregorian)
    private var log: CelebrationLog { CelebrationLog(defaults: defaults) }

    private func due(_ counts: Celebration.Counts, among: [Celebration] = Celebration.today) -> Celebration? {
        log.due(among: among, counts, now: now, calendar: calendar)
    }

    @Test func theFirstLookOnlyStarts() {
        #expect(due(.init(moments: 120, surprises: 4, movies: 2)) == nil, "an update: all of it was before")
        #expect(due(.init(moments: 120, surprises: 4, movies: 2)) == nil)
        #expect(due(.init(moments: 120, surprises: 4, movies: 2), among: Celebration.movies) == nil)
        #expect(due(.init(moments: 365)) == .moments365)
    }

    @Test func aNewPersonGetsEachOnce() {
        #expect(due(.init()) == nil)
        let first = Celebration.Counts(moments: 1, surprises: 1)
        #expect(due(first) == .firstMoment, "the first moment wins over the first surprise")
        #expect(log.claim(.firstMoment, among: Celebration.today, first, now: now, calendar: calendar))
        #expect(due(first) == nil, "one save never celebrates twice")
        #expect(!log.claim(.firstMoment, among: Celebration.today, first, now: now, calendar: calendar), "another window")
        #expect(due(.init(moments: 9, surprises: 1)) == nil)
        #expect(due(.init(moments: 10, surprises: 1)) == .moments10)
    }

    /// O10 says it already: the first moment from onboarding gets no confetti, the next milestone still does.
    @Test func onboardingsFirstMomentIsHadAlready() {
        _ = due(.init())
        log.had(.firstMoment)
        #expect(due(.init(moments: 1)) == nil)
        #expect(due(.init(moments: 10)) == .moments10)
    }

    @Test func theFirstMomentOfOnboardingTellsTheLog() {
        var told = false
        let flow = OnboardingFlow(permissions: PresetPermissionService(status: .granted), store: InMemoryOnboardingStore())
        flow.firstMomentCelebrated = { told = true }
        flow.firstMomentSaved(SavedMoment(photo: .placeholder, selfie: nil, capturedAt: now))
        #expect(told)
    }

    @Test func moviesOnlyOnExportReady() {
        _ = due(.init())
        let counts = Celebration.Counts(moments: 3, movies: 1, yearMovies: 1)
        #expect(due(counts) == .firstMoment)
        #expect(due(counts, among: Celebration.movies) == .firstYearMovie)
        #expect(log.claim(.firstYearMovie, among: Celebration.movies, counts, now: now, calendar: calendar))
        #expect(due(counts, among: Celebration.movies) == nil, "the first movie went with it")
    }

    @Test func aYearSinceTheFirstMoment() {
        _ = due(.init())
        let first = calendar.date(byAdding: .year, value: -1, to: now)!
        #expect(due(.init(moments: 1, firstMoment: first.addingTimeInterval(60))) == .firstMoment)
        #expect(due(.init(moments: 1, firstMoment: first)) == .firstYear)
        #expect(Celebration.firstYear.kind == .fireworks && Celebration.moments10.kind == .confetti)
    }

    @Test func ourOwnHapticsAreValidPatterns() throws {
        for kind in [Celebration.Kind.confetti, .fireworks] {
            _ = try CHHapticPattern(events: CelebrationHaptics.events(kind), parameterCurves: CelebrationHaptics.curves(kind))
        }
        // Each firework pops when it bursts on screen.
        let pops = CelebrationHaptics.events(.fireworks).filter { $0.type == .hapticTransient && $0.eventParameters.contains { $0.parameterID == .hapticIntensity && $0.value == 1 } }
        #expect(pops.map(\.relativeTime) == CelebrationPieces.bursts.map(\.time))
    }
}
