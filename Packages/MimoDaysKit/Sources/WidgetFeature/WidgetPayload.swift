import Foundation

/// P8.2: what the app hands its widgets. Only what they show: no captions, notes, tags or moods. Pictures only with
/// Show photos in widgets on, and nothing at all under App Lock.
public struct WidgetPayload: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case photo
        case video
        case livePhoto
        /// A moment in words: a paper tile, never its text.
        case text
    }

    public struct Memory: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        /// The day it was taken, yyyymmdd.
        public var day: Int
        public var place: String?
        public var kind: Kind
        /// A small picture's file name on the shelf; nil with photos off and for words.
        public var image: String?

        public init(id: UUID, day: Int, place: String?, kind: Kind, image: String? = nil) {
            self.id = id
            self.day = day
            self.place = place
            self.kind = kind
            self.image = image
        }
    }

    /// On this day for one day: the nearest earlier year with moments on its month and day.
    public struct Day: Codable, Equatable, Sendable {
        /// The day it shows on, yyyymmdd.
        public var today: Int
        /// How many moments that year has on the day.
        public var count: Int
        public var cover: Memory

        public init(today: Int, count: Int, cover: Memory) {
            self.today = today
            self.count = count
            self.cover = cover
        }
    }

    public var isLocked: Bool
    /// Show photos in widgets: pictures, and a paper tile for words.
    public var showsPhotos: Bool
    /// The language MimoDays shows, so the widgets speak it too.
    public var language: String
    /// The days On this day was worked out for, yyyymmdd; a day outside them shows the plain tile.
    public var firstDay: Int
    public var lastDay: Int
    public var onThisDay: [Day]
    /// Random memory's pool.
    public var random: [Memory]
    /// N14.4 LS01: how many moments `month` (yyyymm) has; another month shows none.
    public var month: Int
    public var monthMoments: Int

    public init(
        isLocked: Bool = false, showsPhotos: Bool = false, language: String, firstDay: Int = 0, lastDay: Int = 0, onThisDay: [Day] = [], random: [Memory] = [],
        month: Int = 0, monthMoments: Int = 0
    ) {
        self.isLocked = isLocked
        self.showsPhotos = showsPhotos
        self.language = language
        self.firstDay = firstDay
        self.lastDay = lastDay
        self.onThisDay = onThisDay
        self.random = random
        self.month = month
        self.monthMoments = monthMoments
    }

    /// A shelf written by 1.0.7 has no month yet: it reads as none until the app writes again.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isLocked = try container.decode(Bool.self, forKey: .isLocked)
        showsPhotos = try container.decode(Bool.self, forKey: .showsPhotos)
        language = try container.decode(String.self, forKey: .language)
        firstDay = try container.decode(Int.self, forKey: .firstDay)
        lastDay = try container.decode(Int.self, forKey: .lastDay)
        onThisDay = try container.decode([Day].self, forKey: .onThisDay)
        random = try container.decode([Memory].self, forKey: .random)
        month = try container.decodeIfPresent(Int.self, forKey: .month) ?? 0
        monthMoments = try container.decodeIfPresent(Int.self, forKey: .monthMoments) ?? 0
    }

    /// App Lock on: only MimoDays and Open MimoDays.
    public static func locked(language: String) -> WidgetPayload {
        WidgetPayload(isLocked: true, language: language)
    }

    /// Every picture it names.
    public var images: Set<String> {
        Set((onThisDay.map(\.cover) + random).compactMap(\.image))
    }
}

/// Where a widget's tap leads (`mimodays://…`, read by the app's router).
public enum WidgetLink {
    public static func memory(_ id: UUID) -> URL { URL(string: "mimodays://memory/\(id.uuidString)")! }
    public static let onThisDay = URL(string: "mimodays://onthisday")!
    public static let app = URL(string: "mimodays://today")!
    /// N14.4 Catch: the camera, as from a control, so it may start by itself.
    public static let camera = URL(string: "mimodays://capture?control=1")!
}

/// The widgets' words for the extension's own configuration (gallery names, the control's name).
public enum WidgetText {
    public static func resource(_ key: String.LocalizationValue) -> LocalizedStringResource {
        LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
    }

    public static var onThisDay: LocalizedStringResource { resource("On this day") }
    public static var randomMemory: LocalizedStringResource { resource("Random memory") }
    public static var onThisDayDescription: LocalizedStringResource { resource("Moments from this date in past years.") }
    public static var randomMemoryDescription: LocalizedStringResource { resource("One memory at a time; Another shows a different one.") }
    public static var camera: LocalizedStringResource { resource("MimoDays Camera") }
    public static var another: LocalizedStringResource { resource("Another") }
    public static var catchMoment: LocalizedStringResource { resource("Catch a moment") }
    public static var catchDescription: LocalizedStringResource { resource("Opens the MimoDays camera.") }
    public static var thisMonth: LocalizedStringResource { resource("Moments this month") }
    public static var thisMonthDescription: LocalizedStringResource { resource("How many moments you've caught this month.") }
}
