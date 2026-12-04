import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// The picked photo or video, copied to tmp as Photos stores it (HEIC stays HEIC, with its EXIF).
public struct PickedFile: Transferable, Sendable {
    public let url: URL
    public let isVideo: Bool
    /// P8.6: a Live Photo's paired motion.
    public var motionURL: URL?
    /// A Live Photo, with or without its motion: without it, E05 asks before importing the still alone.
    public var isLivePhoto = false
    /// P8.12: when the file has no date of its own, the one its source gave (a Journaling Suggestion's photo).
    public var date: Date?

    public init(url: URL, isVideo: Bool, motionURL: URL? = nil, isLivePhoto: Bool = false, date: Date? = nil) {
        self.url = url
        self.isVideo = isVideo
        self.motionURL = motionURL
        self.isLivePhoto = isLivePhoto
        self.date = date
    }

    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in PickedFile(url: try copy(received.file), isVideo: true) }
        FileRepresentation(importedContentType: .image) { received in PickedFile(url: try copy(received.file), isVideo: false) }
    }

    public static func target(extension pathExtension: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Import", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(UUID().uuidString).\(pathExtension.isEmpty ? "dat" : pathExtension)")
    }

    public static func copy(_ file: URL) throws -> URL {
        let target = try target(extension: file.pathExtension)
        try FileManager.default.copyItem(at: file, to: target)
        return target
    }
}
