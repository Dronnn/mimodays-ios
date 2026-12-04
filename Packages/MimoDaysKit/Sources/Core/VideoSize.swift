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

    /// About how many MB a minute of video takes with both cameras, shown under the size picker, the same on every
    /// iPhone (Andrew, 2026-12-04). High is the encoder's own 1080p 30 fps HEVC: iOS Camera settings say 65 MB a
    /// minute for one camera. Balanced and Compact follow from `averageBitRate` (two streams; 6 and 2.5 Mbit/s).
    public var megabytesPerMinute: Int {
        switch self {
        case .high: 130
        case .balanced: 90
        case .compact: 38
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
