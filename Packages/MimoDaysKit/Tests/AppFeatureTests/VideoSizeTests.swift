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

    /// Andrew, 2026-12-04: a fixed size a minute, the same on every iPhone, shown before any video is taken.
    @Test func everySizeSaysHowMuchAMinuteTakes() {
        #expect(VideoSize.high.megabytesPerMinute == 130)
        #expect(VideoSize.balanced.megabytesPerMinute == 90)
        #expect(VideoSize.compact.megabytesPerMinute == 38)
        // Balanced and Compact follow from what their encoders are asked: two streams for a minute.
        for size in [VideoSize.balanced, .compact] {
            let fromBitRate = Double(2 * size.averageBitRate!) * 60 / 8 / 1_000_000
            #expect(abs(Double(size.megabytesPerMinute) - fromBitRate) <= 1)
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
}
