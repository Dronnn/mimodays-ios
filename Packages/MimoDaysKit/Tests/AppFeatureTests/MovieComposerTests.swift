@preconcurrency import AVFoundation
@testable import AppFeature
@testable import Core
import CoreImage
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// 11.7 A project plays as one movie: clips back to back, the picture fitted to the movie's shape, the selfie window
/// on the movie's frame, captions, fades, clip sound and voice notes.
@MainActor
struct MovieComposerTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let now = Date(timeIntervalSince1970: 1_794_398_400) // Nov 11, 2026, noon UTC

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "MovieComposer-\(UUID().uuidString)"))
    }

    private var context: ModelContext { container.mainContext }
    private var movies: MovieStore { MovieStore(context: context, store: store, now: { [now] in now }) }
    private let portrait = MovieAspectRatio.portrait9x16.renderSize(.p720)

    /// Simulated-camera moments, both cameras; `videos` indexes are 1 s videos.
    private func save(_ count: Int, videos: Set<Int> = [], format: CaptureFormat = .portrait) async throws -> [UUID] {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        // 16:9 is recorded with the phone sideways.
        if format == .landscape { await engine.setCaptureHold(.landscapeLeft) }
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        var ids: [UUID] = []
        for index in 0..<count {
            let media: CaptureResult.Media = videos.contains(index)
                ? .video(try await engine.record(limit: .seconds(1)))
                : .photo(try await engine.capturePhoto(flash: .off, silent: true))
            var capture = CaptureResult(media: media, window: .init(), capturedAt: CaptureTime(instant: now, timeZone: .gmt))
            capture.format = format
            let draft = MomentDraft(
                capture: capture, caption: "",
                window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
                promptID: nil
            )
            ids.append(try await saver.save(draft).id)
        }
        return ids
    }

    private func project(_ ids: [UUID], shape: MovieAspectRatio = .portrait9x16, fit: MovieFit = .fill) throws -> MovieProject {
        try movies.create(title: "Test", source: MovieSourceRule(kind: .selection), length: .full, aspectRatio: shape, fit: fit, momentIDs: ids)
    }

    private func frame(_ composed: MovieComposer.Composed, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: composed.asset)
        generator.videoComposition = composed.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// RGB at a point counted from the top left.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    private func brightness(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
        let p = pixel(image, x, y)
        return max(p.r, p.g, p.b)
    }

    // MARK: Layout

    @Test func fillCoversTheFrameAndShowAllFitsInside() {
        let canvas = CGSize(width: 1920, height: 1080)
        let source = CGSize(width: 900, height: 1200)
        #expect(MovieComposer.pictureRect(source: source, canvas: canvas, fit: .fill) == CGRect(x: 0, y: -740, width: 1920, height: 2560))
        #expect(MovieComposer.pictureRect(source: source, canvas: canvas, fit: .showAll) == CGRect(x: 555, y: 0, width: 810, height: 1080))
    }

    @Test func theWindowSitsWhereF07SaysAndStaysInsideTheFrame() throws {
        let canvas = CGSize(width: 1080, height: 1920)
        let picture = CGRect(origin: .zero, size: canvas)
        let margin = 1080 * MovieComposer.marginScale
        let right = try #require(MovieComposer.windowRect(window: nil, placement: .topRight, picture: picture, canvas: canvas))
        #expect(abs(right.maxX - (1080 - margin)) < 0.01 && abs(right.minY - margin) < 0.01)
        #expect(abs(right.width - 1080 * 112 / 402) < 0.01)
        let bottom = try #require(MovieComposer.windowRect(window: nil, placement: .bottom, picture: picture, canvas: canvas))
        #expect(abs(bottom.maxY - (1920 - margin)) < 0.01 && abs(bottom.maxX - (1080 - margin)) < 0.01)
        #expect(MovieComposer.windowRect(window: nil, placement: .hidden, picture: picture, canvas: canvas) == nil)
        // Recorded in the top right corner of a picture that Fill pushes past the frame: kept inside it.
        let wide = CGSize(width: 1920, height: 1080)
        let filled = MovieComposer.pictureRect(source: CGSize(width: 900, height: 1200), canvas: wide, fit: .fill)
        let kept = try #require(MovieComposer.windowRect(window: PiPLayout(centerX: 0.8, centerY: 0.1, scale: 0.28), placement: nil, picture: filled, canvas: wide))
        #expect(kept.minY >= 1080 * MovieComposer.marginScale - 0.01)
        #expect(kept.maxX <= 1920 - 1080 * MovieComposer.marginScale + 0.01)
    }

    @Test func aLateSelfieStartsLaterAndAnEarlyOneIsTrimmed() throws {
        let late = try #require(MovieComposer.selfiePart(mainStart: 0, length: 2, offset: 0.5, selfieLength: 3))
        #expect(late.0.start.seconds == 0 && abs(late.0.duration.seconds - 1.5) < 0.01 && abs(late.1.seconds - 0.5) < 0.01)
        let early = try #require(MovieComposer.selfiePart(mainStart: 1, length: 2, offset: -0.5, selfieLength: 4))
        #expect(abs(early.0.start.seconds - 1.5) < 0.01 && abs(early.0.duration.seconds - 2) < 0.01 && early.1.seconds == 0)
        #expect(MovieComposer.selfiePart(mainStart: 0, length: 1, offset: 2, selfieLength: 3) == nil)
        // N13: only the selfie's own seconds.
        let own = try #require(MovieComposer.selfiePart(mainStart: 0, length: 3, offset: 0, selfieLength: 3, span: TimeSpan(start: 1, end: 2)))
        #expect(own.0.start.seconds == 1 && own.0.duration.seconds == 1 && own.1.seconds == 1)
    }

    // MARK: Plan

    @Test func thePlanTimesPhotosAndVideosAndCaptionsThem() async throws {
        let ids = try await save(3, videos: [1])
        let project = try project(ids)
        try #require(project.orderedClips.count == 3)
        project.showsPlaces = false
        project.orderedClips[2].clipAudio = .muted
        let plan = MoviePlan(project, store: store)
        try #require(plan.clips.map(\.momentID) == ids)
        #expect(plan.clips[0].duration == MovieSelection.photoSeconds)
        #expect(plan.clips[1].duration > 0.9 && plan.clips[1].duration < 1.2, "the 1 s video at 10 fps: \(plan.clips[1].duration)")
        #expect(plan.clips[0].caption == "Wed, Nov 11")
        #expect(plan.title == "Test")
        #expect(plan.clips[0].selfieURL != nil && plan.clips[0].window != nil)
        #expect(!plan.clips[2].soundOn)

        let moment = try #require(project.orderedClips[0].moment)
        moment.deletedAt = now
        #expect(MoviePlan(project, store: store).clips.map(\.momentID) == Array(ids.dropFirst()))
    }

    /// P8.11: a written moment plays as a paper card with the start of its words and the date line.
    @Test func aWrittenMomentIsAPaperCard() async throws {
        let ids = try await save(1)
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        let written = try saver.saveText(TextMomentDraft(capturedAt: CaptureTime(instant: now, timeZone: .gmt), body: "Rain all day\nand tea"))
        let project = try project(ids + [written.id])
        project.showsPlaces = false
        let plan = MoviePlan(project, store: store)
        let card = try #require(plan.clips.last)
        #expect(card.momentID == written.id)
        #expect(card.media == .card(text: "Rain all day and tea", look: .paper))
        #expect(card.caption == "Wed, Nov 11" && card.duration == MovieSelection.photoSeconds && !card.soundOn)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        #expect(abs(composed.asset.duration.seconds - plan.duration) < 0.01)
    }

    /// P3c: a mood alone plays as its own card: its face and name over the few words, on paper of its colour.
    @Test func aMoodAloneIsAMoodCard() async throws {
        let ids = try await save(1)
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        var draft = TextMomentDraft(capturedAt: CaptureTime(instant: now, timeZone: .gmt), caption: "Long walk")
        draft.mood = .calm
        let mood = try saver.saveText(draft)
        let project = try project(ids + [mood.id])
        let plan = MoviePlan(project, store: store)
        let card = try #require(plan.clips.last)
        #expect(card.momentID == mood.id && card.duration == MovieSelection.photoSeconds)
        #expect(card.media == .card(text: "Long walk", look: .paper, mood: MoviePlan.Clip.MoodCard(face: .calm, name: "Calm")))
        let image = try #require(MovieComposer.cardImage("Long walk", look: .paper, mood: MoviePlan.Clip.MoodCard(face: .calm, name: "Calm"), still: nil, canvas: portrait))
        #expect(image.extent.size == portrait)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        #expect(abs(composed.asset.duration.seconds - plan.duration) < 0.01)
    }

    /// P8.6: a Live Photo plays its motion, without a window; with the motion gone, its still.
    @Test func aLivePhotoPlaysItsMotion() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let clip = try await engine.record(limit: .seconds(1))
        if let selfie = clip.selfieURL { try? FileManager.default.removeItem(at: selfie) }
        let still = try await engine.capturePhoto(flash: .off, silent: true)
        if let selfie = still.selfieURL { try? FileManager.default.removeItem(at: selfie) }
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        let moment = try await saver.save(MomentDraft(
            capture: CaptureResult(
                media: .photo(CapturedPhoto(mainURL: still.mainURL, mainPosition: .back, selfieURL: nil, motionURL: clip.mainURL)),
                window: nil, capturedAt: CaptureTime(instant: now, timeZone: .gmt)
            ),
            caption: "", window: nil, promptID: nil, origin: .imported
        ))
        let motion = try #require(moment.livePhotoMotion)
        #expect(moment.movieVideoDuration == motion.duration)
        let project = try project([moment.id])
        let plan = MoviePlan(project, store: store)
        let planned = try #require(plan.clips.first)
        #expect(planned.mainURL == (try store.url(for: motion.relativePath)))
        #expect(planned.selfieURL == nil && planned.window == nil)
        #expect(planned.duration > 0.9 && planned.duration < 1.2)
        if case .video = planned.media {} else { Issue.record("the motion plays as video") }
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        #expect(abs(composed.asset.duration.seconds - plan.duration) < 0.01)

        try store.remove(motion.relativePath)
        let fallback = try #require(MoviePlan(project, store: store).clips.first)
        #expect(fallback.media == .photo && fallback.duration == MovieSelection.photoSeconds)
    }

    // MARK: Composition

    @Test func theMoviePlaysEveryClipInTurnAtItsShape() async throws {
        let ids = try await save(3, videos: [1])
        let plan = MoviePlan(try project(ids), store: store)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        #expect(abs(composed.asset.duration.seconds - plan.duration) < 0.01)
        // Main stream and the video's selfie stream; no sound anywhere.
        #expect(composed.asset.tracks(withMediaType: .video).count == 2)
        #expect(composed.asset.tracks(withMediaType: .audio).isEmpty)

        let photo = try await frame(composed, at: 1)
        #expect(photo.width == 720 && photo.height == 1280)
        let warm = pixel(photo, 100, 1000)
        #expect(warm.r > 150 && warm.r > warm.b, "the rear photo fills the frame: \(warm)")
        let video = try await frame(composed, at: 2.5 + 0.5)
        #expect(brightness(video, 100, 1000) > 100, "the video's frames are drawn")
    }

    /// N11: in "One second per day" a video shorter than a second still gets its whole second: it plays, then its last
    /// frame holds (`OneSecondPerDay.beat`), instead of the day running short.
    @Test func aShortVideoHoldsItsLastFrameForTheRestOfItsSecond() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        let capture = CaptureResult(
            media: .video(try await engine.record(limit: .milliseconds(400))), window: .init(), capturedAt: CaptureTime(instant: now, timeZone: .gmt)
        )
        let moment = try await saver.save(MomentDraft(capture: capture, caption: "", window: nil, promptID: nil))
        let day = moment.localDay
        let days = try MoviesModel.oneSecondDays(in: context, store: store, days: day...day)
        let project = try movies.createOneSecond(title: "Day", period: day...day, days: days, aspectRatio: .portrait9x16, fit: .fill)
        let plan = MoviePlan(project, store: store)
        #expect(plan.clips.map(\.duration) == [OneSecondPerDay.seconds])
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        #expect(abs(composed.asset.duration.seconds - 1) < 0.01)
        let main = try #require(composed.asset.tracks(withMediaType: .video).first as? AVCompositionTrack)
        let played = try #require(main.segments.first { !$0.isEmpty })
        #expect(played.timeMapping.source.duration == played.timeMapping.target.duration, "it plays at its own speed")
        // The simulated camera writes half a second at least, and a frame more.
        #expect(played.timeMapping.target.duration.seconds < 0.8, "\(played.timeMapping.target.duration.seconds)")
        let held = try #require(main.segments.last)
        // A millisecond before the end: only the frame on screen there, at any frame rate.
        #expect(held.timeMapping.target.end.seconds > 0.99 && held.timeMapping.source.duration == MovieComposer.heldSlice, "then one frame holds")
        let playing = brightness(try await frame(composed, at: 0.2), 360, 900)
        let holding = brightness(try await frame(composed, at: 0.9), 360, 900)
        #expect(holding > 20 && abs(holding - playing) < 60, "the held frame shows, not black: \(playing) then \(holding)")
    }

    /// Codex review: a day trimmed shorter than its second plays only its trim, sound too, then holds; the selfie holds
    /// with it instead of leaving.
    @Test func aTrimmedDayPlaysItsTrimThenHoldsBothCameras() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        let capture = CaptureResult(
            media: .video(try await engine.record(limit: .milliseconds(1500))), window: .init(), capturedAt: CaptureTime(instant: now, timeZone: .gmt)
        )
        let window = SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536))
        let moment = try await saver.save(MomentDraft(capture: capture, caption: "", window: window, promptID: nil))
        let day = moment.localDay
        let days = try MoviesModel.oneSecondDays(in: context, store: store, days: day...day)
        let project = try movies.createOneSecond(title: "Day", period: day...day, days: days, aspectRatio: .portrait9x16, fit: .fill)
        project.orderedClips[0].trimStart = 0
        project.orderedClips[0].trimEnd = 0.3
        let plan = MoviePlan(project, store: store)
        #expect(plan.clips.map(\.duration) == [OneSecondPerDay.seconds] && plan.clips.first?.shown == 0.3)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        #expect(abs(composed.asset.duration.seconds - 1) < 0.01)
        let tracks = composed.asset.tracks(withMediaType: .video).compactMap { $0 as? AVCompositionTrack }
        let main = try #require(tracks.first)
        let played = try #require(main.segments.first { !$0.isEmpty })
        #expect(abs(played.timeMapping.target.duration.seconds - 0.3) < 0.01, "\(played.timeMapping.target.duration.seconds)")
        #expect((main.segments.last?.timeMapping.target.end.seconds ?? 0) > 0.99)
        let selfie = try #require(tracks.dropFirst().first { $0.segments.contains { !$0.isEmpty } }, "the recording has a selfie")
        #expect((selfie.segments.last?.timeMapping.target.end.seconds ?? 0) > 0.99, "the selfie holds with it")
        for audio in composed.asset.tracks(withMediaType: .audio).compactMap({ $0 as? AVCompositionTrack }) {
            #expect(audio.segments.filter { !$0.isEmpty }.allSatisfy { $0.timeMapping.target.end.seconds < 0.31 }, "no sound past the trim")
        }
    }

    @Test func aFadeDipsThroughBlack() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        project.orderedClips[1].transition = .fade
        let composed = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait)
        let full = brightness(try await frame(composed, at: 1), 360, 900)
        let fading = brightness(try await frame(composed, at: 2.5 - MovieComposer.fadeSeconds / 2), 360, 900)
        let cut = brightness(try await frame(composed, at: 2.5), 360, 900)
        let after = brightness(try await frame(composed, at: 2.5 + 0.6), 360, 900)
        #expect(cut < 20, "black at the cut")
        #expect(fading > cut && fading < full, "half way out: \(fading) of \(full)")
        #expect(after > 150)
    }

    @Test func showAllLeavesBarsWhereFillCrops() async throws {
        let ids = try await save(1)
        let wide = MovieAspectRatio.landscape16x9.renderSize(.p720)
        let fitted = try await MovieComposer.compose(MoviePlan(try project(ids, shape: .landscape16x9, fit: .showAll), store: store), renderSize: wide)
        #expect(brightness(try await frame(fitted, at: 1), 20, 360) < 10)
        let filled = try await MovieComposer.compose(MoviePlan(try project(ids, shape: .landscape16x9, fit: .fill), store: store), renderSize: wide)
        #expect(brightness(try await frame(filled, at: 1), 20, 360) > 100)
    }

    @Test func aHiddenWindowLeavesThePictureAlone() async throws {
        let ids = try await save(1)
        let project = try project(ids)
        let shown = try await frame(try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait), at: 1)
        project.orderedClips[0].selfiePlacement = .topLeft
        let moved = try await frame(try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait), at: 1)
        project.orderedClips[0].selfiePlacement = .hidden
        let hidden = try await frame(try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait), at: 1)
        // The top-left corner area: the window's cream frame and mint selfie only once it's moved there.
        let spot = (x: 110, y: 160)
        let mint = pixel(moved, spot.x, spot.y)
        #expect(mint.g > mint.r, "the selfie window is top left: \(mint)")
        #expect(pixel(hidden, spot.x, spot.y) == pixel(shown, spot.x, spot.y), "recorded top right: nothing top left")
        let warm = pixel(hidden, spot.x, spot.y)
        #expect(warm.r > warm.g)
    }

    @Test func theTitleIsOnTheFirstClipAndTheLevelsAndMusicFollowF09() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        project.voiceNoteLevel = 0.5
        let voiceFile = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        try #require(project.orderedClips[1].moment).voiceNotes.append(MomentVoiceNote(relativePath: voiceFile.relativePath, duration: 2, recordedAt: now))
        project.orderedClips[1].includesVoiceNote = true
        let song = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        project.audioTracks.append(MovieAudioTrack(kind: .soundtrack, relativePath: song.relativePath, gain: 0.8))
        let composed = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait)
        let instructions = composed.videoComposition.instructions.compactMap { $0 as? MovieClipInstruction }
        #expect(instructions.map(\.title) == ["Test", nil])

        let parameters = composed.audioMix.inputParameters
        #expect(parameters.count == 2, "voice notes and music")
        var start: Float = -1
        var end: Float = -1
        var range = CMTimeRange.zero
        let voice = try #require(parameters.first { $0.trackID == composed.asset.tracks(withMediaType: .audio).first?.trackID })
        #expect(voice.getVolumeRamp(for: .zero, startVolume: &start, endVolume: &end, timeRange: &range) && start == 0.5)
        let music = try #require(parameters.last)
        #expect(music.getVolumeRamp(for: .zero, startVolume: &start, endVolume: &end, timeRange: &range))
        #expect(start == 0 && end == 0.8, "fades in")
        #expect(music.getVolumeRamp(for: CMTime(seconds: 1.9, preferredTimescale: 600), startVolume: &start, endVolume: &end, timeRange: &range))
        #expect(start == 0.8 && end == 0 && abs(range.end.seconds - 2) < 0.05, "fades out where the 2 s song ends")

        project.showsTitle = false
        let untitled = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait)
        let titles = untitled.videoComposition.instructions.compactMap { ($0 as? MovieClipInstruction)?.title }
        #expect(titles.isEmpty)
    }

    /// F09: the person's voice over the movie plays from the start at its level, without music's fades.
    @Test func theVoiceOverTheMoviePlaysAtItsLevelWithoutFades() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        let voice = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        project.audioTracks.append(MovieAudioTrack(kind: .voiceover, relativePath: voice.relativePath, gain: 0.6))
        let plan = MoviePlan(project, store: store)
        #expect(plan.music == [MoviePlan.Music(url: try store.url(for: voice.relativePath), gain: 0.6, fades: false)])
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        let track = try #require(composed.asset.tracks(withMediaType: .audio).first)
        #expect(composed.asset.tracks(withMediaType: .audio).count == 1, "photos only: the voice is the sound")
        #expect(track.segments.first { !$0.isEmpty }?.timeMapping.target.start == .zero)
        let parameters = try #require(composed.audioMix.inputParameters.first { $0.trackID == track.trackID })
        var start: Float = -1
        var end: Float = -1
        var range = CMTimeRange.zero
        for seconds in [0, 1.9] {
            #expect(parameters.getVolumeRamp(for: CMTime(seconds: seconds, preferredTimescale: 600), startVolume: &start, endVolume: &end, timeRange: &range))
            #expect(start == 0.6 && end == 0.6, "no fade at \(seconds) s")
        }
    }

    /// N29: two music pieces and a voice play at once, each on its own track from where it starts, none replacing another.
    @Test func everyPieceOfMusicAndVoicePlaysFromItsOwnStart() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        let voice = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        let song = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        project.audioTracks.append(MovieAudioTrack(kind: .soundtrack, relativePath: song.relativePath, startOffset: 1, gain: 0.5))
        project.audioTracks.append(MovieAudioTrack(kind: .voiceover, relativePath: voice.relativePath, startOffset: 0.5, gain: 0.6))
        project.audioTracks.append(MovieAudioTrack(kind: .soundtrack, relativePath: song.relativePath, startOffset: 0, gain: 0.4))
        let plan = MoviePlan(project, store: store)
        #expect(plan.music.map(\.start) == [0, 0.5, 1], "in the order they start")
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        let tracks = composed.asset.tracks(withMediaType: .audio)
        #expect(tracks.count == 3, "photos only: one track per piece")
        let starts = tracks.compactMap { $0.segments.first { !$0.isEmpty }?.timeMapping.target.start.seconds }.sorted()
        #expect(starts.count == 3 && abs(starts[0]) < 0.01 && abs(starts[1] - 0.5) < 0.01 && abs(starts[2] - 1) < 0.01)
        #expect(composed.audioMix.inputParameters.count == 3)
    }

    /// F09: a voice whose microphone started part way into the movie plays from there, and stops with the movie.
    @Test func theVoicePlaysFromWhereItWasRecorded() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        let voice = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        project.audioTracks.append(MovieAudioTrack(kind: .voiceover, relativePath: voice.relativePath, startOffset: 0.5))
        let plan = MoviePlan(project, store: store)
        #expect(plan.music.first?.start == 0.5)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        let track = try #require(composed.asset.tracks(withMediaType: .audio).first)
        let segment = try #require(track.segments.first { !$0.isEmpty })
        #expect(abs(segment.timeMapping.target.start.seconds - 0.5) < 0.01)
        #expect(segment.timeMapping.target.end.seconds <= plan.duration + 0.01)
    }

    /// The 2 s fixture clip with the 2 s voice fixture as its own sound, like a video recorded with the microphone.
    private func clipWithSound() async throws -> URL {
        let composition = AVMutableComposition()
        let picture = AVURLAsset(url: Fixture.clip.url)
        let sound = AVURLAsset(url: Fixture.voiceNote.url)
        let video = try #require(try await picture.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await sound.loadTracks(withMediaType: .audio).first)
        let range = try await video.load(.timeRange)
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(range, of: video, at: .zero)
        let audioRange = CMTimeRange(start: .zero, duration: CMTimeMinimum(range.duration, try await audio.load(.timeRange).duration))
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(audioRange, of: audio, at: .zero)
        let url = FileManager.default.temporaryDirectory.appending(path: "sound-\(UUID().uuidString).mov")
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: url, as: .mov)
        return url
    }

    /// Doc 01 §17: a clip's sound stays with its picture. Tolerance: one frame at 30 fps (33 ms), for every clip,
    /// after photos and other clips before it.
    @Test func aClipsSoundStaysWithItsPicture() async throws {
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        var ids: [UUID] = []
        for index in 0..<3 {
            let media: CaptureResult.Media
            if index == 1 {
                let engine = SimulatedCaptureEngine()
                _ = await engine.start()
                media = .photo(try await engine.capturePhoto(flash: .off, silent: true))
            } else {
                media = .video(CapturedVideo(mainURL: try await clipWithSound(), mainPosition: .back, selfieURL: nil, duration: 2, selfieOffset: 0, hasAudio: true))
            }
            let capture = CaptureResult(media: media, window: .init(), capturedAt: CaptureTime(instant: now.addingTimeInterval(Double(index)), timeZone: .gmt))
            ids.append(try await saver.save(MomentDraft(capture: capture, caption: "", window: nil, promptID: nil)).id)
        }
        let plan = MoviePlan(try project(ids), store: store)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        let frame = 1.0 / 30
        // The sound as a clip carries it (AAC in a .mov runs a little short of the voice file's 2 s).
        let probe = try await clipWithSound()
        defer { try? FileManager.default.removeItem(at: probe) }
        let soundTrack = try #require(try await AVURLAsset(url: probe).loadTracks(withMediaType: .audio).first)
        let soundLength = try await soundTrack.load(.timeRange).duration.seconds
        let main = try #require(composed.asset.tracks(withMediaType: .video).first)
        let sound = try #require(composed.asset.tracks(withMediaType: .audio).first)
        var start = 0.0
        var checked = 0
        for clip in plan.clips {
            defer { start += clip.duration }
            guard case .video = clip.media else { continue }
            let picture = try #require(main.segments.first { !$0.isEmpty && abs($0.timeMapping.target.start.seconds - start) < frame })
            let audio = try #require(sound.segments.first { !$0.isEmpty && abs($0.timeMapping.target.start.seconds - start) < frame })
            #expect(abs(audio.timeMapping.target.start.seconds - picture.timeMapping.target.start.seconds) < frame)
            #expect(abs(audio.timeMapping.source.start.seconds - picture.timeMapping.source.start.seconds) < frame)
            // All of the sound plays (this one is 1.9 s, its picture 2 s), and never past its picture.
            let expected = min(soundLength, picture.timeMapping.target.duration.seconds)
            #expect(abs(audio.timeMapping.target.duration.seconds - expected) < frame, "\(audio.timeMapping.target.duration.seconds) vs \(expected) (sound \(soundLength))")
            #expect(audio.timeMapping.target.end.seconds <= picture.timeMapping.target.end.seconds + frame)
            checked += 1
        }
        #expect(checked == 2)
    }

    /// Doc 01 §17: a voice note stays out of a movie until it's turned on for its clip.
    @Test func aNewClipLeavesItsVoiceNoteOut() async throws {
        let ids = try await save(1)
        let project = try project(ids)
        let file = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        try #require(project.orderedClips[0].moment).voiceNotes.append(MomentVoiceNote(relativePath: file.relativePath, duration: 2, recordedAt: now))
        #expect(MoviePlan(project, store: store).clips.allSatisfy { $0.voiceURL == nil })
    }

    @Test func aVoiceNotePlaysWithItsClipAndTheMovieExports() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        let file = try store.store(copyOf: Fixture.voiceNote.url, in: .originals, fileExtension: "m4a")
        try #require(project.orderedClips[0].moment).voiceNotes.append(MomentVoiceNote(relativePath: file.relativePath, duration: 2, recordedAt: now))
        project.orderedClips[0].includesVoiceNote = true
        let composed = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait)
        let voice = try #require(composed.asset.tracks(withMediaType: .audio).first)
        let segment = try #require(voice.segments.first { !$0.isEmpty })
        #expect(segment.timeMapping.target.start == .zero)
        #expect(abs(segment.timeMapping.target.duration.seconds - 2) < 0.05)

        let url = FileManager.default.temporaryDirectory.appending(path: "movie-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try #require(AVAssetExportSession(asset: composed.asset, presetName: AVAssetExportPresetHighestQuality))
        session.videoComposition = composed.videoComposition
        session.audioMix = composed.audioMix
        try await session.export(to: url, as: .mp4)
        let movie = AVURLAsset(url: url)
        #expect(abs(try await movie.load(.duration).seconds - 5) < 0.1)
        let track = try #require(try await movie.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == portrait)
        #expect(try await movie.loadTracks(withMediaType: .audio).count == 1)
    }

    // MARK: Editor (U50-U55)

    /// A card between two photos, by its shared position.
    private func carded(_ ids: [UUID], look: TextCardLook) throws -> MovieProject {
        let project = try project(ids)
        project.orderedClips[1].position = 2
        context.insert(MovieTextCard(project: project, position: 1, text: "The long way home", look: look, duration: 3))
        return project
    }

    /// A card is drawn when the compositor first needs it, and only the two drawn last stay in memory (32 MB each at 4K).
    @Test func cardsAreDrawnWhenNeededAndOnlyTwoAreKept() async throws {
        let pool = CardRaster.Pool()
        let rasters = (0..<3).map { _ in CardRaster(pool: pool) { CIImage(color: .red) } }
        #expect(rasters.allSatisfy { !$0.isDrawn })
        for raster in rasters { #expect(raster.image != nil) }
        #expect(rasters.map(\.isDrawn) == [false, true, true])
        _ = rasters[0].image
        #expect(rasters.map(\.isDrawn) == [true, false, true])
        // A drawn card and its pool go with the movie: they don't keep each other.
        weak var gone: CardRaster?
        do {
            let raster = CardRaster(pool: CardRaster.Pool()) { CIImage(color: .red) }
            _ = raster.image
            gone = raster
        }
        #expect(gone == nil)

        let ids = try await save(2)
        let composed = try await MovieComposer.compose(MoviePlan(try carded(ids, look: .paper), store: store), renderSize: portrait)
        let card = try #require(composed.videoComposition.instructions.compactMap { $0 as? MovieClipInstruction }.first { $0.clip.isCard })
        #expect(card.card != nil)
    }

    @Test func aTextCardPlaysInItsPlaceOnPaperOrPlum() async throws {
        let ids = try await save(2)
        let paper = MoviePlan(try carded(ids, look: .paper), store: store)
        #expect(paper.clips.map(\.isCard) == [false, true, false])
        #expect(paper.clips[1].duration == 3)
        #expect(abs(paper.duration - (2 * MovieSelection.photoSeconds + 3)) < 0.01)
        let composed = try await MovieComposer.compose(paper, renderSize: portrait)
        let titles = composed.videoComposition.instructions.compactMap { $0 as? MovieClipInstruction }.map(\.title)
        #expect(titles == ["Test", nil, nil])

        // A card first: the title waits for the first clip instead of covering the card's words.
        let first = try project(try await save(1))
        context.insert(MovieTextCard(project: first, position: -1, text: "Hello", look: .plum))
        let opened = try await MovieComposer.compose(MoviePlan(first, store: store), renderSize: portrait)
        #expect(opened.videoComposition.instructions.compactMap { ($0 as? MovieClipInstruction)?.title } == ["Test"])
        #expect(opened.videoComposition.instructions.compactMap { $0 as? MovieClipInstruction }.first?.card != nil)
        let corner = pixel(try await frame(composed, at: 2.5 + 1.5), 20, 20)
        #expect(abs(corner.r - 0xF3) < 8 && abs(corner.g - 0xE8) < 8 && abs(corner.b - 0xDE) < 8, "paper: \(corner)")

        let ids2 = try await save(2)
        let plum = try await MovieComposer.compose(MoviePlan(try carded(ids2, look: .plum), store: store), renderSize: portrait)
        let dark = pixel(try await frame(plum, at: 2.5 + 1.5), 20, 20)
        #expect(abs(dark.r - 0x4B) < 8 && abs(dark.g - 0x29) < 8 && abs(dark.b - 0x38) < 8, "plum: \(dark)")
    }

    /// N20 (§X7): a sticker shows only in its own seconds, where it was put, turned and grown; the clips it spans each
    /// carry it.
    @Test func aStickerShowsInItsSecondsWhereItWasPut() async throws {
        let project = try project(try await save(2))
        let heart = MovieOverlay(project: project, kind: .sticker, start: 1, duration: 2.5)
        heart.sticker = .heart
        heart.centerX = 0.5
        heart.centerY = 0.5
        heart.scale = 1.5
        heart.rotation = 30
        context.insert(heart)
        let plan = MoviePlan(project, store: store)
        #expect(plan.overlays.map(\.id) == [heart.id])
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        let carried = composed.videoComposition.instructions.compactMap { $0 as? MovieClipInstruction }.map(\.overlays.count)
        #expect(carried == [1, 1], "1-3.5 s spans both 2.5 s clips")
        let centre = (Int(portrait.width / 2), Int(portrait.height / 2))
        let coral = (r: 0xF0, g: 0x6E, b: 0x45)
        func isCoral(_ p: (r: Int, g: Int, b: Int)) -> Bool { abs(p.r - coral.r) < 12 && abs(p.g - coral.g) < 12 && abs(p.b - coral.b) < 12 }
        #expect(!isCoral(pixel(try await frame(composed, at: 0.5), centre.0, centre.1)), "before its start")
        let shown = pixel(try await frame(composed, at: 1.5), centre.0, centre.1)
        #expect(isCoral(shown), "the heart over the middle: \(shown)")
        #expect(isCoral(pixel(try await frame(composed, at: 3), centre.0, centre.1)), "over the second clip too")
        #expect(!isCoral(pixel(try await frame(composed, at: 4), centre.0, centre.1)), "after its end")
    }

    /// N26: confetti falls over the whole frame in its seconds and leaves the picture as it was outside them.
    @Test func confettiFallsOverThePictureInItsSeconds() async throws {
        let ids = try await save(1)
        let plain = try await MovieComposer.compose(MoviePlan(try project(ids), store: store), renderSize: portrait)
        let project = try project(ids)
        context.insert(MovieOverlay(project: project, kind: .confetti, start: 0.5, duration: 1.5))
        let festive = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait)
        func changed(at seconds: Double) async throws -> Int {
            let a = try await frame(plain, at: seconds), b = try await frame(festive, at: seconds)
            var count = 0
            for x in stride(from: 4, to: Int(portrait.width), by: 9) {
                for y in stride(from: 4, to: Int(portrait.height), by: 9) {
                    let p = pixel(a, x, y), q = pixel(b, x, y)
                    if abs(p.r - q.r) + abs(p.g - q.g) + abs(p.b - q.b) > 60 { count += 1 }
                }
            }
            return count
        }
        #expect(try await changed(at: 0.2) == 0)
        #expect(try await changed(at: 1.4) > 5, "paper all over")
        #expect(try await changed(at: 2.3) == 0)
    }

    @Test func atmosphereHoldsThePictureBackThenFadesItIn() async throws {
        let ids = try await save(2)
        let project = try project(ids)
        project.orderedClips[1].transition = .atmosphere
        project.orderedClips[1].atmosphere = MovieAtmosphere(lead: 1)
        let plan = MoviePlan(project, store: store)
        #expect(plan.clips[1].lead == 1)
        #expect(plan.clips[0].lead == nil)
        let composed = try await MovieComposer.compose(plan, renderSize: portrait)
        let start = MovieSelection.photoSeconds
        let held = brightness(try await frame(composed, at: start + 0.5), 100, 1000)
        let fading = brightness(try await frame(composed, at: start + 1 + MovieComposer.atmosphereFade / 2), 100, 1000)
        let shown = brightness(try await frame(composed, at: start + 1 + MovieComposer.atmosphereFade + 0.2), 100, 1000)
        #expect(held < 20, "black while the sound leads: \(held)")
        #expect(fading > held && fading < shown, "half way in: \(fading) of \(shown)")
        #expect(shown > 150)

        // A lead never takes more than half the clip.
        project.orderedClips[1].atmosphere = MovieAtmosphere(lead: 5)
        #expect(MoviePlan(project, store: store).clips[1].lead == MovieSelection.photoSeconds / 2)
        let instruction = try #require(composed.videoComposition.instructions.compactMap { $0 as? MovieClipInstruction }.last)
        #expect(instruction.emergence(at: 0.5) == 0 && instruction.emergence(at: 3) == 1)
    }

    @Test func theCameraLayoutSwapsOrSplitsThePicture() async throws {
        let ids = try await save(1)
        let project = try project(ids)
        func shot(_ layout: ClipCameraLayout?) async throws -> CGImage {
            project.orderedClips[0].cameraLayout = layout
            return try await frame(try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: portrait), at: 1)
        }
        let recorded = pixel(try await shot(nil), 100, 1000)
        #expect(recorded.r > recorded.g, "the rear photo is the picture: \(recorded)")
        for layout in [ClipCameraLayout.swapped, .selfieOnly] {
            let mint = pixel(try await shot(layout), 100, 1000)
            #expect(mint.g > mint.r, "\(layout): the selfie is the picture: \(mint)")
        }
        let split = try await shot(.sideBySide)
        let top = pixel(split, 100, 300)
        let bottom = pixel(split, 100, 1000)
        #expect(top.r > top.g && bottom.g > bottom.r, "rear on top, selfie below: \(top) \(bottom)")

        project.orderedClips[0].selfiePlacement = .hidden
        let hidden = try await shot(nil)
        project.orderedClips[0].selfiePlacement = nil
        let main = try await shot(.mainOnly)
        #expect(pixel(main, 560, 330) == pixel(hidden, 560, 330), "no window where it was recorded")
    }

    /// F.6/F.7: the editor's stage plays the same frames the export writes, on every shape and camera layout, with a
    /// text card and an Atmosphere lead in the movie.
    @Test(arguments: zip(
        [MovieAspectRatio.portrait9x16, .landscape16x9, .square1x1, .portrait9x16, .landscape16x9],
        [ClipCameraLayout.window, .swapped, .sideBySide, .selfieOnly, .mainOnly]
    ))
    func thePreviewIsTheExport(_ shape: MovieAspectRatio, _ layout: ClipCameraLayout) async throws {
        try await expectPreviewIsExport(shape, layout)
    }

    /// The test matrix's moment shapes: square and sideways wide moments, a video clip then a photo, in a movie of
    /// another shape - preview and export agree there too.
    @Test(arguments: zip(
        [CaptureFormat.square, .landscape, .landscape, .square],
        [MovieAspectRatio.portrait9x16, .portrait9x16, .landscape16x9, .square1x1]
    ))
    func thePreviewIsTheExportForEveryMomentShape(_ format: CaptureFormat, _ shape: MovieAspectRatio) async throws {
        let ids = try await save(2, videos: [0], format: format)
        let project = try project(ids, shape: shape)
        project.orderedClips[0].cameraLayout = .swapped
        let size = shape.renderSize(.p720)
        let composed = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: size)
        let end = try await composed.asset.load(.duration).seconds
        try await expectExportMatches(composed, at: [0.5, end - 0.5], "\(format) in \(shape)")
    }

    private func expectPreviewIsExport(_ shape: MovieAspectRatio, _ layout: ClipCameraLayout) async throws {
        let ids = try await save(2)
        let project = try carded(ids, look: .overClip)
        project.aspectRatio = shape
        project.orderedClips[0].cameraLayout = layout
        project.orderedClips[1].transition = .atmosphere
        let size = shape.renderSize(.p720)
        let composed = try await MovieComposer.compose(MoviePlan(project, store: store), renderSize: size)
        let card = MovieSelection.photoSeconds + 1.5
        let lead = MovieSelection.photoSeconds + 3 + 2
        try await expectExportMatches(composed, at: [1.0, card, lead], "\(shape) \(layout)")
    }

    /// Exports `composed` and compares the preview's frames with the file's at `times`.
    private func expectExportMatches(_ composed: MovieComposer.Composed, at times: [Double], _ name: String) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "preview-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try #require(AVAssetExportSession(asset: composed.asset, presetName: AVAssetExportPresetHighestQuality))
        session.videoComposition = composed.videoComposition
        try await session.export(to: url, as: .mp4)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for seconds in times {
            let preview = try await frame(composed, at: seconds)
            let exported = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
            #expect(exported.width == preview.width && exported.height == preview.height)
            for (x, y) in [(0.15, 0.2), (0.5, 0.5), (0.8, 0.8)] {
                let a = pixel(preview, Int(Double(preview.width) * x), Int(Double(preview.height) * y))
                let b = pixel(exported, Int(Double(exported.width) * x), Int(Double(exported.height) * y))
                #expect(abs(a.r - b.r) < 24 && abs(a.g - b.g) < 24 && abs(a.b - b.b) < 24, "\(name) at \(seconds) s (\(x), \(y)): \(a) vs \(b)")
            }
        }
    }
}

/// A voice recorded over the movie keeps to its pictures when a clip it was recorded over breaks later.
struct MovieVoiceAnchorTests {
    private let a = UUID(), b = UUID(), c = UUID()

    private func clip(_ id: UUID, _ seconds: Double) -> MoviePlan.Clip {
        MoviePlan.Clip(
            momentID: id, media: .photo, mainURL: URL(filePath: "/dev/null"), selfieURL: nil, window: nil, placement: nil, layout: nil,
            duration: seconds, transition: .cut, atmosphere: nil, caption: nil, voiceURL: nil, soundOn: true
        )
    }

    private func plan(voiceAt start: Double, recordedOver: Set<UUID>?) -> MoviePlan {
        MoviePlan(
            clips: [clip(a, 2), clip(b, 3), clip(c, 4)], aspectRatio: .portrait9x16, fit: .fill,
            music: [.init(url: URL(filePath: "/dev/null"), gain: 1, fades: false, start: start, recordedOver: recordedOver)]
        )
    }

    @Test func aClipThatBrokeBeforeTheVoiceTakesItsTimeWithIt() {
        let left = plan(voiceAt: 6, recordedOver: [a, b, c]).leavingOut([b])
        #expect(left.clips.map(\.momentID) == [a, c])
        #expect(left.music.first?.start == 3)
    }

    @Test func aVoiceThatStartedInTheBrokenClipStartsWhereItWas() {
        #expect(plan(voiceAt: 3.5, recordedOver: [a, b, c]).leavingOut([b]).music.first?.start == 2)
    }

    @Test func aClipBrokenAlreadyWhenTheVoiceWasRecordedOrAfterItMovesNothing() {
        #expect(plan(voiceAt: 6, recordedOver: [a, c]).leavingOut([b]).music.first?.start == 6)
        #expect(plan(voiceAt: 3, recordedOver: [a, b, c]).leavingOut([c]).music.first?.start == 3)
    }

    @Test func musicAndOlderVoicesStayPut() {
        #expect(plan(voiceAt: 6, recordedOver: nil).leavingOut([a, b]).music.first?.start == 6)
    }

    /// N29: music loud under the first clip, quiet under the second, loud again under the third: it fades in from
    /// silence, glides between the clips' levels and fades out.
    @Test func musicFollowsEachClipsLevel() {
        let t = { (s: Double) in CMTime(seconds: s, preferredTimescale: 600) }
        let clips = [
            MovieComposer.Level(at: t(0), volume: 1, glide: MovieComposer.trackGlide),
            MovieComposer.Level(at: t(4), volume: 0.2, glide: MovieComposer.trackGlide),
            MovieComposer.Level(at: t(8), volume: 1, glide: MovieComposer.trackGlide),
        ]
        let levels = MovieComposer.trackLevels(clips, gain: 0.5, fades: true, over: CMTimeRange(start: .zero, duration: t(12)))
        #expect(levels.map(\.at.seconds) == [0, 0, 4, 8, 10.5])
        #expect(levels.map(\.volume) == [0, 0.5, 0.1, 0.5, 0])
        #expect(levels[2].glide == MovieComposer.trackGlide && levels[4].glide == MovieComposer.musicFadeSeconds)
        // A voice starts and stops at its level; one starting under the second clip takes that clip's.
        let voice = MovieComposer.trackLevels(clips, gain: 1, fades: false, over: CMTimeRange(start: t(5), duration: t(7)))
        #expect(voice.map(\.volume) == [0.2, 1])
        // The last clip starts inside the fade-out after a muted one: it's heard, then fades from its own level.
        let late = [MovieComposer.Level(at: t(0), volume: 0), MovieComposer.Level(at: t(11), volume: 1)]
        let end = MovieComposer.trackLevels(late, gain: 1, fades: true, over: CMTimeRange(start: .zero, duration: t(12)))
        #expect(end.map(\.volume) == [0, 0, 1, 0])
        #expect(end.map(\.at.seconds) == [0, 0, 11, 11.15])
    }
}

/// TX04: a moment's pieces in the movie: in its clip's seconds and on its picture.
struct MoviePiecePlacementTests {
    private let a = UUID(), b = UUID()

    private func video(_ id: UUID, from start: Double, lasts: Double, shown: Double? = nil, picture: CGSize? = nil) -> MoviePlan.Clip {
        var clip = MoviePlan.Clip(
            momentID: id, media: .video(start: start, selfieOffset: 0, hasAudio: false), mainURL: URL(filePath: "/dev/null"), selfieURL: nil,
            window: nil, placement: nil, layout: nil, duration: lasts, transition: .cut, atmosphere: nil, caption: nil, voiceURL: nil, soundOn: true
        )
        clip.shown = shown
        clip.pictureSize = picture
        return clip
    }

    private func sticker(of id: UUID, from start: Double, lasts: Double) -> MoviePlan.Overlay {
        var piece = MoviePlan.Overlay(
            id: UUID(), kind: .sticker, text: "", sticker: .star, font: .bold, color: .sun, backing: .outline,
            start: start, duration: lasts, centerX: 0.5, centerY: 0.25, scale: 1, rotation: 0
        )
        piece.momentID = id
        return piece
    }

    @Test func aPieceTrimmedOutOfTheFirstClipPlaysInTheNextOneThatShowsIt() throws {
        let plan = MoviePlan(clips: [video(a, from: 0, lasts: 1), video(b, from: 0, lasts: 2), video(a, from: 4, lasts: 3)], aspectRatio: .portrait9x16, fit: .fill)
        let placed = try #require(plan.place(sticker(of: a, from: 5, lasts: 1)))
        #expect(placed.start == 4 && placed.duration == 1)
    }

    @Test func aPieceOnAHeldLastFrameHoldsWithIt() throws {
        let plan = MoviePlan(clips: [video(a, from: 0, lasts: 1, shown: 0.4)], aspectRatio: .portrait9x16, fit: .fill)
        // Put on at 0.6 s: the clip never plays that second.
        #expect(plan.place(sticker(of: a, from: 0.6, lasts: 5)) == nil)
        // On from 0.2 s to the end: through the held frame.
        let held = try #require(plan.place(sticker(of: a, from: 0.2, lasts: 5)))
        #expect(abs(held.start - 0.2) < 0.001 && abs(held.end - 1) < 0.001)
    }

    @Test func aSquareMomentsPieceStaysOnTheSquareTheCameraShowed() throws {
        var clip = video(a, from: 0, lasts: 3, picture: CGSize(width: 1080, height: 1920))
        clip.format = .square
        let plan = MoviePlan(clips: [clip], aspectRatio: .portrait9x16, fit: .fill)
        let placed = try #require(plan.place(sticker(of: a, from: 0, lasts: 3)))
        // The square is the picture's middle 1080 x 1080.
        let square: Double = 1080 / 1920
        #expect(abs(placed.centerY - (0.5 - square / 2 + 0.25 * square)) < 0.0001)
        #expect(abs(placed.scale - 1) < 0.0001)
    }

    @Test func aLandscapeMomentsPieceStaysOnItsPictureInAPortraitMovie() throws {
        let plan = MoviePlan(
            clips: [video(a, from: 0, lasts: 3, picture: CGSize(width: 1920, height: 1080))], aspectRatio: .portrait9x16, fit: .showAll
        )
        let placed = try #require(plan.place(sticker(of: a, from: 0, lasts: 3)))
        // The picture is the middle band: 1080 x 607.5 of 1080 x 1920.
        #expect(placed.centerX == 0.5)
        let band: Double = 607.5 / 1920
        let expected: Double = 0.5 - band / 2 + 0.25 * band
        #expect(abs(placed.centerY - expected) < 0.0001)
        #expect(abs(placed.scale - 607.5 / 1080) < 0.0001)
    }
}
