@preconcurrency import AVFoundation
@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// 9.5 Edit moment (M07): words, favourite, place and voice note change only on Save; files follow the store.
@MainActor
struct EditMomentTests {
    private let container = try! TestStore.container()
    private let root = FileManager.default.temporaryDirectory.appending(path: "Edit-\(UUID().uuidString)")
    private let store: MediaStore

    init() throws {
        store = try MediaStore(root: root)
    }

    private var library: MediaLibrary { MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()) }

    private func tone(seconds: Double) throws -> URL {
        let url = root.appending(path: "voice-\(UUID().uuidString).m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: seconds)
        return url
    }

    private func save(voice: Bool = false, place: String? = "Yerevan") async throws -> UUID {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let capture = CaptureResult(
            media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(),
            capturedAt: CaptureTime(instant: Date(timeIntervalSince1970: 1_794_400_000), timeZone: .gmt)
        )
        var draft = MomentDraft(
            capture: capture, caption: "First snow",
            window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
            promptID: nil, place: place.map { ReviewPlace(label: $0, latitude: 40.18, longitude: 44.51, precision: .city, source: .gps) }
        )
        if voice {
            draft.voice = ReviewVoiceNote(url: try tone(seconds: 1.2), duration: 1.2, recordedAt: .now)
        }
        return try await MomentSaver(context: container.mainContext, store: store, clock: TestDateProvider(), freeBytes: { nil }).save(draft).id
    }

    private func edit(_ id: UUID, voice: VoiceServices = .simulated) throws -> EditMomentModel {
        try #require(EditMomentModel(id: id, library: library, voice: voice, places: .simulated))
    }

    private func moment() throws -> Moment {
        try #require(try container.mainContext.fetch(FetchDescriptor<Moment>()).first)
    }

    /// P3c: a mood alone saves with no words; without its mood, a written moment needs them again.
    @Test func aMoodAloneKeepsSavingWithoutWords() throws {
        let saver = MomentSaver(context: container.mainContext, store: store, clock: TestDateProvider(), freeBytes: { nil })
        var draft = TextMomentDraft(capturedAt: CaptureTime(instant: .now, timeZone: .current), caption: "Long walk")
        draft.mood = .calm
        let edit = try edit(try saver.saveText(draft).id)
        #expect(edit.note.isEmpty && edit.canSave)
        edit.mood = .joyful
        #expect(edit.canSave)
        edit.mood = nil
        #expect(!edit.canSave)
    }

    @Test func wordsAndFavoriteAreSavedTrimmed() async throws {
        let edit = try edit(try await save())
        #expect(edit.caption == "First snow" && edit.place?.label == "Yerevan" && edit.voice == nil && !edit.hasChanges)
        edit.caption = "  First snow, finally "
        edit.note = "\nIt melted by noon.\n"
        edit.isFavorite = true
        #expect(edit.hasChanges)
        #expect(try moment().title == "First snow")
        try await edit.save()
        let saved = try moment()
        #expect(saved.title == "First snow, finally" && saved.note == "It melted by noon." && saved.isFavorite)
        #expect(container.mainContext.hasChanges == false)
    }

    @Test func emptyWordsClearTheCaptionAndNote() async throws {
        let edit = try edit(try await save())
        edit.caption = "  "
        try await edit.save()
        #expect(try moment().title == nil && moment().note == nil)
    }

    @Test func aPlaceCanBeChangedOrRemoved() async throws {
        let edit = try edit(try await save())
        edit.choose(ReviewPlace(label: "Dilijan", latitude: 40.74, longitude: 44.86, precision: .exact, source: .manual))
        try await edit.save()
        #expect(try moment().location?.placeLabel == "Dilijan" && moment().location?.source == .manual)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<MomentLocation>()) == 1)

        let again = try self.edit(try moment().id)
        again.choose(nil)
        #expect(again.hasChanges)
        try await again.save()
        #expect(try moment().location == nil)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<MomentLocation>()) == 0)
    }

    @Test func aNewRecordingReplacesTheVoiceNoteAndItsFile() async throws {
        let edit = try edit(try await save(voice: true))
        let oldPath = try #require(try moment().voiceNotes.first?.relativePath)
        #expect(edit.voice?.duration == 1.2)
        let recording = try tone(seconds: 2)
        edit.addVoice(at: recording, recordedAt: .now)
        #expect(abs((edit.voice?.duration ?? 0) - 2) < 0.1 && edit.hasChanges)
        try await edit.save()
        let note = try #require(try moment().voiceNotes.first)
        #expect(try moment().voiceNotes.count == 1 && note.relativePath != oldPath && abs(note.duration - 2) < 0.1)
        #expect(store.fileExists(note.relativePath) && !store.fileExists(oldPath))
        #expect(!FileManager.default.fileExists(atPath: recording.path()))
        #expect(try container.mainContext.fetchCount(FetchDescriptor<MomentVoiceNote>()) == 1)
    }

    /// 9.14: the voice note plays from its row - the saved one, and a new recording before Save; recording
    /// again or removing it stops it. (CI simulators have no audio output, so this checks what is loaded.)
    @Test func theVoiceNotePlaysFromItsRow() async throws {
        func loaded(_ edit: EditMomentModel) -> URL? { (edit.voicePlayer.currentItem?.asset as? AVURLAsset)?.url }
        let edit = try edit(try await save(voice: true))
        let saved = try store.url(for: try #require(try moment().voiceNotes.first?.relativePath))
        edit.toggleVoice()
        #expect(edit.isPlayingVoice && loaded(edit) == saved)
        edit.toggleVoice()
        #expect(!edit.isPlayingVoice && loaded(edit) == nil)

        edit.toggleVoice()
        let recording = try tone(seconds: 2)
        edit.addVoice(at: recording, recordedAt: .now)
        #expect(!edit.isPlayingVoice && loaded(edit) == nil)
        edit.toggleVoice()
        #expect(edit.isPlayingVoice && loaded(edit) == recording)
        edit.removeVoice()
        #expect(!edit.isPlayingVoice)
        edit.toggleVoice()
        #expect(!edit.isPlayingVoice)
    }

    @Test func aRemovedVoiceNoteLeavesNoFile() async throws {
        let edit = try edit(try await save(voice: true))
        let oldPath = try #require(try moment().voiceNotes.first?.relativePath)
        edit.removeVoice()
        try await edit.save()
        #expect(try moment().voiceNotes.isEmpty && !store.fileExists(oldPath))
    }

    @Test func cancellingDropsANewRecording() async throws {
        let edit = try edit(try await save(voice: true))
        let recording = try tone(seconds: 1)
        edit.addVoice(at: recording, recordedAt: .now)
        edit.discardRecording()
        #expect(!FileManager.default.fileExists(atPath: recording.path()) && !edit.hasChanges)
        #expect(try moment().voiceNotes.count == 1)
    }

    /// Save waits for the transcript; Discard while it waits writes nothing, and a second Save doesn't pass as done.
    @Test func discardingWhileSaveWaitsWritesNothing() async throws {
        // Transcribes until it's cancelled: on a slow machine a quick one is done, and saved, before Discard.
        struct EndlessTranscriber: VoiceTranscriber {
            func prepare() async {}

            func transcribe(_: URL) async -> String? {
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }
        }
        let edit = try edit(try await save(), voice: VoiceServices(makeRecorder: { SimulatedVoiceRecorder() }, transcriber: EndlessTranscriber()))
        edit.caption = "Changed"
        edit.addVoice(at: try tone(seconds: 2), recordedAt: .now)
        let saving = Task { try await edit.save() }
        await Task.yield()
        await #expect(throws: CancellationError.self) { try await edit.save() }
        edit.discard()
        await #expect(throws: CancellationError.self) { try await saving.value }
        let kept = try moment()
        #expect(kept.title == "First snow" && kept.voiceNotes.isEmpty)
    }

    /// Delete moment while Save waits for the transcript: the trashed moment keeps what it had, so Recover shows no
    /// edit that was never saved.
    @Test func deletingWhileSaveWaitsWritesNothing() async throws {
        let edit = try edit(try await save())
        edit.caption = "Changed"
        edit.addVoice(at: try tone(seconds: 2), recordedAt: .now)
        let saving = Task { try await edit.save() }
        await Task.yield()
        #expect(edit.delete())
        await #expect(throws: CancellationError.self) { try await saving.value }
        let kept = try moment()
        #expect(kept.deletedAt != nil && kept.title == "First snow" && kept.voiceNotes.isEmpty)
    }

    @Test func aTooShortRecordingIsDropped() async throws {
        let edit = try edit(try await save())
        let recording = try tone(seconds: 0.2)
        edit.addVoice(at: recording, recordedAt: .now)
        #expect(edit.voice == nil && !FileManager.default.fileExists(atPath: recording.path()))
    }

    @Test func aDeletedMomentCantBeEdited() async throws {
        let id = try await save()
        try moment().deletedAt = .now
        #expect(EditMomentModel(id: id, library: library, voice: .simulated, places: .simulated) == nil)
    }

    /// P8.4, P8.10: tags and mood change only on Save.
    @Test func tagsAndMoodChangeOnSave() async throws {
        let id = try await save()
        let edit = try edit(id)
        #expect(edit.tags.isEmpty && edit.mood == nil && !edit.hasChanges)
        edit.tags = ["Lena"]
        edit.mood = .calm
        #expect(edit.hasChanges)
        #expect(try moment().tags.isEmpty && moment().mood == nil)
        try await edit.save()
        #expect(try moment().tags == ["Lena"] && moment().mood == .calm)
        let again = try self.edit(id)
        again.mood = nil
        try await again.save()
        #expect(try moment().mood == nil && moment().tags == ["Lena"])
    }
}
