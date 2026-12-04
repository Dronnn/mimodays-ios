import Foundation
import Persistence
import SwiftData

// The stores under Fixtures/ were written once by these, with the schema as it shipped, and are never rewritten:
// a model or value type that changes without a new schema version can't open them, or reads them back wrong.

enum StoreFixture {
    static let momentA = UUID(uuidString: "A0000000-0000-0000-0000-00000000000A")!
    static let momentB = UUID(uuidString: "B0000000-0000-0000-0000-00000000000B")!
    static let momentC = UUID(uuidString: "C0000000-0000-0000-0000-00000000000C")!
    static let mediaStill = UUID(uuidString: "D0000000-0000-0000-0000-000000000001")!
    static let mediaMotion = UUID(uuidString: "D0000000-0000-0000-0000-000000000002")!
    static let voice = UUID(uuidString: "E0000000-0000-0000-0000-000000000001")!
    static let prompt = UUID(uuidString: "F0000000-0000-0000-0000-000000000001")!
    static let collection = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    static let project = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!
    static let card = UUID(uuidString: "30000000-0000-0000-0000-000000000001")!
    static let track = UUID(uuidString: "40000000-0000-0000-0000-000000000001")!
    static let job = UUID(uuidString: "50000000-0000-0000-0000-000000000001")!
    static let archive = UUID(uuidString: "60000000-0000-0000-0000-000000000001")!

    /// Whole seconds after 2026-11-11 08:42 UTC.
    static func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: 1_794_386_520 + Double(seconds)) }
}

extension SchemaV1 {
    /// Every entity, every field away from its default, so a value that stops reading back shows.
    static func fillFixture(_ context: ModelContext) throws {
        let a = Moment(
            id: StoreFixture.momentA, capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_11_11,
            origin: .randomPrompt, mediaType: .photo, promptID: StoreFixture.prompt, status: .ready, createdAt: StoreFixture.date(10)
        )
        a.title = "Lake"
        a.note = "Lena rode all the way"
        a.tags = ["lake", "lena"]
        a.isFavorite = true
        a.pipLayout = PiPLayout(centerX: 0.8, centerY: 0.2, scale: 0.3, shape: .circle, rotation: -5.4, source: .frontSource, arrangement: .halves)
        a.captureFormatRaw = CaptureFormat.landscape.rawValue
        a.modifiedAt = StoreFixture.date(20)
        context.insert(a)
        let b = Moment(
            id: StoreFixture.momentB, capturedAt: StoreFixture.date(100), timeZoneID: "Europe/Berlin", localDay: 2026_11_12,
            origin: .manual, mediaType: .video, status: .processing, createdAt: StoreFixture.date(110)
        )
        b.deletedAt = StoreFixture.date(120)
        context.insert(b)
        let c = Moment(
            id: StoreFixture.momentC, capturedAt: StoreFixture.date(200), timeZoneID: "America/Los_Angeles", localDay: 2026_11_13,
            origin: .imported, mediaType: .text, createdAt: StoreFixture.date(210)
        )
        c.note = "Written words"
        context.insert(c)

        a.media.append(MomentMedia(
            id: StoreFixture.mediaStill, role: .rearSource, relativePath: "originals/a.heic", uniformType: "public.heic",
            pixelWidth: 4032, pixelHeight: 3024, checksum: "still", byteCount: 2_000_000, orientation: 6
        ))
        a.media.append(MomentMedia(
            id: StoreFixture.mediaMotion, role: .livePhotoMotion, relativePath: "originals/a.mov", uniformType: "com.apple.quicktime-movie",
            pixelWidth: 1920, pixelHeight: 1440, checksum: "motion", byteCount: 3_000_000, codec: "hvc1", duration: 2.5, hasAudio: true,
            startOffset: 1.25
        ))
        a.voiceNotes.append(MomentVoiceNote(
            id: StoreFixture.voice, relativePath: "voice/a.m4a", duration: 7.5, recordedAt: StoreFixture.date(30), transcript: "Hello lake"
        ))
        a.location = MomentLocation(latitude: 40.18, longitude: 44.51, precision: .approximate, source: .gps, horizontalAccuracy: 35, placeLabel: "Yerevan")

        let schedule = SurpriseSchedule(
            frequency: .twiceADay, weekdayMask: 0b011_1110, earliestMinute: 9 * 60, latestMinute: 21 * 60, timeZonePolicy: .fixed, expiryMinutes: 30
        )
        schedule.fixedTimeZoneID = "Asia/Tokyo"
        schedule.pausedUntil = StoreFixture.date(500)
        schedule.isPausedIndefinitely = true
        schedule.isEnabled = false
        context.insert(schedule)
        let prompt = SurprisePrompt(id: StoreFixture.prompt, plannedAt: StoreFixture.date(-60), expiresAt: StoreFixture.date(840), notificationRequestID: "surprise-1")
        prompt.openedAt = StoreFixture.date(-30)
        prompt.capturedMomentID = StoreFixture.momentA
        prompt.outcomeRaw = PromptOutcome.captured.rawValue
        context.insert(prompt)

        let collection = MomentCollection(id: StoreFixture.collection, title: "Summer", sortOrder: 3, createdAt: StoreFixture.date(300))
        collection.coverMomentID = StoreFixture.momentC
        context.insert(collection)
        context.insert(CollectionMembership(collection: collection, moment: a, position: 0, addedAt: StoreFixture.date(310)))
        context.insert(CollectionMembership(collection: collection, moment: c, position: 1, addedAt: StoreFixture.date(320)))

        let project = MovieProject(
            id: StoreFixture.project, title: "November",
            sourceRule: MovieSourceRule(kind: .dateRange, start: StoreFixture.date(0), end: StoreFixture.date(1000), collectionID: StoreFixture.collection, momentIDs: [StoreFixture.momentA, StoreFixture.momentC]),
            aspectRatio: .landscape16x9, length: .custom, createdAt: StoreFixture.date(400)
        )
        project.style = "warm"
        project.statusRaw = MovieStatus.rendered.rawValue
        project.customLength = 95
        project.fitRaw = MovieFit.showAll.rawValue
        project.showsDates = false
        project.showsPlaces = false
        project.showsTitle = false
        project.clipSoundLevel = 0.4
        project.voiceNoteLevel = 0.8
        project.selectionSeed = 42
        project.render = MovieRender(relativePath: "movies/n.mov", renderedAt: StoreFixture.date(450), duration: 95, resolution: .p2160, byteCount: 90_000_000)
        project.updatedAt = StoreFixture.date(460)
        context.insert(project)
        let clip = MovieClip(project: project, moment: a, position: 0)
        clip.trimStart = 0.5
        clip.trimEnd = 2
        clip.crop = NormalizedRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6)
        clip.selfiePlacementRaw = MovieSelfiePlacement.bottom.rawValue
        clip.transitionRaw = MovieTransition.fade.rawValue
        clip.clipAudioRaw = ClipAudio.ducked.rawValue
        clip.clipVolume = 0.5
        clip.includesVoiceNote = true
        clip.cameraLayoutRaw = ClipCameraLayout.sideBySide.rawValue
        clip.pipFrame = PiPLayout(centerX: 0.3, centerY: 0.7, scale: 0.25)
        clip.atmosphere = MovieAtmosphere(lead: 3, leadsWith: .voiceComment)
        context.insert(clip)
        let card = MovieTextCard(id: StoreFixture.card, project: project, position: 1, text: "The end", look: .plum, duration: 4)
        card.transitionRaw = MovieTransition.atmosphere.rawValue
        card.atmosphere = MovieAtmosphere(lead: 1.5, leadsWith: .clipSound)
        card.voiceNoteID = StoreFixture.voice
        context.insert(card)
        let track = MovieAudioTrack(id: StoreFixture.track, kind: .voiceover, relativePath: "audio/v.m4a", startOffset: 1.5, gain: 0.9)
        track.name = "Voice"
        track.gainEnvelope = [GainPoint(time: 0, gain: 1), GainPoint(time: 4, gain: 0.3)]
        track.project = project
        context.insert(track)

        let job = ExportJob(
            id: StoreFixture.job, kind: .movie, sourceIDs: [StoreFixture.project], destination: .files,
            options: ExportOptions(includesLocation: true, includesVoiceNotes: true, includesNotes: false), createdAt: StoreFixture.date(600)
        )
        job.progress = 1
        job.stateRaw = ExportState.failed.rawValue
        job.errorMessage = "Disk full"
        job.finishedAt = StoreFixture.date(650)
        context.insert(job)
        let backup = BackupManifest(archiveID: StoreFixture.archive, formatVersion: 1, createdAt: StoreFixture.date(700), checksums: ["media/a.heic": "abc"], entityCounts: ["Moment": 3])
        backup.restoredAt = StoreFixture.date(750)
        context.insert(backup)
        let preferences = AppPreferences()
        preferences.hasCompletedOnboarding = true
        preferences.onboardingStep = 5
        preferences.seenExplanations = ["camera", "location"]
        preferences.preferredTabRaw = AppTab.movies.rawValue
        preferences.appearanceRaw = AppearancePreference.dark.rawValue
        preferences.defaultExportOptions = ExportOptions(includesLocation: true, includesVoiceNotes: false, includesNotes: false)
        context.insert(preferences)
        try context.save()
    }
}

extension SchemaV2 {
    /// Every entity, every field away from its default, so a value that stops reading back shows.
    static func fillFixture(_ context: ModelContext) throws {
        let a = Moment(
            id: StoreFixture.momentA, capturedAt: StoreFixture.date(0), timeZoneID: "Asia/Yerevan", localDay: 2026_11_11,
            origin: .randomPrompt, mediaType: .photo, promptID: StoreFixture.prompt, status: .ready, createdAt: StoreFixture.date(10)
        )
        a.title = "Lake"
        a.note = "Lena rode all the way"
        a.tags = ["lake", "lena"]
        a.isFavorite = true
        a.pipLayout = PiPLayout(centerX: 0.8, centerY: 0.2, scale: 0.3, shape: .circle, rotation: -5.4, source: .frontSource, arrangement: .halves)
        a.captureFormatRaw = CaptureFormat.landscape.rawValue
        a.modifiedAt = StoreFixture.date(20)
        a.isHiddenFromMemories = true
        a.repeatOfMomentID = StoreFixture.momentB
        a.moodRaw = Mood.calm.rawValue
        context.insert(a)
        let b = Moment(
            id: StoreFixture.momentB, capturedAt: StoreFixture.date(100), timeZoneID: "Europe/Berlin", localDay: 2026_11_12,
            origin: .manual, mediaType: .video, status: .processing, createdAt: StoreFixture.date(110)
        )
        b.deletedAt = StoreFixture.date(120)
        context.insert(b)
        let c = Moment(
            id: StoreFixture.momentC, capturedAt: StoreFixture.date(200), timeZoneID: "America/Los_Angeles", localDay: 2026_11_13,
            origin: .imported, mediaType: .text, createdAt: StoreFixture.date(210)
        )
        c.note = "Written words"
        context.insert(c)

        a.media.append(MomentMedia(
            id: StoreFixture.mediaStill, role: .rearSource, relativePath: "originals/a.heic", uniformType: "public.heic",
            pixelWidth: 4032, pixelHeight: 3024, checksum: "still", byteCount: 2_000_000, orientation: 6
        ))
        a.media.append(MomentMedia(
            id: StoreFixture.mediaMotion, role: .livePhotoMotion, relativePath: "originals/a.mov", uniformType: "com.apple.quicktime-movie",
            pixelWidth: 1920, pixelHeight: 1440, checksum: "motion", byteCount: 3_000_000, codec: "hvc1", duration: 2.5, hasAudio: true,
            startOffset: 1.25
        ))
        a.voiceNotes.append(MomentVoiceNote(
            id: StoreFixture.voice, relativePath: "voice/a.m4a", duration: 7.5, recordedAt: StoreFixture.date(30), transcript: "Hello lake"
        ))
        a.location = MomentLocation(latitude: 40.18, longitude: 44.51, precision: .approximate, source: .gps, horizontalAccuracy: 35, placeLabel: "Yerevan")

        let schedule = SurpriseSchedule(
            frequency: .twiceADay, weekdayMask: 0b011_1110, earliestMinute: 9 * 60, latestMinute: 21 * 60, timeZonePolicy: .fixed, expiryMinutes: 30
        )
        schedule.fixedTimeZoneID = "Asia/Tokyo"
        schedule.pausedUntil = StoreFixture.date(500)
        schedule.isPausedIndefinitely = true
        schedule.isEnabled = false
        context.insert(schedule)
        let prompt = SurprisePrompt(id: StoreFixture.prompt, plannedAt: StoreFixture.date(-60), expiresAt: StoreFixture.date(840), notificationRequestID: "surprise-1")
        prompt.openedAt = StoreFixture.date(-30)
        prompt.capturedMomentID = StoreFixture.momentA
        prompt.outcomeRaw = PromptOutcome.captured.rawValue
        context.insert(prompt)

        let collection = MomentCollection(id: StoreFixture.collection, title: "Summer", sortOrder: 3, createdAt: StoreFixture.date(300))
        collection.coverMomentID = StoreFixture.momentC
        context.insert(collection)
        context.insert(CollectionMembership(collection: collection, moment: a, position: 0, addedAt: StoreFixture.date(310)))
        context.insert(CollectionMembership(collection: collection, moment: c, position: 1, addedAt: StoreFixture.date(320)))

        let project = MovieProject(
            id: StoreFixture.project, title: "November",
            sourceRule: MovieSourceRule(kind: .dateRange, start: StoreFixture.date(0), end: StoreFixture.date(1000), collectionID: StoreFixture.collection, momentIDs: [StoreFixture.momentA, StoreFixture.momentC]),
            aspectRatio: .landscape16x9, length: .custom, createdAt: StoreFixture.date(400)
        )
        project.style = "warm"
        project.statusRaw = MovieStatus.rendered.rawValue
        project.customLength = 95
        project.fitRaw = MovieFit.showAll.rawValue
        project.showsDates = false
        project.showsPlaces = false
        project.showsTitle = false
        project.clipSoundLevel = 0.4
        project.voiceNoteLevel = 0.8
        project.selectionSeed = 42
        project.render = MovieRender(relativePath: "movies/n.mov", renderedAt: StoreFixture.date(450), duration: 95, resolution: .p2160, byteCount: 90_000_000)
        project.updatedAt = StoreFixture.date(460)
        context.insert(project)
        let clip = MovieClip(project: project, moment: a, position: 0)
        clip.trimStart = 0.5
        clip.trimEnd = 2
        clip.crop = NormalizedRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6)
        clip.selfiePlacementRaw = MovieSelfiePlacement.bottom.rawValue
        clip.transitionRaw = MovieTransition.fade.rawValue
        clip.clipAudioRaw = ClipAudio.ducked.rawValue
        clip.clipVolume = 0.5
        clip.includesVoiceNote = true
        clip.cameraLayoutRaw = ClipCameraLayout.sideBySide.rawValue
        clip.pipFrame = PiPLayout(centerX: 0.3, centerY: 0.7, scale: 0.25)
        clip.atmosphere = MovieAtmosphere(lead: 3, leadsWith: .voiceComment)
        context.insert(clip)
        let card = MovieTextCard(id: StoreFixture.card, project: project, position: 1, text: "The end", look: .plum, duration: 4)
        card.transitionRaw = MovieTransition.atmosphere.rawValue
        card.atmosphere = MovieAtmosphere(lead: 1.5, leadsWith: .clipSound)
        card.voiceNoteID = StoreFixture.voice
        context.insert(card)
        let track = MovieAudioTrack(id: StoreFixture.track, kind: .voiceover, relativePath: "audio/v.m4a", startOffset: 1.5, gain: 0.9)
        track.name = "Voice"
        track.gainEnvelope = [GainPoint(time: 0, gain: 1), GainPoint(time: 4, gain: 0.3)]
        track.recordedOver = [StoreFixture.momentA]
        track.project = project
        context.insert(track)

        let job = ExportJob(
            id: StoreFixture.job, kind: .movie, sourceIDs: [StoreFixture.project], destination: .files,
            options: ExportOptions(includesLocation: true, includesVoiceNotes: true, includesNotes: false), createdAt: StoreFixture.date(600)
        )
        job.progress = 1
        job.stateRaw = ExportState.failed.rawValue
        job.errorMessage = "Disk full"
        job.finishedAt = StoreFixture.date(650)
        context.insert(job)
        let backup = BackupManifest(archiveID: StoreFixture.archive, formatVersion: 1, createdAt: StoreFixture.date(700), checksums: ["media/a.heic": "abc"], entityCounts: ["Moment": 3])
        backup.restoredAt = StoreFixture.date(750)
        context.insert(backup)
        let preferences = AppPreferences()
        preferences.hasCompletedOnboarding = true
        preferences.onboardingStep = 5
        preferences.seenExplanations = ["camera", "location"]
        preferences.preferredTabRaw = AppTab.movies.rawValue
        preferences.appearanceRaw = AppearancePreference.dark.rawValue
        preferences.defaultExportOptions = ExportOptions(includesLocation: true, includesVoiceNotes: false, includesNotes: false)
        context.insert(preferences)
        context.insert(HiddenDay(localDay: 2026_11_12, createdAt: StoreFixture.date(800)))
        try context.save()
    }
}
