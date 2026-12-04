@testable import AppFeature
@testable import Core
import DesignSystem
import Foundation
import Persistence
import SnapshotTesting
import SwiftUI
import Testing
import TestSupport

/// P8.11 II01, II02: Write a moment, empty and written.
@MainActor
@Suite(.tags(.snapshot))
struct WriteMomentSnapshotTests {
    /// Nov 11, 2026, 2:37 PM in the snapshot time zone.
    private let time = CaptureTime(instant: Date(timeIntervalSince1970: 1_794_407_820), timeZone: .gmt)

    private func model() -> WriteMomentModel {
        WriteMomentModel(now: time, drafts: nil)
    }

    /// II01 without the keyboard (it doesn't render in snapshots).
    @Test func writeMomentEmpty() {
        assertScreenSnapshots(of: WriteMomentView(model: model()), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
        ] + SnapshotVariant.languages)
    }

    /// II02.
    @Test func writeMomentFilled() {
        let model = model()
        model.caption = "Rain day"
        model.body = "Lena and I built a blanket fort and read three chapters with a flashlight. She fell asleep before the dragon came back."
        model.choose(ReviewPlace(label: "Yerevan", latitude: 40.18, longitude: 44.51, precision: .city, source: .manual))
        model.tags = ["lena"]
        model.mood = .calm
        assertScreenSnapshots(of: WriteMomentView(model: model), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
            SnapshotVariant(.iPhone, .light, rightToLeft: true), SnapshotVariant(.iPad, .light),
        ])
    }

    /// P3c §W7 MD02: Log a mood before a face is picked.
    @Test func logMoodEmpty() {
        assertScreenSnapshots(of: LogMoodView(model: WriteMomentModel(kind: .mood, now: time, drafts: nil)), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
            SnapshotVariant(.iPhoneCompact, .light),
        ] + SnapshotVariant.languages)
    }

    /// P2.3 §X1 VN02: a voice moment 12 s into its minute, Pause beside Stop. One variant per test: the screen ends the
    /// take when it goes away, so a second rendering would no longer be recording.
    @Test func voiceMomentRecording() {
        assertScreenSnapshots(of: voiceMomentRecording(), variants: [SnapshotVariant(.iPhone, .light)])
    }

    @Test func voiceMomentRecordingInGerman() {
        assertScreenSnapshots(of: voiceMomentRecording(), variants: [SnapshotVariant(.iPhone, .light, language: "de")])
    }

    private func voiceMomentRecording() -> some View {
        let start = Date(timeIntervalSince1970: 0)
        var now = start
        let recording = VoiceRecording(recorder: SimulatedVoiceRecorder(now: { now }), url: URL(filePath: "/dev/null"), limit: ReviewModel.voiceLimit)
        _ = recording.start()
        now = start + 12
        recording.elapsed = 12
        recording.levels = (0 ..< 11).map { Float(0.35 + 0.3 * sin(Double($0) * 1.3)) + 0.25 }
        return VoiceMomentView(model: WriteMomentModel(kind: .voice, now: time, drafts: nil), startsRecording: false, recording: recording)
    }

    /// VN03: recorded, its words worked out, a few words, a place and a tag; Save on.
    @Test func voiceMomentRecorded() async throws {
        let model = WriteMomentModel(kind: .voice, now: time, drafts: nil, voice: VoiceServices(
            makeRecorder: { SimulatedVoiceRecorder() }, transcriber: SimulatedTranscriber(text: "The first snow, Lena ran out in her slippers")
        ))
        let url = try CaptureFiles.temporaryURL("m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: 12)
        model.take?.add(at: url, recordedAt: Date(timeIntervalSince1970: 0))
        await model.take?.finishTranscription()
        model.caption = "First snow"
        model.choose(ReviewPlace(label: "Yerevan", latitude: 40.18, longitude: 44.51, precision: .city, source: .manual))
        model.tags = ["lena"]
        assertScreenSnapshots(of: VoiceMomentView(model: model, startsRecording: false), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, rightToLeft: true),
            SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge), SnapshotVariant(.iPad, .light),
        ])
    }

    /// MD03: Calm picked, a few words, a place and a tag.
    @Test func logMoodPicked() {
        let model = WriteMomentModel(kind: .mood, now: time, drafts: nil)
        model.mood = .calm
        model.caption = "Long walk by the river"
        model.choose(ReviewPlace(label: "Yerevan", latitude: 40.18, longitude: 44.51, precision: .city, source: .manual))
        model.tags = ["lena"]
        assertScreenSnapshots(of: LogMoodView(model: model), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, rightToLeft: true),
            SnapshotVariant(.iPad, .light),
        ])
    }
}
