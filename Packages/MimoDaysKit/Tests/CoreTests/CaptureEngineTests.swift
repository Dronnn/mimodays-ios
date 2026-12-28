import AVFoundation
@testable import Core
import Foundation
import ImageIO
import Testing

struct SimulatedCaptureEngineTests {
    private func pixelSize(_ url: URL) throws -> CGSize {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return CGSize(width: properties[kCGImagePropertyPixelWidth] as? Int ?? 0, height: properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    @Test func dualSetupCapturesBothCameras() async throws {
        let engine = SimulatedCaptureEngine()
        #expect(await engine.start() == .dual)
        let photo = try await engine.capturePhoto(flash: .off, silent: false)
        #expect(photo.mainPosition == .back)
        #expect(try pixelSize(photo.mainURL) == CGSize(width: 900, height: 1200))
        #expect(try pixelSize(try #require(photo.selfieURL)) == CGSize(width: 360, height: 480))
    }

    @Test func singleSetupStartsOnTheRearAndFlips() async throws {
        let engine = SimulatedCaptureEngine(multiCam: false)
        #expect(await engine.start() == .single(.back))
        #expect(try await engine.flip() == .single(.front))
        let photo = try await engine.capturePhoto(flash: .on, silent: true)
        #expect(photo.mainPosition == .front)
        #expect(photo.selfieURL == nil)
        #expect(try await engine.flip() == .single(.back))
    }

    @Test func dualSetupDoesNotFlip() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        #expect(try await engine.flip() == .dual)
    }

    @Test func nothingIsCapturedBeforeStartOrAfterStop() async {
        let engine = SimulatedCaptureEngine()
        await #expect(throws: CaptureError.notRunning) { try await engine.capturePhoto(flash: .off, silent: false) }
        _ = await engine.start()
        await engine.stop()
        await #expect(throws: CaptureError.notRunning) { try await engine.record(limit: .seconds(1)) }
    }

    @Test func recordingStopsAtTheLimitWithOneFilePerCamera() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let video = try await engine.record(limit: .seconds(1))
        #expect(abs(video.duration - 1) < 0.2)
        for url in [video.mainURL, try #require(video.selfieURL)] {
            let duration = try await AVURLAsset(url: url).load(.duration).seconds
            #expect(abs(duration - video.duration) < 0.2)
        }
    }

    @Test func stopRecordingEndsItEarly() async throws {
        let engine = SimulatedCaptureEngine(multiCam: false)
        _ = await engine.start()
        async let video = engine.record(limit: .seconds(60))
        // A stop before the recording starts is ignored, so wait for it (slow CI runners).
        while await !engine.isRecording { try await Task.sleep(for: .milliseconds(20)) }
        await engine.stopRecording()
        let clip = try await video
        // Before its limit, however slow the runner (one stalled 22 s between start and stop).
        #expect(clip.duration < 60)
        #expect(clip.selfieURL == nil)
    }

    /// A take stopped early: its limit's timer doesn't stop the next take.
    @Test func anEarlyStopDoesNotLeaveItsTimerForTheNextTake() async throws {
        let engine = SimulatedCaptureEngine(multiCam: false)
        _ = await engine.start()
        async let first = engine.record(limit: .seconds(1))
        while await !engine.isRecording { try await Task.sleep(for: .milliseconds(20)) }
        await engine.stopRecording()
        _ = try await first
        async let second = engine.record(limit: nil)
        while await !engine.isRecording { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(1.5))
        #expect(await engine.isRecording)
        await engine.stopRecording()
        _ = try await second
    }

    @Test func oneRecordingAtATime() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        async let first = engine.record(limit: .seconds(30))
        while await !engine.isRecording { try await Task.sleep(for: .milliseconds(20)) }
        await #expect(throws: CaptureError.alreadyRecording) { try await engine.record(limit: nil) }
        await engine.stopRecording()
        _ = try await first
    }
}

struct AVCaptureEngineTests {
    /// Sideways the front camera's photos and videos take the other half turn (they came out upside down); upright and the back
    /// camera stay as they were.
    @Test func sidewaysTheFrontCameraRecordsTheOtherWayRound() {
        #expect(AVCaptureEngine.recordingAngle(0, for: .front) == 180)
        #expect(AVCaptureEngine.recordingAngle(180, for: .front) == 0)
        #expect(AVCaptureEngine.recordingAngle(90, for: .front) == 90)
        for angle: CGFloat in [0, 90, 180] { #expect(AVCaptureEngine.recordingAngle(angle, for: .back) == angle) }
    }

    /// The sideways selfie: a camera iOS says is upright at 0 instead of 90 (newer iPhones' front one) gets every
    /// angle a quarter turn on, which for the front camera's photos and movies is the table measured on an iPhone 17 Pro Max
    /// (portrait 0, sideways 90 and 270). Cameras that sit like the old ones keep their angles.
    @Test func newFrontCamerasTurnTheirAnglesAQuarterOn() {
        #expect(AVCaptureEngine.sensorTurn(portraitAngle: 90) == 0)
        #expect(AVCaptureEngine.sensorTurn(portraitAngle: 0) == 270)
        #expect(AVCaptureEngine.sensorTurn(portraitAngle: 180) == 90)
        #expect(AVCaptureEngine.sensorTurn(portraitAngle: 45) == 0)
        let turn = AVCaptureEngine.sensorTurn(portraitAngle: 0)
        let recorded = { (angle: CGFloat) in AVCaptureEngine.turned(AVCaptureEngine.recordingAngle(angle, for: .front), by: turn) }
        #expect(recorded(90) == 0)
        #expect(recorded(0) == 90)
        #expect(recorded(180) == 270)
        for angle: CGFloat in [0, 90, 180] { #expect(AVCaptureEngine.turned(angle, by: 0) == angle) }
        // iOS 26: told by the angle a new connection starts at.
        #expect(AVCaptureEngine.sensorTurn(startAngle: 270) == turn)
        for angle: CGFloat in [0, 90, 180] { #expect(AVCaptureEngine.sensorTurn(startAngle: angle) == 0) }
    }

    /// The simulator has no cameras: starting reports it instead of crashing.
    @Test @MainActor func startWithoutCamerasFails() async {
        let engine = AVCaptureEngine()
        await #expect(throws: CaptureError.cameraUnavailable) { try await engine.start() }
        await #expect(throws: CaptureError.notRunning) { try await engine.capturePhoto(flash: .off, silent: false) }
        #expect(engine.previewLayer(for: .back) != nil)
    }
}

struct CapturePressurePolicyTests {
    typealias Policy = CapturePressurePolicy

    @Test(arguments: [(Policy.Level.nominal, 30), (.fair, 30), (.serious, 24), (.critical, 15), (.shutdown, 15)])
    func frameRateFallsWithPressure(level: Policy.Level, frameRate: Int) {
        #expect(Policy.response(to: level, setup: .dual, isRecording: false).frameRate == frameRate)
    }

    @Test func onlyCriticalPressureDropsTheSelfieCamera() {
        #expect(!Policy.response(to: .serious, setup: .dual, isRecording: false).dropsSelfie)
        #expect(Policy.response(to: .critical, setup: .dual, isRecording: false).dropsSelfie)
        #expect(Policy.response(to: .shutdown, setup: .dual, isRecording: false).dropsSelfie)
    }

    @Test func aRecordingIsNeverCutAndOneCameraHasNothingToDrop() {
        #expect(!Policy.response(to: .critical, setup: .dual, isRecording: true).dropsSelfie)
        #expect(!Policy.response(to: .critical, setup: .single(.front), isRecording: false).dropsSelfie)
    }

    @Test func reliefNeverRaisesTheFrameRateAboveTheBudget() {
        #expect(Policy.response(to: .nominal, setup: .dual, isRecording: false, frameRateCap: 24).frameRate == 24)
        #expect(Policy.response(to: .nominal, setup: .dual, isRecording: false).frameRate == 30)
        #expect(Policy.response(to: .fair, setup: .single(.back), isRecording: false, frameRateCap: 60).frameRate == 60)
        #expect(Policy.response(to: .serious, setup: .single(.back), isRecording: false, frameRateCap: 60).frameRate == 30)
        #expect(Policy.response(to: .critical, setup: .dual, isRecording: false, frameRateCap: 24).frameRate == 15)
    }

    /// rev-capture 9: a hidden selfie window records one camera, with all the room the two would have shared.
    @Test func oneCameraRecordsWithTheWholeBudget() async throws {
        let engine = SimulatedCaptureEngine(freeBytes: 230_000_000)
        _ = await engine.start()
        await #expect(throws: CaptureError.lowStorage) { try await engine.record(limit: .milliseconds(100)) }
        let video = try await engine.record(limit: .milliseconds(100), only: .back)
        defer { try? FileManager.default.removeItem(at: video.mainURL) }
        #expect(video.mainPosition == .back && video.selfieURL == nil)
        let front = try await engine.record(limit: .milliseconds(100), only: .front)
        defer { try? FileManager.default.removeItem(at: front.mainURL) }
        #expect(front.mainPosition == .front && front.selfieURL == nil)
    }

    /// P1.1: the virtual rear camera at every width first, then the lens's own camera; never wider than the size.
    /// 60 fps on two cameras costs 2.27 of system pressure on an iPhone 16 Pro: held to 1, it never ran (2026-12-12).
    @Test func sixtyFramesMayWarmThePhoneAndHalveWhenItIsWarm() {
        #expect(Policy.pressureLimit(frameRate: 60) > 2.27)
        #expect(Policy.pressureLimit(frameRate: 30) == 1)
        #expect(Policy.response(to: .fair, setup: .dual, isRecording: false, frameRateCap: 60).frameRate == 60)
        #expect(Policy.response(to: .serious, setup: .dual, isRecording: false, frameRateCap: 60).frameRate == 30)
        #expect(Policy.response(to: .serious, setup: .dual, isRecording: false).frameRate == 24)
    }

    @Test func dualTiersTryTheVirtualCameraFirst() {
        #expect(Policy.dualTiers(hasVirtualPair: true, maxWidth: 1920) == [
            .init(virtualBack: true, width: 1920), .init(virtualBack: true, width: 1280), .init(virtualBack: true, width: 640),
            .init(virtualBack: false, width: 1920), .init(virtualBack: false, width: 1280), .init(virtualBack: false, width: 640),
        ])
        #expect(Policy.dualTiers(hasVirtualPair: false, maxWidth: 1280) == [.init(virtualBack: false, width: 1280), .init(virtualBack: false, width: 640)])
        #expect(Policy.dualTiers(hasVirtualPair: true, maxWidth: 1920).allSatisfy { $0.frameRates == [30, 24, 15] })
        // P15.4: 60 fps asked for goes before the size, down to 720p; then the usual order.
        let usual = Policy.dualTiers(hasVirtualPair: true, maxWidth: 1920)
        #expect(Policy.dualTiers(hasVirtualPair: true, maxWidth: 1920, frameRate: 60) == [
            .init(virtualBack: true, width: 1920, frameRates: [60]), .init(virtualBack: true, width: 1280, frameRates: [60]),
            .init(virtualBack: false, width: 1920, frameRates: [60]), .init(virtualBack: false, width: 1280, frameRates: [60]),
        ] + usual)
    }

    @Test func dualFormatsStepDown() {
        #expect(Policy.dualFormatWidths == Policy.dualFormatWidths.sorted(by: >))
    }

    @Test func simulatedEngineReportsTheDroppedSelfieCamera() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        var events = engine.events.makeAsyncIterator()
        await engine.simulatePressure(.serious)
        await engine.simulatePressure(.critical)
        #expect(await events.next() == .setupChanged(.single(.back)))
        #expect(try await engine.capturePhoto(flash: .off, silent: false).selfieURL == nil)
    }
}

struct CaptureInterruptionTests {
    @Test func storageBudgetKeepsAReserveAndASensibleMinimum() {
        #expect(CaptureStorage.budgetPerStream(freeBytes: 10_000_000_000, streams: 2) == 4_900_000_000)
        #expect(CaptureStorage.budgetPerStream(freeBytes: 250_000_000, streams: 2) == 25_000_000)
        #expect(CaptureStorage.budgetPerStream(freeBytes: 230_000_000, streams: 2) == nil)
        #expect(CaptureStorage.budgetPerStream(freeBytes: 10_000_000_000, streams: 0) == nil)
    }

    @Test func lowPowerModeLowersTheFrameRateButDropsNothing() {
        #expect(CapturePressurePolicy.response(to: .nominal, lowPower: true, setup: .dual, isRecording: false) == .init(frameRate: 24, dropsSelfie: false))
        #expect(CapturePressurePolicy.response(to: .critical, lowPower: true, setup: .dual, isRecording: false).dropsSelfie)
    }

    @Test func sessionReasonsMapToWhatThePersonSees() {
        #expect(CaptureInterruption(.videoDeviceNotAvailableInBackground) == .background)
        #expect(CaptureInterruption(.audioDeviceInUseByAnotherClient) == .anotherApp)
        #expect(CaptureInterruption(.videoDeviceInUseByAnotherClient) == .anotherApp)
        #expect(CaptureInterruption(.videoDeviceNotAvailableDueToSystemPressure) == .tooWarm)
    }

    @Test func recordingErrorsMapToInterruptions() {
        #expect(CaptureInterruption(endingRecording: AVError(.maximumDurationReached)) == nil)
        #expect(CaptureInterruption(endingRecording: AVError(.diskFull)) == .lowStorage)
        #expect(CaptureInterruption(endingRecording: AVError(.maximumFileSizeReached)) == .lowStorage)
        #expect(CaptureInterruption(endingRecording: AVError(.sessionWasInterrupted)) == .other)
    }

    @Test func anInterruptedRecordingKeepsWhatItHas() async throws {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        async let video = engine.record(limit: .seconds(30))
        while await !engine.isRecording { try await Task.sleep(for: .milliseconds(20)) }
        await engine.simulateInterruption(.anotherApp)
        let clip = try await video
        defer { [clip.mainURL, clip.selfieURL].compactMap(\.self).forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(clip.interruption == .anotherApp)
        #expect(clip.duration < 30, "ended by the interruption, not its limit")
        #expect(clip.selfieURL != nil)
        // Nothing is captured until the camera is back.
        await #expect(throws: CaptureError.notRunning) { try await engine.capturePhoto(flash: .off, silent: false) }
        await engine.simulateInterruptionEnded()
        let photo = try await engine.capturePhoto(flash: .off, silent: false)
        [photo.mainURL, photo.selfieURL].compactMap(\.self).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    @Test func noRoomNoRecording() async {
        let engine = SimulatedCaptureEngine(freeBytes: 210_000_000)
        _ = await engine.start()
        await #expect(throws: CaptureError.lowStorage) { try await engine.record(limit: .seconds(10)) }
    }

    @Test func interruptionsAreReported() async {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        var events = engine.events.makeAsyncIterator()
        await engine.simulateInterruption(.background)
        await engine.simulateInterruptionEnded()
        #expect(await events.next() == .interrupted(.background))
        #expect(await events.next() == .resumed)
    }
}

struct CameraZoomReachTests {
    /// The 0.5x/1x pair and a 1x lens go to 10×; a 5× telephoto alone to 25×, a 3× one to 15×, as the Camera app.
    @Test func aLongerLensZoomsToFiveTimesItsOwn() {
        #expect(CameraZoom.maxShown(multiplier: 0.5) == 10)
        #expect(CameraZoom.maxShown(multiplier: 1) == 10)
        #expect(CameraZoom.maxShown(multiplier: 5) == 25)
        #expect(CameraZoom.maxShown(multiplier: 3) == 15)
    }
}
