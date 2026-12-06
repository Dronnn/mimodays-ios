import Core
import Foundation
import Persistence
import SwiftData
import Testing

/// Andrew, 2026-12-04: "users must never lose anything they saved". Stores written once by each shipped schema
/// (Fixtures/StoreV1: 1.0.5-1.0.6, Fixtures/StoreV2: 1.0.7-1.0.8) open with today's code and read back every field.
/// A model or value type changed without a new schema version and a migration stage fails here, not on a phone.
struct StoreMigrationTests {
    @Test func aVersionOneStoreKeepsEverything() throws {
        try open("StoreV1") { try Self.verify($0, fromV1: true) }
    }

    @Test func aVersionTwoStoreKeepsEverything() throws {
        try open("StoreV2") { try Self.verify($0, fromV1: false) }
    }

    /// 1.0.9 test builds hold V3 stores (the pattern lock); N2's V4 opens them with every lock and no split.
    @Test func aVersionThreeStoreMovesToFour() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "MimoDays.store")
        let id = UUID()
        do {
            let schema = Schema(versionedSchema: SchemaV3.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let moment = SchemaV3.Moment(
                id: id, capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_12_05, origin: .manual, mediaType: .video
            )
            moment.isLocked = true
            moment.isInVault = true
            context.insert(moment)
            try context.save()
        }
        let context = ModelContext(try MimoDaysStore.makeContainer(url: url))
        let moment = try Self.one(context, Moment.self)
        #expect(moment.id == id && moment.isLocked && moment.isInVault && moment.mediaType == .video)
        #expect(moment.splitFromMomentID == nil && moment.splitLayout == nil)
    }

    /// N29: a 1.0.9 development store from before the sound per clip opens, its clips at full level.
    @Test func aVersionFourStoreMovesToFive() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "MimoDays.store")
        do {
            let schema = Schema(versionedSchema: SchemaV4.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let moment = SchemaV4.Moment(
                capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_12_05, origin: .manual, mediaType: .video
            )
            moment.splitFromMomentID = UUID()
            let project = SchemaV4.MovieProject(title: "December", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
            context.insert(moment)
            context.insert(project)
            let clip = SchemaV4.MovieClip(project: project, moment: moment, position: 0)
            clip.clipVolume = 0.4
            context.insert(clip)
            try context.save()
        }
        let context = ModelContext(try MimoDaysStore.makeContainer(url: url))
        let clip = try Self.one(context, MovieClip.self)
        #expect(clip.clipVolume == 0.4 && clip.voiceNoteVolume == 1 && clip.trackVolume == 1)
        #expect(try Self.one(context, Moment.self).splitFromMomentID != nil)
    }

    /// N31: a store from before the collection lock opens, its collections open and out of the vault, members kept.
    @Test func aVersionFiveStoreMovesToSix() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "MimoDays.store")
        do {
            let schema = Schema(versionedSchema: SchemaV5.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let moment = SchemaV5.Moment(
                capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_12_05, origin: .manual, mediaType: .photo
            )
            let collection = SchemaV5.MomentCollection(title: "Italy", sortOrder: 0)
            context.insert(moment)
            context.insert(collection)
            context.insert(SchemaV5.CollectionMembership(collection: collection, moment: moment, position: 0))
            let project = SchemaV5.MovieProject(title: "December", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
            context.insert(project)
            let clip = SchemaV5.MovieClip(project: project, moment: moment, position: 0)
            clip.trackVolume = 0.3
            context.insert(clip)
            try context.save()
        }
        let context = ModelContext(try MimoDaysStore.makeContainer(url: url))
        let collection = try Self.one(context, MomentCollection.self)
        #expect(collection.title == "Italy" && !collection.isLocked && !collection.isInVault)
        #expect(collection.orderedMoments.count == 1)
        #expect(try Self.one(context, MovieClip.self).trackVolume == 0.3)
    }

    /// N20: a store from before the pieces over the picture opens with its movie whole and no pieces on it.
    @Test func aVersionSixStoreMovesToSeven() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "MimoDays.store")
        do {
            let schema = Schema(versionedSchema: SchemaV6.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let moment = SchemaV6.Moment(
                capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_12_05, origin: .manual, mediaType: .photo
            )
            context.insert(moment)
            let collection = SchemaV6.MomentCollection(title: "Italy", sortOrder: 0)
            collection.isLocked = true
            context.insert(collection)
            let project = SchemaV6.MovieProject(title: "December", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
            context.insert(project)
            context.insert(SchemaV6.MovieClip(project: project, moment: moment, position: 0))
            context.insert(SchemaV6.MovieTextCard(project: project, position: 1, text: "Hooray"))
            try context.save()
        }
        let context = ModelContext(try MimoDaysStore.makeContainer(url: url))
        let project = try Self.one(context, MovieProject.self)
        #expect(project.clips.count == 1 && project.textCards.first?.text == "Hooray" && project.overlays.isEmpty)
        #expect(try Self.one(context, MomentCollection.self).isLocked)
        let overlay = MovieOverlay(project: project, kind: .text, start: 1)
        overlay.text = "Ура"
        context.insert(overlay)
        try context.save()
        #expect(try Self.one(context, MovieOverlay.self).project?.id == project.id)
    }

    /// N13/N25: a store from before the edits opens with every moment whole and no look anywhere.
    @Test func aVersionSevenStoreMovesToEight() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "MimoDays.store")
        do {
            let schema = Schema(versionedSchema: SchemaV7.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let moment = SchemaV7.Moment(
                capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_12_06, origin: .manual, mediaType: .video
            )
            moment.piecesData = Data("[]".utf8)
            context.insert(moment)
            let project = SchemaV7.MovieProject(title: "December", sourceRule: MovieSourceRule(kind: .selection), aspectRatio: .portrait9x16, length: .short)
            context.insert(project)
            let clip = SchemaV7.MovieClip(project: project, moment: moment, position: 0)
            clip.trimStart = 1
            context.insert(clip)
            try context.save()
        }
        let context = ModelContext(try MimoDaysStore.makeContainer(url: url))
        let moment = try Self.one(context, Moment.self)
        #expect(moment.edits.isEmpty && moment.piecesData == Data("[]".utf8))
        let clip = try Self.one(context, MovieClip.self)
        #expect(clip.trimStart == 1 && clip.videoLook == nil && clip.effectiveLook == nil)
        #expect(try Self.one(context, MovieProject.self).videoLook == nil)
        moment.edits = MomentEdits(trim: TimeSpan(start: 1, end: 4), look: VideoLook(kind: .oldFilm))
        clip.project?.videoLook = VideoLook(kind: .warm, strength: 0.5)
        try context.save()
        #expect(try Self.one(context, Moment.self).edits.trim == TimeSpan(start: 1, end: 4))
        #expect(try Self.one(context, MovieClip.self).effectiveLook == VideoLook(kind: .warm, strength: 0.5))
    }

    /// Writes the fixtures; run once per new schema version with TEST_RUNNER_WRITE_STORE_FIXTURES=<folder>, then
    /// fold each store's journal into it (sqlite3 MimoDays.store "PRAGMA wal_checkpoint(TRUNCATE)") and never again.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRITE_STORE_FIXTURES"] != nil))
    func writeFixtures() throws {
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment["WRITE_STORE_FIXTURES"]), directoryHint: .isDirectory)
        func write(_ name: String, _ versioned: any VersionedSchema.Type, fill: (ModelContext) throws -> Void) throws {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let schema = Schema(versionedSchema: versioned)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: folder.appending(path: "MimoDays.store")))
            try fill(ModelContext(container))
        }
        try write("StoreV1", SchemaV1.self, fill: SchemaV1.fillFixture)
        try write("StoreV2", SchemaV2.self, fill: SchemaV2.fillFixture)
    }

    /// A copy, so the fixture itself is never migrated in place.
    private func open(_ name: String, check: (ModelContext) throws -> Void) throws {
        let fixture = try #require(Bundle.module.url(forResource: "MimoDays", withExtension: "store", subdirectory: "Fixtures/\(name)"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "MimoDays.store")
        try FileManager.default.copyItem(at: fixture, to: url)
        try check(ModelContext(try MimoDaysStore.makeContainer(url: url)))
    }

    private static func one<T: PersistentModel>(_ context: ModelContext, _ type: T.Type) throws -> T {
        let all = try context.fetch(FetchDescriptor<T>())
        #expect(all.count == 1, "\(T.self)")
        return try #require(all.first)
    }

    private static func verify(_ context: ModelContext, fromV1: Bool) throws {
        let moments = try context.fetch(FetchDescriptor<Moment>(sortBy: [SortDescriptor(\.capturedAt)]))
        #expect(moments.map(\.id) == [StoreFixture.momentA, StoreFixture.momentB, StoreFixture.momentC])
        let a = try #require(moments.first)
        #expect(a.capturedAt == StoreFixture.date(0) && a.timeZoneID == "Asia/Yerevan" && a.localDay == 2026_11_11)
        #expect(a.origin == .randomPrompt && a.mediaType == .photo && a.status == .ready && a.promptID == StoreFixture.prompt)
        #expect(a.title == "Lake" && a.note == "Lena rode all the way" && a.tags == ["lake", "lena"] && a.isFavorite)
        #expect(a.pipLayout == PiPLayout(centerX: 0.8, centerY: 0.2, scale: 0.3, shape: .circle, rotation: -5.4, source: .frontSource, arrangement: .halves))
        #expect(a.captureFormat == .landscape && a.createdAt == StoreFixture.date(10) && a.modifiedAt == StoreFixture.date(20) && a.deletedAt == nil)
        if fromV1 {
            #expect(!a.isHiddenFromMemories && a.repeatOfMomentID == nil && a.mood == nil)
        } else {
            #expect(a.isHiddenFromMemories && a.repeatOfMomentID == StoreFixture.momentB && a.mood == .calm)
        }
        let b = moments[1]
        #expect(b.origin == .manual && b.mediaType == .video && b.status == .processing && b.deletedAt == StoreFixture.date(120))
        let c = moments[2]
        #expect(c.origin == .imported && c.mediaType == .text && c.note == "Written words" && c.timeZoneID == "America/Los_Angeles")

        let media = a.media.sorted { $0.relativePath < $1.relativePath }
        #expect(media.map(\.id) == [StoreFixture.mediaStill, StoreFixture.mediaMotion])
        let still = media[0], motion = media[1]
        #expect(still.role == .rearSource && still.uniformType == "public.heic" && still.pixelWidth == 4032 && still.pixelHeight == 3024)
        #expect(still.checksum == "still" && still.byteCount == 2_000_000 && still.orientation == 6 && !still.hasAudio && still.codec == nil)
        #expect(motion.role == .livePhotoMotion && motion.codec == "hvc1" && motion.duration == 2.5 && motion.hasAudio && motion.startOffset == 1.25)
        #expect(try context.fetchCount(FetchDescriptor<MomentMedia>()) == 2)

        let voice = try #require(a.voiceNotes.first)
        #expect(voice.id == StoreFixture.voice && voice.relativePath == "voice/a.m4a" && voice.duration == 7.5)
        #expect(voice.recordedAt == StoreFixture.date(30) && voice.transcript == "Hello lake")
        let place = try #require(a.location)
        #expect(place.latitude == 40.18 && place.longitude == 44.51 && place.horizontalAccuracy == 35)
        #expect(place.precision == .approximate && place.source == .gps && place.placeLabel == "Yerevan")

        let schedule = try one(context, SurpriseSchedule.self)
        #expect(schedule.frequency == .twiceADay && schedule.weekdayMask == 0b011_1110 && schedule.earliestMinute == 540 && schedule.latestMinute == 1260)
        #expect(schedule.timeZonePolicy == .fixed && schedule.fixedTimeZoneID == "Asia/Tokyo" && schedule.pausedUntil == StoreFixture.date(500))
        #expect(schedule.isPausedIndefinitely && schedule.expiryMinutes == 30 && !schedule.isEnabled)
        let prompt = try one(context, SurprisePrompt.self)
        #expect(prompt.id == StoreFixture.prompt && prompt.plannedAt == StoreFixture.date(-60) && prompt.expiresAt == StoreFixture.date(840))
        #expect(prompt.notificationRequestID == "surprise-1" && prompt.openedAt == StoreFixture.date(-30))
        #expect(prompt.capturedMomentID == StoreFixture.momentA && prompt.outcome == .captured)

        let collection = try one(context, MomentCollection.self)
        #expect(collection.id == StoreFixture.collection && collection.title == "Summer" && collection.sortOrder == 3)
        #expect(collection.coverMomentID == StoreFixture.momentC && collection.createdAt == StoreFixture.date(300))
        #expect(collection.orderedMoments.map(\.id) == [StoreFixture.momentA, StoreFixture.momentC])
        #expect(collection.memberships.map(\.addedAt).sorted() == [StoreFixture.date(310), StoreFixture.date(320)])

        let project = try one(context, MovieProject.self)
        #expect(project.id == StoreFixture.project && project.title == "November" && project.style == "warm")
        #expect(project.sourceRule == MovieSourceRule(
            kind: .dateRange, start: StoreFixture.date(0), end: StoreFixture.date(1000), collectionID: StoreFixture.collection,
            momentIDs: [StoreFixture.momentA, StoreFixture.momentC]
        ))
        #expect(project.aspectRatio == .landscape16x9 && project.length == .custom && project.status == .rendered && project.customLength == 95)
        #expect(project.fit == .showAll && !project.showsDates && !project.showsPlaces && !project.showsTitle)
        #expect(project.clipSoundLevel == 0.4 && project.voiceNoteLevel == 0.8 && project.selectionSeed == 42)
        #expect(project.render == MovieRender(relativePath: "movies/n.mov", renderedAt: StoreFixture.date(450), duration: 95, resolution: .p2160, byteCount: 90_000_000))
        #expect(project.createdAt == StoreFixture.date(400) && project.updatedAt == StoreFixture.date(460))
        let clip = try #require(project.orderedClips.first)
        #expect(project.clips.count == 1 && clip.moment?.id == StoreFixture.momentA && clip.position == 0)
        #expect(clip.trimStart == 0.5 && clip.trimEnd == 2 && clip.crop == NormalizedRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6))
        #expect(clip.selfiePlacement == .bottom && clip.transition == .fade && clip.clipAudio == .ducked && clip.clipVolume == 0.5)
        #expect(clip.includesVoiceNote && clip.cameraLayout == .sideBySide && clip.pipFrame == PiPLayout(centerX: 0.3, centerY: 0.7, scale: 0.25))
        #expect(clip.atmosphere == MovieAtmosphere(lead: 3, leadsWith: .voiceComment))
        let card = try #require(project.textCards.first)
        #expect(project.textCards.count == 1 && card.id == StoreFixture.card && card.position == 1 && card.text == "The end")
        #expect(card.look == .plum && card.duration == 4 && card.transition == .atmosphere && card.voiceNoteID == StoreFixture.voice)
        #expect(card.atmosphere == MovieAtmosphere(lead: 1.5, leadsWith: .clipSound))
        let track = try #require(project.audioTracks.first)
        #expect(project.audioTracks.count == 1 && track.id == StoreFixture.track && track.kind == .voiceover && track.relativePath == "audio/v.m4a")
        #expect(track.name == "Voice" && track.startOffset == 1.5 && track.gain == 0.9)
        #expect(track.gainEnvelope == [GainPoint(time: 0, gain: 1), GainPoint(time: 4, gain: 0.3)])
        #expect(track.recordedOver == (fromV1 ? nil : [StoreFixture.momentA]))

        let job = try one(context, ExportJob.self)
        #expect(job.id == StoreFixture.job && job.kind == .movie && job.sourceIDs == [StoreFixture.project] && job.destination == .files)
        #expect(job.options == ExportOptions(includesLocation: true, includesVoiceNotes: true, includesNotes: false))
        #expect(job.progress == 1 && job.state == .failed && job.errorMessage == "Disk full")
        #expect(job.createdAt == StoreFixture.date(600) && job.finishedAt == StoreFixture.date(650))
        let backup = try one(context, BackupManifest.self)
        #expect(backup.archiveID == StoreFixture.archive && backup.formatVersion == 1 && backup.createdAt == StoreFixture.date(700))
        #expect(backup.checksums == ["media/a.heic": "abc"] && backup.entityCounts == ["Moment": 3] && backup.restoredAt == StoreFixture.date(750))
        let preferences = try one(context, AppPreferences.self)
        #expect(preferences.hasCompletedOnboarding && preferences.onboardingStep == 5 && preferences.seenExplanations == ["camera", "location"])
        #expect(preferences.preferredTab == .movies && preferences.appearance == .dark)
        #expect(preferences.defaultExportOptions == ExportOptions(includesLocation: true, includesVoiceNotes: false, includesNotes: false))

        // N27 (V3): nothing comes over locked or in the vault.
        #expect(moments.allSatisfy { !$0.isLocked && !$0.isInVault })
        #expect(try context.fetchCount(FetchDescriptor<LockedDay>()) == 0)

        let hidden = try context.fetch(FetchDescriptor<HiddenDay>())
        #expect(hidden.map(\.localDay) == (fromV1 ? [] : [2026_11_12]))

        // Still writable after the move: a new moment saves and reads back.
        context.insert(Moment(capturedAt: .now, timeZoneID: "UTC", localDay: 2026_12_04, origin: .manual, mediaType: .photo))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<Moment>()) == 4)
    }
}
