@preconcurrency import AVFoundation
@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// 11.8, 11.9: the editor's changes are kept as they're made, Undo steps back through them, and the movie follows.
@MainActor
struct MovieEditorModelTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let clock = TestDateProvider(Date(timeIntervalSince1970: 1_794_398_400))

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "MovieEditor-\(UUID().uuidString)"))
    }

    private var context: ModelContext { container.mainContext }
    private var library: MediaLibrary { MediaLibrary(context: context, store: store, thumbnails: ThumbnailPipeline()) }
    private var movies: MovieStore { MovieStore(context: context, store: store, now: { [clock] in clock.now() }) }

    private func save(_ count: Int, videos: Set<Int> = []) async throws -> [UUID] {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: context, store: store, clock: clock, freeBytes: { nil })
        var ids: [UUID] = []
        for index in 0..<count {
            let media: CaptureResult.Media = videos.contains(index)
                ? .video(try await engine.record(limit: .seconds(1)))
                : .photo(try await engine.capturePhoto(flash: .off, silent: true))
            let capture = CaptureResult(media: media, window: .init(), capturedAt: CaptureTime(instant: clock.now().addingTimeInterval(Double(index) * 3600), timeZone: .gmt))
            let draft = MomentDraft(
                capture: capture, caption: "",
                window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
                promptID: nil
            )
            ids.append(try await saver.save(draft).id)
        }
        return ids
    }

    /// Long enough that a busy CI runner can't play it through before the microphone starts (N6: 5 s did).
    private func longMovie() async throws -> [UUID] { try await save(12) }

    private func editor(_ ids: [UUID], voice: VoiceServices = .simulated) throws -> MovieEditorModel {
        let project = try movies.create(
            title: "October 2026", source: MovieSourceRule(kind: .selection, momentIDs: ids), length: .full,
            aspectRatio: .portrait9x16, fit: .fill, momentIDs: ids
        )
        return MovieEditorModel(project: project, library: library, clock: clock, voice: voice)
    }

    private func order(_ model: MovieEditorModel) -> [UUID] { model.clips.compactMap { $0.moment?.id } }

    /// What's in the store, read fresh.
    private func stored(_ model: MovieEditorModel) throws -> [UUID] {
        let id = model.project.id
        let project = try #require(try context.fetch(FetchDescriptor<MovieProject>(predicate: #Predicate { $0.id == id })).first)
        return project.orderedClips.compactMap { $0.moment?.id }
    }

    @Test func removingAClipSavesAndUndoBringsItBack() async throws {
        let ids = try await save(5)
        let model = try editor(ids)
        model.select(2)
        model.remove()
        #expect(order(model) == [ids[0], ids[1], ids[3], ids[4]])
        #expect(try stored(model) == [ids[0], ids[1], ids[3], ids[4]])
        #expect(model.plan.clips.count == 4)
        #expect(model.canUndo)
        model.undo()
        #expect(order(model) == ids)
        #expect(try stored(model) == ids)
        #expect(!model.canUndo)
    }

    /// R12: a movie made with a clip that's taken out is a draft again: it would keep showing that moment.
    @Test func removingAClipFromAMadeMovieMakesItADraft() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        let file = try store.store(Data("movie".utf8), in: .derived, fileExtension: "mp4")
        model.project.render = MovieRender(relativePath: file.relativePath, renderedAt: .now, duration: 3, resolution: .p1080, byteCount: file.byteCount)
        model.project.status = .rendered
        model.select(1)
        model.remove()
        #expect(model.project.render == nil && model.project.status == .draft)
        model.undo()
        #expect(model.project.render?.relativePath == file.relativePath && model.project.status == .rendered)
        model.select(1)
        model.replace(with: ids[0])
        #expect(model.project.render == nil && model.project.status == .draft)
    }

    // MARK: N25 (FX01)

    @Test func aClipsOwnLookWinsOverTheMoviesWhichWinsOverTheMoments() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        let moment = try #require(model.clips[2].moment)
        moment.edits = MomentEdits(look: VideoLook(kind: .warm))
        model.setLook(VideoLook(kind: .cold), forClip: false, dragging: false)
        #expect(model.plan.clips.map(\.look?.kind) == [.cold, .cold, .cold])
        model.select(1)
        model.setLook(nil, forClip: true, dragging: false)
        model.select(0)
        model.setLook(VideoLook(kind: .oldFilm, strength: 0.4), forClip: true, dragging: false)
        #expect(model.plan.clips.map(\.look?.kind) == [.oldFilm, nil, .cold])
        #expect(model.plan.clips[0].look?.strength == 0.4)
        // Picking the movie's own look on a clip makes it follow the movie again.
        model.select(1)
        model.setLook(VideoLook(kind: .cold), forClip: true, dragging: false)
        #expect(model.selectedClip?.videoLook == nil)
        model.undo()
        model.undo()
        model.undo()
        model.undo()
        #expect(model.project.videoLook == nil && model.plan.clips.map(\.look?.kind) == [nil, nil, .warm], "the moment's own look when the movie has none")
    }

    // MARK: N20/N26 (§X7)

    @Test func aStickerLandsAtThePlayheadForThreeSecondsAndUndoTakesItAway() async throws {
        let model = try editor(try await save(5))
        model.seek(to: 4)
        let sticker = try #require(model.addOverlay(.sticker, sticker: .heart))
        #expect(sticker.start == 4 && sticker.duration == 3)
        #expect(model.selectedOverlayID == sticker.id)
        #expect(model.plan.overlays.map(\.id) == [sticker.id])
        model.undo()
        #expect(model.project.overlays.isEmpty && model.selectedOverlayID == nil && model.plan.overlays.isEmpty)
    }

    /// Andrew, 2026-12-12: an effect goes on until the movie ends.
    @Test func anEffectLastsFromThePlayheadToTheMoviesEnd() async throws {
        let model = try editor(try await save(5))
        model.seek(to: 1)
        let snow = try #require(model.addOverlay(.snow))
        #expect(snow.start == 1 && abs(snow.start + snow.duration - model.duration) < 0.001)
        #expect(snow.duration > MovieEditorModel.overlayLength)
    }

    @Test func aPieceNearTheEndIsShortenedToFit() async throws {
        let model = try editor(try await save(2))
        model.seek(to: model.duration - 1)
        let confetti = try #require(model.addOverlay(.confetti))
        #expect(abs(confetti.start + confetti.duration - model.duration) < 0.001)
        #expect(confetti.duration >= MovieEditorModel.shortestOverlay)
    }

    @Test func aPieceInAVeryShortMovieLastsTheWholeMovie() async throws {
        let model = try editor(try await save(1))
        let sticker = try #require(model.addOverlay(.sticker, sticker: .sun))
        #expect(sticker.start == 0 && sticker.duration <= model.duration + 0.001)
        model.timeOverlay(start: 0, duration: 0)
        #expect(sticker.duration == min(MovieEditorModel.shortestOverlay, model.duration))
    }

    @Test func aTypedWordIsOneUndoStepAndAnEmptyOneIsntMade() async throws {
        let model = try editor(try await save(3))
        model.commitWord(nil, text: "  ", font: .hand, color: .coral, backing: .plate)
        #expect(model.project.overlays.isEmpty && !model.canUndo)
        model.commitWord(nil, text: "Hooray!", font: .hand, color: .coral, backing: .plate)
        let word = try #require(model.selectedOverlay)
        #expect((word.text, word.font, word.color, word.backing) == ("Hooray!", .hand, .coral, .plate))
        model.commitWord(word.id, text: "Yay", font: .bold, color: .sun, backing: .outline)
        #expect(word.text == "Yay" && word.font == .bold)
        model.undo()
        #expect(model.selectedOverlay?.text == "Hooray!")
        model.undo()
        #expect(model.project.overlays.isEmpty && !model.canUndo)
    }

    @Test func emptyingAWordRemovesIt() async throws {
        let model = try editor(try await save(3))
        model.commitWord(nil, text: "Hi", font: .bold, color: .sun, backing: .outline)
        let id = try #require(model.selectedOverlayID)
        model.commitWord(id, text: "", font: .bold, color: .sun, backing: .outline)
        #expect(model.project.overlays.isEmpty)
        model.undo()
        #expect(model.selectedOverlay?.text == "Hi")
    }

    @Test func movingTurningAndRetimingKeepThePieceOnThePictureAndInTheMovie() async throws {
        let model = try editor(try await save(3))
        let sticker = try #require(model.addOverlay(.sticker, sticker: .star))
        model.beginOverlayChange()
        model.placeOverlay(center: CGPoint(x: 1.4, y: -0.2), scale: 9, rotation: 400)
        model.endOverlayChange()
        #expect((sticker.centerX, sticker.centerY, sticker.scale, sticker.rotation) == (1, 0, 5, 40))
        model.beginOverlayChange()
        model.timeOverlay(start: -3, duration: 0.1)
        model.endOverlayChange()
        #expect(sticker.start == 0 && sticker.duration == MovieEditorModel.shortestOverlay)
        model.timeOverlay(start: model.duration, duration: 2)
        #expect(abs(sticker.start + sticker.duration - model.duration) < 0.001)
        model.undo()
        model.undo()
        // Undo puts the piece back as it was, picked.
        let back = try #require(model.selectedOverlay)
        #expect(back.id == sticker.id)
        #expect((back.centerX, back.centerY, back.scale, back.rotation) == (0.5, 0.4, 1, 0))
    }

    @Test func thePickedWordIsLeftOutOfTheMovieWhileEffectsIsOpen() async throws {
        let model = try editor(try await save(3))
        model.commitWord(nil, text: "Hi", font: .bold, color: .sun, backing: .outline)
        let fireworks = try #require(model.addOverlay(.fireworks))
        let word = try #require(model.overlays.first { $0.kind == .text })
        model.tool = .effects
        model.selectOverlay(word.id)
        #expect(model.plan.overlays.map(\.id) == [fireworks.id])
        model.selectOverlay(fireworks.id)
        #expect(Set(model.plan.overlays.map(\.id)) == [word.id, fireworks.id])
        model.selectOverlay(word.id)
        model.tool = .clips
        #expect(model.plan.overlays.count == 2)
    }

    // MARK: TX04: pieces filmed on the camera

    private func piece(_ kind: OverlayKind, start: Double, duration: Double) -> MoviePlan.Overlay {
        MoviePlan.Overlay(
            id: UUID(), kind: kind, text: kind == .text ? "Hi" : "", sticker: kind == .sticker ? .star : nil, font: .bold, color: .sun,
            backing: .outline, start: start, duration: duration, centerX: 0.3, centerY: 0.6, scale: 1.2, rotation: 10
        )
    }

    private func moment(_ id: UUID) throws -> Moment {
        try #require(try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first)
    }

    @Test func aMomentsPiecesComeIntoTheMovieAndRideWithItsClip() async throws {
        let ids = try await save(4)
        try moment(ids[2]).pieces = [piece(.sticker, start: 0, duration: 99)]
        let model = try editor(ids)
        let overlay = try #require(model.project.overlays.first)
        #expect(overlay.momentID == ids[2] && overlay.sticker == .star && overlay.scale == 1.2)
        let placed = try #require(model.plan.placedOverlays.first)
        #expect(placed.start == model.starts[2] && abs(placed.end - (model.starts[2] + model.plan.clips[2].duration)) < 0.001)
        model.move(from: 2, to: 0)
        #expect(model.plan.placedOverlays.first?.start == 0)
        #expect(model.overlays.map(\.id) == [overlay.id])
    }

    @Test func aMomentsPiecesComeOnceAndGoWhenItsClipIsReplaced() async throws {
        let ids = try await save(4)
        try moment(ids[1]).pieces = [piece(.text, start: 0, duration: 99), piece(.confetti, start: 0, duration: 99)]
        try moment(ids[3]).pieces = [piece(.fireworks, start: 0, duration: 99)]
        let project = try movies.create(
            title: "Twice", source: MovieSourceRule(kind: .selection, momentIDs: ids), length: .full, aspectRatio: .portrait9x16, fit: .fill,
            momentIDs: [ids[0], ids[1], ids[1]]
        )
        #expect(project.overlays.count == 2)
        let model = MovieEditorModel(project: project, library: library, clock: clock)
        model.select(1)
        model.replace(with: ids[3])
        // Another clip of the moment stays: its pieces stay; the new moment's come in.
        #expect(Set(model.project.overlays.map(\.kind)) == [.text, .confetti, .fireworks])
        model.select(2)
        model.replace(with: ids[2])
        #expect(model.project.overlays.map(\.kind) == [.fireworks])
        model.undo()
        #expect(model.project.overlays.count == 3)
    }

    @Test func movingAFilmedPieceInTimeKeepsItWhereItWasPut() async throws {
        let ids = try await save(3)
        try moment(ids[1]).pieces = [piece(.sticker, start: 0, duration: 99)]
        let model = try editor(ids)
        let overlay = try #require(model.project.overlays.first)
        model.selectOverlay(overlay.id)
        model.beginOverlayChange()
        model.timeOverlay(start: 0.5, duration: 1)
        model.endOverlayChange()
        #expect(overlay.momentID == nil && overlay.start == 0.5)
        model.undo()
        #expect(model.project.overlays.first?.momentID == ids[1])
    }

    @Test func movingAFilmedPieceOnThePictureKeepsItWhereItPlays() async throws {
        let ids = try await save(3)
        try moment(ids[1]).pieces = [piece(.sticker, start: 0, duration: 99)]
        let model = try editor(ids)
        let overlay = try #require(model.project.overlays.first)
        let before = try #require(model.placed(overlay))
        model.selectOverlay(overlay.id)
        model.beginOverlayChange()
        model.placeOverlay(rotation: 30)
        model.endOverlayChange()
        #expect(overlay.momentID == nil && overlay.start == before.start && overlay.duration == before.duration)
        #expect(overlay.rotation == 30)
    }

    @Test func undoKeepsAFilmedPieceItsClipTrimmedAway() async throws {
        let ids = try await save(2)
        try moment(ids[1]).pieces = [piece(.sticker, start: 0, duration: 99), piece(.text, start: 50, duration: 1)]
        let model = try editor(ids)
        #expect(model.project.overlays.count == 2 && model.overlays.count == 1)
        let shown = try #require(model.overlays.first)
        model.selectOverlay(shown.id)
        model.setOverlayColor(.sky)
        model.undo()
        #expect(model.project.overlays.count == 2)
    }

    @Test func theLastClipCantBeRemoved() async throws {
        let ids = try await save(1)
        let model = try editor(ids)
        #expect(!model.canRemove)
        model.remove()
        #expect(order(model) == ids)
    }

    @Test func movingAClipReordersTheMovie() async throws {
        let ids = try await save(4)
        let model = try editor(ids)
        model.move(from: 0, to: 3)
        #expect(order(model) == [ids[1], ids[2], ids[3], ids[0]])
        #expect(model.selected == 3)
        #expect(model.plan.clips.map(\.momentID) == [ids[1], ids[2], ids[3], ids[0]])
        model.undo()
        #expect(order(model) == ids)
    }

    @Test func transitionShapeAndCaptionsAreKept() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        model.select(1)
        model.setTransition(.fade)
        model.setAspectRatio(.square1x1)
        model.setFit(.showAll)
        model.setShowsDates(false)
        model.setPlacement(.hidden)
        #expect(model.clips[1].transition == .fade)
        #expect(model.plan.clips[1].transition == .fade)
        #expect(model.plan.clips[1].placement == .hidden)
        #expect(model.project.aspectRatio == .square1x1)
        #expect(model.plan.aspectRatio == .square1x1)
        #expect(model.plan.fit == .showAll)
        #expect(model.plan.clips[0].caption == nil || !(model.plan.clips[0].caption ?? "").contains("Nov"))
        for _ in 0..<5 { model.undo() }
        #expect(model.clips[1].transition == .cut)
        #expect(model.project.aspectRatio == .portrait9x16)
        #expect(model.project.fit == .fill)
        #expect(model.project.showsDates)
        #expect(model.clips[1].selfiePlacement == nil)
    }

    @Test func everyChangeMovesTheEditedDate() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        clock.advance(by: 3600)
        model.setTransition(.fade)
        #expect(model.project.updatedAt == clock.now())
    }

    @Test func trimmingAPhotoSetsHowLongItShows() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.select(0)
        model.trim(start: 0, end: 4)
        #expect(model.plan.clips[0].duration == 4)
        #expect(model.duration == 4 + MovieSelection.photoSeconds)
        model.trim(start: 0, end: 30)
        #expect(model.plan.clips[0].duration == MoviePlan.longestPhoto)
    }

    @Test func trimmingAVideoPlaysThatPart() async throws {
        let ids = try await save(2, videos: [1])
        let model = try editor(ids)
        model.select(1)
        model.trim(start: 0.2, end: 0.7)
        guard case let .video(start, _, _) = model.plan.clips[1].media else {
            Issue.record("Not a video")
            return
        }
        #expect(abs(start - 0.2) < 0.001)
        #expect(abs(model.plan.clips[1].duration - 0.5) < 0.001)
    }

    @Test func replaceShowsAnotherMomentInTheSamePlace() async throws {
        let ids = try await save(4)
        let model = try editor(Array(ids.prefix(3)))
        model.select(1)
        model.setTransition(.fade)
        let offered = model.replacements().map(\.id)
        #expect(offered == [ids[3]])
        model.replace(with: ids[3])
        #expect(order(model) == [ids[0], ids[3], ids[2]])
        #expect(model.clips[1].transition == .fade)
        model.undo()
        #expect(order(model) == Array(ids.prefix(3)))
    }

    @Test func titleIsTheMoviesNameAndCanBeHidden() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.setTitle("  Autumn  ", shows: false)
        #expect(model.project.title == "Autumn")
        #expect(model.plan.title == nil)
        model.setTitle("", shows: true)
        #expect(model.project.title == "Autumn")
        #expect(model.plan.title == "Autumn")
    }

    @Test func aSliderDragIsOneUndoStep() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.beginLevelChange()
        model.setClipSoundLevel(0.5)
        model.setClipSoundLevel(0.2)
        model.setClipSoundLevel(1.4)
        model.endLevelChange()
        #expect(model.project.clipSoundLevel == 1)
        #expect(model.plan.clipSoundLevel == 1)
        model.undo()
        #expect(model.project.clipSoundLevel == 0.7)
    }

    /// A song in Files: the voice fixture under a song's name.
    private func song() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/Sunday song.m4a")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixture.voiceNote.url, to: url)
        return url
    }

    @Test func musicIsCopiedInAndItsFileGoesWhenNothingUsesIt() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.setMusic(from: try song())
        let track = try #require(model.track)
        #expect(track.name == "Sunday song")
        #expect(store.fileExists(track.relativePath))
        let path = track.relativePath
        model.removeTrack()
        #expect(model.track == nil)
        // Undo can still bring it back while the editor is open.
        #expect(store.fileExists(path))
        model.undo()
        #expect(model.track?.relativePath == path)
        model.removeTrack()
        // Closing (Export pushed over it too) keeps what Undo can bring back; nothing else points to it, so the
        // launch sweep takes it.
        model.close()
        #expect(store.fileExists(path))
        model.undo()
        #expect(model.track?.relativePath == path && store.fileExists(path))
        model.removeTrack()
        model.close()
        OrphanFiles.remove(context: context, store: store)
        #expect(!store.fileExists(path))
    }

    @Test func aFileThatIsntAudioLeavesTheMusicAsItWas() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.setMusic(from: try song())
        let kept = try #require(model.track).relativePath
        let files = Set(try store.orphans(referenced: []))
        let broken = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
        try Data([1, 2, 3]).write(to: broken)
        model.setMusic(from: broken)
        #expect(model.track?.relativePath == kept && model.project.audioTracks.count == 1)
        #expect(Set(try store.orphans(referenced: [])) == files, "nothing copied in")
        model.undo()
        #expect(model.track == nil, "only the song was a step")
    }

    /// Export pushed over the editor right after a change closes it before the stage caught up; coming back builds
    /// the stage again, so it plays the movie as it now is.
    @Test func comingBackAfterAChangeTheStageHadntCaughtUpWithPlaysIt() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        await model.settled()
        #expect((model.player.currentItem?.asset as? AVComposition)?.tracks(withMediaType: .audio).isEmpty == true, "photos only: no sound yet")
        model.addVoiceover(at: try recordedVoice())
        model.close()
        model.observeTime()
        await model.settled()
        #expect((model.player.currentItem?.asset as? AVComposition)?.tracks(withMediaType: .audio).count == 1, "the voice")
    }

    // MARK: Voice over the movie (F09)

    /// A recorded voice, `seconds` long, where a recording would leave it.
    private func recordedVoice(seconds: TimeInterval = 2) throws -> URL {
        let url = try CaptureFiles.temporaryURL("m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: seconds)
        return url
    }

    /// N29: a recorded voice joins the music; both play, the voice is the piece picked.
    @Test func aRecordedVoiceJoinsTheMusic() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.setMusic(from: try song())
        let music = try #require(model.track).relativePath
        let recorded = try recordedVoice()
        model.addVoiceover(at: recorded)
        #expect(model.project.audioTracks.count == 2, "the music stays")
        let track = try #require(model.track)
        #expect(track.kind == .voiceover && track.startOffset == 0 && track.name == nil)
        #expect(track.gain == MovieEditorModel.voiceoverGain)
        #expect(track.relativePath.hasPrefix(MediaStore.Area.originals.rawValue))
        #expect(store.fileExists(track.relativePath) && !FileManager.default.fileExists(atPath: recorded.path()), "moved in")
        // The movie plays it, as it is: no fades over the first and last words.
        // It keeps the moments it was recorded over, so a clip that breaks later moves it with its pictures.
        #expect(Set(track.recordedOver ?? []) == Set(ids))
        #expect(model.plan.music.contains(MoviePlan.Music(
            url: try store.url(for: track.relativePath), gain: MovieEditorModel.voiceoverGain, fades: false, recordedOver: Set(ids)
        )))
        #expect(model.plan.music.contains { $0.url == (try? store.url(for: music)) && $0.fades })
        // Its level is the person's to set, one Undo step for the drag; the music's stays.
        model.beginLevelChange()
        model.setTrackLevel(0.3)
        model.endLevelChange()
        #expect(model.track?.gain == 0.3 && model.plan.music.map(\.gain).sorted() == [0.3, MovieEditorModel.musicGain])
        model.undo()
        #expect(model.track?.gain == MovieEditorModel.voiceoverGain)
        // Undo takes the voice out; the music, its file kept, is what's left.
        model.undo()
        #expect(model.project.audioTracks.count == 1)
        #expect(model.track?.kind == .soundtrack && model.track?.relativePath == music && store.fileExists(music))
    }

    /// N29: a piece dragged along its lane plays from there; the whole drag is one Undo step; it can't leave the movie.
    @Test func aPieceMovesInTimeAsOneStep() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        await model.settled()
        model.setMusic(from: try song())
        let piece = try #require(model.track)
        model.beginLevelChange()
        model.moveTrack(piece.id, to: 0.5)
        model.moveTrack(piece.id, to: 1)
        model.endLevelChange()
        await model.settled()
        #expect(piece.startOffset == 1 && model.plan.music.first?.start == 1 && model.plannedStart(of: piece) == 1)
        model.moveTrack(piece.id, to: -3)
        #expect(piece.startOffset == 0)
        model.moveTrack(piece.id, to: 1_000)
        #expect(piece.startOffset == model.duration - MovieEditorModel.shortestVoiceover)
        model.undo()
        #expect(model.track?.startOffset == 0)
    }

    /// P5.3: no room for a take: none starts, and the editor says why.
    @Test func aTakeWithoutRoomDoesntStartAndSaysWhy() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        await model.settled()
        model.freeBytes = { 100_000_000 }
        #expect(model.newVoiceover() == nil)
        #expect(model.noRoomForVoice)
        model.noRoomForVoice = false
        model.freeBytes = { 10_000_000_000 }
        let take = try #require(model.newVoiceover())
        #expect(!model.noRoomForVoice)
        model.finishVoiceover(take)
        #expect(MovieEditorModel.isOutOfSpace(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
        #expect(!MovieEditorModel.isOutOfSpace(NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)))
    }

    /// P5.3: the voice's band runs where it was recorded, from its start for its length; a song's spans the movie.
    /// N29: Undo puts the pick back too, so Remove never takes a piece the person didn't pick.
    @Test func undoPicksThePieceThatWasPicked() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        await model.settled()
        model.setMusic(from: try song())
        let first = try #require(model.track)
        model.addVoiceover(at: try recordedVoice(), startingAt: 1)
        model.selectTrack(first.id)
        model.addVoiceover(at: try recordedVoice(), startingAt: 0.5)
        model.undo()
        #expect(model.project.audioTracks.count == 2 && model.track?.id == first.id)
    }

    /// N29: overlapping pieces take a row each; one starting where another ends shares its row.
    @Test func overlappingPiecesTakeARowEach() {
        #expect(MovieTimeline.rows([(0, 100), (50, 120), (100, 160), (130, 200)]) == [0, 1, 0, 1])
        #expect(MovieTimeline.rows([(0, 40), (0, 40), (0, 40)]) == [0, 1, 2])
    }

    @Test func theVoicesBandRunsWhereItWasRecorded() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        await model.settled()
        model.setMusic(from: try song())
        model.addVoiceover(at: try recordedVoice(seconds: 1.5), startingAt: 1)
        let voice = try #require(model.track)
        let length = try #require(await model.length(of: voice))
        #expect(abs(length - 1.5) < 0.1)
        #expect(voice.startOffset == 1)
        let first = try #require(model.plan.clips.first).duration
        let start = try #require(model.position(at: 1))
        #expect(start.index == 0 && abs(start.fraction - 1 / first) < 0.001)
    }

    @Test func recordingAgainAddsAVoiceAndTheFilesGoOnceNothingUsesThem() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.addVoiceover(at: try recordedVoice())
        let first = try #require(model.track).relativePath
        model.addVoiceover(at: try recordedVoice(seconds: 1))
        let second = try #require(model.track).relativePath
        #expect(first != second && model.project.audioTracks.count == 2)
        // Remove takes the picked one, then the other; Undo could still bring them back while the editor is open.
        model.removeTrack()
        #expect(model.track?.relativePath == first && store.fileExists(second))
        model.removeTrack()
        #expect(model.track == nil && model.plan.music.isEmpty)
        model.close()
        OrphanFiles.remove(context: context, store: store)
        #expect(!store.fileExists(first) && !store.fileExists(second))
    }

    @Test func aTooShortOrUnreadableRecordingLeavesTheTrackAsItWas() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.addVoiceover(at: try recordedVoice())
        let kept = try #require(model.track).relativePath
        let short = try recordedVoice(seconds: 0.2)
        model.addVoiceover(at: short)
        let broken = try CaptureFiles.temporaryURL("m4a")
        try Data([1, 2, 3]).write(to: broken)
        model.addVoiceover(at: broken)
        #expect(model.track?.relativePath == kept && model.project.audioTracks.count == 1)
        #expect(!FileManager.default.fileExists(atPath: short.path()) && !FileManager.default.fileExists(atPath: broken.path()), "dropped")
        model.undo()
        #expect(model.track == nil, "only the first recording was a step")
    }

    private static func playerState(_ model: MovieEditorModel) -> String {
        let player = model.player
        let item = player.currentItem
        return "time control \(player.timeControlStatus.rawValue), waiting for \(player.reasonForWaitingToPlay?.rawValue ?? "-"), "
            + "item \(item.map { "\($0.status.rawValue) \($0.error.map(String.init(describing:)) ?? "")" } ?? "none"), "
            + "at \(player.currentTime().seconds) of \(model.duration), audio \(AVAudioSession.sharedInstance().category.rawValue)"
    }

    @Test func theMoviePlaysFromTheStartAndTheVoiceRecordsFromWhereItMoves() async throws {
        let ids = try await save(2, videos: [0])
        let recorderClock = TestDateProvider()
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { SimulatedVoiceRecorder(now: recorderClock.now) }, transcriber: SimulatedTranscriber()))
        await model.settled()
        model.select(1)
        let take = try #require(model.newVoiceover())
        #expect(model.player.isMuted && !model.isPlaying, "getting ready: silent, so its sound isn't recorded into the voice")
        #expect(model.newVoiceover() == nil, "one take at a time")
        let began = ContinuousClock.now
        let started = await model.startVoiceover(take)
        // Seen red on CI only (2026-12): what the player was doing, and how long it took to give up.
        #expect(started, "after \(ContinuousClock.now - began): \(Self.playerState(model))")
        #expect(model.isPlaying && model.player.isMuted && model.player.timeControlStatus == .playing)
        // The microphone records what's left of the movie from where it was when it started.
        #expect(take.limit > 0 && take.limit <= model.duration)
        recorderClock.advance(by: 1.5)
        model.finishVoiceover(take)
        #expect(!model.isPlaying && !model.player.isMuted && model.voiceover == nil)
        let track = try #require(model.track)
        #expect(track.kind == .voiceover && store.fileExists(track.relativePath))
        #expect(abs(track.startOffset - (model.duration - take.limit)) < 0.001)
        #expect(model.plan.music.first?.start == track.startOffset)
        // The sheet going away later finishes nothing more, and the take can't start again.
        model.finishVoiceover(take)
        #expect(await model.startVoiceover(take) == false)
        model.undo()
        #expect(model.track == nil, "one take, one step")
    }

    /// The sheet went away while the movie got ready (a change just before kept the stage busy): the microphone never
    /// starts, and everything is as it was.
    @Test func aTakeEndedBeforeItStartedLeavesNothing() async throws {
        let ids = try await save(2)
        let spy = SpyRecorder()
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { spy }, transcriber: SimulatedTranscriber()))
        await model.settled()
        model.beginLevelChange()
        model.setClipSoundLevel(0.4)
        model.endLevelChange()
        let take = try #require(model.newVoiceover())
        let starting = Task { await model.startVoiceover(take) }
        await Task.yield()
        model.finishVoiceover(take)
        #expect(await starting.value == false)
        #expect(spy.starts == 0 && model.voiceover == nil && model.track == nil)
        #expect(!model.isPlaying && !model.player.isMuted)
        #expect(!FileManager.default.fileExists(atPath: take.url.path()))
        // Undo has the level change only.
        model.undo()
        #expect(model.project.clipSoundLevel == 0.7 && !model.canUndo)
    }

    /// The microphone takes a moment to start while the movie already plays: the voice goes where the movie was once it
    /// had started, not before.
    @Test func theVoiceGoesWhereTheMovieWasOnceTheMicrophoneStarted() async throws {
        let ids = try await longMovie()
        let recorderClock = TestDateProvider()
        let spy = SpyRecorder(now: recorderClock.now)
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { spy }, transcriber: SimulatedTranscriber()))
        var before = 0.0
        spy.onStart = {
            before = model.player.currentTime().seconds
            Thread.sleep(forTimeInterval: 0.25)
        }
        let take = try #require(model.newVoiceover())
        #expect(await model.startVoiceover(take), "\(stage(model))")
        recorderClock.advance(by: 1)
        model.finishVoiceover(take)
        let track = try #require(model.track)
        #expect(track.startOffset >= before + 0.2)
        #expect(abs(take.limit - (model.duration - track.startOffset)) < 0.001)
    }

    /// The movie plays to its end: the take is done there and kept.
    @Test func theMoviesEndFinishesTheTake() async throws {
        let ids = try await longMovie()
        let recorderClock = TestDateProvider()
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { SimulatedVoiceRecorder(now: recorderClock.now) }, transcriber: SimulatedTranscriber()))
        let take = try #require(model.newVoiceover())
        #expect(await model.startVoiceover(take), "\(stage(model))")
        recorderClock.advance(by: 1)
        await model.player.seek(to: CMTime(seconds: model.duration - 0.1, preferredTimescale: 600))
        #expect(await eventually { model.voiceover == nil })
        #expect(take.isFinished && model.track?.kind == .voiceover && !model.player.isMuted && !model.isPlaying)
    }

    /// The movie reached its end while the microphone started: nothing to record over, so nothing is kept and
    /// everything is as it was.
    @Test func aMovieThatEndedAsTheMicrophoneStartedKeepsNothing() async throws {
        let ids = try await longMovie()
        let spy = SpyRecorder()
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { spy }, transcriber: SimulatedTranscriber()))
        spy.onStart = {
            let end = model.player.currentItem?.duration ?? .zero
            model.player.currentItem?.seek(to: end, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            Thread.sleep(forTimeInterval: 0.3)
        }
        let take = try #require(model.newVoiceover())
        #expect(await model.startVoiceover(take) == false)
        #expect(spy.starts == 1 && take.isFinished && model.voiceover == nil && model.track == nil, "\(stage(model))")
        #expect(!model.isPlaying && !model.player.isMuted && !model.canUndo)
        #expect(!FileManager.default.fileExists(atPath: take.url.path()))
    }

    @Test func aTakeWithNoTimeLeftDrawsWithoutDividingByZero() {
        let take = VoiceRecording(recorder: SimulatedVoiceRecorder(), url: URL(filePath: "/dev/null"), limit: 0)
        take.tick()
        #expect(take.levels.count == VoiceRecording.bars)
    }

    /// A start that comes after its take was finished leaves the editor where it was.
    @Test func aStaleStartTouchesNothing() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        await model.settled()
        model.select(1)
        let time = model.time
        let take = try #require(model.newVoiceover())
        model.finishVoiceover(take)
        #expect(await model.startVoiceover(take) == false)
        #expect(model.time == time && time > 0 && !model.isPlaying && model.voiceover == nil)
    }

    /// Export pushed over the editor (or the editor left) while a take records: it ends there, kept, and coming back
    /// doesn't pick it up again.
    @Test func closingTheEditorFinishesTheTake() async throws {
        let ids = try await longMovie()
        let recorderClock = TestDateProvider()
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { SimulatedVoiceRecorder(now: recorderClock.now) }, transcriber: SimulatedTranscriber()))
        let take = try #require(model.newVoiceover())
        #expect(await model.startVoiceover(take), "\(stage(model))")
        recorderClock.advance(by: 1)
        model.close()
        #expect(model.voiceover == nil && model.track?.kind == .voiceover && !model.player.isMuted && !model.isPlaying)
        model.observeTime()
        #expect(await model.startVoiceover(take) == false && model.voiceover == nil)
    }

    @Test func aVoiceStartedPartWayKeepsItsPlace() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.addVoiceover(at: try recordedVoice(), startingAt: 0.25)
        #expect(model.track?.startOffset == 0.25 && model.plan.music.first?.start == 0.25)
        model.removeTrack()
        model.undo()
        #expect(model.track?.startOffset == 0.25, "Undo puts it back where it was")
    }

    @Test func aShortMovieKeepsAShortTake() async throws {
        let ids = try await save(1, videos: [0])
        let model = try editor(ids)
        model.trim(start: 0, end: 0.3)
        #expect(model.duration < MovieEditorModel.shortestVoiceover)
        model.addVoiceover(at: try recordedVoice(seconds: 0.4))
        #expect(model.track?.kind == .voiceover)
    }

    @Test func aMicrophoneThatCantStartRecordsNothing() async throws {
        let ids = try await save(2)
        let model = try editor(ids, voice: VoiceServices(makeRecorder: { FailingRecorder() }, transcriber: SimulatedTranscriber()))
        model.addVoiceover(at: try recordedVoice())
        let kept = try #require(model.track).relativePath
        await model.settled()
        let take = try #require(model.newVoiceover())
        #expect(await model.startVoiceover(take) == false)
        #expect(!model.isPlaying && !model.player.isMuted && model.voiceover == nil && model.track?.relativePath == kept)
    }

    @Test func deletedMomentsDropOutOfTheMovie() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        let id = ids[1]
        let moment = try #require(try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first)
        moment.deletedAt = clock.now()
        try context.save()
        model.reload()
        #expect(order(model) == [ids[0], ids[2]])
        #expect(model.plan.clips.count == 2)
    }

    /// rev-library: a card's voice plays only while the card sheet can show it; a deleted moment's note goes quiet.
    @Test func aCardsVoiceFromADeletedMomentGoesQuiet() async throws {
        let ids = try await save(2)
        let id = ids[1]
        let moment = try #require(try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first)
        let file = try store.store(copyOf: Fixture.voiceNote.url, in: .originals)
        let note = MomentVoiceNote(relativePath: file.relativePath, duration: 2, recordedAt: clock.now())
        moment.voiceNotes.append(note)
        try context.save()
        let model = try editor(ids)
        model.addCard()
        model.setCardHasVoice(true)
        #expect(model.selectedCardVoice?.id == note.id)
        #expect(model.plan.clips.first?.voiceURL != nil)

        moment.deletedAt = clock.now()
        try context.save()
        model.reload()
        model.select(0)
        #expect(model.selectedCardVoice == nil)
        #expect(model.plan.clips.first?.isCard == true && model.plan.clips.first?.voiceURL == nil)
    }

    /// rev-library: the preview leaves a damaged picture out as the export does, and a voice note that can't be read
    /// doesn't stop the movie playing.
    @Test func thePreviewLeavesOutWhatTheExportLeavesOut() async throws {
        let ids = try await save(3)
        let id = ids[1]
        let moment = try #require(try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first)
        try Data("not a picture".utf8).write(to: try store.url(for: try #require(MomentSummary(moment).mainPath)))
        let voiced = ids[2]
        let other = try #require(try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == voiced })).first)
        let file = try store.store(Data("not a sound".utf8), in: .originals, fileExtension: "m4a")
        other.voiceNotes.append(MomentVoiceNote(relativePath: file.relativePath, duration: 2, recordedAt: clock.now()))
        try context.save()

        let model = try editor(ids)
        await model.settled()
        model.select(1)
        model.setIncludesVoiceNote(true)
        await model.settled()
        #expect(order(model) == [ids[0], ids[2]])
        #expect(model.plan.clips.map(\.momentID) == [ids[0], ids[2]])
        #expect(!model.failed)
        let export = await MoviePlan(model.project, store: store).leavingOutUnreadable()
        #expect(export.clips.map(\.momentID) == model.plan.clips.map(\.momentID))
    }

    @Test func thePlayheadFollowsTheTime() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        model.select(1)
        #expect(model.time == MovieSelection.photoSeconds)
        #expect(model.playhead?.index == 1)
        #expect(model.playhead?.fraction == 0)
        model.seek(to: MovieSelection.photoSeconds * 2.5)
        #expect(model.playhead?.index == 2)
        #expect(abs((model.playhead?.fraction ?? 0) - 0.5) < 0.001)
    }

    /// Scrubbed to the third clip in the preview, Edit lands on it: Trim or Remove act on what was last seen.
    @Test func backFromThePreviewTheClipThereIsSelected() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        await model.settled()
        #expect(model.selected == 0)
        await model.player.seek(
            to: CMTime(seconds: MovieSelection.photoSeconds * 2.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
        )
        model.caughtUp()
        #expect(model.selected == 2)
    }

    @Test func theStageGetsAPlayableMovie() async throws {
        let ids = try await save(2, videos: [1])
        let model = try editor(ids)
        await model.settled()
        let item = try #require(model.player.currentItem)
        #expect(item.videoComposition != nil)
        #expect(!model.failed)
    }

    @Test func duplicateKeepsEveryEdit() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.setTitle("Fall", shows: false)
        model.beginLevelChange()
        model.setVoiceNoteLevel(0.3)
        model.endLevelChange()
        let copy = try movies.duplicate(model.project)
        #expect(copy.showsTitle == false)
        #expect(copy.voiceNoteLevel == 0.3)
    }

    // MARK: U50-U54

    /// P8.11: a written moment is a paper card in the plan and its own item in the editor, so the items after it stay
    /// in step with the plan (rev-movies 1).
    @Test func aWrittenMomentKeepsTheItemsInStep() async throws {
        let photos = try await save(2)
        let saver = MomentSaver(context: context, store: store, clock: clock, freeBytes: { nil })
        let written = try saver.saveText(TextMomentDraft(capturedAt: CaptureTime(instant: clock.now().addingTimeInterval(1800), timeZone: .gmt), body: "Rain all day"))
        let ids = [photos[0], written.id, photos[1]]
        let model = try editor(ids)
        #expect(model.items.count == model.plan.clips.count)
        #expect(model.items.map { $0.clip?.moment?.id } == model.plan.clips.map(\.momentID))
    }

    @Test func aCardGoesInFirstMovesBetweenClipsAndUndoes() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.addCard()
        #expect(model.items.count == 3 && model.selectedCard != nil && model.selected == 0)
        #expect(model.plan.clips.map(\.isCard) == [true, false, false])
        model.move(from: 0, to: 1)
        #expect(model.items[1].card != nil)
        #expect(model.plan.clips.map(\.isCard) == [false, true, false])
        #expect(order(model) == ids)
        model.undo()
        #expect(model.items[0].card != nil)
        model.undo()
        #expect(model.items.count == 2 && model.project.textCards.isEmpty)
    }

    @Test func aCardsWordsLookAndLengthAreKept() async throws {
        let ids = try await save(1)
        let model = try editor(ids)
        model.addCard()
        let card = try #require(model.selectedCard)
        model.setCardText(String(repeating: "a", count: 80), of: card)
        #expect(model.selectedCard?.text.count == MovieEditorModel.cardLimit)
        model.setCardText("   ", of: card)
        #expect(model.selectedCard?.text.count == MovieEditorModel.cardLimit, "blank words are ignored")
        model.setCardLook(.plum)
        model.setCardDuration(5)
        #expect(model.plan.clips[0].duration == 5)
        guard case let .card(text, look, _) = model.plan.clips[0].media else { Issue.record("not a card"); return }
        #expect(text.count == MovieEditorModel.cardLimit && look == .plum)
        #expect(model.canRemove, "a card can go even with one clip")
        model.remove()
        #expect(model.items.count == 1 && model.project.textCards.isEmpty)
    }

    @Test func theTransitionDotAndAtmosphereAreKept() async throws {
        let ids = try await save(3)
        let model = try editor(ids)
        model.setTransition(.atmosphere, at: 2)
        model.setAtmosphere(MovieAtmosphere(lead: 1, leadsWith: .voiceComment), at: 2)
        #expect(model.transition(at: 2) == .atmosphere)
        #expect(model.atmosphere(at: 2) == MovieAtmosphere(lead: 1, leadsWith: .voiceComment))
        #expect(model.plan.clips[2].lead == 1)
        model.undo()
        #expect(model.atmosphere(at: 2) == MovieAtmosphere())
        model.undo()
        #expect(model.transition(at: 2) == .cut && model.plan.clips[2].lead == nil)
    }

    @Test func camerasWindowAndSoundArePerClip() async throws {
        let ids = try await save(2)
        let model = try editor(ids)
        model.select(1)
        model.setCameraLayout(.sideBySide)
        #expect(model.plan.clips[1].layout == .sideBySide && model.plan.clips[0].layout == nil)
        model.setPlacement(.topLeft)
        let frame = PiPLayout(centerX: 0.3, centerY: 0.7, scale: 0.35)
        model.setWindow(frame)
        #expect(model.clips[1].pipFrame == frame && model.clips[1].selfiePlacement == nil)
        #expect(model.plan.clips[1].window == frame)
        #expect(model.clips[1].cameraLayout == .sideBySide, "a chosen layout stays")
        model.setClipSound(false)
        #expect(!model.plan.clips[1].soundOn)
        model.beginLevelChange()
        model.setClipVolume(1.4)
        #expect(model.clips[1].clipVolume == 1)
        model.setClipVolume(0.4)
        model.endLevelChange()
        #expect(model.plan.clips[1].volume == 0.4)
        for _ in 0..<5 { model.undo() }
        #expect(model.clips[1].cameraLayout == nil && model.clips[1].pipFrame == nil && model.clips[1].clipAudio != .muted)
    }
}

/// A microphone that won't start (taken by a call, or not allowed).
@MainActor
private final class FailingRecorder: VoiceRecorder {
    func start(to _: URL, limit _: TimeInterval) throws { throw VoiceRecorderError.couldNotStart }
    var elapsed: TimeInterval { 0 }
    var level: Float { 0 }
    var isRecording: Bool { false }
    func stop() {}
}

/// The simulated microphone, watched: how often it started, and a hook as it starts.
@MainActor
private final class SpyRecorder: VoiceRecorder {
    private let inner: SimulatedVoiceRecorder
    private(set) var starts = 0
    var onStart: () -> Void = {}

    init(now: @escaping () -> Date = Date.init) {
        inner = SimulatedVoiceRecorder(now: now)
    }

    func start(to url: URL, limit: TimeInterval) throws {
        starts += 1
        try inner.start(to: url, limit: limit)
        onStart()
    }

    var elapsed: TimeInterval { inner.elapsed }
    var level: Float { inner.level }
    var isRecording: Bool { inner.isRecording }
    func stop() { inner.stop() }
}

/// N6: where the stage stood when a take didn't start; the voiceover tests failed now and then on CI after waiting
/// minutes for it.
@MainActor
private func stage(_ model: MovieEditorModel) -> String {
    let item = model.player.currentItem
    return "item \(item.map { String(describing: $0.status.rawValue) } ?? "none"), error \(String(describing: item?.error)), "
        + "control \(model.player.timeControlStatus.rawValue), waiting \(model.player.reasonForWaitingToPlay?.rawValue ?? "-"), "
        + "failed \(model.failed), duration \(model.duration)"
}

/// Up to three seconds for `condition`.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< 100 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(30))
    }
    return condition()
}
