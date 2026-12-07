@testable import AppFeature
import Core
import Foundation
import Persistence
import ShareFeature
import SwiftData
import TestSupport
import Testing

/// P3d: a Save from the share extension comes in once, as Import would bring it, a text as a written moment.
@MainActor
@Suite(.serialized)
struct ShareIntakeTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let root = FileManager.default.temporaryDirectory.appending(path: "ShareIntake-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        store = try MediaStore(root: root.appending(path: "Media"))
    }

    private func bringIn(_ inbox: ShareInbox, freeBytes: @escaping @Sendable () -> Int64? = { nil }) async -> Bool {
        await ShareIntake.bringIn(
            inbox, library: MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()),
            saver: MomentSaver(context: container.mainContext, store: store, freeBytes: freeBytes), lookup: SimulatedPlaceLookup()
        )
    }

    private func moments() throws -> [Moment] {
        try container.mainContext.fetch(FetchDescriptor<Moment>(sortBy: [SortDescriptor(\.capturedAt)]))
    }

    @Test func aSavedPhotoAndTextComeInOnce() async throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let photo = root.appending(path: "shared.jpg")
        try PhotoImportTests.photo.write(to: photo)
        let folder = try inbox.open()
        let name = try folder.put(photo)
        let sharedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        try folder.finish(sharedAt: sharedAt, keepsPlace: false, items: [.photo(file: name, motion: nil, isLivePhoto: false), .text("  A long walk  ")], timeZone: tokyo)

        #expect(await bringIn(inbox))
        let saved = try moments()
        #expect(saved.count == 2)
        // The photo keeps the day it was taken, without its place; the text is dated when and where it was shared.
        #expect(saved[0].mediaType == .photo && saved[0].origin == .imported && saved[0].location == nil)
        #expect(saved[0].capturedAt == MediaMetadata.captureTime(exif: "2026:11:11 18:42:05", offset: "+04:00")?.instant)
        #expect(saved[1].mediaType == .text && saved[1].note == "A long walk" && saved[1].capturedAt == sharedAt && saved[1].timeZoneID == "Asia/Tokyo")
        #expect(inbox.deliveries().isEmpty)

        #expect(await bringIn(inbox) == false)
        #expect(try moments().count == 2)
    }

    @Test func theSamePhotoSharedAgainIsNotASecondMoment() async throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        for _ in 0 ..< 2 {
            let photo = root.appending(path: "\(UUID().uuidString).jpg")
            try PhotoImportTests.photo.write(to: photo)
            let folder = try inbox.open()
            try folder.finish(sharedAt: .now, keepsPlace: true, items: [.photo(file: try folder.put(photo), motion: nil, isLivePhoto: false)])
        }
        #expect(await bringIn(inbox))
        #expect(try moments().count == 1)
        #expect(try moments().first?.location != nil)
    }

    @Test func aSaveThatDidntComeInWaitsAndItsTextComesOnce() async throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let photo = root.appending(path: "full.jpg")
        try PhotoImportTests.photo.write(to: photo)
        let folder = try inbox.open()
        try folder.finish(sharedAt: .now, keepsPlace: false, items: [.photo(file: try folder.put(photo), motion: nil, isLivePhoto: false), .text("Rain")])

        // No space: the text comes in, the photo waits.
        _ = await bringIn(inbox, freeBytes: { 0 })
        #expect(try moments().map(\.mediaType) == [.text])
        #expect(inbox.deliveries().first?.items.count == 1)

        #expect(await bringIn(inbox))
        #expect(try moments().map(\.mediaType).sorted { $0.rawValue < $1.rawValue } == [.photo, .text])
        #expect(inbox.deliveries().isEmpty)
    }

    @Test func noInboxBringsNothing() async {
        #expect(await ShareIntake.bringIn(
            nil, library: MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()),
            saver: MomentSaver(context: container.mainContext, store: store, freeBytes: { nil }), lookup: SimulatedPlaceLookup()
        ) == false)
    }
}
