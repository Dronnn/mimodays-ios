import Core
import CoreGraphics
import Foundation
import os
import Persistence
import SwiftData
import UniformTypeIdentifiers

/// What grids and sharing show of a moment, made again from its cameras: the thumbnail, and a photo's composed
/// picture. After the viewer moves the selfie window, and after N2 keeps one camera or puts the other back.
@MainActor
struct MomentPictures {
    let library: MediaLibrary
    private static let logger = Logger(subsystem: "MimoDays", category: "Pictures")

    /// Both cameras: the window or halves where the moment has them. One camera: that camera alone, and a photo
    /// loses its composed picture. A photo's new composed path, if it has one.
    @discardableResult
    func refresh(_ viewed: ViewerMoment) async -> String? {
        do {
            if let video = viewed.video {
                guard let main = url(video.mainPath),
                      let image = await MomentSaver.videoThumbnail(
                          mainURL: main, selfieURL: url(video.selfiePath), selfieOffset: video.timing.selfieOffset,
                          window: video.timing.window, halves: video.timing.halves, pieces: video.timing.pieces ?? [], format: viewed.format,
                          start: video.timing.timeline.kept.start, look: viewed.look
                      ) else { return nil }
                try await replace(.thumbnail, of: viewed.id, with: image)
            } else if viewed.photo != nil, let look = viewed.look, let original = url(viewed.mainPath) {
                // N25: the look on each camera first; then composed as without one, the pieces over it.
                let main = try await LookFilter.fileDetached(original, look: look)
                defer { try? FileManager.default.removeItem(at: main) }
                let selfie = if let original = url(viewed.selfiePath) { try await LookFilter.fileDetached(original, look: look) } else { URL?.none }
                defer { if let selfie { try? FileManager.default.removeItem(at: selfie) } }
                return try await composePhoto(viewed, main: main, selfie: selfie, alone: main)
            } else if let photo = viewed.photo, let layout = photo.layout,
                      let main = url(viewed.mainPath), let selfie = url(viewed.selfiePath) {
                let composed = layout.isHalves
                    ? try await PhotoComposer.compose(mainURL: main, selfieURL: selfie, halves: viewed.format, pieces: photo.pieces)
                    : try await PhotoComposer.compose(
                        mainURL: main, selfieURL: selfie,
                        window: layout.windowFrame(in: MomentComposition.formatCrop(photo.pixelSize, viewed.format).size), format: viewed.format,
                        pieces: photo.pieces
                    )
                defer { try? FileManager.default.removeItem(at: composed) }
                let path = try await replace(.composedPreview, of: viewed.id, with: composed)
                guard let image = await ReviewModel.still(composed, maxPixelSize: MomentSaver.thumbnailSize, at: 0)?.cgImage else { return path }
                try await replace(.thumbnail, of: viewed.id, with: image)
                return path
            } else if let photo = viewed.photo, !photo.pieces.isEmpty, let main = url(viewed.mainPath) {
                // TX04: one camera with pieces over it: they stay in its picture.
                let composed = try await PhotoComposer.compose(mainURL: main, format: viewed.format, pieces: photo.pieces)
                defer { try? FileManager.default.removeItem(at: composed) }
                let path = try await replace(.composedPreview, of: viewed.id, with: composed)
                guard let image = await ReviewModel.still(composed, maxPixelSize: MomentSaver.thumbnailSize, at: 0)?.cgImage else { return path }
                try await replace(.thumbnail, of: viewed.id, with: image)
                return path
            } else if viewed.photo != nil, let main = url(viewed.mainPath) {
                // N2: one camera left: no composed picture of two, the thumbnail from the one.
                try remove(.composedPreview, of: viewed.id)
                guard let image = await ReviewModel.still(main, maxPixelSize: MomentSaver.thumbnailSize, at: 0)?.cgImage else { return nil }
                try await replace(.thumbnail, of: viewed.id, with: image)
            }
        } catch {
            Self.logger.error("Making the pictures again failed: \(error.localizedDescription, privacy: .public)")
        }
        return nil
    }

    /// N25: a photo's cameras in its look, composed as they'd be without one; one camera alone is the picture.
    private func composePhoto(_ viewed: ViewerMoment, main: URL, selfie: URL?, alone: URL) async throws -> String? {
        guard let photo = viewed.photo else { return nil }
        var made: URL?
        if let layout = photo.layout, let selfie {
            made = layout.isHalves
                ? try await PhotoComposer.compose(mainURL: main, selfieURL: selfie, halves: viewed.format, pieces: photo.pieces)
                : try await PhotoComposer.compose(
                    mainURL: main, selfieURL: selfie,
                    window: layout.windowFrame(in: MomentComposition.formatCrop(photo.pixelSize, viewed.format).size), format: viewed.format,
                    pieces: photo.pieces
                )
        } else if !photo.pieces.isEmpty {
            made = try await PhotoComposer.compose(mainURL: main, format: viewed.format, pieces: photo.pieces)
        }
        defer { if let made { try? FileManager.default.removeItem(at: made) } }
        let composed = made ?? alone
        let path = try await replace(.composedPreview, of: viewed.id, with: composed)
        guard let image = await ReviewModel.still(composed, maxPixelSize: MomentSaver.thumbnailSize, at: 0)?.cgImage else { return path }
        try await replace(.thumbnail, of: viewed.id, with: image)
        return path
    }

    private func url(_ path: String?) -> URL? {
        path.flatMap { try? library.store.url(for: $0) }
    }

    private func fetch(_ id: UUID) -> Moment? {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? library.context.fetch(descriptor).first
    }

    private func replace(_ role: MediaRole, of id: UUID, with image: CGImage) async throws {
        let temporary = try CaptureFiles.temporaryURL("jpg")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await ThumbnailPipeline.writeJPEG(image, to: temporary)
        try await replace(role, of: id, with: temporary)
    }

    /// Stores a copy of `file` as the moment's media of that role, then removes the old file. The new path.
    @discardableResult
    private func replace(_ role: MediaRole, of id: UUID, with file: URL) async throws -> String? {
        let info = try MomentSaver.imageInfo(file)
        let stored = try await library.store.storeDetached(copyOf: file, in: .derived)
        // Deleted while the file was copied: the copy goes too.
        guard let moment = fetch(id) else {
            try? library.store.remove(stored.relativePath)
            return nil
        }
        let existing = moment.media.first { $0.role == role }
        var old: String?
        if let media = existing {
            old = media.relativePath
            media.relativePath = stored.relativePath
            media.checksum = stored.checksum
            media.byteCount = stored.byteCount
        } else {
            // A save whose composite failed has none yet: it's made now (rev-capture 14).
            moment.media.append(MomentMedia(
                role: role, relativePath: stored.relativePath, uniformType: UTType(filenameExtension: file.pathExtension)?.identifier ?? "public.jpeg",
                pixelWidth: info.width, pixelHeight: info.height, checksum: stored.checksum, byteCount: stored.byteCount, orientation: info.orientation
            ))
        }
        do {
            try library.context.save()
        } catch {
            library.context.rollback()
            try? library.store.remove(stored.relativePath)
            throw error
        }
        if let old { try? library.store.remove(old) }
        return stored.relativePath
    }

    /// The moment's media of that role and its file go.
    private func remove(_ role: MediaRole, of id: UUID) throws {
        guard let moment = fetch(id), let media = moment.media.first(where: { $0.role == role }) else { return }
        let path = media.relativePath
        library.context.delete(media)
        do {
            try library.context.save()
        } catch {
            library.context.rollback()
            throw error
        }
        try? library.store.remove(path)
    }
}
