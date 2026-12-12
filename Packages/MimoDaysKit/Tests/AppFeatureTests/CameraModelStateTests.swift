@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import Testing

/// 6.10: the camera's state machine on the simulated engine.
@MainActor
struct CameraModelStateTests {
    private final class Captures {
        var results: [CaptureResult] = []
        deinit { results.forEach { $0.discardFiles() } }
    }

    private func camera(
        _ engine: any CaptureEngine = SimulatedCaptureEngine(), mode: CameraSettings.Mode = .photo, captures: Captures = Captures()
    ) async -> CameraModel {
        var settings = CameraSettings()
        settings.opensIn = mode
        let model = CameraModel(
            engine: engine, store: InMemoryCameraSettingsStore(settings), isSurprise: false,
            microphoneStatus: { .granted }, onCapture: { captures.results.append($0) }
        )
        #expect(model.phase == .starting)
        await model.start()
        return model
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<50 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func dualStartsReadyWithTheRearCameraBig() async {
        let model = await camera()
        #expect(model.phase == .ready)
        #expect(model.setup == .dual)
        #expect(model.mainPosition == .back && model.selfiePosition == .front)
        #expect(!model.showsSingleCameraNote)
        #expect(model.canCapture)
    }

    @Test func singleStartsOnTheRearWithTheNote() async {
        let model = await camera(SimulatedCaptureEngine(multiCam: false))
        #expect(model.setup == .single(.back))
        #expect(model.selfiePosition == nil)
        #expect(model.showsSingleCameraNote)
        #expect(!model.canToggleSelfie)
    }

    @Test func noCameraFails() async {
        let model = await camera(AVCaptureEngine())
        #expect(model.phase == .failed(.cameraUnavailable))
        #expect(!model.canCapture)
    }

    @Test func flipSwapsOnDualAndSwitchesOnSingle() async {
        let dual = await camera()
        await dual.flip()
        #expect(dual.isSwapped && dual.mainPosition == .front && dual.selfiePosition == .back)

        let single = await camera(SimulatedCaptureEngine(multiCam: false))
        await single.flip()
        #expect(single.setup == .single(.front))
        #expect(!single.showsSingleCameraNote)
    }

    @Test func aSwappedPhotoKeepsTheFrontCameraAsMain() async throws {
        let captures = Captures()
        let model = await camera(captures: captures)
        await model.flip()
        await model.shutter()
        guard case let .photo(photo) = try #require(captures.results.first).media else { Issue.record("not a photo"); return }
        #expect(photo.mainPosition == .front)
        #expect(photo.selfieURL != nil)
        #expect(model.phase == .ready)
    }

    @Test func aHiddenSelfieWindowIsNeverKept() async throws {
        let captures = Captures()
        let model = await camera(captures: captures)
        model.toggleSelfie()
        #expect(model.selfiePosition == nil)
        await model.shutter()
        let result = try #require(captures.results.first)
        guard case let .photo(photo) = result.media else { Issue.record("not a photo"); return }
        #expect(photo.selfieURL == nil && result.window == nil)
    }

    /// N30: the Selfie camera switch off films with the main camera alone, and the next camera opens that way too.
    @Test func theSelfieCameraSwitchedOffFilmsWithOneCamera() async throws {
        let captures = Captures()
        let model = await camera(mode: .video, captures: captures)
        model.settings.usesSelfie = false
        #expect(model.selfiePosition == nil)
        await model.shutter()
        try await eventually { model.recordingHasBegun }
        await model.shutter()
        let result = try #require(captures.results.first)
        guard case let .video(video) = result.media else { Issue.record("not a video"); return }
        #expect(video.selfieURL == nil && result.window == nil)
        // It doesn't run unseen: one camera, with the switch still there to bring the other back.
        #expect(model.setup == .single(.back) && model.hasSelfieCamera && !model.showsSingleCameraNote)
        model.settings.usesSelfie = true
        try await eventually { model.selfiePosition == .front }
    }

    @Test func recordingStopsOnTheSecondTapAndLocksTheControls() async throws {
        let captures = Captures()
        let model = await camera(mode: .video, captures: captures)
        async let first: Void = model.shutter()
        // Begun, not only starting: a Stop while it starts ends it with no clip.
        try await eventually { model.recordingHasBegun }
        #expect(model.isRecording && !model.canCapture)
        model.toggleSelfie()
        await model.flip()
        #expect(model.selfiePosition == .front && !model.isSwapped)
        await model.shutter()
        await first
        #expect(model.phase == .ready)
        guard case let .video(video) = try #require(captures.results.first).media else { Issue.record("not a video"); return }
        #expect(video.selfieURL != nil && video.interruption == nil)
    }

    @Test func recordingTimerShowsElapsedAgainstTheLimit() async {
        let model = await camera(mode: .video)
        let start = Date(timeIntervalSince1970: 1_000)
        model.phase = .recording(startedAt: start)
        #expect(model.recordingLabel(at: start.addingTimeInterval(7.5)) == "00:07 / 00:10")
        #expect(abs(model.recordingProgress(at: start.addingTimeInterval(7.5)) - 0.75) < 0.001)
        #expect(model.recordingProgress(at: start.addingTimeInterval(20)) == 1)
        // A length picked while recording is for the next one: this one keeps its own.
        model.settings.videoLength = .long
        #expect(model.recordingLabel(at: start.addingTimeInterval(61)) == "00:10 / 00:10")
    }

    /// From the shutter until the files are written the timer doesn't run: someone speaking at once would see
    /// "recording" while nothing was kept yet. The engine saying it began starts it.
    @Test func theTimerWaitsForTheRecordingToBegin() async throws {
        let model = await camera(mode: .video)
        model.phase = .recording(startedAt: nil)
        #expect(model.isRecording && !model.recordingHasBegun)
        #expect(model.recordingLabel(at: .now).isEmpty && model.recordingProgress(at: .now) == 0)
        model.phase = .ready
        let recording = Task { await model.shutter() }
        try await eventually { model.recordingHasBegun }
        #expect(model.recordingLabel(at: .now).hasSuffix(" / 00:10"))
        await model.shutter()
        await recording.value
        #expect(model.phase == .ready)
    }

    @Test func droppingTheSelfieCameraUnderPressureEndsTheSwap() async throws {
        let engine = SimulatedCaptureEngine()
        let model = await camera(engine)
        await model.flip()
        await engine.simulatePressure(.critical)
        try await eventually { model.setup == .single(.back) }
        #expect(model.setup == .single(.back))
        #expect(!model.isSwapped && model.mainPosition == .back)
    }

    // MARK: N23 (SM01)

    @Test func slowMoIsOnlyWhereTheCameraFilmsFastEnough() async {
        let model = await camera(mode: .video)
        #expect(model.slowRates.isEmpty)
        let fast = await camera(SimulatedCaptureEngine(slowRates: [240, 120]), mode: .video)
        #expect(fast.slowRates == [240, 120])
    }

    @Test func slowMoFilmsOneCameraAndTheClipKnowsItsRate() async throws {
        let captures = Captures()
        let engine = SimulatedCaptureEngine(slowRates: [240, 120])
        let model = await camera(engine, mode: .video, captures: captures)
        model.mode = .slowMo
        try await eventually { model.slowRate == 240 }
        #expect(model.setup == .single(.back) && model.slowRate == 240)
        model.nextSlowRate()
        try await eventually { model.slowRate == 120 }
        #expect(model.slowRate == 120)
        let recording = Task { await model.shutter() }
        try await eventually { model.recordingHasBegun }
        await model.shutter()
        await recording.value
        try await eventually { !captures.results.isEmpty }
        #expect(captures.results.first?.frameRate == 120)
        #expect(ReviewModel(capture: try #require(captures.results.first)).edits?.frameRate == 120)
        model.mode = .video
        try await eventually { model.slowRate == nil && model.setup == .dual }
        #expect(model.setup == .dual && model.slowRate == nil)
    }

    /// P15.8: a look on at the shutter comes to Review as the moment's edit, there to change; none leaves no edit.
    @Test func theLookOnTheCameraComesToReview() async throws {
        let captures = Captures()
        let model = await camera(SimulatedCaptureEngine(), mode: .photo, captures: captures)
        await model.shutter()
        model.look = .warm
        await model.shutter()
        try await eventually { captures.results.count == 2 }
        #expect(ReviewModel(capture: try #require(captures.results.first)).edits == nil)
        #expect(ReviewModel(capture: try #require(captures.results.last)).look == VideoLook(kind: .warm))
    }
}
