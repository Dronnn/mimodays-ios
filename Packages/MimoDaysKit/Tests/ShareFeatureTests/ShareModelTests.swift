import CoreGraphics
import Foundation
import ImageIO
@testable import ShareFeature
import Testing
import UniformTypeIdentifiers

/// P3d: what Share handed over becomes previews by the files' own dates, words join one written moment, and Save
/// leaves one sealed Save in the inbox.
@MainActor
struct ShareModelTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ShareModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// A small JPEG taken "2026:11:11 18:42:05" at +04:00.
    private func photo() throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let context = CGContext(
            data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.8, green: 0.5, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let url = root.appending(path: "\(UUID().uuidString).jpg")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let properties: [CFString: Any] = [kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:11:11 18:42:05", kCGImagePropertyExifOffsetTimeOriginal: "+04:00",
        ]]
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return url
    }

    @Test func filesByTheirDateAndWordsAsOneWrittenMoment() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let inbox = ShareInbox(directory: root.appending(path: "Inbox"))
        let model = ShareModel(providers: [], inbox: inbox, now: { now })
        let picture = try photo()
        let broken = root.appending(path: "broken.jpg")
        try Data("not a picture".utf8).write(to: broken)
        await model.show([
            .file(PickedFile(url: picture, isVideo: false)), .text(" Soup "), .text("Soup"), .text("https://example.com"),
            .file(PickedFile(url: broken, isVideo: false)),
        ], offered: 6)

        #expect(model.phase == .ready)
        #expect(model.previews.count == 2)
        #expect(model.leftOut == 2)
        let photo = try #require(model.previews.first { $0.kind == .photo(isLivePhoto: false) })
        #expect(photo.capturedAt == MediaMetadata.captureTime(exif: "2026:11:11 18:42:05", offset: "+04:00"))
        #expect(model.previews.contains { $0.kind == .text("Soup\n\nhttps://example.com") && $0.capturedAt.instant == now })

        #expect(model.save())
        let delivery = try #require(inbox.deliveries().first)
        #expect(delivery.sharedAt == now)
        #expect(delivery.items.count == 2)
        #expect(delivery.items.contains(.text("Soup\n\nhttps://example.com")))
        #expect(!FileManager.default.fileExists(atPath: photo.file!.url.path(percentEncoded: false)))
    }

    @Test func nothingUsableIsEmptyAndSavesNothing() async {
        let model = ShareModel(providers: [], inbox: ShareInbox(directory: root.appending(path: "Inbox")))
        await model.show([.text("  ")], offered: 1)
        #expect(model.phase == .empty)
        #expect(!model.save())
    }
    /// Photos' Share hands a third-party extension only a Live Photo's still (on device, 2026-12-04): no Live badge,
    /// and the screen says how to keep the motion.
    @Test func aLivePhotoWithoutItsMotionIsAPhotoAndSaysSo() async throws {
        let model = ShareModel(providers: [], inbox: ShareInbox(directory: root.appending(path: "Inbox")))
        await model.show([.file(PickedFile(url: try photo(), isVideo: false, isLivePhoto: true))], offered: 1)
        #expect(model.previews.map(\.kind) == [.photo(isLivePhoto: false)])
        #expect(model.livePhotosAsStills == 1)
    }

    @Test func aLivePhotoWithItsMotionKeepsItsBadge() async throws {
        let model = ShareModel(providers: [], inbox: ShareInbox(directory: root.appending(path: "Inbox")))
        let still = try photo()
        let motion = root.appending(path: "motion.mov")
        try Data().write(to: motion)
        await model.show([.file(PickedFile(url: still, isVideo: false, motionURL: motion, isLivePhoto: true))], offered: 1)
        #expect(model.previews.map(\.kind) == [.photo(isLivePhoto: true)])
        #expect(model.livePhotosAsStills == 0)
    }
}

/// Shared text arrives as bytes too: UTF-8, or a property list or keyed archive with the string (Notes, 2026-12-04).
struct SharedTextTests {
    @Test func bytesAreReadAsUTF8OrAnArchivedString() throws {
        #expect(SharedItems.text(from: Data("Шин маркет".utf8)) == "Шин маркет")
        let archive = try NSKeyedArchiver.archivedData(withRootObject: "домашка нем" as NSString, requiringSecureCoding: true)
        #expect(SharedItems.text(from: archive) == "домашка нем")
        let plist = try PropertyListSerialization.data(fromPropertyList: "стр 108-109", format: .binary, options: 0)
        #expect(SharedItems.text(from: plist) == "стр 108-109")
    }

    /// Bytes that aren't UTF-8 are left out, never guessed as another encoding (the CJK garble of 2026-12-04).
    @Test func otherBytesAreNotGuessed() {
        #expect(SharedItems.text(from: Data([0x41, 0xd8, 0xff])) == nil)
        #expect(SharedItems.text(from: Data("A".utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] })) == nil)
    }

    /// Codex review: text that only starts like a property list, and UTF-16 with its mark, still come in.
    @Test func textThatLooksLikeAnArchiveOrIsUTF16IsKept() throws {
        #expect(SharedItems.text(from: Data("bplist example".utf8)) == "bplist example")
        let utf16 = try #require("Шин маркет".data(using: .utf16))
        #expect(SharedItems.text(from: utf16) == "Шин маркет")
    }
}
