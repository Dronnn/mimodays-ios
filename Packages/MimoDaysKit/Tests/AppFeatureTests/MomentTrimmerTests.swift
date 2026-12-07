@preconcurrency import AVFoundation
@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// N13 (§X8): a saved video's ends, remembered or cut.
@MainActor
@Suite(.serialized)
struct MomentTrimmerTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let clock = TestDateProvider(Date(timeIntervalSince1970: 1_794_398_400))

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Trim-\(UUID().uuidString)"))
    }

    private var library: MediaLibrary { MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()) }
    private var trimmer: MomentTrimmer { MomentTrimmer(library: library, now: { [clock] in clock.now() }) }

    /// Three seconds from both cameras, a sticker from 0.5 s to 2.5 s.
    private func moment() async throws -> Moment {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        var capture = CaptureResult(
            media: .video(try await engine.record(limit: .seconds(3))), window: .init(), capturedAt: CaptureTime(instant: clock.now(), timeZone: .gmt)
        )
        capture.pieces = [MoviePlan.Overlay(
            id: UUID(), kind: .sticker, text: "", sticker: .heart, font: .bold, color: .cream, backing: .outline, start: 0.5, duration: 2,
            centerX: 0.5, centerY: 0.5, scale: 1, rotation: 0
        )]
        let draft = MomentDraft(
            capture: capture, caption: "",
            window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
            promptID: nil
        )
        return try await saver.save(draft)
    }

    @Test func rememberedEndsLeaveTheFilesWhole() async throws {
        let moment = try await moment()
        let paths = moment.media.map(\.relativePath)
        try await trimmer.remember(MomentEdits(trim: TimeSpan(start: 1, end: 2)), on: moment)
        #expect(moment.edits.trim == TimeSpan(start: 1, end: 2))
        #expect(Set(moment.media.filter { $0.role == .rearSource || $0.role == .frontSource }.map(\.relativePath)).isSubset(of: Set(paths)))
        #expect(ViewerMoment(moment).video?.timing.timeline.duration == 1)
    }

    @Test func moviesPlayOnlyTheKeptSeconds() async throws {
        let moment = try await moment()
        try await trimmer.remember(MomentEdits(trim: TimeSpan(start: 1, end: 2.5)), on: moment)
        let project = MovieProject(title: "Week", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
        container.mainContext.insert(project)
        container.mainContext.insert(MovieClip(project: project, moment: moment, position: 0))
        try container.mainContext.save()
        let clip = try #require(MoviePlan(project, store: store).clips.first)
        guard case .video(let start, _, _) = clip.media else { Issue.record("not a video"); return }
        #expect(start == 1 && abs(clip.duration - 1.5) < 0.01)
    }

    /// N23 (SM03): a Slow-mo clip's slow part plays 4 times slower in a movie and counts at that length.
    @Test func moviesPlayTheSlowPartSlowly() async throws {
        let moment = try await moment()
        try await trimmer.remember(MomentEdits(frameRate: 120, slowPart: TimeSpan(start: 1, end: 2)), on: moment)
        let project = MovieProject(title: "Slow", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
        container.mainContext.insert(project)
        container.mainContext.insert(MovieClip(project: project, moment: moment, position: 0))
        MovieStore.adoptPieces(of: moment, into: project, in: container.mainContext)
        try container.mainContext.save()
        let plan = MoviePlan(project, store: store)
        let clip = try #require(plan.clips.first)
        #expect(clip.slow == TimeSpan(start: 1, end: 2) && clip.slowFactor == 4)
        // The sticker from 0.5 s to 2.5 s lasts through the slowed second: 0.5 s, 4 s, 0.5 s.
        let sticker = try #require(plan.placedOverlays.first)
        #expect(abs(sticker.start - 0.5) < 0.01 && abs(sticker.duration - 5) < 0.01)
        // The recording is a touch longer than its 3 s: the slow second adds 3 more.
        #expect(abs(clip.duration - clip.sourceLength - 3) < 0.01)
        let composed = try await MovieComposer.compose(plan, renderSize: CGSize(width: 360, height: 640))
        #expect(abs(composed.asset.duration.seconds - clip.duration) < 0.05)
    }

    @Test func aDayOfOneSecondKeepsItsSecondInsideTheKeptPart() async throws {
        let moment = try await moment()
        try await trimmer.remember(MomentEdits(trim: TimeSpan(start: 1.5, end: 3)), on: moment)
        let project = MovieProject(title: "Days", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
        container.mainContext.insert(project)
        let clip = MovieClip(project: project, moment: moment, position: 0)
        clip.trimStart = 0
        clip.trimEnd = 1
        container.mainContext.insert(clip)
        try container.mainContext.save()
        let planned = try #require(MoviePlan(project, store: store).clips.first)
        guard case .video(let start, _, _) = planned.media else { Issue.record("not a video"); return }
        #expect(start == 1.5 && abs(planned.duration - 1) < 0.01)
    }

    @Test func aSelfieWithNothingLeftInTheKeptSecondsGoesWithThem() async throws {
        let moment = try await moment()
        let main = try #require(MomentTrimmer.main(of: moment))
        let selfie = try #require(moment.media.first { ($0.role == .rearSource || $0.role == .frontSource) && $0.id != main.id })
        let selfiePath = selfie.relativePath
        try await trimmer.cut(moment, to: MomentEdits(trim: TimeSpan(start: 0, end: 1), selfieTrim: TimeSpan(start: 2, end: 3)))
        #expect(!moment.media.contains { ($0.role == .rearSource || $0.role == .frontSource) && $0.id != main.id })
        #expect(moment.pipLayout == nil && !store.fileExists(selfiePath))
        #expect(moment.media.contains { $0.role == .thumbnail })
    }

    @Test func cuttingKeepsOnlyTheSecondsAndMovesWhatWasTimed() async throws {
        let moment = try await moment()
        let main = try #require(MomentTrimmer.main(of: moment))
        let oldPath = main.relativePath
        let project = MovieProject(title: "Week", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
        container.mainContext.insert(project)
        let clip = MovieClip(project: project, moment: moment, position: 0)
        clip.trimStart = 1.5
        clip.trimEnd = 2.5
        container.mainContext.insert(clip)
        // A day's second wholly before the cut keeps its second; a camera piece in the movie moves with the picture.
        let early = MovieClip(project: project, moment: moment, position: 1)
        early.trimStart = 0
        early.trimEnd = 0.5
        container.mainContext.insert(early)
        let riding = MovieOverlay(project: project, kind: .sticker, start: 1.5, duration: 1)
        riding.momentID = moment.id
        container.mainContext.insert(riding)
        try container.mainContext.save()

        try await trimmer.cut(moment, to: MomentEdits(trim: TimeSpan(start: 1, end: 2.8), look: VideoLook(kind: .warm)))
        #expect(early.trimStart == 0 && abs((early.trimEnd ?? 0) - 0.5) < 0.01)
        #expect(abs(riding.start - 0.5) < 0.01 && abs(riding.duration - 1) < 0.01)

        #expect(main.relativePath != oldPath && !store.fileExists(oldPath) && store.fileExists(main.relativePath))
        #expect(try store.verify(main.relativePath, checksum: main.checksum))
        let length = try await AVURLAsset(url: try store.url(for: main.relativePath)).load(.duration).seconds
        #expect(abs(length - 1.8) < 0.2)
        #expect(abs((main.duration ?? 0) - length) < 0.01)
        #expect(moment.edits == MomentEdits(look: VideoLook(kind: .warm)), "the ends are in the files now; the look stays")
        let piece = try #require(moment.pieces.first)
        #expect(piece.start == 0 && abs(piece.end - 1.5) < 0.01)
        #expect(clip.trimStart == 0.5 && abs((clip.trimEnd ?? 0) - 1.5) < 0.01)
        let selfie = try #require(moment.media.first { ($0.role == .rearSource || $0.role == .frontSource) && $0.id != main.id })
        #expect(abs(selfie.startOffset ?? -1) < 0.01 && store.fileExists(selfie.relativePath))
        #expect(moment.media.contains { $0.role == .thumbnail })
    }

    /// A slow part cut away whole doesn't come back as the middle half of what's left.
    @Test func aSlowPartCutAwayLeavesTheVideoAtItsSpeed() async throws {
        let moment = try await moment()
        try await trimmer.cut(moment, to: MomentEdits(trim: TimeSpan(start: 1, end: 2.8), frameRate: 240, slowPart: TimeSpan(start: 0, end: 0.8)))
        #expect(moment.edits.frameRate == nil && moment.edits.slowPart == nil)
    }
}
