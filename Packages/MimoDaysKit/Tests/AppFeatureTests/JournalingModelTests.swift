@testable import AppFeature
import Core
import Foundation
import ShareFeature
import Testing

/// P8.12: the suggestion picked in Apple's picker, through a stand-in for the picker.
@MainActor
struct JournalingModelTests {
    private struct Unreadable: Error {}

    private func model(_ pick: @escaping @MainActor () throws -> JournalingPick) async -> JournalingModel {
        let model = JournalingModel(load: pick)
        await model.start()
        return model
    }

    @Test func aSuggestionThatCantBeReadOffersTryAgain() async {
        var fails = true
        let model = JournalingModel {
            if fails { throw Unreadable() }
            return try LaunchConfiguration.JournalingFixture.prompt.pick()
        }
        await model.start()
        #expect(model.phase == .failed && model.next == nil)
        fails = false
        await model.start()
        #expect(model.phase == .ready && model.onlyPrompt)
    }

    /// Nothing in it: nothing to add.
    @Test(arguments: [JournalingPick(title: "Empty"), try! LaunchConfiguration.JournalingFixture.nothing.pick()])
    func nothingUsableHasNothingToAdd(pick: JournalingPick) async {
        let model = await model { pick }
        #expect(model.phase == .unsupported && model.next == nil)
    }

    /// P5.1 DD04 v2: every photo and fact kept at first, each its own moment; a fact without a time takes the
    /// suggestion's.
    @Test func everythingIsKeptAtFirst() async throws {
        var pick = try LaunchConfiguration.JournalingFixture.everything.pick()
        pick.facts[1].date = nil
        let model = await model { pick }
        #expect(model.phase == .ready && !model.onlyPrompt && model.thumbnails.count == 3)
        #expect(model.count == 8 && model.prompt == "What made you smile today?")
        guard case let .add(media, facts) = model.next else { Issue.record("no Add"); return }
        #expect(media.map(\.url) == pick.media.map(\.url) && facts.count == 5)
        // A photo with no date of its own is dated by its suggestion too; one with a date keeps it.
        #expect(facts[1].date == pick.date && media.map(\.date) == [pick.media[0].date, pick.date, pick.date])
    }

    /// A tap leaves one out, another brings it back; with nothing kept, Add does nothing.
    @Test func aTapLeavesOneOut() async throws {
        let pick = try LaunchConfiguration.JournalingFixture.everything.pick()
        let model = await model { pick }
        model.toggleMedia(1)
        model.toggleFact(0)
        model.toggleFact(3)
        model.toggleFact(3)
        #expect(model.count == 6)
        guard case let .add(media, facts) = model.next else { Issue.record("no Add"); return }
        #expect(media.map(\.url) == [pick.media[0].url, pick.media[2].url] && facts.map(\.line) == pick.facts.dropFirst().map(\.line))
        model.keptMedia = []
        model.keptFacts = []
        #expect(model.count == 0 && model.next == nil)
    }

    @Test func aPhotoThatDoesntOpenIsLeftOut() async throws {
        var pick = try LaunchConfiguration.JournalingFixture.photos.pick()
        pick.media[1].url = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).jpg")
        let model = await model { pick }
        #expect(model.pick?.media.map(\.url) == [pick.media[0].url, pick.media[2].url] && model.count == 2)
    }

    @Test func photosThatDontOpenCantBeAdded() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).jpg")
        let model = await model { JournalingPick(title: "Gone", media: [.init(url: missing)]) }
        #expect(model.phase == .failed)
    }

    /// Only a prompt: Write a moment with it.
    @Test func onlyAPromptWritesAMoment() async {
        let model = await model { JournalingPick(title: "Reflection", prompts: ["  ", " What made you smile today? "]) }
        #expect(model.onlyPrompt && model.prompt == "What made you smile today?" && model.next == nil)
    }

    /// DD05: a fact is a moment in words; a State of Mind a mood moment; a place keeps its spot as Privacy says.
    @Test func factsBecomeMomentsInWords() throws {
        let now = Date(timeIntervalSince1970: 1_795_300_000)
        let pick = try LaunchConfiguration.JournalingFixture.everything.pick()
        let run = pick.facts[0].draft(now: now, privacy: PrivacySettings())
        #expect(run.body == "Run · 5.2 km · 32 min" && run.mood == nil && run.place == nil && run.capturedAt.instant == pick.date)
        let mood = pick.facts[3].draft(now: now, privacy: PrivacySettings())
        #expect(mood.mood == .calm && mood.body.isEmpty)
        let place = try #require(pick.facts[2].draft(now: now, privacy: PrivacySettings()).place)
        // At the city's precision the square isn't kept, only the city.
        #expect(place.label == "Yerevan" && place.source == .imported && place.precision == .city && place.latitude == 40.18)
        var exact = PrivacySettings()
        exact.precision = .exact
        #expect(pick.facts[2].draft(now: now, privacy: exact).place?.label == "Republic Square, Yerevan")
        var noPlaces = PrivacySettings()
        noPlaces.savesPlace = false
        #expect(pick.facts[2].draft(now: now, privacy: noPlaces).place == nil)
        // Never later than now.
        var later = pick.facts[0]
        later.date = now.addingTimeInterval(3600)
        #expect(later.draft(now: now, privacy: PrivacySettings()).capturedAt.instant == now)
    }

    @Test func aStateOfMindIsOneOfTheFiveMoods() {
        #expect([1, 0.3, 0, -0.3, -1].map(JournalingPick.Fact.mood(valence:)) == [.joyful, .calm, .okay, .low, .heavy])
    }

    @Test func aWorkoutSaysWhatIsKnown() {
        #expect(JournalingPick.Fact.workout(name: "Yoga", meters: nil, seconds: 30) == "Yoga")
        #expect(JournalingPick.Fact.workout(name: nil, meters: 0, seconds: nil) == "Workout")
        #expect(JournalingPick.Fact.workout(name: "Run", meters: 5200, seconds: 1920).hasPrefix("Run · "))
        #expect(JournalingPick.Fact.joined(" Golden Hour ", nil, "", "JVKE") == "Golden Hour · JVKE")
    }

    /// A video goes in as a video; a Live Photo with its motion.
    @Test func videosAndLivePhotosKeepWhatTheyAre() async throws {
        let pick = try LaunchConfiguration.JournalingFixture.photos.pick()
        let video = try #require(await JournalingMediaItem(media: .init(url: pick.media[1].url, kind: .video)).loadFile())
        #expect(video.isVideo && !video.isLivePhoto)
        let live = try #require(await JournalingMediaItem(media: .init(url: pick.media[0].url, kind: .livePhoto(motion: pick.media[2].url))).loadFile())
        #expect(live.isLivePhoto && !live.isVideo && live.motionURL != nil && live.motionURL != pick.media[2].url)
    }

    /// A photo without a date of its own is dated by the suggestion; without either, by its file's own date.
    @Test func aPhotoWithoutItsOwnDateTakesTheSuggestions() async throws {
        let pick = try LaunchConfiguration.JournalingFixture.photos.pick()
        let dated = try #require(await JournalingMediaItem(media: pick.media[0]).loadFile())
        let read = try #require(await PhotoImportModel.read(dated, id: 0))
        #expect(read.capturedAt.instant == pick.media[0].date)
        // The undated file's own creation date stands in, set here to a day long gone so the import's clock can't pass.
        let undated = try #require(await JournalingMediaItem(media: pick.media[1]).loadFile())
        let created = Date(timeIntervalSince1970: 1_790_000_000)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: undated.url.path(percentEncoded: false))
        let fallback = try #require(await PhotoImportModel.read(undated, id: 1))
        #expect(fallback.capturedAt.instant == created)
        // The copy is the import's, not the picker's file.
        #expect(dated.url != pick.media[0].url)
    }
}
