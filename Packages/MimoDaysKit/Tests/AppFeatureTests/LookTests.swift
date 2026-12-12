@testable import AppFeature
@testable import Core
import CoreGraphics
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// N25 (FX01/FX02): looks drawn over pictures, the files left as they are.
@MainActor
@Suite(.serialized)
struct LookTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let clock = TestDateProvider(Date(timeIntervalSince1970: 1_794_398_400))

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Look-\(UUID().uuidString)"))
    }

    private var library: MediaLibrary { MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()) }

    @Test func noneLeavesTheStillAsItIs() throws {
        let image = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        #expect(LookFilter.image(image, look: nil) === image)
        #expect(LookFilter.image(image, look: VideoLook(kind: .warm, strength: 0)) === image)
        #expect(LookFilter.image(image, look: VideoLook(kind: .blackAndWhite)) !== image)
    }

    @Test func aPhotosLookGoesIntoItsPicturesNotItsFiles() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        let capture = CaptureResult(
            media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(),
            capturedAt: CaptureTime(instant: clock.now(), timeZone: .gmt)
        )
        let moment = try await saver.save(MomentDraft(
            capture: capture, caption: "",
            window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
            promptID: nil
        ))
        let sources = Set(moment.media.filter { $0.role == .rearSource || $0.role == .frontSource }.map(\.checksum))
        let composed = try #require(moment.media.first { $0.role == .composedPreview }?.checksum)
        moment.edits = MomentEdits(look: VideoLook(kind: .oldFilm))
        await MomentPictures(library: library).refresh(ViewerMoment(moment))
        #expect(Set(moment.media.filter { $0.role == .rearSource || $0.role == .frontSource }.map(\.checksum)) == sources)
        #expect(moment.media.first { $0.role == .composedPreview }?.checksum != composed)
        #expect(ViewerMoment(moment).look == VideoLook(kind: .oldFilm))
        // Today, Day and Then/Now draw the look over the cameras' files, the window apart.
        let summary = MomentSummary(moment)
        #expect(summary.picture == TilePicture(path: try #require(summary.mainPath), look: VideoLook(kind: .oldFilm)))
        #expect(summary.window == TilePicture(path: try #require(summary.selfiePath), look: VideoLook(kind: .oldFilm)))
    }
}
