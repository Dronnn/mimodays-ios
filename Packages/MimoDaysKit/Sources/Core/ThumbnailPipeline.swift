import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ThumbnailError: Error, Equatable, Sendable {
    case unreadable(String)
    case encodingFailed
}

/// Makes small images for grids, strips and previews without decoding full-size media.
/// Results are cached in memory by file and size; the cache drops entries under memory pressure.
public actor ThumbnailPipeline {
    private struct Key: Hashable {
        var path: String
        var maxPixelSize: Int
        var start: Double
    }

    private var cache: [Key: CGImage] = [:]
    private var order: [Key] = []
    private let capacity: Int
    /// How many images were actually decoded (for tests and diagnostics).
    public private(set) var renderCount = 0

    public init(capacity: Int = 300) {
        self.capacity = capacity
    }

    /// A thumbnail whose longer side is at most `maxPixelSize`, keeping the aspect ratio and orientation.
    /// `start`: a video's first kept second. `skipsCancelled`: see `ImageDecoding.thumbnail`.
    public func thumbnail(for url: URL, maxPixelSize: Int, start: Double = 0, skipsCancelled: Bool = false) async throws -> CGImage {
        let key = Key(path: url.standardizedFileURL.path, maxPixelSize: maxPixelSize, start: start)
        if let cached = cache[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return cached
        }
        let image = try await Self.render(url, maxPixelSize: maxPixelSize, start: start, skipsCancelled: skipsCancelled)
        renderCount += 1
        cache[key] = image
        order.append(key)
        if order.count > capacity {
            cache[order.removeFirst()] = nil
        }
        return image
    }

    /// Writes a JPEG thumbnail into the store's derived area, for records that keep a thumbnail file.
    public func storeThumbnail(for url: URL, maxPixelSize: Int, in store: MediaStore) async throws -> StoredFile {
        let image = try await thumbnail(for: url, maxPixelSize: maxPixelSize)
        return try store.store(Self.jpegData(image), in: .derived, fileExtension: "jpg")
    }

    public func removeAll() {
        cache.removeAll()
        order.removeAll()
    }

    // MARK: Rendering

    private static func render(_ url: URL, maxPixelSize: Int, start: Double, skipsCancelled: Bool) async throws -> CGImage {
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .movie) == true || type?.conforms(to: .audiovisualContent) == true {
            return try await videoFrame(url, maxPixelSize: maxPixelSize, start: start)
        }
        return try await imageThumbnail(url, maxPixelSize: maxPixelSize, skipsCancelled: skipsCancelled)
    }

    private static func imageThumbnail(_ url: URL, maxPixelSize: Int, skipsCancelled: Bool) async throws -> CGImage {
        guard let image = await ImageDecoding.thumbnail(url, maxPixelSize: maxPixelSize, cacheImmediately: true, skipsCancelled: skipsCancelled) else {
            throw ThumbnailError.unreadable(url.lastPathComponent)
        }
        return image
    }

    /// A frame a little into the clip, so fades from black don't become the poster.
    private static func videoFrame(_ url: URL, maxPixelSize: Int, start: Double) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        do {
            let duration = try await asset.load(.duration)
            if start > 0 {
                // Never a frame cut away before it: left alone, the generator takes the nearest key frame.
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
            }
            let time = CMTime(seconds: start + min(0.5, max(0, duration.seconds - start) / 2), preferredTimescale: 600)
            return try await generator.image(at: time).image
        } catch {
            throw ThumbnailError.unreadable(url.lastPathComponent)
        }
    }

    /// Encoded and written off the caller's actor.
    public static func writeJPEG(_ image: CGImage, to url: URL) async throws {
        try await ImageEncoding.run { try jpegData(image).write(to: url) }
    }

    public static func jpegData(_ image: CGImage, quality: Double = 0.8) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ThumbnailError.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ThumbnailError.encodingFailed }
        return data as Data
    }
}
