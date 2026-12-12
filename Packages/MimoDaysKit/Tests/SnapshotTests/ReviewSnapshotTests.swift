@testable import AppFeature
@testable import Core
import DesignSystem
import Foundation
import Persistence
import SnapshotTesting
import SwiftUI
import Testing
import TestSupport

/// C07 review and C13d with simulated captures, stills loaded before the snapshot.
@MainActor
@Suite(.tags(.snapshot))
struct ReviewSnapshotTests {
    /// Nov 11, 2026, 2:37 PM in the snapshot time zone.
    private let time = CaptureTime(instant: Date(timeIntervalSince1970: 1_794_407_820), timeZone: .gmt)

    private func review(
        video: Bool = false, interruption: CaptureInterruption? = nil, soundLost: Bool = false, window: CameraSettings.SelfieWindow = .init(),
        format: CaptureFormat = .portrait, halves: Bool = false
    ) async throws -> ReviewModel {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        await engine.setCaptureHold(format == .landscape ? .landscapeLeft : .upright)
        let media: CaptureResult.Media
        if video {
            var clip = try await engine.record(limit: .seconds(1))
            clip.interruption = interruption
            if soundLost { clip.soundLost = true }
            clip.duration = 6.2
            media = .video(clip)
        } else {
            media = .photo(try await engine.capturePhoto(flash: .off, silent: true))
        }
        let model = ReviewModel(capture: CaptureResult(
            media: media, window: window, capturedAt: time, format: format, arrangement: halves ? .halves : nil
        ))
        await model.load()
        // The still, not wherever the player has got to by the time the picture is taken (CI, run 44784801668).
        model.autoplays = false
        return model
    }

    /// C.5: a 16:9 photo taken sideways, the window on its side.
    @Test func widePhoto() async throws {
        let model = try await review(format: .landscape)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// C.5: a 1:1 video, the middle of the frame.
    @Test func squareVideo() async throws {
        let model = try await review(video: true, format: .square)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// The test matrix's other cells: a 16:9 video taken sideways and a 1:1 photo.
    @Test func wideVideo() async throws {
        let model = try await review(video: true, format: .landscape)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// H.8: a photo in halves on the card, 9:16 top and bottom, 16:9 side by side.
    @Test func halvesPhoto() async throws {
        let model = try await review(halves: true)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    @Test func wideHalvesVideo() async throws {
        let model = try await review(video: true, format: .landscape, halves: true)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    @Test func squarePhoto() async throws {
        let model = try await review(format: .square)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    private func screen(_ model: ReviewModel) -> some View {
        ReviewView(model: model, onRetake: {}, onSave: {})
    }

    @Test func photo() async throws {
        let model = try await review()
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model))
    }

    /// N25 (FX02): Old film on the take, its chip filled.
    @Test func photoInOldFilm() async throws {
        let model = try await review()
        defer { model.discard() }
        model.look = VideoLook(kind: .oldFilm)
        for _ in 0..<100 where model.shownMain === model.main { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.shownMain !== model.main)
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    @Test func photoWithACaptionAndTheWindowMoved() async throws {
        let model = try await review(window: .init(corner: .bottomLeft, scale: .large))
        defer { model.discard() }
        model.caption = "Lena finally rode without training wheels"
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    @Test func photoWithANote() async throws {
        let model = try await review()
        defer { model.discard() }
        model.note = "Lena finally rode without training wheels. She shouted \"don't let go\" for the whole street"
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)])
    }

    /// §V8 CC02: tags and a mood chosen, each tag its own chip.
    @Test func photoWithTagsAndMood() async throws {
        let model = try await review()
        defer { model.discard() }
        await model.locate()
        model.tags = ["bike", "lena"]
        model.mood = .joyful
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)] + SnapshotVariant.languages)
    }

    /// P8.8 GG03: Review says which moment this takes again.
    @Test func repeating() async throws {
        let container = try TestStore.container()
        let root = FileManager.default.temporaryDirectory.appending(path: "ReviewRepeat-\(UUID().uuidString)")
        let library = MediaLibrary(context: container.mainContext, store: try MediaStore(root: root), thumbnails: ThumbnailPipeline())
        let then = Moment(
            captured: CaptureTime(instant: Date(timeIntervalSince1970: 1_762_872_120), timeZoneID: "GMT"), origin: .manual, mediaType: .photo, createdAt: .now
        )
        container.mainContext.insert(then)
        try container.mainContext.save()
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let model = ReviewModel(
            capture: CaptureResult(media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(), capturedAt: time),
            repeatOf: then.id
        )
        await model.load()
        defer { model.discard() }
        assertScreenSnapshots(
            of: screen(model).environment(\.mediaLibrary, library),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
        )
        withExtendedLifetime(container) {}
    }

    /// §V8 CC03: two tags, one typed, the ones used before suggested.
    @Test func tagSheet() {
        var tags = ["bike", "lena"]
        let binding = Binding { tags } set: { tags = $0 }
        assertScreenSnapshots(
            of: TagEditorSheet(tags: binding, recent: ["lake", "lena", "lake tahoe", "lakeside picnic"]),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)] + SnapshotVariant.languages
        )
    }

    /// §V8 CC04.
    @Test func moodSheet() {
        var mood: Mood? = .joyful
        let binding = Binding { mood } set: { mood = $0 }
        assertScreenSnapshots(
            of: MoodPickerSheet(mood: binding),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)] + SnapshotVariant.languages
        )
    }

    /// C08 with the keyboard's space left out (the keyboard doesn't render in snapshots).
    @Test func noteEditor() async throws {
        let model = try await review()
        defer { model.discard() }
        model.note = "Lena finally rode without training wheels. She shouted \"don't let go\" for the whole street"
        assertScreenSnapshots(of: NoteEditorView(model: model), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
        ])
    }

    /// C10: a 12 s voice note with its words; the Voice note chip gives way to the card.
    @Test func photoWithAVoiceNote() async throws {
        let model = try await review()
        defer { model.discard() }
        let url = FileManager.default.temporaryDirectory.appending(path: "snapshot-voice-\(UUID().uuidString).m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: 12)
        model.addVoice(at: url, recordedAt: time.instant)
        model.voice?.transcript = "She did it, she actually did it, look at her go, all the way to the corner"
        assertScreenSnapshots(of: screen(model), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
        ])
    }

    /// C07 with the city filled in by itself, as in the design.
    @Test func photoWithAPlace() async throws {
        let model = try await review()
        defer { model.discard() }
        await model.locate()
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)])
    }

    /// The largest text on the smaller iPhone, with everything filled in: the panel outgrows the screen and scrolls,
    /// Save at its end.
    @Test func everythingAtTheLargestText() async throws {
        let model = try await review()
        defer { model.discard() }
        await model.locate()
        model.note = "Lena finally rode without training wheels"
        model.caption = "Lena finally rode without training wheels"
        let url = FileManager.default.temporaryDirectory.appending(path: "snapshot-voice-\(UUID().uuidString).m4a")
        try SimulatedVoiceRecorder.writeTone(to: url, seconds: 12)
        model.addVoice(at: url, recordedAt: time.instant)
        model.voice?.transcript = "She did it, she actually did it, look at her go, all the way to the corner"
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhoneCompact, .light, .accessibilityExtraExtraExtraLarge)])
    }

    /// 7.6: a capture answering a surprise says so by its time (Penpot §H20).
    @Test func photoFromASurprise() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let capture = CaptureResult(media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(), capturedAt: time)
        let model = ReviewModel(capture: capture, promptID: UUID())
        defer { model.discard() }
        await model.load()
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// 7.6: every origin in both orders, as lists and the viewer will show them.
    @Test func originLabels() {
        let time = Text(verbatim: "8:05 AM")
        let rows = VStack(alignment: .leading, spacing: 16) {
            ForEach([MomentOrigin.randomPrompt, .manual, .imported], id: \.self) { origin in
                OriginLabel(origin: origin, time: time)
                OriginLabel(origin: origin, time: Text(verbatim: "Wed, Nov 11 · 6:42 PM"), order: .originFirst)
            }
        }
        .textStyle(.reviewMeta)
        .foregroundStyle(ColorToken.textBody.color)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ColorToken.canvas.color)
        assertScreenSnapshots(of: rows, variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)])
    }

    /// C11: the current city chosen, places nearby and one used before.
    @Test func choosingAPlace() async throws {
        let recent = RecentPlace(place: ReviewPlace(label: "Grandma's house", latitude: 40.2, longitude: 44.49, precision: .city, source: .manual), uses: 4)
        let places = PlaceServices(location: SimulatedLocationProvider(), lookup: SimulatedPlaceLookup(), recents: { [recent] })
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let model = ReviewModel(capture: CaptureResult(media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(), capturedAt: time), places: places)
        defer { model.discard() }
        await model.locate()
        await model.loadNearby()
        let screen = ZStack(alignment: .bottom) {
            Color.black.opacity(0.35).ignoresSafeArea()
            PlaceSheet(model: model, showsCurrent: true)
                .frame(maxWidth: .infinity)
                .background(ColorToken.surfaceSheet.color, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
                .ignoresSafeArea(edges: .bottom)
        }
        assertScreenSnapshots(of: screen, variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
        ])
    }

    /// C09 at 0:12 of 1:00, drawn as the sheet sits over review; Pause left of Stop (P2.3 VN02).
    @Test func recordingAVoiceNote() {
        assertScreenSnapshots(of: voiceSheet(paused: false), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// P2.3 VN02b: paused at 0:12, a coral dot to go on.
    @Test func pausedVoiceNote() {
        // One variant: the sheet ends the take when it goes away, so a second rendering would no longer be paused.
        assertScreenSnapshots(of: voiceSheet(paused: true), variants: [SnapshotVariant(.iPhone, .light)])
    }

    private func voiceSheet(paused: Bool) -> some View {
        // 12 s in on the recorder's clock, so the sheet's own ticks agree.
        let start = Date(timeIntervalSince1970: 0)
        var now = start
        let recorder = SimulatedVoiceRecorder(now: { now })
        let recording = VoiceRecording(recorder: recorder, url: URL(filePath: "/dev/null"), limit: ReviewModel.voiceLimit)
        #expect(recording.start())
        now = start + 12
        recording.elapsed = 12
        recording.levels = (0 ..< 11).map { Float(0.35 + 0.3 * sin(Double($0) * 1.3)) + 0.25 }
        if paused { recording.togglePause() }
        return ZStack(alignment: .bottom) {
            Color.black.opacity(0.35).ignoresSafeArea()
            VoiceRecordingSheet(recording: recording, canPause: true) { _ in }
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                .background(ColorToken.surfaceSheet.color, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
                .ignoresSafeArea(edges: .bottom)
        }
    }

    @Test func video() async throws {
        let model = try await review(video: true)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// C13d: a call stopped the recording at 0:06.
    @Test func interruptedByACall() async throws {
        let model = try await review(video: true, interruption: .anotherApp)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model))
    }

    /// Sound on, the microphone held by another app: the take is kept silent and review says so.
    @Test func soundLost() async throws {
        let model = try await review(video: true, soundLost: true)
        defer { model.discard() }
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// SM02, P15.2: a 240 fps take - the part that plays slowly and how many times slower.
    @Test func slowMotion() async throws {
        let model = try await review(video: true)
        defer { model.discard() }
        model.edits = MomentEdits(frameRate: 240, slowTimes: 4)
        assertScreenSnapshots(of: screen(model), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)])
    }

    /// A slow-mo take's card is narrow (its bar under it): the controls drop the times, then the sound button, with
    /// Play in the middle (Andrew's device, 2026-12-08: the times wrapped into a column under Play).
    @Test func videoControlsOnNarrowCards() {
        let screen = VStack(spacing: 16) {
            ForEach([340, 200, 150, 100] as [CGFloat], id: \.self) { width in
                MemoryCardVideoControls(playback: nil, fallbackDuration: 79)
                    .frame(width: width)
                    .background(Color(hex: 0x6B5A52))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ColorToken.canvas.color)
        assertScreenSnapshots(of: screen, variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// C12 over the canvas, as it shows on Today.
    @Test func savedToast() {
        let screen = ZStack(alignment: .bottom) {
            ColorToken.canvas.color.ignoresSafeArea()
            SavedToast().padding(.bottom, 100)
        }
        assertScreenSnapshots(of: screen, variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }
}
