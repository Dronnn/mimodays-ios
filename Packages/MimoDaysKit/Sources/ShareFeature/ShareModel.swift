@preconcurrency import AVFoundation
import Core
import Foundation
import ImageIO
import Observation
import os
import UIKit

/// P3d: the share screen's state. What came is loaded and read (its day, a picture), shown as the moments it will
/// make; Save moves it into the inbox.
@MainActor
@Observable
public final class ShareModel {
    /// One moment-to-be.
    public struct Preview: Identifiable, Sendable {
        public enum Kind: Sendable, Equatable {
            case photo(isLivePhoto: Bool)
            case video(duration: TimeInterval)
            case text(String)
        }

        public let id: Int
        public var kind: Kind
        /// Its day: when the file says it was taken, else now (a text is always now).
        public var capturedAt: CaptureTime
        /// The file's own date was missing, so it lands on today.
        public var isUndated: Bool
        public var hasPlace: Bool
        var file: PickedFile?
    }

    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        /// Nothing usable came (an unsupported file, a failed download).
        case empty
        case saving
        case failed
    }

    /// What a written moment keeps (TextMoment.bodyLimit).
    public static let textLimit = 500

    public internal(set) var phase = Phase.loading
    public internal(set) var previews: [Preview] = []
    public internal(set) var thumbnails: [Int: UIImage] = [:]
    /// Items Share offered that couldn't be read.
    public internal(set) var leftOut = 0
    public var keepsPlace = true

    private let providers: [NSItemProvider]
    private let inbox: ShareInbox?
    private let now: () -> Date
    private static let logger = Logger(subsystem: "MimoDays", category: "Share")

    public init(providers: [NSItemProvider], inbox: ShareInbox?, now: @escaping () -> Date = Date.init) {
        self.providers = providers
        self.inbox = inbox
        self.now = now
    }

    /// Loads what Share handed over; the screen shows a spinner meanwhile.
    public func load() async {
        let items = await SharedItems.load(providers)
        await show(items, offered: providers.count)
    }

    /// Reads loaded items into previews: files by their own date, every text and link joined into one written moment.
    func show(_ items: [SharedItem], offered: Int) async {
        var previews: [Preview] = []
        var words: [String] = []
        var unreadable = 0
        for item in items {
            switch item {
            case let .text(text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !words.contains(trimmed) { words.append(trimmed) }
            case let .file(file):
                guard let info = await MediaMetadata.read(file.url, isVideo: file.isVideo) else {
                    [file.url, file.motionURL].compactMap(\.self).forEach { try? FileManager.default.removeItem(at: $0) }
                    unreadable += 1
                    continue
                }
                let id = previews.count
                previews.append(Preview(
                    id: id, kind: file.isVideo ? .video(duration: info.duration ?? 0) : .photo(isLivePhoto: file.isLivePhoto || file.motionURL != nil),
                    capturedAt: info.capturedAt ?? CaptureTime(instant: now(), timeZone: .current), isUndated: info.capturedAt == nil,
                    hasPlace: info.point != nil, file: file
                ))
                thumbnails[id] = await Self.thumbnail(file)
            }
        }
        if !words.isEmpty {
            previews.append(Preview(
                id: previews.count, kind: .text(words.joined(separator: "\n\n")), capturedAt: CaptureTime(instant: now(), timeZone: .current),
                isUndated: false, hasPlace: false
            ))
        }
        leftOut = max(0, offered - items.count) + unreadable
        self.previews = previews.sorted { $0.capturedAt.instant < $1.capturedAt.instant }
        phase = previews.isEmpty ? .empty : .ready
    }

    /// The moments-to-be by day, oldest first, for the screen's sections.
    public var days: [(day: Date, previews: [Preview])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: previews) { calendar.startOfDay(for: $0.capturedAt.instant) }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    public var hasPlaces: Bool { previews.contains(where: \.hasPlace) }

    /// Save: everything into one inbox folder, sealed last. False when it couldn't be written (no App Group, disk full).
    public func save() -> Bool {
        guard phase == .ready, let inbox else {
            phase = .failed
            return false
        }
        phase = .saving
        do {
            let folder = try inbox.open()
            do {
                var items: [ShareInbox.Item] = []
                for preview in previews {
                    switch preview.kind {
                    case let .text(text):
                        items.append(.text(text))
                    case .photo, .video:
                        guard let file = preview.file else { continue }
                        let name = try folder.put(file.url, moving: true)
                        if file.isVideo {
                            items.append(.video(file: name))
                        } else {
                            items.append(.photo(file: name, motion: try file.motionURL.map { try folder.put($0, moving: true) }, isLivePhoto: file.isLivePhoto))
                        }
                    }
                }
                try folder.finish(sharedAt: now(), keepsPlace: keepsPlace, items: items)
            } catch {
                folder.discard()
                throw error
            }
            return true
        } catch {
            Self.logger.error("Saving a share failed: \(error.localizedDescription, privacy: .public)")
            phase = .failed
            return false
        }
    }

    /// Cancel: the copies made for this screen go.
    public func discard() {
        for preview in previews {
            [preview.file?.url, preview.file?.motionURL].compactMap(\.self).forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }

    private static func thumbnail(_ file: PickedFile) async -> UIImage? {
        if file.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 400, height: 400)
            return (try? await generator.image(at: .zero).image).map(UIImage.init(cgImage:))
        }
        guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 400,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
