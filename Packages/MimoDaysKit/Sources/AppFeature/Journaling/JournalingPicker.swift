import Core
import SwiftUI
#if canImport(JournalingSuggestions)
import HealthKit
import JournalingSuggestions
#endif

extension View {
    /// P8.12 DD03: Apple's Journaling Suggestions picker, or the UI tests' stand-in where it can't run. `picked` gets
    /// a way to open the suggestion chosen; closing the picker without one does nothing.
    func journalingPicker(
        isPresented: Binding<Bool>, fixture: LaunchConfiguration.JournalingFixture?,
        picked: @escaping @MainActor (@escaping @MainActor () async throws -> JournalingPick) -> Void
    ) -> some View {
        modifier(JournalingPickerModifier(isPresented: isPresented, fixture: fixture, picked: picked))
    }
}

private struct JournalingPickerModifier: ViewModifier {
    @Binding var isPresented: Bool
    let fixture: LaunchConfiguration.JournalingFixture?
    let picked: @MainActor (@escaping @MainActor () async throws -> JournalingPick) -> Void

    func body(content: Content) -> some View {
        if let fixture {
            content.onChange(of: isPresented) { _, shown in
                guard shown else { return }
                isPresented = false
                picked { try fixture.pick() }
            }
        } else {
            #if canImport(JournalingSuggestions)
            content.journalingSuggestionsPicker(isPresented: $isPresented) { @Sendable [picked] suggestion in
                // Only this one suggestion reaches the app, and only what it holds.
                let pick = await JournalingPick(suggestion)
                await picked { pick }
            }
            #else
            content
            #endif
        }
    }
}

#if canImport(JournalingSuggestions)
extension JournalingPick {
    /// Every item once, in the suggestion's order, by the richest form it has: a Live Photo before its still.
    init(_ suggestion: JournalingSuggestion) async {
        self.init(title: suggestion.title, date: suggestion.date?.start)
        for item in suggestion.items {
            await add(item)
        }
    }

    private mutating func add(_ item: JournalingSuggestion.ItemContent) async {
        typealias S = JournalingSuggestion
        if let live = try? await item.content(forType: S.LivePhoto.self) {
            media.append(Media(url: live.image, kind: .livePhoto(motion: live.video), date: live.date))
        } else if let video = try? await item.content(forType: S.Video.self) {
            media.append(Media(url: video.url, kind: .video, date: video.date))
        } else if let photo = try? await item.content(forType: S.Photo.self) {
            media.append(Media(url: photo.photo, date: photo.date))
        } else if let reflection = try? await item.content(forType: S.Reflection.self) {
            prompts.append(reflection.prompt)
        } else if let mind = try? await item.content(forType: S.StateOfMind.self) {
            let mood = Fact.mood(valence: mind.state.valence)
            facts.append(Fact(kind: .mood(mood), line: Fact.feeling(mood), date: mind.state.startDate))
        } else if let workout = try? await item.content(forType: S.Workout.self) {
            facts.append(Self.fact(workout))
        } else if let group = try? await item.content(forType: S.WorkoutGroup.self) {
            facts += group.workouts.map(Self.fact)
        } else if let song = try? await item.content(forType: S.Song.self) {
            facts.append(Fact(kind: .song, line: Fact.joined(song.song, song.artist), date: song.date))
        } else if let podcast = try? await item.content(forType: S.Podcast.self) {
            facts.append(Fact(kind: .podcast, line: Fact.joined(podcast.episode, podcast.show), date: podcast.date))
        } else if let media = try? await item.content(forType: S.GenericMedia.self) {
            facts.append(Fact(kind: .listening, line: Fact.joined(media.title, media.artist), date: media.date))
        } else if let location = try? await item.content(forType: S.Location.self) {
            facts.append(Self.fact(location))
        } else if let group = try? await item.content(forType: S.LocationGroup.self) {
            facts += group.locations.map(Self.fact)
        } else if let motion = try? await item.content(forType: S.MotionActivity.self), motion.steps > 0 {
            facts.append(Fact(kind: .steps, line: Fact.steps(motion.steps), date: motion.date?.start))
        } else if let contact = try? await item.content(forType: S.Contact.self) {
            facts.append(Fact(kind: .person, line: contact.name, date: nil))
        } else if #available(iOS 26, *), let event = try? await item.content(forType: S.EventPoster.self) {
            facts.append(Fact(kind: .event, line: Fact.joined(String(event.title.characters), event.placeName), date: event.eventStart))
        }
    }

    private static func fact(_ workout: JournalingSuggestion.Workout) -> Fact {
        let details = workout.details
        var name: String?
        if #available(iOS 26, *) { name = details?.localizedName }
        let line = Fact.workout(
            name: name, meters: details?.distance?.doubleValue(for: .meter()), seconds: details?.date?.duration
        )
        return Fact(kind: .workout, line: line, date: details?.date?.start)
    }

    private static func fact(_ location: JournalingSuggestion.Location) -> Fact {
        let point = location.location.map {
            GeoPoint(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, horizontalAccuracy: $0.horizontalAccuracy)
        }
        return Fact(kind: .place, line: Fact.joined(location.place, location.city), date: location.date, point: point, city: location.city)
    }
}
#endif
