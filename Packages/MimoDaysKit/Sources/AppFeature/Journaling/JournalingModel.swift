@preconcurrency import AVFoundation
import Core
import DesignSystem
import Foundation
import Observation
import Persistence
import ShareFeature
import UIKit

/// P8.12, P5.1 (§X11 DD04 v2, DD05): what MimoDays takes from the suggestion picked in Apple's Journaling Suggestions
/// picker. Its photos, videos and Live Photos go through the import review; every other item is a fact of the day that
/// becomes a moment in words (a State of Mind, a mood moment); its writing prompt opens Write a moment.
struct JournalingPick: Equatable, Sendable {
    struct Media: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case photo
            case video
            /// The still, and its motion beside it.
            case livePhoto(motion: URL)
        }

        var url: URL
        var kind = Kind.photo
        /// When it was taken, if the suggestion says.
        var date: Date?
    }

    struct Fact: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case workout, song, podcast, listening, place, steps, event, person
            case mood(Mood)
        }

        var kind: Kind
        /// "Run · 5.2 km · 32 min": the moment's words.
        var line: String
        var date: Date?
        /// A place's spot, kept with the moment.
        var point: GeoPoint?
        /// A place's city: its name when Privacy keeps places to the city.
        var city: String?
    }

    var title: String
    /// When the suggestion happened.
    var date: Date?
    var media: [Media] = []
    var facts: [Fact] = []
    var prompts: [String] = []
}

/// DD04 v2 and its states: opening the suggestion, keeping what it holds, nothing to add, couldn't open.
@MainActor
@Observable
final class JournalingModel: Identifiable {
    enum Phase: Equatable {
        case loading
        case ready
        /// Nothing MimoDays can use: no media, no fact, no prompt.
        case unsupported
        /// Its media couldn't be read, and there's nothing else.
        case failed
    }

    /// What the sheet's buttons lead to, after it has closed.
    enum Next: Equatable {
        /// Add N moments: the facts are saved, the media go to the import review.
        case add(media: [JournalingPick.Media], facts: [JournalingPick.Fact])
        case write(prompt: String?)
        case chooseAgain
    }

    let id = UUID()
    private(set) var phase = Phase.loading
    private(set) var pick: JournalingPick?
    /// What's kept, by place: everything at first, a tap leaves one out.
    var keptMedia: Set<Int> = []
    var keptFacts: Set<Int> = []
    private(set) var thumbnails: [Int: UIImage] = [:]
    /// A video's length, for its badge.
    private(set) var durations: [Int: TimeInterval] = [:]
    private let load: @MainActor () async throws -> JournalingPick

    init(load: @escaping @MainActor () async throws -> JournalingPick) {
        self.load = load
    }

    /// Opens the suggestion; Try again runs it once more.
    func start() async {
        phase = .loading
        pick = nil
        keptMedia = []
        keptFacts = []
        thumbnails = [:]
        durations = [:]
        guard let loaded = try? await load() else {
            phase = .failed
            return
        }
        // A photo or video is usable once it opens as a picture.
        var usable: [JournalingPick.Media] = []
        var thumbnails: [Int: UIImage] = [:]
        var durations: [Int: TimeInterval] = [:]
        for media in loaded.media {
            guard let image = await ReviewModel.still(media.url, maxPixelSize: 360, at: 0) else { continue }
            if media.kind == .video {
                durations[usable.count] = try? await AVURLAsset(url: media.url).load(.duration).seconds
            }
            thumbnails[usable.count] = image
            usable.append(media)
        }
        var pick = loaded
        // A photo or fact without a time of its own happened when its suggestion did.
        pick.media = usable.map { media in
            var media = media
            media.date = media.date ?? loaded.date
            return media
        }
        pick.facts = loaded.facts.filter { !$0.line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { fact in
            var fact = fact
            fact.date = fact.date ?? loaded.date
            return fact
        }
        pick.prompts = loaded.prompts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.thumbnails = thumbnails
        self.durations = durations
        self.pick = pick
        keptMedia = Set(usable.indices)
        keptFacts = Set(pick.facts.indices)
        if usable.isEmpty, pick.facts.isEmpty, pick.prompts.isEmpty {
            phase = loaded.media.isEmpty ? .unsupported : .failed
        } else {
            phase = .ready
        }
    }

    var prompt: String? { pick?.prompts.first }
    /// Only a prompt: Write a moment is the one way on.
    var onlyPrompt: Bool { (pick?.media.isEmpty ?? true) && (pick?.facts.isEmpty ?? true) && prompt != nil }
    /// The moments Add makes.
    var count: Int { keptMedia.count + keptFacts.count }

    func toggleMedia(_ index: Int) {
        if keptMedia.remove(index) == nil { keptMedia.insert(index) }
    }

    func toggleFact(_ index: Int) {
        if keptFacts.remove(index) == nil { keptFacts.insert(index) }
    }

    /// Add N moments, in the suggestion's order.
    var next: Next? {
        guard phase == .ready, count > 0, let pick else { return nil }
        return .add(
            media: pick.media.indices.filter(keptMedia.contains).map { pick.media[$0] },
            facts: pick.facts.indices.filter(keptFacts.contains).map { pick.facts[$0] }
        )
    }
}

extension JournalingPick.Fact {
    /// Its moment in words, dated by the fact (or its suggestion), never later than now; a place keeps its spot, at
    /// the precision Privacy asks for.
    func draft(now: Date, privacy: PrivacySettings) -> TextMomentDraft {
        let instant = date ?? now
        var draft = TextMomentDraft(capturedAt: CaptureTime(instant: min(instant, now), timeZone: .current))
        if case let .mood(mood) = kind {
            draft.mood = mood
        } else {
            draft.body = line
        }
        if let point, privacy.savesPlace {
            // At the city's precision the venue isn't kept either.
            var place = ReviewPlace.current(city: privacy.precision == .city ? city : line, at: point, precision: privacy.precision)
            place.source = .imported
            draft.place = place
        }
        return draft
    }
}

extension JournalingPick.Fact {
    /// "Feeling: Calm".
    static func feeling(_ mood: Mood) -> String {
        String(appLocalized: "Feeling: \(mood.nameString)", bundle: .module, comment: "P5.1 DD04 v2: a State of Mind from Journaling Suggestions, with the mood's name")
    }

    /// "8,412 steps".
    static func steps(_ count: Int) -> String {
        String(appLocalized: "\(count) steps", bundle: .module, comment: "P5.1 DD04 v2: the steps of a day from Journaling Suggestions")
    }

    /// "Run · 5.2 km · 32 min": what it was, how far and how long, as much as is known.
    static func workout(name: String?, meters: Double?, seconds: TimeInterval?) -> String {
        let locale = AppLanguage.shared.locale
        var parts = [name ?? String(appLocalized: "Workout", bundle: .module, comment: "P5.1 DD04 v2: a workout from Journaling Suggestions whose kind isn't named")]
        if let meters, meters > 0 {
            parts.append(Measurement(value: meters, unit: UnitLength.meters).formatted(
                .measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0...1))).locale(locale)
            ))
        }
        if let seconds, seconds >= 60 {
            parts.append(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale)))
        }
        return parts.joined(separator: " · ")
    }

    /// "Golden Hour · JVKE".
    static func joined(_ parts: String?...) -> String {
        parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// A State of Mind's pleasantness, -1...1, as one of the five moods.
    static func mood(valence: Double) -> Mood {
        switch valence {
        case 0.6...: .joyful
        case 0.2..<0.6: .calm
        case -0.2..<0.2: .okay
        case -0.6 ..< -0.2: .low
        default: .heavy
        }
    }

    var glyph: Icon {
        switch kind {
        case .workout: .glyphHeart
        case .song, .listening: .glyphMusic
        case .podcast: .glyphMic
        case .place: .glyphPin
        case .steps: .glyphLocate
        case .event: .glyphCalendar
        case .person: .glyphStar
        case .mood: .glyphMood
        }
    }
}

/// A kept photo, video or Live Photo handed to the import review (P8.5): copied out of the picker's files, dated by
/// the suggestion when the file has no date.
struct JournalingMediaItem: PhotoPickerItemLoading {
    let media: JournalingPick.Media

    func loadFile() async throws -> PickedFile? {
        var file = PickedFile(url: try PickedFile.copy(media.url), isVideo: media.kind == .video)
        if case let .livePhoto(motion) = media.kind {
            file.isLivePhoto = true
            file.motionURL = try? PickedFile.copy(motion)
        }
        file.date = media.date
        return file
    }
}

/// Where the menu offers it: Apple's picker runs on iPhone, and on iPad from iPadOS 26. UI tests on the simulator get
/// their stand-in picker instead.
enum JournalingAvailability {
    @MainActor
    static func isOffered(fixture: LaunchConfiguration.JournalingFixture?) -> Bool {
        if fixture != nil { return true }
        #if canImport(JournalingSuggestions)
        if UIDevice.current.userInterfaceIdiom == .phone { return true }
        if #available(iOS 26, *) { return UIDevice.current.userInterfaceIdiom == .pad }
        return false
        #else
        return false
        #endif
    }
}

extension LaunchConfiguration.JournalingFixture {
    /// The suggestion it stands for; its photos are drawn into temporary files.
    func pick() throws -> JournalingPick {
        func photos(_ count: Int) throws -> [JournalingPick.Media] {
            let colors = [UIColor(red: 0.91, green: 0.65, blue: 0.49, alpha: 1), UIColor(red: 0.56, green: 0.73, blue: 0.66, alpha: 1), UIColor(red: 0.78, green: 0.63, blue: 0.79, alpha: 1)]
            return try (0..<count).map { index in
                let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 450)).image { context in
                    colors[index % colors.count].setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 600, height: 450))
                }
                let url = FileManager.default.temporaryDirectory.appending(path: "Journaling-\(UUID().uuidString).jpg")
                try image.jpegData(compressionQuality: 0.8)?.write(to: url)
                return JournalingPick.Media(url: url, date: index == 0 ? Date(timeIntervalSince1970: 1_795_000_000) : nil)
            }
        }
        let date = Date(timeIntervalSince1970: 1_795_250_000)
        switch self {
        case .photos: return JournalingPick(title: "Republic Square", date: date, media: try photos(3))
        case .prompt: return JournalingPick(title: "Reflection", date: date, prompts: ["What made you smile today?"])
        case .both: return JournalingPick(title: "Republic Square", date: date, media: try photos(2), prompts: ["What made you smile today?"])
        case .nothing: return JournalingPick(title: "Morning run", date: date)
        case .everything:
            return JournalingPick(title: "Republic Square", date: date, media: try photos(3), facts: [
                .init(kind: .workout, line: "Run · 5.2 km · 32 min", date: date),
                .init(kind: .song, line: "Golden Hour · JVKE", date: date),
                .init(kind: .place, line: "Republic Square, Yerevan", date: date, point: GeoPoint(latitude: 40.1777, longitude: 44.5126, horizontalAccuracy: 0), city: "Yerevan"),
                .init(kind: .mood(.calm), line: JournalingPick.Fact.feeling(.calm), date: date),
                .init(kind: .steps, line: JournalingPick.Fact.steps(8412), date: date),
            ], prompts: ["What made you smile today?"])
        }
    }
}
