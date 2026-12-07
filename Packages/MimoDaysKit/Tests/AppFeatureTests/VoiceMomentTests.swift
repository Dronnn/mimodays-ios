@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// P2.3 §X1: a moment that is only a voice note, saved as a written moment with no words and its one voice note.
@MainActor
struct VoiceMomentTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private let now = Date(timeIntervalSince1970: 1_794_398_400)

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "VoiceMoment-\(UUID().uuidString)"))
    }

    private var saver: MomentSaver { MomentSaver(context: container.mainContext, store: store, clock: TestDateProvider(now), freeBytes: { nil }) }

    private func model(transcript: String? = "The first snow") -> WriteMomentModel {
        WriteMomentModel(
            kind: .voice, now: CaptureTime(instant: now, timeZone: TimeZone(identifier: "Asia/Yerevan")!), drafts: nil,
            voice: VoiceServices(makeRecorder: { SimulatedVoiceRecorder() }, transcriber: SimulatedTranscriber(text: transcript))
        )
    }

    /// A recorded file handed to the take, as stopping the recorder does.
    private func record(_ seconds: TimeInterval, into model: WriteMomentModel) throws -> URL {
        let url = try CaptureFiles.temporaryURL("m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: seconds)
        model.take?.add(at: url, recordedAt: now)
        return url
    }

    @Test func itSavesOnlyOnceThereIsAVoiceNote() async throws {
        let model = model()
        #expect(!model.canSave && !model.hasEdits)
        let url = try record(1.5, into: model)
        #expect(model.canSave && model.hasEdits)
        await model.take?.finishTranscription()
        model.caption = "  First snow  "
        model.tags = ["lena"]
        let moment = try await model.saveVoice(with: saver)
        #expect(moment.mediaType == .text && moment.note == nil && moment.mood == nil)
        #expect(moment.title == "First snow" && moment.tags == ["lena"] && moment.isVoiceOnly && !moment.isMoodOnly)
        let note = try #require(moment.voiceNotes.first)
        #expect(moment.voiceNotes.count == 1 && note.transcript == "The first snow" && abs(note.duration - 1.5) < 0.2)
        #expect(FileManager.default.fileExists(atPath: try store.url(for: note.relativePath).path))
        // The temporary recording is gone once kept.
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(moment.paperExcerpt() == "First snow" && moment.paperFace == .voice)
    }

    @Test func withoutWordsTheTranscriptIsWhatItSays() async throws {
        let model = model()
        _ = try record(1, into: model)
        await model.take?.finishTranscription()
        let moment = try await model.saveVoice(with: saver)
        #expect(moment.title == nil && moment.paperExcerpt() == "The first snow")
    }

    @Test func aTooShortTakeIsDroppedAndCancelLeavesNoFile() throws {
        let model = model()
        let short = try record(0.2, into: model)
        #expect(model.take?.voice == nil && !FileManager.default.fileExists(atPath: short.path))
        let url = try record(1, into: model)
        model.discard()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// Words or a mood make it a written moment or a mood alone, never a voice note alone.
    @Test func onlyAVoiceNoteWithoutWordsOrAMoodIsAVoiceMoment() throws {
        let moment = Moment(captured: CaptureTime(instant: now, timeZone: .gmt), origin: .manual, mediaType: .text, promptID: nil, createdAt: now)
        container.mainContext.insert(moment)
        #expect(moment.paperFace == nil)
        moment.voiceNotes = [MomentVoiceNote(relativePath: "voice/a.m4a", duration: 3, recordedAt: now, transcript: nil)]
        #expect(moment.isVoiceOnly)
        moment.mood = .calm
        #expect(moment.paperFace == .mood(.calm))
        moment.mood = nil
        moment.note = "Snow"
        #expect(moment.paperFace == nil)
        #expect(PaperFace.of(mediaType: .photo, note: nil, mood: nil, hasVoice: true) == nil)
    }
}
