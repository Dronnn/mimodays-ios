import CoreGraphics
@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// 7.5 / 7.7: the save path. Media and record land together or not at all.
@MainActor
struct MomentSaverTests {
    private let container: ModelContainer
    private let store: MediaStore
    private let root: URL
    private let time = CaptureTime(instant: Date(timeIntervalSince1970: 1_794_407_820), timeZoneID: "Asia/Yerevan")
    private let window = SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536))

    init() throws {
        container = try TestStore.container()
        root = FileManager.default.temporaryDirectory.appending(path: "MomentSaverTests-\(UUID().uuidString)")
        store = try MediaStore(root: root)
    }

    private func saver(freeBytes: Int64? = nil) -> MomentSaver {
        MomentSaver(context: container.mainContext, store: store, clock: TestDateProvider(), freeBytes: { freeBytes })
    }

    private func photo(swapped: Bool = false) async throws -> CaptureResult {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        var photo = try await engine.capturePhoto(flash: .off, silent: true)
        if swapped, let selfie = photo.selfieURL {
            photo = CapturedPhoto(mainURL: selfie, mainPosition: .front, selfieURL: photo.mainURL)
        }
        return CaptureResult(media: .photo(photo), window: .init(), capturedAt: time)
    }

    private func video() async throws -> CaptureResult {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        var video = try await engine.record(limit: .seconds(1))
        video.selfieOffset = 0.04
        return CaptureResult(media: .video(video), window: .init(), capturedAt: time)
    }

    private func moments() throws -> [Moment] {
        try container.mainContext.fetch(FetchDescriptor<Moment>())
    }

    @Test func aPhotoKeepsBothSourcesTheCompositeAndAThumbnail() async throws {
        let capture = try await photo()
        let moment = try await saver().save(MomentDraft(
            capture: capture, caption: "  Lena on her bike ", note: "She shouted \"don't let go\"\n", window: window, promptID: nil
        ))

        #expect(try moments().count == 1)
        #expect(moment.mediaType == .photo && moment.origin == .manual && moment.promptID == nil)
        #expect(moment.title == "Lena on her bike")
        #expect(moment.note == "She shouted \"don't let go\"")
        #expect(moment.timeZoneID == "Asia/Yerevan" && moment.localDay == 20261111)
        #expect(Set(moment.media.map(\.role)) == [.rearSource, .frontSource, .composedPreview, .thumbnail])
        for media in moment.media {
            #expect(try store.verify(media.relativePath, checksum: media.checksum), "\(media.role)")
        }
        let rear = try #require(moment.media.first { $0.role == .rearSource })
        #expect(rear.pixelWidth == 900 && rear.pixelHeight == 1200)
        #expect(rear.relativePath.hasPrefix("originals/"))
        #expect(try #require(moment.media.first { $0.role == .thumbnail }).relativePath.hasPrefix("derived/"))
        let layout = try #require(moment.pipLayout)
        #expect(layout.source == .frontSource)
        #expect(abs(layout.centerX - window.frame.midX / 402) < 0.0001)
        // The temporary capture files are gone once the moment is kept.
        #expect(!FileManager.default.fileExists(atPath: capture.mainURL.path))
    }

    /// TX04: a one-camera photo with a word over it keeps the word and gets a picture with it drawn in.
    @Test func aPhotoWithAWordKeepsItAndItsPictureShowsIt() async throws {
        let engine = SimulatedCaptureEngine(multiCam: false)
        _ = await engine.start()
        var capture = CaptureResult(media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(), capturedAt: time)
        let word = MoviePlan.Overlay(
            id: UUID(), kind: .text, text: "Hooray", sticker: nil, font: .bold, color: .sun, backing: .plate, start: 0, duration: 1,
            centerX: 0.5, centerY: 0.5, scale: 1, rotation: 0
        )
        capture.pieces = [word]
        let moment = try await saver().save(MomentDraft(capture: capture, caption: "", window: nil, promptID: nil))
        #expect(moment.pieces == [word])
        #expect(Set(moment.media.map(\.role)) == [.rearSource, .composedPreview, .thumbnail])
    }

    /// P15.8: filmed in a look on the camera, also on the Lock Screen: the picture grids show has it, the source doesn't.
    @Test func aPhotoInALookShowsItWhereverItComesFrom() async throws {
        let engine = SimulatedCaptureEngine(multiCam: false)
        _ = await engine.start()
        var capture = CaptureResult(media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(), capturedAt: time)
        capture.look = .blackAndWhite
        let moment = try await saver().save(LockedCaptures.draft(capture, id: UUID()))
        #expect(moment.edits.look?.kind == .blackAndWhite)
        #expect(Set(moment.media.map(\.role)) == [.rearSource, .composedPreview, .thumbnail])
        func colour(_ role: MediaRole) async throws -> Int {
            let path = try #require(moment.media.first { $0.role == role }).relativePath
            let image = try #require(await ImageDecoding.thumbnail(try store.url(for: path), maxPixelSize: 16))
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            let context = try #require(CGContext(
                data: &pixels, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return stride(from: 0, to: pixels.count, by: 4).reduce(0) { $0 + abs(Int(pixels[$1]) - Int(pixels[$1 + 2])) }
        }
        // A look starts at 70 %: most of the colour goes.
        let source = try await colour(.rearSource)
        #expect(source > 1000)
        #expect(try await colour(.composedPreview) < source / 2)
        #expect(try await colour(.thumbnail) < source / 2)
    }

    /// TX04: a video's thumbnail shows the stickers on its first frame, not the ones that come later.
    @Test func aVideosThumbnailShowsItsFirstFramesStickers() throws {
        let black = try #require(CGContext(
            data: nil, width: 90, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage())
        func sun(from start: Double) -> MoviePlan.Overlay {
            MoviePlan.Overlay(
                id: UUID(), kind: .sticker, text: "", sticker: .sun, font: .bold, color: .sun, backing: .outline, start: start, duration: 5,
                centerX: 0.5, centerY: 0.5, scale: 1, rotation: 0
            )
        }
        #expect(MomentSaver.withPieces(black, [sun(from: 2)], format: .portrait) === black)
        let drawn = MomentSaver.withPieces(black, [sun(from: 0)], format: .portrait)
        #expect(drawn !== black && drawn.width == 90 && drawn.height == 160)
    }

    /// H.8: halves keep the composed halves as the picture tiles show, and a window for the card's switch.
    @Test func aHalvesPhotoKeepsHalvesAndTilesShowItsComposite() async throws {
        var capture = try await photo()
        capture.arrangement = .halves
        let moment = try await saver().save(MomentDraft(capture: capture, caption: "", window: window, promptID: nil))
        let layout = try #require(moment.pipLayout)
        #expect(layout.isHalves && layout.source == .frontSource)
        let composed = try #require(moment.media.first { $0.role == .composedPreview })
        #expect(composed.pixelWidth == 674 && composed.pixelHeight == 1200)
        let summary = MomentSummary(moment)
        #expect(summary.isHalves && summary.window == nil && summary.picture == TilePicture(path: composed.relativePath))
        #expect(summary.selfiePath != nil)
    }

    @Test func oldLayoutsWithoutAnArrangementAreTheWindow() throws {
        let json = #"{"centerX":0.5,"centerY":0.2,"scale":0.3,"shape":"roundedRectangle","rotation":-5.4,"source":"frontSource"}"#
        let layout = try JSONDecoder().decode(PiPLayout.self, from: Data(json.utf8))
        #expect(layout.arrangement == nil && !layout.isHalves)
        #expect(try JSONDecoder().decode(CameraSettings.self, from: JSONEncoder().encode(CameraSettings())).arrangement == .window)
    }

    @Test func theRecordingFormatIsKeptOnTheMoment() async throws {
        #expect(try await saver().save(MomentDraft(capture: try await photo(), caption: "", window: window, promptID: nil)).captureFormat == .portrait)
        var capture = try await video()
        capture.format = .landscape
        #expect(try await saver().save(MomentDraft(capture: capture, caption: "", window: window, promptID: nil)).captureFormat == .landscape)
    }

    @Test func aSwappedPhotoRemembersTheRearCameraIsInTheWindow() async throws {
        let moment = try await saver().save(MomentDraft(capture: try await photo(swapped: true), caption: "", window: window, promptID: nil))
        #expect(moment.title == nil && moment.note == nil)
        #expect(moment.pipLayout?.source == .rearSource)
        #expect(try #require(moment.media.first { $0.role == .frontSource }).pixelWidth == 360)
    }

    @Test func aVideoKeepsStreamsAndTimingWithoutAComposedFile() async throws {
        let capture = try await video()
        let promptID = UUID()
        let moment = try await saver().save(MomentDraft(capture: capture, caption: "", window: window, promptID: promptID))
        #expect(moment.mediaType == .video && moment.origin == .randomPrompt && moment.promptID == promptID)
        #expect(Set(moment.media.map(\.role)) == [.rearSource, .frontSource, .thumbnail])
        let rear = try #require(moment.media.first { $0.role == .rearSource })
        let front = try #require(moment.media.first { $0.role == .frontSource })
        #expect(rear.startOffset == nil && front.startOffset == 0.04)
        #expect(abs((rear.duration ?? 0) - 1) < 0.2)
        #expect(rear.codec != nil && !rear.hasAudio)
        #expect(rear.pixelWidth == 450 && rear.pixelHeight == 600)
        // The saved layout gives back the window the clip is composed with.
        let restored = try #require(moment.pipLayout).windowFrame(in: window.preview)
        #expect(abs(restored.frame.minX - window.frame.minX) < 0.01 && abs(restored.frame.minY - window.frame.minY) < 0.01)
        #expect(abs(restored.frame.height - window.frame.height) < 0.01)
    }

    @Test func tooLittleSpaceKeepsTheCaptureAndWritesNothing() async throws {
        let capture = try await photo()
        defer { capture.discardFiles() }
        await #expect(throws: SaveError.self) {
            _ = try await saver(freeBytes: 10_000_000).save(MomentDraft(capture: capture, caption: "", window: window, promptID: nil))
        }
        do {
            _ = try await saver(freeBytes: 10_000_000).save(MomentDraft(capture: capture, caption: "", window: window, promptID: nil))
        } catch let SaveError.lowStorage(shortfall) {
            #expect(shortfall > MomentSaver.reserve - 10_000_000)
        }
        #expect(try moments().isEmpty)
        #expect(try store.orphans(referenced: []).isEmpty)
        #expect(FileManager.default.fileExists(atPath: capture.mainURL.path))
    }

    @Test func aFailurePartWayRemovesWhatWasWrittenAndKeepsTheRest() async throws {
        let capture = try await photo()
        defer { capture.discardFiles() }
        // The selfie file disappears before the save: the main copy is rolled back, nothing is recorded.
        try FileManager.default.removeItem(at: try #require(capture.selfieURL))
        await #expect(throws: SaveError.failed) {
            _ = try await saver().save(MomentDraft(capture: capture, caption: "", window: window, promptID: nil))
        }
        #expect(try moments().isEmpty)
        #expect(try store.orphans(referenced: []).isEmpty)
        #expect(FileManager.default.fileExists(atPath: capture.mainURL.path))
    }

    @Test func aVoiceNoteThatCannotBeCopiedRollsBackEveryFile() async throws {
        let capture = try await photo()
        defer { capture.discardFiles() }
        // The voice note is copied last: its file is gone, so the sources, composite and thumbnail already written go too.
        let voice = ReviewVoiceNote(url: root.appending(path: "missing.m4a"), duration: 3, recordedAt: .now, transcript: nil)
        var draft = MomentDraft(capture: capture, caption: "", window: window, promptID: nil)
        draft.voice = voice
        await #expect(throws: SaveError.failed) { _ = try await saver().save(draft) }
        #expect(try moments().isEmpty)
        #expect(try store.orphans(referenced: []).isEmpty)
        #expect(FileManager.default.fileExists(atPath: capture.mainURL.path))
    }

    @Test func aMomentWithoutASelfieHasNoWindow() async throws {
        let engine = SimulatedCaptureEngine(multiCam: false)
        _ = await engine.start()
        let photo = try await engine.capturePhoto(flash: .off, silent: true)
        let capture = CaptureResult(media: .photo(photo), window: nil, capturedAt: time)
        let moment = try await saver().save(MomentDraft(capture: capture, caption: "", window: nil, promptID: nil))
        #expect(moment.pipLayout == nil)
        #expect(Set(moment.media.map(\.role)) == [.rearSource, .thumbnail])
    }

    /// P8.8: the new moment links to what it repeats, or to its first; nothing else is copied from it.
    @Test func aRepeatLinksToItsSource() async throws {
        let source = Moment(captured: time, origin: .manual, mediaType: .photo, createdAt: .now)
        source.note = "Old note"
        source.mood = .calm
        container.mainContext.insert(source)
        try container.mainContext.save()
        var draft = MomentDraft(capture: try await photo(), caption: "", window: window, promptID: nil)
        draft.repeatOf = source.id
        let moment = try await saver().save(draft)
        #expect(moment.repeatOfMomentID == source.id)
        #expect(moment.note == nil && moment.mood == nil && moment.origin == .manual)

        source.deletedAt = .now
        var late = MomentDraft(capture: try await photo(), caption: "", window: window, promptID: nil)
        late.repeatOf = source.id
        #expect(try await saver().save(late).repeatOfMomentID == nil)
    }

    /// rev-capture 19: iOS ended the app after the commit, before the draft went: saving it again makes no second moment.
    @Test func savingTheSameDraftAgainKeepsOneMoment() async throws {
        var draft = MomentDraft(capture: try await photo(), caption: "", window: window, promptID: nil)
        draft.momentID = UUID()
        let mainURL = draft.capture.mainURL
        try FileManager.default.copyItem(at: mainURL, to: mainURL.appendingPathExtension("keep"))
        let first = try await saver().save(draft)
        try FileManager.default.moveItem(at: mainURL.appendingPathExtension("keep"), to: mainURL)
        let again = try await saver().save(draft)
        #expect(first.id == draft.momentID && again.id == first.id)
        #expect(try moments().count == 1)
        #expect(!FileManager.default.fileExists(atPath: mainURL.path))
    }

    /// rev-capture 18: a note saved before its words were ready gets them later; one replaced meanwhile doesn't.
    @Test func aSavedVoiceNoteGetsItsWordsLater() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: 1.2)
        var draft = MomentDraft(capture: try await photo(), caption: "", window: window, promptID: nil)
        draft.voice = ReviewVoiceNote(url: url, duration: 1.2, recordedAt: time.instant)
        let moment = try await saver().save(draft)
        #expect(moment.voiceNotes.first?.transcript == nil)
        await SavedTranscripts.fill(moment.id, context: container.mainContext, store: store, transcriber: SimulatedTranscriber(text: "first snow"))
        #expect(moment.voiceNotes.first?.transcript == "first snow")
        await SavedTranscripts.fill(moment.id, context: container.mainContext, store: store, transcriber: SimulatedTranscriber(text: "other"))
        #expect(moment.voiceNotes.first?.transcript == "first snow")
    }

    @Test func tagsAndMoodAreSaved() async throws {
        var draft = MomentDraft(capture: try await photo(), caption: "", window: window, promptID: nil)
        draft.tags = ["Lena", "bike"]
        draft.mood = .heavy
        let moment = try await saver().save(draft)
        #expect(moment.tags == ["Lena", "bike"] && moment.mood == .heavy)
    }
}
