import Foundation

/// A stretch of a video, in seconds of the moment's main video.
public struct TimeSpan: Codable, Equatable, Hashable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = max(end, start)
    }

    public var duration: Double { end - start }

    public func contains(_ seconds: Double) -> Bool { seconds >= start && seconds <= end }
}

/// N25 (§X12): a look over a video or photo. Drawn over the picture; the files stay as they were.
public enum VideoLookKind: String, Codable, CaseIterable, Sendable {
    case none
    case oldFilm
    case faded
    case warm
    case cold
    case blackAndWhite
    case punchy
}

public struct VideoLook: Codable, Equatable, Hashable, Sendable {
    public static let defaultStrength = 0.7

    public var kind: VideoLookKind
    /// 0...1.
    public var strength: Double

    public init(kind: VideoLookKind, strength: Double = Self.defaultStrength) {
        self.kind = kind
        self.strength = min(max(strength, 0), 1)
    }

    /// Nothing to draw.
    public var isNone: Bool { kind == .none || strength <= 0 }
}

/// N13/N23/N25 (1.0.9): what was done to a moment without touching its files.
public struct MomentEdits: Codable, Equatable, Hashable, Sendable {
    /// N13 (§X8): the main camera's kept seconds; both cameras' when `selfieTrim` is nil. Nil: the whole video.
    public var trim: TimeSpan?
    /// N13 (TR03): the selfie camera's own kept seconds, in the main video's time; outside them the window isn't
    /// shown. Nil: the same as `trim`.
    public var selfieTrim: TimeSpan?
    /// N25 (§X12 FX02).
    public var look: VideoLook?
    /// N23 (§X13): frames a second the video was filmed at, for slow motion; nil for normal video.
    public var frameRate: Double?
    /// N23 (SM02): the part that plays slowly, in the video's own seconds; nil with `frameRate`: the middle half.
    public var slowPart: TimeSpan?
    /// P15.2: how many times slower it plays, one of `slowChoices`; nil: the slowest of them.
    public var slowTimes: Int?

    public init(
        trim: TimeSpan? = nil, selfieTrim: TimeSpan? = nil, look: VideoLook? = nil, frameRate: Double? = nil, slowPart: TimeSpan? = nil,
        slowTimes: Int? = nil
    ) {
        self.trim = trim
        self.selfieTrim = selfieTrim
        self.look = look
        self.frameRate = frameRate
        self.slowPart = slowPart
        self.slowTimes = slowTimes
    }

    public var isEmpty: Bool { self == MomentEdits() }

    /// Filmed fast enough to play slowly.
    public var isSlowMotion: Bool { (frameRate ?? 0) >= 100 }

    /// The slowdowns that still show 30 new pictures a second: 2, 4 and 8 times for 240 fps, 2 and 4 for 120.
    public var slowChoices: [Int] { isSlowMotion ? [2, 4, 8].filter { Double($0) * 30 <= frameRate ?? 0 } : [] }

    /// How many times slower the slow part plays.
    public var slowFactor: Int { slowTimes.flatMap { slowChoices.contains($0) ? $0 : nil } ?? slowChoices.last ?? 1 }

    /// The selfie camera's kept seconds.
    public var selfieSpan: TimeSpan? { selfieTrim ?? trim }

    /// The slow part for a video `duration` long: the one chosen (within the video), or the middle half.
    public func slowSpan(duration: Double) -> TimeSpan? {
        guard isSlowMotion, duration > 0 else { return nil }
        if let slowPart {
            let span = TimeSpan(start: min(max(0, slowPart.start), duration), end: min(max(0, slowPart.end), duration))
            if span.duration > 0.1 { return span }
        }
        return TimeSpan(start: duration / 4, end: duration * 3 / 4)
    }
}

extension SchemaV8.Moment {
    /// Decoded from `editsData`; setting an empty one clears it.
    public var edits: MomentEdits {
        get { editsData.flatMap { try? JSONDecoder().decode(MomentEdits.self, from: $0) } ?? MomentEdits() }
        set {
            if newValue.isEmpty { editsData = nil } else if let data = try? JSONEncoder().encode(newValue) { editsData = data }
        }
    }
}

extension SchemaV8.MovieProject {
    /// N25: the whole movie's look.
    public var videoLook: VideoLook? {
        get { videoLookRaw.flatMap(VideoLookKind.init(rawValue:)).map { VideoLook(kind: $0, strength: videoLookStrength) } }
        set {
            videoLookRaw = newValue.flatMap { $0.kind == .none ? nil : $0.kind.rawValue }
            videoLookStrength = newValue?.strength ?? VideoLook.defaultStrength
        }
    }
}

extension SchemaV8.MovieClip {
    /// N25: this clip's own look (`.none` too); nil follows the movie's.
    public var videoLook: VideoLook? {
        get { videoLookRaw.flatMap(VideoLookKind.init(rawValue:)).map { VideoLook(kind: $0, strength: videoLookStrength) } }
        set {
            videoLookRaw = newValue?.kind.rawValue
            videoLookStrength = newValue?.strength ?? VideoLook.defaultStrength
        }
    }

    /// What this clip looks like in its movie.
    public var effectiveLook: VideoLook? {
        let look = videoLook ?? project?.videoLook
        return look?.isNone == false ? look : nil
    }
}
