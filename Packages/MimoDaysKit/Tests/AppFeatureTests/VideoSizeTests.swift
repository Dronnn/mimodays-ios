@testable import AppFeature
@testable import Core
import Foundation
import Testing

/// P3.4: the video size setting, what it measures, and the camera taking it between takes.
@MainActor
struct VideoSizeTests {
    @Test func theSizesSetWidthAndBitRate() {
        #expect(VideoSize.high.maxFormatWidth == 1920 && VideoSize.high.averageBitRate == nil)
        #expect(VideoSize.balanced.maxFormatWidth == 1920)
        #expect(VideoSize.compact.maxFormatWidth == 1280)
        let rates = VideoSize.allCases.compactMap(\.averageBitRate)
        #expect(rates == rates.sorted(by: >), "Smaller sizes ask for less")
    }

    /// Andrew, 2026-12-04: a rounded size a minute, the same on every iPhone, shown before any video is taken.
    @Test func everySizeSaysHowMuchAMinuteTakes() {
        #expect(VideoSize.high.megabytesPerMinute == 150)
        #expect(VideoSize.balanced.megabytesPerMinute == 100)
        #expect(VideoSize.compact.megabytesPerMinute == 50)
        // Rounded up, never below what two streams at the encoder's asked rate take in a minute.
        for size in [VideoSize.balanced, .compact] {
            #expect(Double(size.megabytesPerMinute) >= Double(2 * size.averageBitRate!) * 60 / 8 / 1_000_000)
        }
    }

    /// X02: a size chosen in the camera's ••• sheet reaches the running camera, once per change.
    @Test func theCameraTakesANewSizeBetweenTakes() async {
        let engine = SimulatedCaptureEngine()
        let model = CameraModel(
            engine: engine, store: InMemoryCameraSettingsStore(), isSurprise: false,
            microphoneStatus: { .granted }, onCapture: { _ in }
        )
        await model.start()
        model.settings.videoSize = .compact
        model.settings.videoLength = .long
        model.settings.videoSize = .balanced
        for _ in 0..<50 where await engine.videoSizes.count < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(await engine.videoSizes == [.compact, .balanced])
    }

    /// P3.3: a camera budget that holds both cameras below the size shows in the ••• sheet; gone when it fits.
    @Test func aReducedSizeIsShown() async {
        let engine = SimulatedCaptureEngine()
        await engine.setSimulatedReducedWidth(1280)
        let model = CameraModel(
            engine: engine, store: InMemoryCameraSettingsStore(), isSurprise: false,
            microphoneStatus: { .granted }, onCapture: { _ in }
        )
        await model.start()
        #expect(model.reducedWidth == 1280)
        await engine.setSimulatedReducedWidth(nil)
        model.settings.videoSize = .compact
        for _ in 0..<50 where model.reducedWidth != nil { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(model.reducedWidth == nil)
    }

    /// P15.4: 60 fps chosen but held at 30 shows in the ••• sheet.
    @Test func aReducedFrameRateIsShown() async {
        let engine = SimulatedCaptureEngine()
        await engine.setSimulatedReducedFrameRate(30)
        let model = CameraModel(
            engine: engine, store: InMemoryCameraSettingsStore(), isSurprise: false,
            microphoneStatus: { .granted }, onCapture: { _ in }
        )
        await model.start()
        #expect(model.reducedFrameRate == 30)
        await engine.setSimulatedReducedFrameRate(nil)
        model.settings.videoFrameRate = model.settings.videoFrameRate == 60 ? 30 : 60
        for _ in 0..<50 where model.reducedFrameRate != nil { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(model.reducedFrameRate == nil)
    }
}
