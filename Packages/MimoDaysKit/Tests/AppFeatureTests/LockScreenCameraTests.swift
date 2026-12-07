@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// P6.1: what the Lock Screen camera keeps, and how it comes in as moments when MimoDays opens.
@MainActor
struct LockScreenCameraTests {
    private let content = FileManager.default.temporaryDirectory.appending(path: "LockScreenCameraTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let time = CaptureTime(instant: Date(timeIntervalSince1970: 1_800_000_000), timeZone: .gmt)

    private func capture(at time: CaptureTime) async throws -> CaptureResult {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        return CaptureResult(media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(), capturedAt: time)
    }

    @Test func aKeptCaptureReadsBackWithItsFilesWhereTheyAreNow() async throws {
        let later = try await capture(at: CaptureTime(instant: time.instant + 60, timeZone: .gmt))
        let first = try await capture(at: time)
        try LockedCaptures.keep(later, in: content)
        try LockedCaptures.keep(first, in: content)
        // The files moved in: nothing is left where the camera wrote them.
        #expect(!FileManager.default.fileExists(atPath: first.mainURL.path))
        // A folder the camera didn't finish (no capture.json) is passed over.
        try FileManager.default.createDirectory(at: content.appending(path: UUID().uuidString), withIntermediateDirectories: true)

        let found = LockedCaptures.read(content)
        #expect(found.isComplete)
        // One whose files moved in but whose capture.json never came keeps the folder from being cleared.
        let unfinished = content.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: unfinished.appending(path: "main.mov"))
        #expect(!LockedCaptures.read(content).isComplete && LockedCaptures.read(content).captures.count == 2)
        let kept = found.captures
        #expect(kept.count == 2)
        #expect(kept.map(\.capture.capturedAt) == [first.capturedAt, later.capturedAt])
        for (_, capture) in kept {
            #expect(capture.mainURL.path.hasPrefix(content.path))
            #expect(FileManager.default.fileExists(atPath: capture.mainURL.path))
            if let selfie = capture.selfieURL { #expect(FileManager.default.fileExists(atPath: selfie.path)) }
        }
    }

    @Test func aCaptureBecomesOneMomentEvenWhenBroughtInTwice() async throws {
        try LockedCaptures.keep(try await capture(at: time), in: content)
        let (id, capture) = try #require(LockedCaptures.read(content).captures.first)
        let draft = LockedCaptures.draft(capture, id: id)
        #expect(draft.momentID == id)
        #expect(draft.caption.isEmpty)
        #expect((draft.window != nil) == (capture.selfieURL != nil))

        let container = try TestStore.container()
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "LockScreenCameraTests-media-\(UUID().uuidString)"))
        let saver = MomentSaver(context: container.mainContext, store: store, clock: TestDateProvider(), freeBytes: { nil })
        let moment = try await saver.save(draft)
        #expect(moment.id == id)
        #expect(moment.capturedAt == time.instant)
        // The system didn't clear the folder yet: the next launch finds it again, and nothing is saved twice.
        let again = try #require(LockedCaptures.read(content).captures.first)
        _ = try await saver.save(LockedCaptures.draft(again.capture, id: again.id))
        #expect(try container.mainContext.fetchCount(FetchDescriptor<Moment>()) == 1)
    }

    @Test func aCaptureThatCantBeReadKeepsItsFolder() throws {
        let broken = content.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not a capture".utf8).write(to: broken.appending(path: LockedCaptures.captureName))
        #expect(!LockedCaptures.read(content).isComplete)
        #expect(!LockedCaptures.read(content.appending(path: "missing")).isComplete)
    }
}
