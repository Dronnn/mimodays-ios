import Foundation
import os
import Photos
import UIKit
import UniformTypeIdentifiers

/// P3d: one thing another app's Share handed over, loaded into the extension's tmp.
public enum SharedItem: Sendable, Equatable {
    case file(PickedFile)
    case text(String)
}

extension PickedFile: Equatable {
    public static func == (lhs: PickedFile, rhs: PickedFile) -> Bool {
        lhs.url == rhs.url && lhs.isVideo == rhs.isVideo && lhs.motionURL == rhs.motionURL && lhs.isLivePhoto == rhs.isLivePhoto
    }
}

/// Reads Share's attachments: a Live Photo as its still and motion, a video or photo as its file (or its bytes when
/// an app hands over only those), a text or a web link as words. Anything else is left out.
@MainActor
public enum SharedItems {
    private static let logger = Logger(subsystem: "MimoDays", category: "Share")

    public static func load(_ providers: [NSItemProvider]) async -> [SharedItem] {
        var items: [SharedItem] = []
        for provider in providers {
            if let item = await load(provider) { items.append(item) }
        }
        return items
    }

    static func load(_ provider: NSItemProvider) async -> SharedItem? {
        if provider.hasItemConformingToTypeIdentifier(UTType.livePhotoBundle.identifier),
           let file = try? await file(provider, type: .livePhotoBundle, convert: LivePhotoFiles.split(bundle:)) {
            return .file(file)
        }
        if provider.canLoadObject(ofClass: PHLivePhoto.self), let livePhoto = await object(provider, PHLivePhoto.self),
           let file = try? await LivePhotoFiles.write(livePhoto) {
            return .file(file)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier),
           let file = try? await file(provider, type: .movie, convert: { PickedFile(url: try PickedFile.copy($0), isVideo: true) }) {
            return .file(file)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let isLive = provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier)
            if var file = try? await file(provider, type: .image, convert: { PickedFile(url: try PickedFile.copy($0), isVideo: false) }) {
                file.isLivePhoto = isLive
                return .file(file)
            }
            // Some apps hand over a picture, not a file.
            if let image = await object(provider, UIImage.self), let data = image.jpegData(compressionQuality: 0.92),
               let url = try? PickedFile.target(extension: "jpg"), (try? data.write(to: url)) != nil {
                return .file(PickedFile(url: url, isVideo: false))
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let text = await text(provider) {
            return .text(text)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), let url = await object(provider, NSURL.self) as URL?, !url.isFileURL {
            return .text(url.absoluteString)
        }
        logger.info("A shared item of types \(provider.registeredTypeIdentifiers, privacy: .public) was left out")
        return nil
    }

    /// Notes hands over plain text that doesn't load as a string object, as an item that is a string, its bytes or
    /// an archive of them (2026-12-04, on device).
    private static func text(_ provider: NSItemProvider) async -> String? {
        if let text = await object(provider, NSString.self) { return text as String }
        let item: Handed<NSSecureCoding> = await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in continuation.resume(returning: Handed(value: item)) }
        }
        switch item.value {
        case let text as String: return text
        case let text as NSAttributedString: return text.string
        case let data as Data: if let text = text(from: data) { return text }
        case let url as URL where url.isFileURL: if let text = (try? Data(contentsOf: url)).flatMap(text(from:)) { return text }
        default: break
        }
        if let data = await data(provider, type: .plainText) { return text(from: data) }
        return nil
    }

    /// UTF-8 text, UTF-16 text with its byte-order mark, or a property list or keyed archive holding a string; bytes
    /// that are none of these are left out, never guessed as another encoding.
    nonisolated static func text(from data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) { return String(data: data, encoding: .utf16) }
        if data.starts(with: Data("bplist".utf8)) {
            if let object = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSString.self, NSAttributedString.self], from: data),
               let text = (object as? String) ?? (object as? NSAttributedString)?.string {
                return text
            }
            if let text = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? String { return text }
        }
        // Text with NULs in it is UTF-16 without its mark (or not text at all).
        guard let text = String(data: data, encoding: .utf8), !text.contains("\u{0}") else { return nil }
        return text
    }

    private static func data
(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
        }
    }

    /// The file Share hands over lives only inside the callback: it is copied there.
    private static func file(_ provider: NSItemProvider, type: UTType, convert: @escaping @Sendable (URL) throws -> PickedFile) async throws -> PickedFile {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else { return continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                continuation.resume(with: Result { try convert(url) })
            }
        }
    }

    /// Share's objects (a string, a picture, a Live Photo) aren't Sendable; each is handed over once, here.
    private struct Handed<T>: @unchecked Sendable { let value: T? }

    private static func object<T: NSItemProviderReading>(_ provider: NSItemProvider, _ type: T.Type) async -> T? {
        let handed: Handed<T> = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { object, _ in continuation.resume(returning: Handed(value: object as? T)) }
        }
        return handed.value
    }
}
