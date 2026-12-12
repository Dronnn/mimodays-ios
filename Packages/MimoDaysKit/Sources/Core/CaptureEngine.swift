import os
import Foundation
import QuartzCore

public enum CameraPosition: String, Codable, CaseIterable, Sendable {
    case back
    case front

    public var other: CameraPosition { self == .back ? .front : .back }
}

/// What the camera session runs with.
public enum CameraSetup: Equatable, Sendable {
    /// Rear frame with the front camera in the selfie window.
    case dual
    /// One camera at a time: devices without multi-camera support (Andrew, 2026-11-13: rear first, flip to front).
    case single(CameraPosition)

    /// Cameras in use, main frame first.
    public var positions: [CameraPosition] {
        switch self {
        case .dual: [.back, .front]
        case let .single(position): [position]
        }
    }
}

/// A photo straight from the cameras, in a temporary file until the moment is saved.
public struct CapturedPhoto: Codable, Equatable, Sendable {
    /// The main frame: the rear camera, or whichever camera a single-camera setup used.
    public var mainURL: URL
    public var mainPosition: CameraPosition
    /// The front camera's frame on dual captures.
    public var selfieURL: URL?
    /// P8.6: an imported Live Photo's paired motion.
    public var motionURL: URL?

    public init(mainURL: URL, mainPosition: CameraPosition, selfieURL: URL?, motionURL: URL? = nil) {
        self.mainURL = mainURL
        self.mainPosition = mainPosition
        self.selfieURL = selfieURL
        self.motionURL = motionURL
    }
}

/// A clip with one file per camera (separate streams), in temporary files until the moment is saved.
public struct CapturedVideo: Codable, Equatable, Sendable {
    public var mainURL: URL
    public var mainPosition: CameraPosition
    public var selfieURL: URL?
    /// Seconds recorded in the main stream.
    public var duration: TimeInterval
    /// How much later the selfie stream started than the main one, in seconds (negative: earlier).
    public var selfieOffset: TimeInterval
    /// Microphone audio, in each stream (its own side's microphone); playback takes the main stream's.
    public var hasAudio: Bool
    /// Why the recording ended early; the part before is kept (C13d). Nil for a stop or the time limit.
    public var interruption: CaptureInterruption?
    /// Sound was on, yet the microphone couldn't join (another app or a call held it): review says so.
    public var soundLost: Bool?

    public init(
        mainURL: URL, mainPosition: CameraPosition, selfieURL: URL?, duration: TimeInterval,
        selfieOffset: TimeInterval, hasAudio: Bool, interruption: CaptureInterruption? = nil
    ) {
        self.interruption = interruption
        self.mainURL = mainURL
        self.mainPosition = mainPosition
        self.selfieURL = selfieURL
        self.duration = duration
        self.selfieOffset = selfieOffset
        self.hasAudio = hasAudio
    }
}

public enum CaptureError: Error, Equatable, Sendable {
    /// No usable camera (simulator, or the hardware is busy or broken).
    case cameraUnavailable
    case configurationFailed
    /// `start()` hasn't run, or the session stopped.
    case notRunning
    case alreadyRecording
    case photoFailed
    case recordingFailed
    /// Too little free space to start a recording.
    case lowStorage
}

/// What took the camera away (doc 01: call, app switching, overheating, low disk space).
public enum CaptureInterruption: String, Codable, Sendable {
    /// A call or another app is using the camera or microphone.
    case anotherApp
    /// MimoDays went to the background.
    case background
    /// The iPhone got too warm.
    case tooWarm
    /// The disk filled up while recording.
    case lowStorage
    case other
}

/// Something the camera screen should react to.
public enum CaptureEvent: Equatable, Sendable {
    /// The engine changed cameras on its own, e.g. dropped the selfie camera under heavy load.
    case setupChanged(CameraSetup)
    /// The camera stopped delivering; a recording in progress ends and keeps what it has.
    case interrupted(CaptureInterruption)
    /// The camera is back after an interruption or a media services reset.
    case resumed
    /// A recording asked for has begun writing: from now on what the cameras and the microphone take is kept.
    case recordingStarted
}

/// How much a recording may write (doc 01: handle low disk space). Pure, so it is tested without a disk.
public enum CaptureStorage {
    /// Left free for the system and for saving the moment.
    public static let reserve: Int64 = 200_000_000
    /// Less than this per stream isn't worth starting (a few seconds of video).
    public static let minimumPerStream: Int64 = 20_000_000

    /// The largest file each stream may grow to, or nil when there isn't room to record.
    public static func budgetPerStream(freeBytes: Int64, streams: Int) -> Int64? {
        guard streams > 0 else { return nil }
        let perStream = (freeBytes - reserve) / Int64(streams)
        return perStream >= minimumPerStream ? perStream : nil
    }

    /// Free space for the temporary capture files, as iOS counts it for important work.
    public static func freeBytes() -> Int64? {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

/// How the engine reacts to heat and load (doc 01: degrade gracefully). Pure, so it is tested without cameras.
public enum CapturePressurePolicy {
    /// Mirrors `AVCaptureDevice.SystemPressureState.Level`.
    public enum Level: Int, Comparable, Sendable {
        case nominal, fair, serious, critical, shutdown

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public struct Response: Equatable, Sendable {
        public var frameRate: Int
        /// Keep only the rear camera. Never mid-recording: that would break the clip.
        public var dropsSelfie: Bool
    }

    /// Low Power Mode counts as at least serious pressure: a lower frame rate saves battery. `frameRateCap` is the
    /// rate the setup was configured at to fit the budget: relief never raises the frame rate above it.
    public static func response(
        to level: Level, lowPower: Bool = false, setup: CameraSetup, isRecording: Bool, frameRateCap: Int = 30
    ) -> Response {
        var response = switch lowPower ? max(level, .serious) : level {
        case .nominal, .fair: Response(frameRate: 60, dropsSelfie: false)
        // 60 fps halves first: 24 right after it shows as a jerk.
        case .serious: Response(frameRate: frameRateCap > 30 ? 30 : 24, dropsSelfie: false)
        case .critical, .shutdown: Response(frameRate: 15, dropsSelfie: setup == .dual && !isRecording)
        }
        response.frameRate = min(response.frameRate, frameRateCap)
        return response
    }

    /// How high a dual setup's system pressure cost may be at `frameRate`. Up to 1 runs without end; above it the phone
    /// warms up and stops the cameras after minutes. 60 fps on two cameras costs 2.27 on an iPhone 16 Pro (Andrew's
    /// device, 2026-12-12): it's asked for in Settings, clips are short, and `response` lowers the rate once it's warm.
    public static func pressureLimit(frameRate: Int) -> Float { frameRate > 30 ? 3 : 1 }

    /// Format widths tried for each camera of a dual setup, largest first, before keeping one camera.
    public static let dualFormatWidths: [Int32] = [1920, 1280, 640]
    /// Frame rates tried at each width, highest first, for normal video at 30 fps.
    public static let dualFrameRates = [30, 24, 15]

    /// P1.1: one way to set up both cameras.
    public struct DualTier: Equatable, Sendable {
        /// The phone's virtual rear camera (switching lenses as it zooms), else the chosen lens's own camera.
        public var virtualBack: Bool
        public var width: Int32
        /// Tried in turn.
        public var frameRates = CapturePressurePolicy.dualFrameRates
    }

    /// P1.1: the order a dual setup is tried in, before the rear camera alone: the virtual rear camera at each width
    /// the size allows, largest first, then the lens's own camera at the same widths. Asked for 60 fps
    /// (N23, P15.4), every tier down to 720p is tried at 60 before any at 30: a smaller picture rather than fewer frames.
    public static func dualTiers(hasVirtualPair: Bool, maxWidth: Int32, frameRate: Int = 30) -> [DualTier] {
        let widths = dualFormatWidths.filter { $0 <= maxWidth }
        let tiers = (hasVirtualPair ? [true, false] : [false]).flatMap { virtual in widths.map { DualTier(virtualBack: virtual, width: $0) } }
        guard frameRate > 30 else { return tiers }
        return tiers.filter { $0.width >= 1280 }.map { DualTier(virtualBack: $0.virtualBack, width: $0.width, frameRates: [frameRate]) } + tiers
    }
}

/// The rear camera's flash for a photo, its light while a video records (Andrew, 2026-11-16).
public enum FlashMode: String, Codable, CaseIterable, Sendable {
    case off
    case auto
    case on
}

/// Which rear camera films: the phone's ultra wide, wide or telephoto lens (Andrew, 2026-11-16).
public enum BackLens: String, Codable, CaseIterable, Sendable {
    case ultraWide
    case wide
    case telephoto
}

/// How far a camera zooms and where its lenses are (P1). `factor` is the device's own zoom; people read
/// `factor * shownMultiplier` (0.5×, 1×, 2× on a phone whose zoom starts at the ultra wide lens).
public struct CameraZoom: Equatable, Sendable {
    /// One per lens, in order, as device factors; a camera with one lens has `[1]`.
    public var stops: [Double]
    /// The rear lens each stop is, where the camera knows (a virtual camera); empty otherwise.
    public var lenses: [BackLens]
    public var minFactor: Double
    public var maxFactor: Double
    public var shownMultiplier: Double
    public var factor: Double

    public init(stops: [Double], lenses: [BackLens] = [], minFactor: Double, maxFactor: Double, shownMultiplier: Double, factor: Double) {
        self.stops = stops
        self.lenses = lenses
        self.minFactor = minFactor
        self.maxFactor = maxFactor
        self.shownMultiplier = shownMultiplier
        self.factor = factor
    }

    /// Never past what people are told the camera reaches.
    public static let maxShown: Double = 10

    /// How far a camera goes, as people read it: 10×, or for a longer lens five times its own (5× to 25×), as the Camera
    /// app does (Andrew, 2026-11-23).
    public static func maxShown(multiplier: Double) -> Double { max(maxShown, multiplier * 5) }

    public func clamped(_ factor: Double) -> Double { min(max(factor, minFactor), maxFactor) }

    public var shown: Double { factor * shownMultiplier }

    /// The stop a tap on the zoom label goes to: the next one up, round to the first after the last (P1.4).
    public var nextStop: Double {
        stops.first { $0 > factor + 0.05 } ?? stops.first ?? 1
    }

    /// The stop the zoom is at, if it's at one.
    public var currentStop: Double? {
        stops.first { abs($0 - factor) < 0.05 }
    }
}

/// What a tap on the picture did (P1.6): the camera may focus, set its exposure there, or both, and keep them.
public struct FocusResult: Equatable, Sendable {
    public var focuses: Bool
    public var exposes: Bool
    public var locks: Bool

    public init(focuses: Bool, exposes: Bool, locks: Bool) {
        self.focuses = focuses
        self.exposes = exposes
        self.locks = locks
    }

    public static let none = FocusResult(focuses: false, exposes: false, locks: false)
}

/// The camera, behind a protocol so the UI can run on a simulated engine (simulator, UI tests).
public protocol CaptureEngine: AnyObject, Sendable {
    /// Configures and starts the session: dual when the device supports it, otherwise the rear camera.
    /// Calling it again restarts a stopped session with the same setup.
    func start() async throws -> CameraSetup
    func stop() async
    /// The rear lenses this phone has; with two cameras at once, only those that pair with the front one.
    func backLenses() async -> [BackLens]
    /// The rear lens from now on; before `start()`, the one it starts with. A lens the phone can't use is the wide one.
    func setBackLens(_ lens: BackLens) async throws
    /// P3.4: the size of videos from now on, the same for both cameras. A new bit rate applies from the next take; a
    /// new width sets the cameras up again, after the recording when one is running.
    func setVideoSize(_ size: VideoSize) async
    /// N23: normal video's frame rate from now on, 30 or 60; like a new size, after the recording when one is running.
    func setFrameRate(_ rate: Int) async
    /// N30, P15.7: off, the rear camera films alone and the selfie camera doesn't run at all; before `start()`, what it
    /// starts with. Like a new size, after the recording when one is running.
    func setUsesSelfie(_ uses: Bool) async
    /// This iPhone can film with both cameras at once.
    var pairsCameras: Bool { get }
    /// P3.3: how wide both cameras record now, when the hardware budget held them below the video size's width; nil
    /// when they record at it, or with one camera.
    func reducedWidth() async -> Int32?
    /// P15.4: the rate normal video runs at now, when the budget, heat or Low Power Mode holds it below the one asked
    /// for; nil when it runs at that one, and in slow motion.
    func reducedFrameRate() async -> Int?
    /// Switches to the other camera. Single-camera setups only; a dual setup is returned unchanged.
    func flip() async throws -> CameraSetup
    /// Adds or removes the microphone. Only with permission, and only for video.
    func setMicrophone(_ enabled: Bool) async throws
    /// Flash applies to the rear camera only; where its photo flash isn't offered (two cameras at once), its light
    /// stands in. `silent` suppresses the shutter sound where iOS allows it.
    /// Only `position`'s camera, when the other one isn't wanted (a hidden selfie window): the hidden camera takes
    /// no picture, so it can never stand in for a failed one. Nil shoots every camera.
    func capturePhoto(flash: FlashMode, silent: Bool, only position: CameraPosition?) async throws -> CapturedPhoto
    /// Records until `stopRecording()` is called or `limit` is reached, then returns the clip.
    func record(limit: Duration?) async throws -> CapturedVideo
    /// Only `position`'s camera, when the other one isn't wanted (a hidden selfie window, rev-capture 9): no file
    /// for it, and its share of the free space stays with the one recording. Nil records every camera.
    func record(limit: Duration?, only position: CameraPosition?) async throws -> CapturedVideo
    func stopRecording() async
    /// The rear camera's light, for the flash button in video mode. Does nothing where there is none.
    func setTorch(_ mode: FlashMode) async
    /// How the next photo or recording is turned: upright, or landscape the way the phone is held. Previews stay upright.
    func setCaptureHold(_ hold: DeviceHold) async
    /// Live preview of one camera for the UI to host; nil when that camera isn't in the setup.
    @MainActor func previewLayer(for position: CameraPosition) -> CALayer?
    /// Turns the previews with the window. Upright, except on iPad, whose window turns with the device.
    @MainActor func setPreviewHold(_ hold: DeviceHold)
    /// Changes the camera screen should show. One listener.
    /// A new stream for each camera start; the one before ends. A listener cancelled while Review shows (which ends
    /// its stream) doesn't leave a retaken camera deaf to calls and heat.
    var events: AsyncStream<CaptureEvent> { get }
    /// The camera's zoom now; nil when that camera isn't in the setup.
    func zoom(on position: CameraPosition) async -> CameraZoom?
    /// Zooms that camera, clamped to its range; `smoothly` ramps there (a tap on the label), otherwise at once (a pinch).
    func setZoom(_ factor: Double, on position: CameraPosition, smoothly: Bool) async
    /// Focus and exposure at `point` (0...1 in the camera's own frame, as the preview layer converts it); `lock` keeps them.
    func focus(at point: CGPoint, on position: CameraPosition, lock: Bool) async -> FocusResult
    /// N23 (SM01): the slow-motion rates that camera films one camera at (240, 120), fastest first; empty: none.
    func slowMotionRates(for position: CameraPosition) async -> [Int]
    /// N23: that camera alone at `rate` frames a second, or nil for normal video again. Returns the setup and the rate
    /// set (the camera's most, up to the one asked for); a failure leaves normal video.
    func setSlowMotion(_ rate: Int?, on position: CameraPosition) async throws -> (setup: CameraSetup, rate: Int?)
}

public extension CaptureEngine {
    func slowMotionRates(for _: CameraPosition) async -> [Int] { [] }
    func setFrameRate(_: Int) async {}
    func setUsesSelfie(_: Bool) async {}
    var pairsCameras: Bool { false }
    func setSlowMotion(_: Int?, on _: CameraPosition) async throws -> (setup: CameraSetup, rate: Int?) { throw CaptureError.configurationFailed }
    func zoom(on _: CameraPosition) async -> CameraZoom? { nil }
    func setZoom(_: Double, on _: CameraPosition, smoothly _: Bool) async {}
    func focus(at _: CGPoint, on _: CameraPosition, lock _: Bool) async -> FocusResult { .none }
}

/// Where capture writes its files until a moment is saved.
public enum CaptureFiles {
    /// A fresh file for captured media in the temporary directory.
    public static func temporaryURL(_ fileExtension: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Capture", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
    }
}

/// Where an engine's events go: the stream handed out last.
final class CaptureEventRelay: Sendable {
    private let sink = OSAllocatedUnfairLock<AsyncStream<CaptureEvent>.Continuation?>(initialState: nil)

    func stream() -> AsyncStream<CaptureEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: CaptureEvent.self)
        sink.withLock { sink in
            sink?.finish()
            sink = continuation
        }
        return stream
    }

    func yield(_ event: CaptureEvent) {
        sink.withLock { _ = $0?.yield(event) }
    }
}

public extension CaptureEngine {
    func reducedWidth() async -> Int32? { nil }
    func reducedFrameRate() async -> Int? { nil }
}

public extension CaptureEngine {
    /// Every camera.
    func capturePhoto(flash: FlashMode, silent: Bool) async throws -> CapturedPhoto {
        try await capturePhoto(flash: flash, silent: silent, only: nil)
    }

    func record(limit: Duration?, only _: CameraPosition?) async throws -> CapturedVideo {
        try await record(limit: limit)
    }
}
