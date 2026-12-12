import Core
import Foundation
import Persistence
import UIKit

/// A picture a tile shows: a camera's own file with the moment's look, words, stickers and effects drawn over it
/// (N25, TX04), or a composed picture that has them already.
struct TilePicture: Hashable, Sendable {
    var path: String
    var look: VideoLook?
    var pieces: [MoviePlan.Overlay] = []
    var format = CaptureFormat.portrait
    /// A trimmed video's first kept second (N13): what was cut away isn't its picture.
    var start = 0.0

    /// Decoded small and dressed, off the main thread.
    func load(_ store: MediaStore, _ thumbnails: ThumbnailPipeline, maxPixelSize: Int, skipsCancelled: Bool = false) async throws -> UIImage {
        let plain = try await thumbnails.thumbnail(for: try store.url(for: path), maxPixelSize: maxPixelSize, start: start, skipsCancelled: skipsCancelled)
        guard look != nil || !pieces.isEmpty else { return UIImage(cgImage: plain) }
        // Scrolled past: the tiles on screen aren't kept waiting for it.
        if skipsCancelled { try Task.checkCancellation() }
        let dressed = try await ImageEncoding.run { MomentSaver.withPieces(LookFilter.image(plain, look: look), pieces, format: format, at: start) }
        return UIImage(cgImage: dressed)
    }
}
