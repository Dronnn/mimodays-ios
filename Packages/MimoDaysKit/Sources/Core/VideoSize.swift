import Foundation

/// P3.4 (Penpot §V3 X01): how big new videos are. Both cameras always record at the same size (P1.0a).
/// High is what MimoDays always recorded; Balanced keeps 1080p at a lower bit rate; Compact is 720p at a lower one
/// still. The bit rates are first numbers, to be checked against clips measured on a phone (P3.1).
public enum VideoSize: String, Codable, CaseIterable, Sendable {
    case high
    case balanced
    case compact

    /// No camera format wider than this.
    public var maxFormatWidth: Int32 {
        switch self {
        case .high, .balanced: 1920
        case .compact: 1280
        }
    }

    /// Roughly how many MB a minute of video takes with both cameras, shown under the size picker, the same on every
    /// iPhone and rounded up (Andrew, 2026-12-04). High: iOS Camera settings say 65 MB a minute for one 1080p 30 fps
    /// camera; Balanced and Compact: two streams at `averageBitRate` (6 and 2.5 Mbit/s) take about 90 and 38.
    public var megabytesPerMinute: Int {
        switch self {
        case .high: 150
        case .balanced: 100
        case .compact: 50
        }
    }

    /// Average bits a second asked of each stream's encoder; nil leaves the encoder its own.
    public var averageBitRate: Int? {
        switch self {
        case .high: nil
        case .balanced: 6_000_000
        case .compact: 2_500_000
        }
    }
}
