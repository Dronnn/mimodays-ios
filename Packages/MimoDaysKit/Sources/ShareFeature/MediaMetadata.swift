@preconcurrency import AVFoundation
import Core
import Foundation
import ImageIO

/// When and where a photo or video was taken, from the file itself (EXIF, QuickTime), with no Photos access.
public enum MediaMetadata {
    public struct Info: Sendable {
        /// Nil when the file doesn't say.
        public var capturedAt: CaptureTime?
        public var point: GeoPoint?
        /// A video's length.
        public var duration: TimeInterval?
        public var hasAudio = false
    }

    /// Nil for a file that isn't a readable photo, or a video without length.
    public static func read(_ url: URL, isVideo: Bool) async -> Info? {
        if isVideo {
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration).seconds, duration > 0 else { return nil }
            let metadata = (try? await asset.load(.metadata)) ?? []
            func value(_ identifier: AVMetadataIdentifier) async -> String? {
                guard let item = metadata.first(where: { $0.identifier == identifier }) else { return nil }
                return try? await item.load(.stringValue)
            }
            let created = await value(.quickTimeMetadataCreationDate)
            var time = created.flatMap(captureTime(iso8601:))
            if time == nil, let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) {
                time = CaptureTime(instant: date, timeZone: .current)
            }
            let location = await value(.quickTimeMetadataLocationISO6709)
            let hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
            return Info(capturedAt: time, point: location.flatMap(point(iso6709:)), duration: duration, hasAudio: hasAudio)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let time = captureTime(
            exif: (exif?[kCGImagePropertyExifDateTimeOriginal] ?? tiff?[kCGImagePropertyTIFFDateTime]) as? String,
            offset: exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
        )
        return Info(capturedAt: time, point: point(gps: properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]))
    }

    /// EXIF's "2026:11:11 18:42:05" with "+04:00"; without an offset, the time is read where this iPhone is.
    public static func captureTime(exif: String?, offset: String?) -> CaptureTime? {
        guard let exif else { return nil }
        let zone = offset.flatMap(zone(offset:)) ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let instant = formatter.date(from: exif) else { return nil }
        return CaptureTime(instant: instant, timeZone: zone)
    }

    /// QuickTime's "2026-11-11T18:42:05+0400".
    public static func captureTime(iso8601 text: String) -> CaptureTime? {
        guard let instant = try? Date(text, strategy: .iso8601) else { return nil }
        let zone = text.firstMatch(of: /([+-]\d{2}):?(\d{2})$/).flatMap { zone(offset: "\($0.1):\($0.2)") } ?? .gmt
        return CaptureTime(instant: instant, timeZone: zone)
    }

    /// "+04:00" as a fixed-offset zone.
    public static func zone(offset: String) -> TimeZone? {
        guard let match = offset.firstMatch(of: /^([+-])(\d{2}):?(\d{2})$/), let hours = Int(match.2), let minutes = Int(match.3) else { return nil }
        return TimeZone(secondsFromGMT: (match.1 == "-" ? -1 : 1) * (hours * 3600 + minutes * 60))
    }

    public static func point(gps: [CFString: Any]?) -> GeoPoint? {
        guard let gps, let latitude = number(gps[kCGImagePropertyGPSLatitude]), let longitude = number(gps[kCGImagePropertyGPSLongitude]) else { return nil }
        let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S"
        let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W"
        return GeoPoint(latitude: south ? -latitude : latitude, longitude: west ? -longitude : longitude, horizontalAccuracy: 0)
    }

    /// "+40.1811+044.5136+000.000/": decimal degrees, two digits then three; ISO 6709's degrees-and-minutes form
    /// ("+4030.0+04430.0/") has more and is left out.
    public static func point(iso6709 text: String) -> GeoPoint? {
        guard let match = text.firstMatch(of: /^([+-]\d{2}(?:\.\d+)?)([+-]\d{3}(?:\.\d+)?)(?![\d.])/),
              let latitude = Double(match.1), let longitude = Double(match.2),
              abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        return GeoPoint(latitude: latitude, longitude: longitude, horizontalAccuracy: 0)
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
    }
}
