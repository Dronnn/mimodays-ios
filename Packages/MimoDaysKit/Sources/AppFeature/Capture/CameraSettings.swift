import Core
import DesignSystem
import Foundation
import Persistence
import SwiftUI
import os

/// The S03 camera settings, also reachable from the camera's ••• sheet (Andrew, 2026-11-13).
struct CameraSettings: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case photo
        case video
        /// N23 (SM01): one camera at 120 or 240 fps; only on iPhones that film that fast. Never what the camera opens in.
        case slowMo

        /// Video and Slow-mo record; Photo takes pictures.
        var records: Bool { self != .photo }

        /// What the camera can open in.
        static let openings: [Mode] = [.photo, .video]
    }

    /// N10: 10 / 30 / 60 and the short button left of them, 1, 2, 3 or 5 s as set in Settings; 10 stays the default.
    enum VideoLength: Int, Codable, CaseIterable, Sendable {
        case one = 1
        case two = 2
        case three = 3
        case five = 5
        case short = 10
        case medium = 30
        case long = 60

        var duration: Duration { .seconds(rawValue) }

        /// What the short button can be (Andrew, 2026-12-02).
        static let shortOnes: [VideoLength] = [.one, .two, .three, .five]
    }

    /// N14.2 AR01: opened from a surprise, the Lock Screen, Control Center or Siri, the camera starts by itself:
    /// at once, or after a 3 or 5 second countdown. Off until the person picks otherwise (Andrew, 2026-12-02).
    enum StartByItself: Int, Codable, CaseIterable, Sendable {
        case off = -1
        case atOnce = 0
        case three = 3
        case five = 5

        /// The countdown, in seconds.
        var seconds: Int { max(0, rawValue) }
    }

    /// Where the selfie window sits and how big it is (C04). Medium in the top right by default.
    struct SelfieWindow: Codable, Equatable, Sendable {
        enum Corner: String, Codable, CaseIterable, Sendable {
            case topLeft
            case topRight
            case bottomLeft
            case bottomRight

            var isTop: Bool { self == .topLeft || self == .topRight }
            var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        }

        /// ±25% around the designed 112 × 150 frame (Andrew, 2026-11-13).
        enum Scale: String, Codable, CaseIterable, Sendable {
            case small
            case medium
            case large

            var factor: CGFloat {
                switch self {
                case .small: 0.75
                case .medium: 1
                case .large: 1.25
                }
            }
        }

        var corner = Corner.topRight
        var scale = Scale.medium
    }

    /// Video until the person picks otherwise in Settings › Camera (or the camera's ••• sheet).
    var opensIn = Mode.video
    var videoLength = VideoLength.short
    /// N10: the short button left of 10 s; 1 s until changed. Changing it while a short length is picked picks it.
    var shortLength = VideoLength.one {
        didSet { if VideoLength.shortOnes.contains(videoLength) { videoLength = shortLength } }
    }

    /// The camera's row and Video length: the short button, then 10 / 30 / 60.
    var lengths: [VideoLength] { [shortLength, .short, .medium, .long] }
    /// P3.4: High, Balanced or Compact, for both cameras.
    var videoSize = VideoSize.high
    /// N23: normal video's frames a second, 30 or 60.
    var videoFrameRate = 30
    var recordsSound = true
    var cameraSounds = false
    var selfieWindow = SelfieWindow()
    /// U01: the recording format; remembered on this device.
    var format = CaptureFormat.portrait
    /// Photos: the flash. Videos: the rear light while recording, also changed mid-recording.
    var flash = FlashMode.off
    /// The rear lens; one the phone can't use is the wide one.
    var backLens = BackLens.wide
    /// H.8: the selfie in its window, or both cameras in halves (9:16 and 16:9; 1:1 keeps the window).
    var arrangement = PiPLayout.Arrangement.window
    var startsByItself = StartByItself.off
    /// N30 (Andrew, 2026-12-05): off, photos and videos are taken with the main camera alone.
    var usesSelfie = true

    init() {}

    /// 1.0.6 kept a video quality instead of the size: 720p becomes Compact, 1080p High.
    private enum LegacyKeys: String, CodingKey {
        case videoQuality
    }

    /// Settings saved by an earlier version lack the newer keys; those keep their defaults. A value this version
    /// doesn't know resets that one setting, not all of them.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if let quality = try? legacy.decodeIfPresent(String.self, forKey: .videoQuality) {
            videoSize = quality == "hd720" ? .compact : .high
        }
        opensIn = (try? container.decodeIfPresent(Mode.self, forKey: .opensIn)) ?? opensIn
        videoLength = (try? container.decodeIfPresent(VideoLength.self, forKey: .videoLength)) ?? videoLength
        shortLength = (try? container.decodeIfPresent(VideoLength.self, forKey: .shortLength)).flatMap { $0 }
            .flatMap { VideoLength.shortOnes.contains($0) ? $0 : nil } ?? shortLength
        if !lengths.contains(videoLength) { videoLength = shortLength }
        videoSize = (try? container.decodeIfPresent(VideoSize.self, forKey: .videoSize)) ?? videoSize
        videoFrameRate = (try? container.decodeIfPresent(Int.self, forKey: .videoFrameRate)).flatMap { [30, 60].contains($0) ? $0 : nil } ?? videoFrameRate
        recordsSound = (try? container.decodeIfPresent(Bool.self, forKey: .recordsSound)) ?? recordsSound
        cameraSounds = (try? container.decodeIfPresent(Bool.self, forKey: .cameraSounds)) ?? cameraSounds
        selfieWindow = (try? container.decodeIfPresent(SelfieWindow.self, forKey: .selfieWindow)) ?? selfieWindow
        format = (try? container.decodeIfPresent(CaptureFormat.self, forKey: .format)) ?? format
        flash = (try? container.decodeIfPresent(FlashMode.self, forKey: .flash)) ?? flash
        backLens = (try? container.decodeIfPresent(BackLens.self, forKey: .backLens)) ?? backLens
        arrangement = (try? container.decodeIfPresent(PiPLayout.Arrangement.self, forKey: .arrangement)) ?? arrangement
        startsByItself = (try? container.decodeIfPresent(StartByItself.self, forKey: .startsByItself)) ?? startsByItself
        usesSelfie = (try? container.decodeIfPresent(Bool.self, forKey: .usesSelfie)) ?? usesSelfie
    }
}

@MainActor
protocol CameraSettingsStore: AnyObject {
    func load() -> CameraSettings
    func save(_ settings: CameraSettings)
}

/// Device preferences, not part of the archive: kept in UserDefaults.
@MainActor
final class UserDefaultsCameraSettingsStore: CameraSettingsStore {
    private static let key = "cameraSettings"
    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "MimoDays", category: "Camera")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> CameraSettings {
        guard let data = defaults.data(forKey: Self.key) else { return CameraSettings() }
        do {
            return try JSONDecoder().decode(CameraSettings.self, from: data)
        } catch {
            logger.error("Reading camera settings failed: \(error.localizedDescription, privacy: .public)")
            return CameraSettings()
        }
    }

    func save(_ settings: CameraSettings) {
        do {
            defaults.set(try JSONEncoder().encode(settings), forKey: Self.key)
        } catch {
            logger.error("Saving camera settings failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

@MainActor
final class InMemoryCameraSettingsStore: CameraSettingsStore {
    private(set) var settings: CameraSettings

    init(_ settings: CameraSettings = CameraSettings()) {
        self.settings = settings
    }

    func load() -> CameraSettings { settings }
    func save(_ settings: CameraSettings) { self.settings = settings }
}

/// What the camera needs from the app: an engine for each time it opens, the settings and the review draft.
struct CameraServices {
    var makeEngine: @MainActor () -> any CaptureEngine
    /// How the phone is held, for the recording formats.
    var makeOrientation: @MainActor () -> any OrientationSensor = { FixedOrientationSensor() }
    var settings: any CameraSettingsStore
    /// Where a capture in review waits, so it survives the app being closed.
    var drafts: ReviewDraftStore
    var voice: VoiceServices
    var places: PlaceServices
    /// P8.11: where a moment being written waits.
    var writing = WritingDraftStore.temporary

    /// Previews and anything without a device camera.
    @MainActor static var simulated: CameraServices {
        CameraServices(
            makeEngine: { SimulatedCaptureEngine() }, settings: InMemoryCameraSettingsStore(),
            drafts: ReviewDraftStore(root: FileManager.default.temporaryDirectory.appending(path: "Review-\(UUID().uuidString)")),
            voice: .simulated,
            places: .simulated
        )
    }
}

/// C09/C10: the recorder and the on-device transcriber.
struct VoiceServices {
    var makeRecorder: @MainActor () -> any VoiceRecorder
    var transcriber: any VoiceTranscriber

    @MainActor static var simulated: VoiceServices {
        VoiceServices(makeRecorder: { SimulatedVoiceRecorder() }, transcriber: SimulatedTranscriber())
    }
}

extension EnvironmentValues {
    @Entry var camera: CameraServices?
}

extension FlashMode {
    /// The flash button's glyph and the ••• sheet's choice.
    var icon: Icon {
        switch self {
        case .off: .glyphFlashOff
        case .auto: .glyphFlashAuto
        case .on: .glyphFlash
        }
    }

    var label: Text {
        switch self {
        case .off: Text("Off", bundle: .module)
        case .auto: Text("Auto", bundle: .module, comment: "Camera: the flash fires only when it's dark (button value, ••• sheet choice)")
        case .on: Text("On", bundle: .module)
        }
    }
}

extension BackLens {
    var label: Text {
        switch self {
        case .ultraWide: Text("Ultra wide", bundle: .module, comment: "Camera ••• sheet: the rear camera choice, the 0.5× lens")
        case .wide: Text("Wide", bundle: .module, comment: "Camera ••• sheet: the rear camera choice, the main 1× lens")
        case .telephoto: Text("Telephoto", bundle: .module, comment: "Camera ••• sheet: the rear camera choice, the zoom lens")
        }
    }
}

extension PiPLayout.Arrangement {
    var label: Text {
        switch self {
        case .window: Text("Window", bundle: .module, comment: "U52: the selfie in its window over the main camera")
        case .halves: Text("Halves", bundle: .module, comment: "H.8: both cameras, each filling half the frame, split across its long side")
        }
    }
}
