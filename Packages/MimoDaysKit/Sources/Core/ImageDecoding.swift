import Foundation
import ImageIO
import os

/// Decodes still images on one serial queue, never on the Swift concurrency pool: decoding blocks its thread,
/// and HEIC through the software decoder (machines without a hardware one, like CI) waits on work of its own.
/// With every pool thread blocked that way, nothing else runs (CI hang, 2026-11-14).
public enum ImageDecoding {
    private static let queue = DispatchQueue(label: "MimoDays.imageDecoding", qos: .userInitiated)

    /// `CGImageSourceCreateThumbnailAtIndex` for the first image in the file; `maxPixelSize` nil keeps the full size.
    /// `skipsCancelled`: nil for a caller cancelled while its turn was coming (a tile scrolled past); a save never asks
    /// for that.
    public static func thumbnail(_ url: URL, maxPixelSize: Int?, cacheImmediately: Bool = false, skipsCancelled: Bool = false) async -> CGImage? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let skips = skipsCancelled && cancelled.withLock { $0 }
                    continuation.resume(returning: skips ? nil : decode(url, maxPixelSize: maxPixelSize, cacheImmediately: cacheImmediately))
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// The same decode, waited for: only for callers on a queue of their own (a video compositor), never on the
    /// Swift concurrency pool.
    public static func thumbnailNow(_ url: URL, maxPixelSize: Int?) -> CGImage? {
        queue.sync { decode(url, maxPixelSize: maxPixelSize, cacheImmediately: true) }
    }

    private static func decode(_ url: URL, maxPixelSize: Int?, cacheImmediately: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        var size = maxPixelSize
        if size == nil {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
            size = max(width, height)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: cacheImmediately,
            kCGImageSourceThumbnailMaxPixelSize: size ?? 0,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Work that blocks its thread until the image encoder is done. Several encodes at once on Swift's cooperative threads
/// stalled the encoder and with it every one of those threads (again on 2026-12-12), so they all run here, one at a time.
public enum ImageEncoding {
    private static let queue = DispatchQueue(label: "MimoDays.imageEncoding", qos: .userInitiated)

    public static func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}
