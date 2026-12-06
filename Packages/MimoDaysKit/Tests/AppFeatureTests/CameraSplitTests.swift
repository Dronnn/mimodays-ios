@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// N2 (Penpot §X4): keeping one of a moment's two cameras; the other waits in Recently deleted and goes back on Recover.
@MainActor
@Suite(.serialized)
struct CameraSplitTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let clock = TestDateProvider(Date(timeIntervalSince1970: 1_794_398_400))

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Split-\(UUID().uuidString)"))
    }

    private var library: MediaLibrary { MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()) }
    private var split: CameraSplit { CameraSplit(library: library, now: { [clock] in clock.now() }) }

    private func moment(video: Bool) async throws -> Moment {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: container.mainContext, store: store, clock: clock, freeBytes: { nil })
        let media: CaptureResult.Media = video
            ? .video(try await engine.record(limit: .seconds(1))) : .photo(try await engine.capturePhoto(flash: .off, silent: true))
        let capture = CaptureResult(media: media, window: .init(), capturedAt: CaptureTime(instant: clock.now(), timeZone: .gmt))
        let draft = MomentDraft(
            capture: capture, caption: "Lunch",
            window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
            promptID: nil
        )
        return try await saver.save(draft)
    }

    private func sources(_ moment: Moment) -> [MomentMedia] {
        moment.media.filter { $0.role == .rearSource || $0.role == .frontSource }
    }

    private func fetch(_ id: UUID) throws -> Moment? {
        try container.mainContext.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first
    }

    @Test func theSelfieGoesToRecentlyDeletedAndTheMainStaysAlone() async throws {
        let moment = try await moment(video: false)
        moment.isLocked = true
        let (main, selfie) = try #require(CameraSplit.cameras(of: moment))
        let layout = moment.pipLayout
        let selfiePath = selfie.relativePath
        let partID = try await split.delete(.selfie, of: moment)

        #expect(sources(moment).map(\.relativePath) == [main.relativePath])
        #expect(moment.pipLayout == nil && moment.deletedAt == nil && moment.title == "Lunch")
        #expect(!moment.media.contains { $0.role == .composedPreview })
        #expect(moment.media.contains { $0.role == .thumbnail })
        #expect(ViewerMoment(moment).selfiePath == nil && ViewerMoment(moment).mainPath == main.relativePath)
        #expect(!CameraSplit.canSplit(moment))

        let part = try #require(try fetch(partID))
        #expect(part.deletedAt == clock.now() && part.splitFromMomentID == moment.id && part.splitLayout == layout)
        #expect(sources(part).map(\.relativePath) == [selfiePath] && part.media.contains { $0.role == .thumbnail })
        #expect(part.localDay == moment.localDay && part.mediaType == .photo && part.isLocked)
        #expect(ViewerMoment(part).mainPath == selfiePath)
    }

    /// R12: a moment locked only by its collection gives the deleted camera the lock too.
    @Test func aCollectionsLockGoesWithTheDeletedCamera() async throws {
        let moment = try await moment(video: false)
        let context = container.mainContext
        let collection = MomentCollection(title: "Italy", sortOrder: 0)
        collection.isLocked = true
        context.insert(collection)
        context.insert(CollectionMembership(collection: collection, moment: moment, position: 0))
        try context.save()
        let partID = try await split.delete(.selfie, of: moment)
        #expect(try #require(try fetch(partID)).isLocked)
    }

    @Test func theMainDeletedLeavesTheSelfieFillingTheCard() async throws {
        let moment = try await moment(video: true)
        let (_, selfie) = try #require(CameraSplit.cameras(of: moment))
        try await split.delete(.main, of: moment)
        #expect(sources(moment).map(\.relativePath) == [selfie.relativePath])
        let viewed = ViewerMoment(moment)
        #expect(viewed.mainPath == selfie.relativePath && viewed.selfiePath == nil && viewed.video?.layout == nil)
    }

    @Test func recoverPutsTheCameraBack() async throws {
        let moment = try await moment(video: true)
        let layout = moment.pipLayout
        let before = Set(sources(moment).map(\.relativePath))
        let partID = try await split.delete(.selfie, of: moment)

        let model = RecentlyDeletedModel(library: library, clock: clock)
        let recovered = model.recover([partID])
        await model.pictures?.value
        #expect(recovered == [partID])
        #expect(try fetch(partID) == nil)
        #expect(moment.media.contains { $0.role == .thumbnail })
        #expect(Set(sources(moment).map(\.relativePath)) == before && moment.pipLayout == layout)
        #expect(CameraSplit.canSplit(moment))
    }

    @Test func withItsMomentGoneTheCameraComesBackAlone() async throws {
        let moment = try await moment(video: false)
        let partID = try await split.delete(.selfie, of: moment)
        try DeletionStore(context: container.mainContext, store: store).moveToRecentlyDeleted([moment.id])

        let recovered = RecentlyDeletedModel(library: library, clock: clock).recover([partID])
        #expect(recovered == [partID])
        let part = try #require(try fetch(partID))
        #expect(part.deletedAt == nil && part.splitFromMomentID == nil && part.splitLayout == nil)
        #expect(sources(part).count == 1 && moment.deletedAt != nil)
    }

    @Test func aMomentOfOneCameraOrInTheVaultHasNothingToKeep() async throws {
        let moment = try await moment(video: false)
        moment.isInVault = true
        #expect(!CameraSplit.canSplit(moment))
        moment.isInVault = false
        moment.pipLayout = nil
        #expect(!CameraSplit.canSplit(moment))
        await #expect(throws: CameraSplit.SplitError.self) { try await split.delete(.selfie, of: moment) }
    }
}
