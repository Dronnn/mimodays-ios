import Foundation
import os

/// P3d: what "Add to MimoDays" saved from another app's Share, waiting in the App Group until MimoDays opens and
/// brings it in (the archive lives in the app's own container). Each Save is one folder: its files, then
/// `delivery.json` naming them, written last, so a folder without it is a Save that didn't finish.
public struct ShareInbox: Sendable {
    public static let appGroup = "group.com.mrmaier.MimoDays"

    /// One item of a Save, by file name inside its folder.
    public enum Item: Codable, Equatable, Sendable {
        case photo(file: String, motion: String?, isLivePhoto: Bool)
        case video(file: String)
        case text(String)
    }

    public struct Delivery: Codable, Equatable, Sendable {
        public var id: UUID
        /// When Save was tapped: a text's time, and a file's when it has no date of its own.
        public var sharedAt: Date
        public var keepsPlace: Bool
        public var items: [Item]
        /// Where Save was tapped: a text keeps that day even if the app opens after a flight.
        public var timeZoneID: String?

        public init(id: UUID = UUID(), sharedAt: Date, keepsPlace: Bool, items: [Item], timeZoneID: String? = TimeZone.current.identifier) {
            self.id = id
            self.sharedAt = sharedAt
            self.keepsPlace = keepsPlace
            self.items = items
            self.timeZoneID = timeZoneID
        }

        public var timeZone: TimeZone { timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current }
    }

    /// A Save copied out of the inbox: its files in tmp, ready for the import. The Save stays in the inbox until
    /// `remove` after the import, so one never brought in (MimoDays ended, no space) comes in next time.
    public struct Taken: Sendable {
        public var delivery: Delivery
        public var files: [PickedFile]
        public var texts: [String]
        /// Every file of the Save was copied.
        public var isWhole = true
    }

    public let directory: URL
    private static let logger = Logger(subsystem: "MimoDays", category: "Share")
    private static let manifest = "delivery.json"
    private static let protection = FileProtectionType.completeUntilFirstUserAuthentication

    public init(directory: URL) {
        self.directory = directory
    }

    /// The App Group's inbox; nil where the group isn't there (tests, a build without the entitlement).
    public static var shared: ShareInbox? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { ShareInbox(directory: $0.appending(path: "Inbox", directoryHint: .isDirectory)) }
    }

    /// A new folder for one Save; `put` copies into it and `finish` seals it.
    public func open() throws -> Folder {
        let id = UUID()
        let folder = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: Self.protection])
        return Folder(id: id, url: folder)
    }

    public struct Folder: Sendable {
        public let id: UUID
        public let url: URL

        /// Copies (or moves, for a file that is already this Save's own) a file in and returns its name there.
        public func put(_ file: URL, moving: Bool = false) throws -> String {
            let name = "\(UUID().uuidString).\(file.pathExtension.isEmpty ? "dat" : file.pathExtension)"
            let target = url.appending(path: name)
            if moving { try FileManager.default.moveItem(at: file, to: target) } else { try FileManager.default.copyItem(at: file, to: target) }
            return name
        }

        /// Writes the manifest last: from now on the Save is in the inbox.
        public func finish(sharedAt: Date, keepsPlace: Bool, items: [Item], timeZone: TimeZone = .current) throws {
            let delivery = Delivery(id: id, sharedAt: sharedAt, keepsPlace: keepsPlace, items: items, timeZoneID: timeZone.identifier)
            let data = try JSONEncoder().encode(delivery)
            try data.write(to: url.appending(path: ShareInbox.manifest), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }

        /// A Save that won't finish (Cancel, a failure) leaves nothing behind.
        public func discard() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Finished Saves, oldest first.
    public func deliveries() -> [Delivery] {
        folders().compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: Self.manifest)) else { return nil }
            return try? JSONDecoder().decode(Delivery.self, from: data)
        }
        .sorted { $0.sharedAt < $1.sharedAt }
    }

    /// Copies a Save's files to `tmp` (the import's own folder); the Save stays in the inbox until `remove`. A second
    /// import of the same files is skipped by the import (files already here), and its texts go with `removeTexts`.
    public func take(_ delivery: Delivery, into target: (String) throws -> URL = PickedFile.target(extension:)) -> Taken {
        let folder = directory.appending(path: delivery.id.uuidString, directoryHint: .isDirectory)
        var files: [PickedFile] = []
        var texts: [String] = []
        var isWhole = true
        func move(_ name: String) -> URL? {
            let source = folder.appending(path: name)
            // Gone is left out: a Save never waits for a file that isn't there.
            guard FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) else { return nil }
            guard let destination = try? target((name as NSString).pathExtension) else {
                isWhole = false
                return nil
            }
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                return destination
            } catch {
                isWhole = false
                Self.logger.error("A shared file couldn't be taken: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        for item in delivery.items {
            switch item {
            case let .photo(file, motion, isLivePhoto):
                guard let still = move(file) else { continue }
                files.append(PickedFile(url: still, isVideo: false, motionURL: motion.flatMap(move), isLivePhoto: isLivePhoto, date: delivery.sharedAt))
            case let .video(file):
                guard let video = move(file) else { continue }
                files.append(PickedFile(url: video, isVideo: true, date: delivery.sharedAt))
            case let .text(text):
                texts.append(text)
            }
        }
        return Taken(delivery: delivery, files: files, texts: texts, isWhole: isWhole)
    }

    /// The Save came in: it leaves the inbox.
    public func remove(_ delivery: Delivery) {
        try? FileManager.default.removeItem(at: directory.appending(path: delivery.id.uuidString, directoryHint: .isDirectory))
    }

    /// Its texts came in: a Save brought in again (its files failed) doesn't bring them twice.
    public func removeTexts(_ delivery: Delivery) {
        var rest = delivery
        rest.items.removeAll { if case .text = $0 { true } else { false } }
        guard rest.items != delivery.items, let data = try? JSONEncoder().encode(rest) else { return }
        let url = directory.appending(path: delivery.id.uuidString, directoryHint: .isDirectory).appending(path: Self.manifest)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Saves that never finished and are older than a day (the extension was killed mid-copy) go.
    public func removeUnfinished(olderThan age: TimeInterval = 24 * 3600, now: Date = .now) {
        for folder in folders() where !FileManager.default.fileExists(atPath: folder.appending(path: Self.manifest).path(percentEncoded: false)) {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
            if now.timeIntervalSince(created) > age { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Delete all data: nothing shared waits any more.
    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func folders() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles))?
            .filter(\.hasDirectoryPath) ?? []
    }
}
