@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// 12.3, 12.5, 12.9: a backup restored on an empty iPhone gives back the same archive; damaged, foreign, newer
/// and repeated backups are handled without touching what's already here.
@MainActor
@Suite(.serialized)
struct BackupTests {
    private let clock = TestDateProvider(Date(timeIntervalSince1970: 1_794_398_400))
    private static var containers: [ModelContainer] = []

    /// A library on its own store, like a separate iPhone.
    private func library() throws -> MediaLibrary {
        let container = try TestStore.container()
        Self.containers.append(container)
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Backup-\(UUID().uuidString)"))
        return MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline())
    }

    private func temporary(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
    }

    /// Four moments (one with a voice note, a place, a note and a heart; one in Recently deleted), a collection
    /// and a rendered movie with music.
    private func fill(_ library: MediaLibrary) async throws -> [UUID] {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: library.context, store: library.store, clock: clock, freeBytes: { nil })
        var moments: [Moment] = []
        for index in 0..<4 {
            let capture = CaptureResult(
                media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(),
                capturedAt: CaptureTime(instant: clock.now().addingTimeInterval(Double(index) * 86_400), timeZone: TimeZone(identifier: "Asia/Yerevan")!)
            )
            var draft = MomentDraft(
                capture: capture, caption: index == 0 ? "Lunch" : "",
                window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
                promptID: nil,
                place: index == 0 ? ReviewPlace(label: "Yerevan", latitude: 40.18, longitude: 44.51, precision: .exact, source: .manual) : nil
            )
            if index == 0 {
                draft.note = "A long note"
                let voice = temporary("voice.m4a")
                try Data(repeating: 7, count: 4_000).write(to: voice)
                draft.voice = ReviewVoiceNote(url: voice, duration: 2, recordedAt: clock.now(), transcript: "hello")
            }
            moments.append(try await saver.save(draft))
        }
        moments[0].isFavorite = true
        moments[3].deletedAt = clock.now()
        let collection = MomentCollection(title: "Trip", sortOrder: 0, createdAt: clock.now())
        library.context.insert(collection)
        for (position, moment) in moments.prefix(2).enumerated() {
            library.context.insert(CollectionMembership(collection: collection, moment: moment, position: position, addedAt: clock.now()))
        }
        let movies = MovieStore(context: library.context, store: library.store, now: { [clock] in clock.now() })
        let project = try movies.create(
            title: "October", source: MovieSourceRule(kind: .selection, momentIDs: moments.map(\.id)), length: .full,
            aspectRatio: .portrait9x16, fit: .fill, momentIDs: moments.prefix(3).map(\.id)
        )
        try #require(project.orderedClips.count == 3)
        project.orderedClips[1].transition = .fade
        moments[1].captureFormat = .square
        project.orderedClips[2].cameraLayout = .sideBySide
        project.orderedClips[2].pipFrame = PiPLayout(centerX: 0.25, centerY: 0.75, scale: 0.35)
        project.orderedClips[2].atmosphere = MovieAtmosphere(lead: 2.5, leadsWith: .voiceComment)
        let card = MovieTextCard(project: project, position: 3, text: "The end", look: .plum, duration: 5)
        card.transition = .fade
        card.voiceNoteID = moments[0].voiceNotes.first?.id
        library.context.insert(card)
        let word = MovieOverlay(project: project, kind: .text, start: 1.5, duration: 2)
        word.text = "Hooray"
        word.font = .hand
        word.color = .coral
        word.backing = .plate
        word.centerX = 0.3
        word.scale = 1.4
        word.rotation = -12
        library.context.insert(word)
        let confetti = MovieOverlay(project: project, kind: .confetti, start: 0)
        confetti.momentID = moments[1].id
        library.context.insert(confetti)
        // TX04: a sticker filmed with a moment.
        moments[1].pieces = [MoviePlan.Overlay(
            id: UUID(), kind: .sticker, text: "", sticker: .heart, font: .bold, color: .cream, backing: .outline, start: 0.4, duration: 2,
            centerX: 0.6, centerY: 0.3, scale: 1.1, rotation: 20
        )]
        // N13/N25: a trimmed moment with a look; the movie's look and one clip's own.
        moments[1].edits = MomentEdits(trim: TimeSpan(start: 0.5, end: 2), look: VideoLook(kind: .oldFilm, strength: 0.4))
        project.videoLook = VideoLook(kind: .warm)
        project.orderedClips.first?.videoLook = VideoLook(kind: VideoLookKind.none)
        let song = try library.store.store(Data(repeating: 3, count: 2_000), in: .originals, fileExtension: "m4a")
        let track = MovieAudioTrack(kind: .soundtrack, relativePath: song.relativePath, gain: 0.8)
        track.name = "Song"
        track.project = project
        library.context.insert(track)
        let render = try library.store.store(Data(repeating: 9, count: 5_000), in: .derived, fileExtension: "mp4")
        project.render = MovieRender(relativePath: render.relativePath, renderedAt: clock.now(), duration: 7.5, resolution: .p720, byteCount: 5_000)
        project.statusRaw = MovieStatus.rendered.rawValue
        try library.context.save()
        return moments.map(\.id)
    }

    private func backUp(_ library: MediaLibrary, renders: Bool = true) throws -> (URL, BackupDocument) {
        let service = BackupService(library: library, now: { [clock] in clock.now() })
        let plan = service.plan(includesRenders: renders)
        let url = temporary("backup.mimodays")
        let document = try BackupArchive.write(plan.document, files: plan.files, to: url)
        return (url, document)
    }

    private func restore(
        _ url: URL, into library: MediaLibrary, mode: BackupService.Mode = .addMissing, losing lost: Int = 0, damaging: Set<String> = [],
        moved: [MovedOriginal] = []
    ) throws -> BackupService.Outcome {
        let service = BackupService(library: library, now: { [clock] in clock.now() })
        var check = try BackupArchive.check(url)
        check.damaged.formUnion(damaging)
        let wanted = service.files(for: check, mode: mode, moved: moved)
        let folder = temporary("unpacked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var unpacked: [String: URL] = [:]
        try BackupArchive.extract(url, paths: wanted, checksums: check.document.files.mapValues(\.sha256), into: folder) { path, file in
            unpacked[path] = file
        }
        // Files that couldn't be unpacked (no space).
        for path in unpacked.keys.sorted().prefix(lost) { unpacked[path] = nil }
        return try service.restore(check, mode: mode, unpacked: unpacked, moved: moved)
    }

    /// P3.6: an original moved to a folder comes back from a backup made before the move, in place of its small copy.
    @Test func addingBringsBackMovedOriginals() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let moment = try #require(try phone.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt == nil })).first)
        let media = try #require(moment.media.first { $0.role == .rearSource })
        let original = (path: media.relativePath, checksum: media.checksum, bytes: media.byteCount)
        // Its Compact copy stands in.
        let small = temporary("small.mov")
        try Data(repeating: 1, count: 100).write(to: small)
        let stored = try phone.store.store(moving: small, in: .originals, fileExtension: "mov")
        try phone.store.remove(original.path)
        media.relativePath = stored.relativePath
        media.checksum = stored.checksum
        media.byteCount = stored.byteCount
        try phone.context.save()
        let entry = MovedOriginal(
            mediaID: media.id, momentID: moment.id, fileName: "x.mov", checksum: original.checksum, byteCount: original.bytes,
            pixelWidth: media.pixelWidth, pixelHeight: media.pixelHeight, codec: media.codec, movedAt: clock.now()
        )
        let outcome = try restore(url, into: phone, moved: [entry])
        #expect(outcome.broughtBack == [media.id])
        #expect(outcome.restored == 0)
        #expect(media.checksum == original.checksum && media.byteCount == original.bytes)
        #expect(try MediaStore.sha256(of: try phone.store.url(for: media.relativePath)) == original.checksum)
        #expect(!FileManager.default.fileExists(atPath: try phone.store.url(for: stored.relativePath).path))
        // Done once: nothing more to bring.
        #expect(try restore(url, into: phone, moved: [entry]).broughtBack.isEmpty)
    }

    /// V7: replacing with a backup one of whose files can't come in keeps the library as it is.
    @Test func aReplacementMissingAFileKeepsTheLibrary() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let other = try library()
        let own = Set(try await fill(other))
        let files = try other.store.orphans(referenced: [])
        #expect(throws: (any Error).self) { try restore(url, into: other, mode: .replaceEverything, losing: 1) }
        #expect(Set(try other.context.fetch(FetchDescriptor<Moment>()).map(\.id)) == own)
        #expect(try other.store.orphans(referenced: []) == files)
    }

    /// The records as a backup would write them, with the store's file names left out.
    private func records(_ library: MediaLibrary) -> BackupDocument {
        var document = BackupService(library: library, now: { [clock] in clock.now() }).plan(includesRenders: true).document
        document.archiveID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        for index in document.moments.indices {
            for media in document.moments[index].media.indices { document.moments[index].media[media].path = "" }
            for voice in document.moments[index].voiceNotes.indices { document.moments[index].voiceNotes[voice].path = "" }
        }
        for index in document.movies.indices {
            for track in document.movies[index].audioTracks.indices { document.movies[index].audioTracks[track].path = "" }
            document.movies[index].render?.relativePath = ""
        }
        return document
    }

    @Test func aRestoredBackupIsTheSameArchive() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, written) = try backUp(phone)
        #expect(written.moments.count == 3)
        #expect(written.files.count == written.moments.flatMap(\.paths).count + 2)

        let newPhone = try library()
        let outcome = try restore(url, into: newPhone)
        #expect(outcome == BackupService.Outcome(restored: 3, wanted: 3, damagedFiles: 0, alreadyHere: 0))
        #expect(records(newPhone) == records(phone))
        // Every file arrived whole.
        for moment in try newPhone.context.fetch(FetchDescriptor<Moment>()) {
            for media in moment.media { #expect(try newPhone.store.verify(media.relativePath, checksum: media.checksum)) }
            #expect(moment.voiceNotes.allSatisfy { newPhone.store.fileExists($0.relativePath) })
        }
        let project = try #require(try newPhone.context.fetch(FetchDescriptor<MovieProject>()).first)
        try #require(project.orderedClips.count == 3)
        #expect(project.orderedClips[2].cameraLayout == .sideBySide)
        #expect(project.textCards.map(\.text) == ["The end"])
        #expect(project.overlays.count == 2 && project.overlays.contains { $0.text == "Hooray" && $0.rotation == -12 && $0.backing == .plate })
        #expect(project.overlays.contains { $0.kind == .confetti && $0.momentID != nil })
        #expect(try newPhone.context.fetch(FetchDescriptor<Moment>()).flatMap(\.pieces).map(\.sticker) == [.heart])
        #expect(try newPhone.context.fetch(FetchDescriptor<Moment>()).compactMap(\.edits.look) == [VideoLook(kind: .oldFilm, strength: 0.4)])
        #expect(project.videoLook == VideoLook(kind: .warm) && project.orderedClips.first?.videoLook?.kind == VideoLookKind.none)
        #expect(project.orderedClips.first?.effectiveLook == nil && project.orderedClips.last?.effectiveLook == VideoLook(kind: .warm))
        #expect(try newPhone.context.fetch(FetchDescriptor<Moment>()).filter { $0.captureFormat == .square }.count == 1)
        #expect(project.status == .rendered)
        #expect(newPhone.store.fileExists(try #require(project.render).relativePath))
        #expect(project.audioTracks.first.map { newPhone.store.fileExists($0.relativePath) } == true)
        let restored = try newPhone.context.fetch(FetchDescriptor<BackupManifest>())
        #expect(restored.count == 1 && restored[0].restoredAt != nil)
    }

    /// F09: a voice recorded over a movie comes back as the person's voice, with its file and level.
    @Test func aVoiceOverTheMovieComesBack() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let track = try #require(try phone.context.fetch(FetchDescriptor<MovieAudioTrack>()).first)
        track.kind = .voiceover
        track.name = nil
        track.gain = 0.4
        let shown = [UUID(), UUID()]
        track.recordedOver = shown
        try phone.context.save()
        let (url, _) = try backUp(phone)

        let newPhone = try library()
        _ = try restore(url, into: newPhone)
        let restored = try #require(try newPhone.context.fetch(FetchDescriptor<MovieAudioTrack>()).first)
        #expect(restored.kind == .voiceover && restored.name == nil && restored.gain == 0.4 && restored.startOffset == 0)
        #expect(restored.recordedOver == shown)
        #expect(newPhone.store.fileExists(restored.relativePath))
        #expect(records(newPhone) == records(phone))
    }

    @Test func withoutRendersTheMovieComesBackAsADraft() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, written) = try backUp(phone, renders: false)
        #expect(try #require(written.movies.first).render == nil)
        let newPhone = try library()
        _ = try restore(url, into: newPhone)
        let project = try #require(try newPhone.context.fetch(FetchDescriptor<MovieProject>()).first)
        #expect(project.render == nil)
        #expect(project.status == .draft)
    }

    @Test func restoringTwiceAddsNothing() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let before = records(phone)
        let outcome = try restore(url, into: phone)
        #expect(outcome == BackupService.Outcome(restored: 0, wanted: 0, damagedFiles: 0, alreadyHere: 3))
        #expect(records(phone) == before)
        #expect(try phone.context.fetchCount(FetchDescriptor<MovieProject>()) == 1)
    }

    @Test func addingKeepsWhatsHereAndReplacingMatchesTheBackup() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let other = try library()
        let own = try await fill(other)

        let check = try BackupArchive.check(url)
        let summary = BackupService(library: other).summary(check)
        #expect(summary.moments == 3 && summary.alreadyHere == 0 && summary.new == 3 && summary.isClean)

        _ = try restore(url, into: other)
        #expect(try other.context.fetchCount(FetchDescriptor<Moment>()) == 7)

        let ownFiles = try other.context.fetch(FetchDescriptor<Moment>()).filter { own.contains($0.id) }.flatMap { $0.media.map(\.relativePath) }
        #expect(!ownFiles.isEmpty)
        _ = try restore(url, into: other, mode: .replaceEverything)
        let ids = Set(try other.context.fetch(FetchDescriptor<Moment>()).map(\.id))
        #expect(ids == Set(check.document.moments.map(\.id)))
        #expect(ids.isDisjoint(with: own))
        #expect(records(other) == records(phone))
        // The old library's files go once the new one is saved; the new one's are all there.
        #expect(ownFiles.allSatisfy { !FileManager.default.fileExists(atPath: (try? other.store.url(for: $0).path) ?? "") })
        let newFiles = try other.context.fetch(FetchDescriptor<Moment>()).flatMap { $0.media.map(\.relativePath) }
        #expect(newFiles.allSatisfy { FileManager.default.fileExists(atPath: (try? other.store.url(for: $0).path) ?? "/") })
    }

    private func hiddenDays(_ library: MediaLibrary) throws -> [Int] {
        try library.context.fetch(FetchDescriptor<HiddenDay>()).map(\.localDay).sorted()
    }

    /// The fill without 1.0.9's pieces, edits, looks and levels: those alone make a backup version 3.
    private static func before109(_ document: BackupDocument) -> BackupDocument {
        var document = document
        for index in document.moments.indices {
            document.moments[index].pieces = nil
            document.moments[index].edits = nil
        }
        for index in document.movies.indices {
            document.movies[index].overlays = nil
            document.movies[index].videoLook = nil
            for clip in document.movies[index].clips.indices {
                document.movies[index].clips[clip].videoLook = nil
                document.movies[index].clips[clip].voiceNoteVolume = nil
                document.movies[index].clips[clip].trackVolume = nil
            }
        }
        return document
    }

    /// P8.3, P8.8, P8.10 on 1.0.5: a backup using none of them stays version 1, so 1.0.5 can still restore it; 1.0.9's
    /// pieces and edits make it 3, which 1.0.7-1.0.8 refuse rather than lose them.
    @Test func aBackupWithNothingNewStaysVersionOne() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (_, document) = try backUp(phone)
        #expect(Self.before109(document).neededVersion == 1 && document.formatVersion == 3 && document.hiddenDays == nil)
        // A locked collection alone is refused by 1.0.8 too, which would show it open.
        var locked = Self.before109(document)
        try #require(!locked.collections.isEmpty)
        locked.collections[0].isLocked = true
        #expect(locked.neededVersion == 3)
    }

    /// Hidden moments and days, moods and Then & Now links come back; the backup is version 2.
    @Test func hidingMoodsAndRepeatsComeBack() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let moments = try phone.context.fetch(FetchDescriptor<Moment>())
        let byID = Dictionary(uniqueKeysWithValues: moments.map { ($0.id, $0) })
        byID[ids[0]]?.isHiddenFromMemories = true
        byID[ids[1]]?.mood = .calm
        byID[ids[2]]?.repeatOfMomentID = ids[0]
        try MemoryVisibility.setDayHidden(true, 2026_11_13, in: phone.context)
        try MemoryVisibility.setDayHidden(true, 2025_01_01, in: phone.context)
        let (url, document) = try backUp(phone)
        #expect(Self.before109(document).neededVersion == 2 && document.hiddenDays == [2025_01_01, 2026_11_13])

        let empty = try library()
        _ = try restore(url, into: empty)
        let back = Dictionary(uniqueKeysWithValues: try empty.context.fetch(FetchDescriptor<Moment>()).map { ($0.id, $0) })
        #expect(back[ids[0]]?.isHiddenFromMemories == true && back[ids[1]]?.isHiddenFromMemories == false)
        #expect(back[ids[1]]?.mood == .calm && back[ids[0]]?.mood == nil)
        #expect(back[ids[2]]?.repeatOfMomentID == ids[0])
        #expect(try hiddenDays(empty) == [2025_01_01, 2026_11_13])
        #expect(records(empty) == records(phone))
    }

    /// N27: locked moments, locked days and the vault come back as they were; the backup is version 3, which
    /// 1.0.7-1.0.8 refuse rather than show them open.
    @Test func locksAndTheVaultComeBack() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let byID = Dictionary(uniqueKeysWithValues: try phone.context.fetch(FetchDescriptor<Moment>()).map { ($0.id, $0) })
        byID[ids[0]]?.isLocked = true
        byID[ids[1]]?.isInVault = true
        phone.context.insert(LockedDay(localDay: 2026_11_13))
        try phone.context.save()
        let (url, document) = try backUp(phone)
        #expect(document.formatVersion == 3 && document.lockedDays == [2026_11_13])

        let empty = try library()
        _ = try restore(url, into: empty)
        let back = Dictionary(uniqueKeysWithValues: try empty.context.fetch(FetchDescriptor<Moment>()).map { ($0.id, $0) })
        #expect(back[ids[0]]?.isLocked == true && back[ids[0]]?.isInVault == false)
        #expect(back[ids[1]]?.isInVault == true && back[ids[1]]?.isLocked == false)
        #expect(try empty.context.fetch(FetchDescriptor<LockedDay>()).map(\.localDay) == [2026_11_13])
        #expect(records(empty) == records(phone))
    }

    /// N27 S14: replacing keeps a moment whose backup copy is damaged; in the vault and locked in the backup, so it stays.
    @Test func aKeptMomentTakesTheBackupsLockAndVault() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let moment = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[1] })
        moment.isLocked = true
        moment.isInVault = true
        try phone.context.save()
        let (url, document) = try backUp(phone)
        moment.isLocked = false
        moment.isInVault = false
        try phone.context.save()
        let hurt = try #require(document.moments.first { $0.id == ids[1] })
        _ = try restore(url, into: phone, mode: .replaceEverything, damaging: [try #require(hurt.paths.first)])
        let kept = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[1] })
        #expect(kept.isLocked && kept.isInVault)
    }

    /// R13: a kept moment that's in Recently deleted here never gets the vault flag: it would show in neither.
    @Test func aKeptDeletedMomentStaysInRecentlyDeleted() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let moment = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[1] })
        moment.isInVault = true
        try phone.context.save()
        let (url, document) = try backUp(phone)
        moment.isInVault = false
        moment.deletedAt = clock.now()
        try phone.context.save()
        let hurt = try #require(document.moments.first { $0.id == ids[1] })
        _ = try restore(url, into: phone, mode: .replaceEverything, damaging: [try #require(hurt.paths.first)])
        let kept = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[1] })
        #expect(kept.deletedAt == nil || !kept.isInVault)
    }

    /// N27 S15: adding into a collection that's here but in the vault in the backup takes all its moments there.
    @Test func addingAVaultCollectionTakesItsMomentsHereThere() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let trip = try #require(try phone.context.fetch(FetchDescriptor<MomentCollection>()).first)
        try MomentVault.move(trip, intoVault: true, in: phone.context)
        let (url, _) = try backUp(phone)
        try MomentVault.move(trip, intoVault: false, in: phone.context)
        _ = try restore(url, into: phone)
        #expect(trip.isInVault && trip.memberships.compactMap(\.moment).allSatisfy(\.isInVault))
    }

    /// P8.11: a written moment comes back with its words and no files; the backup is version 2. Without words it's no moment.
    @Test func aWrittenMomentComesBack() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let saver = MomentSaver(context: phone.context, store: phone.store, clock: clock, freeBytes: { nil })
        let written = try saver.saveText(TextMomentDraft(capturedAt: CaptureTime(instant: clock.now().addingTimeInterval(10 * 86_400), timeZone: .gmt), caption: "Rain", body: "Rain all day"))
        let (url, document) = try backUp(phone)
        #expect(Self.before109(document).neededVersion == 2)
        let record = try #require(document.moments.first { $0.id == written.id })
        #expect(record.hasContent && record.paths.isEmpty)
        var blank = record
        blank.note = "  "
        #expect(!blank.hasContent)
        // A mood this version doesn't know is nothing to show either.
        blank.mood = "unknown"
        #expect(!blank.hasContent)
        blank.mood = Mood.calm.rawValue
        #expect(blank.hasContent)

        let empty = try library()
        _ = try restore(url, into: empty)
        let back = try #require(try empty.context.fetch(FetchDescriptor<Moment>()).first { $0.id == written.id })
        #expect(back.mediaType == .text && back.note == "Rain all day" && back.title == "Rain" && back.media.isEmpty)
        #expect(records(empty) == records(phone))
    }

    /// A voice moment (P2.3) and a written moment with only a mood come back: they have no words, but they're moments.
    @Test func aVoiceMomentAndAMoodComeBack() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let saver = MomentSaver(context: phone.context, store: phone.store, clock: clock, freeBytes: { nil })
        let day = CaptureTime(instant: clock.now().addingTimeInterval(10 * 86_400), timeZone: .gmt)
        let file = FileManager.default.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).m4a")
        try Data("voice".utf8).write(to: file)
        let voice = try await saver.saveVoice(
            TextMomentDraft(capturedAt: day, caption: "Hello", body: ""),
            voice: ReviewVoiceNote(url: file, duration: 3, recordedAt: clock.now())
        )
        var moodDraft = TextMomentDraft(capturedAt: day, caption: "", body: "")
        moodDraft.mood = .calm
        let mood = try saver.saveText(moodDraft)
        let (url, _) = try backUp(phone)
        let empty = try library()
        _ = try restore(url, into: empty)
        let back = Dictionary(uniqueKeysWithValues: try empty.context.fetch(FetchDescriptor<Moment>()).map { ($0.id, $0) })
        #expect(back[voice.id]?.voiceNotes.count == 1 && back[voice.id]?.title == "Hello")
        #expect(back[mood.id]?.mood == .calm)
    }

    /// Adding brings a hidden day only for a day new to this iPhone; replacing brings back every one as backed up.
    @Test func addingKeepsThisIPhonesChoiceForItsOwnDays() async throws {
        let phone = try library()
        _ = try await fill(phone)
        try MemoryVisibility.setDayHidden(true, 2026_11_13, in: phone.context)
        try MemoryVisibility.setDayHidden(true, 2025_01_01, in: phone.context)
        let (url, _) = try backUp(phone)
        let other = try library()
        _ = try await fill(other)
        try MemoryVisibility.setDayHidden(true, 2026_11_12, in: other.context)
        _ = try restore(url, into: other)
        #expect(try hiddenDays(other) == [2025_01_01, 2026_11_12])
        _ = try restore(url, into: other, mode: .replaceEverything)
        #expect(try hiddenDays(other) == [2025_01_01, 2026_11_13])
    }

    /// A backup none of whose moments can come in whole can't replace the library: that would leave nothing.
    @Test func aBackupWithNothingWholeCantReplaceTheLibrary() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        var check = try BackupArchive.check(url)
        check.damaged.formUnion(check.document.moments.compactMap(\.paths.first))
        let summary = BackupService(library: try library(), now: { [clock] in clock.now() }).summary(check)
        #expect(summary.restorable == 0)
        #expect(summary.moments > 0)

        let model = RestoreModel(url: url, library: try library())
        model.phase = .ready(summary)
        model.mode = .replaceEverything
        #expect(model.adding == 0 && !model.canRestore)
    }

    /// A moment with no camera file (a damaged or hand-made manifest) counts as nothing to restore: Replace Everything
    /// can't empty the library for it, and Add brings in no empty moment.
    @Test func aMomentWithoutPicturesIsNothingToRestore() async throws {
        let phone = try library()
        phone.context.insert(Moment(
            captured: CaptureTime(instant: clock.now(), timeZone: .gmt), origin: .manual, mediaType: .photo, createdAt: clock.now()
        ))
        try phone.context.save()
        let (url, document) = try backUp(phone)
        #expect(document.moments.count == 1)
        #expect(document.moments.first?.media.isEmpty == true)
        let newPhone = try library()
        let check = try BackupArchive.check(url)
        let summary = BackupService(library: newPhone, now: { [clock] in clock.now() }).summary(check)
        #expect(summary.restorable == 0 && summary.new == 0)
        let outcome = try restore(url, into: newPhone)
        #expect(outcome.restored == 0 && outcome.wanted == 0)
        #expect(try newPhone.context.fetchCount(FetchDescriptor<Moment>()) == 0)
    }

    /// A manifest listing a moment twice in a collection gives it one row, and the collection still opens.
    @Test func aMomentListedTwiceInACollectionComesBackOnce() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let collection = try #require(try phone.context.fetch(FetchDescriptor<MomentCollection>()).first)
        let moment = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[0] })
        phone.context.insert(CollectionMembership(collection: collection, moment: moment, position: 5, addedAt: clock.now()))
        try phone.context.save()
        let (url, document) = try backUp(phone)
        #expect(document.collections[0].members.count == 3)

        let newPhone = try library()
        _ = try restore(url, into: newPhone)
        let restored = try #require(try newPhone.context.fetch(FetchDescriptor<MomentCollection>()).first)
        #expect(restored.memberships.count == 2)
    }

    @Test func aDamagedFileSkipsOnlyItsMoment() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        // Damage a byte in the middle, where the media is.
        let handle = try FileHandle(forUpdating: url)
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: size / 2)
        let byte = try #require(try handle.read(upToCount: 1)).first ?? 0
        try handle.seek(toOffset: size / 2)
        try handle.write(contentsOf: Data([byte ^ 0xFF]))
        try handle.close()

        let check = try BackupArchive.check(url)
        #expect(check.damaged.count == 1)
        let newPhone = try library()
        let outcome = try restore(url, into: newPhone)
        let hitsAMoment = check.document.moments.contains { !Set($0.paths).isDisjoint(with: check.damaged) }
        #expect(outcome.restored == (hitsAMoment ? 2 : 3))
        #expect(outcome.damagedFiles == 1)
    }

    @Test func anArchiveFromBeforeFormatsAndTextCardsStillReads() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let document = BackupService(library: phone, now: { [clock] in clock.now() }).plan(includesRenders: true).document
        let newKeys: Set<String> = ["captureFormat", "textCards", "cameraLayout", "pipFrame", "atmosphere"]
        func strip(_ value: Any) -> Any {
            if let object = value as? [String: Any] { return object.filter { !newKeys.contains($0.key) }.mapValues(strip) }
            if let array = value as? [Any] { return array.map(strip) }
            return value
        }
        let json = try JSONSerialization.jsonObject(with: try BackupDocument.encoder().encode(document))
        let old = try BackupDocument.decoder().decode(BackupDocument.self, from: try JSONSerialization.data(withJSONObject: strip(json)))
        #expect(old.moments.count == document.moments.count)
        #expect(old.moments.allSatisfy { $0.captureFormat == nil && $0.moment(paths: [:]).captureFormat == .portrait })
        #expect(old.movies.first?.textCards == nil)
        #expect(old.movies.first?.clips.allSatisfy { $0.cameraLayout == nil && $0.pipFrame == nil && $0.atmosphere == nil } == true)
    }

    @Test func anythingElseIsNotABackup() throws {
        let url = temporary("photo.jpg")
        try Data(repeating: 1, count: 10_000).write(to: url)
        #expect(throws: BackupArchive.Failure.notABackup) { try BackupArchive.check(url) }
    }

    @Test func aCutOffBackupIsNotRestored() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let data = try Data(contentsOf: url)
        try data.prefix(data.count / 2).write(to: url)
        #expect(throws: BackupArchive.Failure.notABackup) { try BackupArchive.check(url) }
    }

    @Test func aNewerBackupAsksForAnUpdate() throws {
        var document = BackupDocument(createdAt: clock.now())
        document.formatVersion = BackupDocument.currentVersion + 1
        let url = temporary("newer.mimodays")
        _ = try BackupArchive.write(document, files: [], to: url)
        #expect(throws: BackupArchive.Failure.newerVersion(BackupDocument.currentVersion + 1)) { try BackupArchive.check(url) }
    }

    @Test func cancellingStopsTheBackup() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let plan = BackupService(library: phone).plan(includesRenders: true)
        #expect(throws: BackupArchive.Failure.cancelled) {
            try BackupArchive.write(plan.document, files: plan.files, to: temporary("x.mimodays"), isCancelled: { true })
        }
    }

    @Test func statusCountsMomentsSinceTheLastBackup() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let service = BackupService(library: phone, now: { [clock] in clock.now() })
        #expect(service.status().last == nil)
        #expect(service.status().newSince == 3)
        let (_, document) = try backUp(phone)
        service.record(document)
        #expect(service.status().last == clock.now())
        #expect(service.status().newSince == 0)
    }

    /// Replacing keeps a moment whose copy in the backup has no picture (a damaged manifest) instead of losing it.
    @Test func replacingKeepsAMomentWhoseBackupCopyHasNoPicture() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let (url, _) = try backUp(phone)
        let service = BackupService(library: phone, now: { [clock] in clock.now() })
        var check = try BackupArchive.check(url)
        let index = try #require(check.document.moments.firstIndex { $0.id == ids[1] })
        check.document.moments[index].media = []
        check.document.moments[index].voiceNotes = []
        let folder = temporary("unpacked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var unpacked: [String: URL] = [:]
        let wanted = service.files(for: check, mode: .replaceEverything)
        try BackupArchive.extract(url, paths: wanted, checksums: check.document.files.mapValues(\.sha256), into: folder) { path, file in
            unpacked[path] = file
        }
        _ = try service.restore(check, mode: .replaceEverything, unpacked: unpacked)
        let kept = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[1] })
        #expect(!kept.media.isEmpty && kept.media.allSatisfy { phone.store.fileExists($0.relativePath) })
    }

    /// W2: replacing keeps a moment whose copy in the backup is damaged, in its collection again.
    @Test func replacingKeepsAMomentTheBackupCantBringBack() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let (url, document) = try backUp(phone)
        let hurt = try #require(document.moments.first { $0.id == ids[1] })
        let outcome = try restore(url, into: phone, mode: .replaceEverything, damaging: [try #require(hurt.paths.first)])
        let moments = try phone.context.fetch(FetchDescriptor<Moment>())
        #expect(Set(moments.map(\.id)) == Set(ids.prefix(3)))
        let kept = try #require(moments.first { $0.id == ids[1] })
        #expect(kept.media.allSatisfy { phone.store.fileExists($0.relativePath) })
        let trip = try #require(try phone.context.fetch(FetchDescriptor<MomentCollection>()).first)
        #expect(Set(trip.memberships.compactMap { $0.moment?.id }) == Set(ids.prefix(2)))
        #expect(outcome.skipped.isEmpty)
        // Nothing left behind: every file belongs to a record.
        #expect(OrphanFiles.remove(context: phone.context, store: phone.store) == 0)
    }

    /// W2: a file already gone from the iPhone (a lost voice note) leaves the backup without it, and the moment
    /// comes back with the rest.
    @Test func aMissingFileDoesntCostTheMoment() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let first = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[0] })
        #expect(!BackupService(library: phone).plan(includesRenders: true).missesFiles)
        try phone.store.remove(try #require(first.voiceNotes.first).relativePath)
        // E04 says so instead of "every file" alone.
        #expect(BackupService(library: phone).plan(includesRenders: true).missesFiles)
        let (url, document) = try backUp(phone)
        #expect(try #require(document.moments.first { $0.id == ids[0] }).voiceNotes.isEmpty)
        let newPhone = try library()
        let outcome = try restore(url, into: newPhone)
        #expect(outcome.restored == 3 && outcome.skipped.isEmpty)
    }

    /// W2 review: a backup, export, import or capture cut off when iOS ended the app goes at the next launch. A capture
    /// in review is in the draft's own folder, so tmp's Capture holds nothing to recover.
    @Test func scratchLeftByAnEndedAppGoesAtLaunch() throws {
        let tmp = temporary("tmp")
        let names = ["Backup-1", "Export-2", "Movie-3.mp4", "MimoDays-4.mp4", "Import", "Capture", "Review-5", "MovieFiller-1.mov", "MovieFiller-6.mov"]
        for name in names { try FileManager.default.createDirectory(at: tmp.appending(path: name), withIntermediateDirectories: true) }
        OrphanFiles.removeScratch(in: tmp)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: tmp.path)) == ["Review-5", "MovieFiller-1.mov"])
    }

    /// W2 review: a backup that changed after it was checked brings in nothing that no longer matches.
    @Test func aFileChangedAfterTheCheckIsntBroughtIn() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let check = try BackupArchive.check(url)
        let wanted = BackupService(library: try library(), now: { [clock] in clock.now() }).files(for: check, mode: .addMissing)
        let folder = temporary("unpacked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var unpacked: [String: URL] = [:]
        let first = try #require(wanted.sorted().first)
        var checksums = check.document.files.mapValues(\.sha256)
        checksums[first] = String(repeating: "0", count: 64)
        try BackupArchive.extract(url, paths: wanted, checksums: checksums, into: folder) { path, file in unpacked[path] = file }
        #expect(unpacked[first] == nil)
        #expect(unpacked.count == wanted.count - 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == wanted.count - 1)
    }

    /// W2 review: a moment whose camera files are all gone can't come back, and doesn't stop a replacement either.
    @Test func aMomentWithNoPictureLeftDoesntStopAReplacement() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let first = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[0] })
        for media in first.media where media.role == .rearSource || media.role == .frontSource { try phone.store.remove(media.relativePath) }
        let (url, _) = try backUp(phone)
        #expect(try BackupArchive.check(url).damaged.isEmpty == false)
        let outcome = try restore(url, into: try library(), mode: .replaceEverything)
        #expect(outcome.restored == 2 && outcome.skipped.count == 1, "\(outcome)")
    }

    /// W2 review: when only the selfie stream is left, it comes back as the picture, without a window.
    @Test func aLoneSelfieComesBackAsThePicture() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let first = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[0] })
        let window = try #require(first.pipLayout?.source)
        let main = try #require(first.media.first { ($0.role == .rearSource || $0.role == .frontSource) && $0.role != window })
        try phone.store.remove(main.relativePath)
        let (url, document) = try backUp(phone)
        #expect(try #require(document.moments.first { $0.id == ids[0] }).pipLayout == nil)
        let newPhone = try library()
        _ = try restore(url, into: newPhone)
        let restored = try #require(try newPhone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[0] })
        #expect(MomentSummary(restored).mainPath != nil)
    }

    /// W2: a moment recovered from Recently deleted after a backup isn't in it, though it's older.
    @Test func aMomentRecoveredAfterTheBackupIsNotInIt() async throws {
        let phone = try library()
        let ids = try await fill(phone)
        let service = BackupService(library: phone, now: { [clock] in clock.now() })
        let (_, document) = try backUp(phone)
        service.record(document)
        #expect(service.status().newSince == 0)
        let deleted = try #require(try phone.context.fetch(FetchDescriptor<Moment>()).first { $0.id == ids[3] })
        deleted.deletedAt = nil
        try phone.context.save()
        #expect(service.status().newSince == 1)
    }

    /// W2: adding from a backup whose moments are all here still brings back a movie deleted since.
    @Test func aDeletedMovieAloneCanBeAdded() async throws {
        let phone = try library()
        _ = try await fill(phone)
        let (url, _) = try backUp(phone)
        let service = BackupService(library: phone, now: { [clock] in clock.now() })
        #expect(!service.summary(try BackupArchive.check(url)).addsMore)
        for project in try phone.context.fetch(FetchDescriptor<MovieProject>()) { phone.context.delete(project) }
        try phone.context.save()
        let summary = service.summary(try BackupArchive.check(url))
        #expect(summary.new == 0 && summary.addsMore)
        _ = try restore(url, into: phone)
        #expect(try phone.context.fetchCount(FetchDescriptor<MovieProject>()) == 1)
    }

    /// V6: launch removes only files no record points to; a full library (Recently Deleted, voice note, music,
    /// render, thumbnails, composed pictures) keeps every file.
    @Test func launchRemovesOnlyFilesNoRecordKeeps() async throws {
        let library = try library()
        _ = try await fill(library)
        let before = try library.store.orphans(referenced: [])
        #expect(!before.isEmpty)
        #expect(OrphanFiles.remove(context: library.context, store: library.store) == 0)
        #expect(try library.store.orphans(referenced: []) == before)

        // A save that iOS ended after the files were written, and a half-written copy.
        let left = try library.store.store(Data(repeating: 1, count: 100), in: .originals, fileExtension: "heic")
        let partial = try library.store.url(for: "derived").appending(path: ".x.partial")
        try Data(repeating: 2, count: 10).write(to: partial)
        #expect(OrphanFiles.remove(context: library.context, store: library.store) == 2)
        #expect(!FileManager.default.fileExists(atPath: try library.store.url(for: left.relativePath).path))
        #expect(try library.store.orphans(referenced: []) == before)
    }
}
