import Foundation
@testable import ShareFeature
import Testing

/// P3d: a Save waits in the inbox whole or not at all, and is taken out once.
struct ShareInboxTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ShareInboxTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func file(_ name: String, _ text: String = "bytes") throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aFinishedSaveIsTakenWithItsFilesAndLeavesWhenIn() throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let folder = try inbox.open()
        let still = try folder.put(try file("a.heic", "still"))
        let motion = try folder.put(try file("a.mov", "motion"))
        let video = try folder.put(try file("b.mp4", "video"))
        let sharedAt = Date(timeIntervalSince1970: 1_790_000_000)
        try folder.finish(sharedAt: sharedAt, keepsPlace: false, items: [
            .photo(file: still, motion: motion, isLivePhoto: true), .video(file: video), .text("A long walk"),
        ])

        let deliveries = inbox.deliveries()
        #expect(deliveries.count == 1)
        let taken = inbox.take(try #require(deliveries.first)) { ext in self.root.appending(path: "\(UUID().uuidString).\(ext)") }
        #expect(taken.delivery.keepsPlace == false)
        #expect(taken.texts == ["A long walk"])
        #expect(taken.files.count == 2)
        let photo = try #require(taken.files.first)
        #expect(!photo.isVideo && photo.isLivePhoto && photo.date == sharedAt)
        #expect(try String(contentsOf: photo.url, encoding: .utf8) == "still")
        #expect(try String(contentsOf: #require(photo.motionURL), encoding: .utf8) == "motion")
        #expect(taken.files[1].isVideo && taken.isWhole)
        // It waits until it came in: its texts go first, then the whole Save.
        inbox.removeTexts(try #require(deliveries.first))
        #expect(inbox.deliveries().first?.items.count == 2)
        inbox.remove(try #require(deliveries.first))
        #expect(inbox.deliveries().isEmpty)
    }

    @Test func anUnfinishedSaveIsNotADeliveryAndGoesAfterADay() throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let folder = try inbox.open()
        _ = try folder.put(try file("c.jpg"))
        #expect(inbox.deliveries().isEmpty)
        inbox.removeUnfinished(now: .now)
        #expect(FileManager.default.fileExists(atPath: folder.url.path(percentEncoded: false)))
        inbox.removeUnfinished(now: .now.addingTimeInterval(25 * 3600))
        #expect(!FileManager.default.fileExists(atPath: folder.url.path(percentEncoded: false)))
    }

    @Test func aDiscardedSaveLeavesNothing() throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let folder = try inbox.open()
        _ = try folder.put(try file("d.jpg"))
        folder.discard()
        #expect(!FileManager.default.fileExists(atPath: folder.url.path(percentEncoded: false)))
    }

    @Test func savesComeOldestFirst() throws {
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let later = try inbox.open()
        try later.finish(sharedAt: Date(timeIntervalSince1970: 2_000), keepsPlace: true, items: [.text("later")])
        let earlier = try inbox.open()
        try earlier.finish(sharedAt: Date(timeIntervalSince1970: 1_000), keepsPlace: true, items: [.text("earlier")])
        #expect(inbox.deliveries().map(\.items) == [[.text("earlier")], [.text("later")]])
    }
}
