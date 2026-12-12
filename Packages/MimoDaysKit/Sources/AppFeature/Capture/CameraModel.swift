import Core
import Foundation
import OSLog
import Observation
import Persistence

/// What the camera hands on to review (C07).
struct CaptureResult: Codable, Equatable, Sendable {
    enum Media: Codable, Equatable, Sendable {
        case photo(CapturedPhoto)
        case video(CapturedVideo)
    }

    var media: Media
    /// The selfie window's corner and size at capture; nil without a selfie. Review can still move it, and the
    /// composed preview is made at save with where it ends up (Andrew, 2026-11-13).
    var window: CameraSettings.SelfieWindow?
    var capturedAt: CaptureTime
    /// U01: the format it was recorded in.
    var format = CaptureFormat.portrait
    /// H.8: halves when the two cameras shared the frame; nil is the window.
    var arrangement: PiPLayout.Arrangement?
    /// TX04: the words, stickers and effects placed on the camera, their seconds from the video's start; nil: none.
    var pieces: [MoviePlan.Overlay]?
    /// N23: frames a second a Slow-mo clip was filmed at; nil for anything else.
    var frameRate: Int?
    /// P15.8: the look on at the shutter; nil: none.
    var look: VideoLookKind?
    /// What the capture starts with: its look, and a Slow-mo clip's middle half played slowly (N23).
    var edits: MomentEdits? {
        guard frameRate != nil || look != nil else { return nil }
        return MomentEdits(look: look.map { VideoLook(kind: $0) }, frameRate: frameRate.map(Double.init))
    }

    /// Both cameras in halves: only with a selfie, and never on 1:1.
    var isHalves: Bool { arrangement == .halves && selfieURL != nil && format != .square }

    var mainURL: URL {
        switch media {
        case let .photo(photo): photo.mainURL
        case let .video(video): video.mainURL
        }
    }

    var selfieURL: URL? {
        switch media {
        case let .photo(photo): photo.selfieURL
        case let .video(video): video.selfieURL
        }
    }

    /// P8.6: an imported Live Photo's motion.
    var motionURL: URL? {
        if case let .photo(photo) = media { photo.motionURL } else { nil }
    }

    /// Removes the temporary files of a capture nobody keeps.
    func discardFiles() {
        [mainURL, selfieURL, motionURL].compactMap(\.self).forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

/// A capture that didn't work, for the C13 note.
enum CaptureFailure: Equatable {
    case lowStorage
    case failed

    init(_ error: any Error) {
        self = error as? CaptureError == .lowStorage ? .lowStorage : .failed
    }
}

/// The camera's C13 note (Andrew approved the copy for the undesigned ones, 2026-11-13).
enum CameraNotice: Equatable {
    /// C13b: video with sound on, microphone denied in Settings.
    case microphoneOff
    case lowStorage
    case interrupted(CaptureInterruption)
    /// The camera couldn't start.
    case unavailable
    /// A capture failed or its file was unreadable; nothing was kept.
    case captureFailed
}

/// The camera screen's state (C01-C05): engine setup, mode, controls and recording.
@MainActor
@Observable
final class CameraModel {
    private static let logger = Logger(subsystem: "MimoDays", category: "Camera")

    enum Phase: Equatable {
        case starting
        case ready
        /// A photo is being taken.
        case busy
        /// Nil from the shutter until the files are being written: only then do the timer and its pill show.
        case recording(startedAt: Date?)
        case failed(CaptureError)
    }

    /// Set by the model; tests set it directly to show a state.
    var phase = Phase.starting {
        didSet { if phase == .ready, oldValue == .starting { beginStartByItself() } }
    }
    /// N14.2: how this opening starts by itself, once, when the camera is first ready; off for the app's own buttons.
    var startsByItself = CameraSettings.StartByItself.off
    /// N14.2 AR02: the seconds left before it starts by itself, out of `countdownLength`.
    private(set) var countdown: Int?
    private(set) var countdownLength = 0
    /// A second of the countdown; snapshots stop it.
    @ObservationIgnored var countdownTick = Duration.seconds(1)
    private var startingByItself: Task<Void, Never>?
    private(set) var setup: CameraSetup?
    var mode: CameraSettings.Mode {
        didSet {
            guard mode != oldValue else { return }
            if mode == .slowMo || oldValue == .slowMo {
                Task { await applySlowMotion() }
            } else {
                Task { await refreshMicrophone() }
            }
        }
    }
    /// N23 (SM01): the slow-motion rates the rear camera has; none hides Slow-mo.
    private(set) var slowRates: [Int] = []
    /// The rates the camera filming Slow-mo now has: the chip switches between them.
    private(set) var cameraSlowRates: [Int] = []
    /// The rate Slow-mo films at now; nil outside it.
    private(set) var slowRate: Int?
    /// The rate the chip was last set to; the camera's most when it has less.
    private var wantedSlowRate = 240
    private var slowPosition = CameraPosition.back
    /// The last torch change asked for; each waits for the one before, so they reach the camera in order.
    private var torch: Task<Void, Never>?
    /// The selfie window is shown and captured (dual setups only).
    private(set) var showsSelfie = true
    /// The rear lenses the ••• sheet offers; one means no choice.
    private(set) var lenses: [BackLens] = []
    /// Dual setups: the front camera is the big one (↻).
    private(set) var isSwapped = false
    /// Each camera's zoom as last read; the label shows the big camera's (P1.3, P1.4).
    private(set) var zooms: [CameraPosition: CameraZoom] = [:]
    /// The last tap on a picture: where, on which camera, and what it did (P1.6). A lock stays until the next tap.
    private(set) var focusMark: FocusMark?
    /// A call, the background or heat has the camera; nothing can be captured until it's back.
    private(set) var interruption: CaptureInterruption?
    /// C05 note, shown until the person flips or captures.
    private(set) var showsSingleCameraNote = false
    /// How the phone is held (U01-U07).
    private(set) var hold = DeviceHold.upright
    /// The hold a recording started in; the layout keeps it until the recording ends (U05).
    private(set) var recordingHold: DeviceHold?
    /// P3.3: both cameras record narrower than the chosen size on this iPhone now (the ••• sheet says so).
    private(set) var reducedWidth: Int32?
    /// P15.4: normal video runs at fewer frames a second than chosen now (the ••• sheet says so).
    private(set) var reducedFrameRate: Int?
    var settings: CameraSettings {
        didSet {
            store.save(settings)
            if settings.usesSelfie != oldValue.usesSelfie {
                showsSelfie = settings.usesSelfie
                Task { [weak self, engine, uses = settings.usesSelfie] in
                    await engine.setUsesSelfie(uses)
                    let lenses = await engine.backLenses()
                    self?.lenses = lenses
                }
            }
            if settings.recordsSound != oldValue.recordsSound { Task { await refreshMicrophone() } }
            // P3.4: from the next take, between takes.
            if settings.videoSize != oldValue.videoSize {
                Task { [weak self, engine, size = settings.videoSize] in
                    await engine.setVideoSize(size)
                    await self?.refreshReduced()
                }
            }
            if settings.videoFrameRate != oldValue.videoFrameRate {
                Task { [weak self, engine, rate = settings.videoFrameRate] in
                    await engine.setFrameRate(rate)
                    await self?.refreshReduced()
                }
            }
            if isRecording, settings.flash != oldValue.flash { setTorch(settings.flash) }
            if settings.backLens != oldValue.backLens, phase != .starting {
                Task { [engine, lens = settings.backLens] in
                    try? await engine.setBackLens(lens)
                    await self.refreshZoom()
                }
            }
        }
    }

    let isSurprise: Bool
    /// P8.8 GG02: capturing again the moment taken then.
    var repeating: CaptureTime?
    let engine: any CaptureEngine
    private let orientation: any OrientationSensor
    private var holds: Task<Void, Never>?
    /// How many setup changes the engine has reported.
    private var setupChanges = 0

    /// The event listener lives as long as the model; it ends with it.
    isolated deinit {
        events?.cancel()
        holds?.cancel()
    }
    private let store: any CameraSettingsStore
    private let clock: any DateProvider
    private let microphoneStatus: @MainActor () async -> PermissionStatus
    private let onCapture: @MainActor (CaptureResult) -> Void
    private var events: Task<Void, Never>?

    init(
        engine: any CaptureEngine, store: any CameraSettingsStore, isSurprise: Bool,
        orientation: any OrientationSensor = FixedOrientationSensor(),
        clock: any DateProvider = SystemDateProvider(),
        microphoneStatus: @escaping @MainActor () async -> PermissionStatus,
        onCapture: @escaping @MainActor (CaptureResult) -> Void
    ) {
        self.engine = engine
        self.orientation = orientation
        self.store = store
        self.isSurprise = isSurprise
        self.clock = clock
        self.microphoneStatus = microphoneStatus
        self.onCapture = onCapture
        let settings = store.load()
        self.settings = settings
        showsSelfie = settings.usesSelfie
        mode = settings.opensIn
    }

    // MARK: Cameras

    var mainPosition: CameraPosition {
        switch setup {
        case let .single(position): position
        case .dual: isSwapped ? .front : .back
        case nil: .back
        }
    }

    /// The camera in the selfie window, if one is shown.
    var selfiePosition: CameraPosition? {
        setup == .dual && showsSelfie ? mainPosition.other : nil
    }

    var canToggleSelfie: Bool { setup == .dual }

    /// The selfie camera can be switched off in the ••• sheet, or back on.
    var hasSelfieCamera: Bool { setup == .dual || !settings.usesSelfie && engine.pairsCameras }

    /// The shutter works: the camera is idle, not interrupted, and held the way the format needs.
    var canCapture: Bool { phase == .ready && interruption == nil && formatFitsHold }

    var format: CaptureFormat { settings.format }

    /// H.8: the two cameras each fill half the frame: picked in the ••• sheet, with both cameras, not on 1:1.
    var showsHalves: Bool { settings.arrangement == .halves && selfiePosition != nil && format != .square }

    /// 16:9 needs the phone on its side; 9:16 and 1:1 need it upright (U03, U06).
    var formatFitsHold: Bool { format == .landscape ? hold.isLandscape : !hold.isLandscape }

    /// U03/U06: the rotate hint, while the phone is held the wrong way and nothing is recording.
    var needsRotation: Bool { !formatFitsHold && !isRecording }

    /// The hold the screen is laid out for: the recording's while one runs.
    var layoutHold: DeviceHold { recordingHold ?? hold }

    /// U01: changes the format; it stays fixed while recording (U05).
    func setFormat(_ format: CaptureFormat) {
        guard !isRecording, phase != .busy else { return }
        settings.format = format
    }

    var isRecording: Bool {
        if case .recording = phase { true } else { false }
    }

    /// The files are being written (the shutter was pressed a moment before).
    var recordingHasBegun: Bool {
        if case .recording(startedAt: _?) = phase { true } else { false }
    }

    /// The length chosen at the shutter, which the recording, its timer and its ring keep.
    private(set) var recordingLength = CameraSettings.VideoLength.short

    var microphoneOn: Bool { settings.recordsSound && microphone.isUsable }
    private(set) var microphone = PermissionStatus.notDetermined
    /// The last capture that didn't work; cleared by the next try.
    private(set) var failure: CaptureFailure?

    /// What the C13 note says, most important first. Nil while recording.
    var notice: CameraNotice? {
        if isRecording { return nil }
        if case .failed = phase { return .unavailable }
        if let interruption { return .interrupted(interruption) }
        if let failure { return failure == .lowStorage ? .lowStorage : .captureFailed }
        if mode.records, settings.recordsSound, microphone.needsSettings { return .microphoneOff }
        return nil
    }

    func start() async {
        // One listener for the model's life, from its first start: a call ending while Review shows still arrives,
        // and a second start (Retake, the screen appearing again) doesn't drop what came before.
        // Set up before the first wait, so two starts overlapping can't both subscribe.
        if events == nil { listenForEvents(engine.events) }
        isClosed = false
        do {
            // The saved lens is for the first start only: Retake keeps the framing the shot was taken with.
            if setup == nil {
                await engine.setUsesSelfie(settings.usesSelfie)
                try? await engine.setBackLens(settings.backLens)
                // The microphone joins before the cameras start: added to a running camera, it held the first
                // recording up to 0.8 s on an iPhone 16 Pro (P8.18).
                microphone = await microphoneStatus()
                try? await engine.setMicrophone(mode.records && microphoneOn)
            }
            // A setup change reported while starting (heat dropped the selfie camera) is newer than what start saw.
            let changes = setupChanges
            let started: CameraSetup
            do {
                started = try await engine.start()
            } catch {
                // A microphone the cameras couldn't take mustn't cost the camera: it starts without, as before.
                guard mode.records, microphoneOn else { throw error }
                try? await engine.setMicrophone(false)
                started = try await engine.start()
            }
            // Closed while the camera was starting: its stop ran first, so the camera goes off again.
            guard !isClosed else {
                await engine.stop()
                return
            }
            if setupChanges == changes { setup = started }
            // The shutter first: lenses, zoom and Slow-mo are read while it already works (P15.7).
            // By choice with one camera (N30): nothing to say.
            showsSingleCameraNote = setup != .dual && !hasSelfieCamera
            phase = .ready
            slowRates = await engine.slowMotionRates(for: .back)
            lenses = await engine.backLenses()
            await refreshZoom()
            await refreshReduced()
            await refreshMicrophone()
            listenForHolds()
        } catch {
            phase = .failed(error as? CaptureError ?? .cameraUnavailable)
        }
    }

    /// Back in the app with the camera still stopped by an error: it's started again, so the shutter doesn't stay off
    /// until the camera is closed and reopened. A call or another app ending sends its own "resumed".
    func recover() async {
        guard interruption == .other, phase == .ready, !isClosed else { return }
        _ = try? await engine.start()
    }

    func refreshReduced() async {
        reducedWidth = await engine.reducedWidth()
        reducedFrameRate = await engine.reducedFrameRate()
    }

    /// The camera screen went away (closed, or Review took its place): a photo or clip still finishing is thrown
    /// away instead of opening a review nobody sees, which would come back at the next launch.
    func close() {
        cancelStartByItself()
        isClosed = true
        Task { await stop() }
    }

    private var isClosed = false
    /// P6.1: the Lock Screen camera keeps a photo or video that finishes as it's swiped away; the app's camera drops
    /// it, as Close means not this one.
    var keepsLateCaptures = false

    func stop() async {
        holds?.cancel()
        holds = nil
        if isRecording { await engine.stopRecording() }
        await engine.stop()
    }

    /// The ••• sheet's rear lens. Choosing the one already chosen still goes back to it: a pinch may have left it.
    func chooseBackLens(_ lens: BackLens) {
        guard lens == settings.backLens else {
            settings.backLens = lens
            return
        }
        guard phase != .starting else { return }
        Task { [engine] in
            try? await engine.setBackLens(lens)
            await self.refreshZoom()
        }
    }

    /// ↻: swaps the big camera on dual setups, switches cameras on single ones.
    func flip() async {
        guard phase == .ready else { return }
        showsSingleCameraNote = false
        // N23: Slow-mo films with the other camera, at the most it has up to the rate chosen.
        if mode == .slowMo {
            // A camera that can't film slowly isn't switched to: Slow-mo would film at normal speed.
            guard await !engine.slowMotionRates(for: slowPosition.other).isEmpty else { return }
            slowPosition = slowPosition.other
            await applySlowMotion()
            focusMark = nil
            return
        }
        if setup == .dual {
            isSwapped.toggle()
            // The lock's mark goes with the swap, so every lock goes too: no camera stays held without a sign of it,
            // also one whose mark a tap on the other camera replaced.
            for position in lockedPositions {
                _ = await engine.focus(at: CGPoint(x: 0.5, y: 0.5), on: position, lock: false)
            }
            lockedPositions = []
        } else if let flipped = try? await engine.flip() {
            setup = flipped
            await refreshZoom()
        }
        focusMark = nil
    }

    // MARK: Slow motion (N23)

    /// The fps chip: 120 ⇄ 240 where the camera has both.
    func nextSlowRate() {
        guard cameraSlowRates.count > 1, let slowRate else { return }
        wantedSlowRate = cameraSlowRates.first { $0 != slowRate } ?? slowRate
        Task { await applySlowMotion() }
    }

    /// Into Slow-mo, a new rate or camera in it, or back to normal video; a camera that can't leaves Video.
    private func applySlowMotion() async {
        guard phase == .ready else { return }
        let rates = mode == .slowMo ? await engine.slowMotionRates(for: slowPosition) : []
        let wanted = rates.first { $0 <= wantedSlowRate } ?? rates.last
        do {
            let (changed, rate) = try await engine.setSlowMotion(mode == .slowMo ? wanted : nil, on: slowPosition)
            setup = changed
            slowRate = rate
            cameraSlowRates = rates
            // Normal video comes back with the selfie window it had.
            if mode != .slowMo { slowPosition = .back }
        } catch {
            slowRate = nil
            cameraSlowRates = []
            if mode == .slowMo { mode = .video }
            // The engine went back to normal video; a camera closed meanwhile stays off.
            if !isClosed { setup = (try? await engine.start()) ?? setup }
        }
        showsSingleCameraNote = false
        await refreshZoom()
        await refreshMicrophone()
    }

    func toggleSelfie() {
        // N30: switched off in the settings, the selfie camera stays off until it's switched on there.
        guard canToggleSelfie, settings.usesSelfie, !isRecording else { return }
        showsSelfie.toggle()
    }

    func toggleSound() {
        settings.recordsSound.toggle()
    }

    // MARK: Capture

    /// N14.2: at once, or after the countdown; a photo or a video, as the camera is set. Once per opening.
    private func beginStartByItself() {
        let start = startsByItself
        startsByItself = .off
        guard start != .off else { return }
        countdownLength = start.seconds
        startingByItself = Task { [weak self, countdownTick] in
            for left in stride(from: start.seconds, to: 0, by: -1) {
                self?.countdown = left
                try? await Task.sleep(for: countdownTick)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            countdown = nil
            startingByItself = nil
            await shutter()
        }
    }

    /// Not now, or the person took over: nothing starts by itself.
    func cancelStartByItself() {
        startingByItself?.cancel()
        startingByItself = nil
        countdown = nil
    }

    /// Shutter: a photo, or start/stop a video.
    func shutter() async {
        if startingByItself != nil { cancelStartByItself() }
        switch (mode, phase) {
        case (.photo, .ready) where canCapture: await takePhoto()
        case (.video, .ready) where canCapture, (.slowMo, .ready) where canCapture: await record()
        case (_, .recording) where !isHoldRecording: await stopRecording()
        default: break
        }
    }

    /// Plan-5 P1.1 (Andrew, 2026-12-04): the shutter held past `holdDelay`, in photo or video mode, records a video
    /// until it is let go, then the usual Review. At most a minute. A tap is the shutter as before.
    static let holdDelay = Duration.milliseconds(300)
    private(set) var isHoldRecording = false

    func holdBegan() async {
        guard canCapture else { return }
        if startingByItself != nil { cancelStartByItself() }
        isHoldRecording = true
        await record(length: .long)
        isHoldRecording = false
        // Photo mode keeps no microphone running once the held video is done.
        if mode == .photo { await refreshMicrophone() }
    }

    /// VoiceOver's "Record video" on the shutter in photo mode: the held video, stopped with the Stop button.
    func recordVideo() async {
        guard canCapture else { return }
        if startingByItself != nil { cancelStartByItself() }
        await record(length: .long)
        if mode == .photo { await refreshMicrophone() }
    }

    func holdEnded() async {
        guard isHoldRecording, isRecording else { return }
        await stopRecording()
    }

    /// Stop can come while the recording is still starting (torch, microphone): it's kept for it.
    private func stopRecording() async {
        stopsRecording = true
        if case .recording(startedAt: nil) = phase { stoppedBeforeItBegan = true }
        await engine.stopRecording()
    }

    /// Stop was tapped for the recording now starting or running.
    private var stopsRecording = false
    /// That Stop came before the recording had begun.
    private var stoppedBeforeItBegan = false

    private func takePhoto() async {
        phase = .busy
        showsSingleCameraNote = false
        failure = nil
        do {
            let capturedAt = now
            let shot = shot
            // A hidden selfie window takes no picture, as it records no video (rev-capture 9): the camera shown at
            // the shutter, before heat or a flip can change which one is big. One camera alone is asked for by name too.
            let only = selfiePosition == nil ? mainPosition : nil
            await engine.setCaptureHold(hold)
            let captured = arranged(try await engine.capturePhoto(flash: settings.flash, silent: !settings.cameraSounds, only: only), as: shot)
            guard let photo = try await ImageEncoding.run({ MediaCheck.checked(captured) }) else { throw CaptureError.photoFailed }
            phase = .ready
            deliver(result(.photo(photo), selfie: photo.selfieURL, at: capturedAt, as: shot))
        } catch {
            phase = .ready
            failure = CaptureFailure(error)
        }
    }

    private func record(length: CameraSettings.VideoLength? = nil) async {
        let capturedAt = now
        // The big camera as it was at the shutter: heat dropping the front camera as the clip ends resets the swap.
        var shot = shot
        // The length chosen at the shutter, not one picked while the torch and microphone start.
        recordingLength = length ?? settings.videoLength
        let limit = recordingLength.duration
        phase = .recording(startedAt: nil)
        stopsRecording = false
        stoppedBeforeItBegan = false
        recordingHold = hold
        defer { recordingHold = nil }
        await engine.setCaptureHold(hold)
        showsSingleCameraNote = false
        failure = nil
        if settings.flash != .off { await setTorch(settings.flash).value }
        // The sound setting as it is at the shutter, whatever an earlier change left behind.
        try? await engine.setMicrophone(microphoneOn)
        // Stopped before anything was recorded: no clip, and no recording running on to its limit.
        guard !stopsRecording else {
            await setTorch(.off).value
            phase = .ready
            return
        }
        do {
            // A hidden selfie window records nothing (rev-capture 9).
            let only = shot.showsSelfie ? nil : mainPosition
            let recorded = arranged(try await engine.record(limit: limit, only: only), as: shot)
            // One look for the whole clip: the one it was filmed in at the end.
            shot.look = look
            await setTorch(.off).value
            guard let video = await MediaCheck.checked(recorded) else { throw CaptureError.recordingFailed }
            phase = .ready
            deliver(result(.video(video), selfie: video.selfieURL, at: capturedAt, as: shot))
        } catch {
            await setTorch(.off).value
            phase = .ready
            // Stopped as it started: too short to keep, and nothing failed that the person didn't ask for (rev-camera 3).
            // Any other reason (no space, no camera) is still said.
            if !stoppedBeforeItBegan || error as? CaptureError != .recordingFailed { failure = CaptureFailure(error) }
        }
    }

    private func deliver(_ capture: CaptureResult) {
        guard !isClosed || keepsLateCaptures else {
            capture.discardFiles()
            return
        }
        onCapture(capture)
    }

    /// The flash button: off, auto, on, round again.
    func nextFlash() {
        let all = FlashMode.allCases
        settings.flash = all[(all.firstIndex(of: settings.flash)! + 1) % all.count]
    }

    @discardableResult
    private func setTorch(_ mode: FlashMode) -> Task<Void, Never> {
        let previous = torch
        let engine = engine
        let task = Task {
            await previous?.value
            await engine.setTorch(mode)
        }
        torch = task
        return task
    }

    /// What the screen showed at the shutter. A photo finishes after the flash and a clip after Stop: a format,
    /// window or Halves change made meanwhile is for the next one, not this.
    private struct Shot {
        var swapped: Bool
        var showsSelfie: Bool
        var halves: Bool
        var format: CaptureFormat
        var window: CameraSettings.SelfieWindow
        var look: VideoLookKind
    }

    private var shot: Shot {
        Shot(swapped: isSwapped, showsSelfie: showsSelfie, halves: showsHalves, format: format, window: settings.selfieWindow, look: look)
    }

    /// Big camera first; a hidden selfie window is never kept.
    private func arranged(_ photo: CapturedPhoto, as shot: Shot) -> CapturedPhoto {
        var photo = photo
        if shot.swapped, let selfie = photo.selfieURL {
            photo = CapturedPhoto(mainURL: selfie, mainPosition: photo.mainPosition.other, selfieURL: photo.mainURL)
        }
        if !shot.showsSelfie, let selfie = photo.selfieURL {
            try? FileManager.default.removeItem(at: selfie)
            photo.selfieURL = nil
        }
        return photo
    }

    private var now: CaptureTime { CaptureTime(instant: clock.now(), timeZone: .current) }

    private func result(_ media: CaptureResult.Media, selfie: URL?, at time: CaptureTime, as shot: Shot) -> CaptureResult {
        var length: Double?
        if case let .video(video) = media { length = video.duration }
        // TX04 shows only held upright: held sideways, the shot takes none (they stay for the next one).
        let placed = pieces.taken(length: length)
        let taken = hold.isLandscape ? [] : placed
        return CaptureResult(
            media: media, window: selfie == nil ? nil : shot.window, capturedAt: time, format: shot.format,
            arrangement: selfie != nil && shot.halves ? .halves : nil, pieces: taken.isEmpty ? nil : taken,
            frameRate: mode == .slowMo ? slowRate : nil, look: shot.look == .none ? nil : shot.look
        )
    }

    /// TX04: what's placed over the picture.
    let pieces = CameraPieces()
    /// P15.8: the look the picture shows live; the shot is kept as filmed, with the look as its edit.
    var look = VideoLookKind.none

    /// Seconds into the recording now; nil when not recording.
    var pieceSeconds: Double? { recordingSeconds(at: clock.now()) }

    /// Seconds since the recording began; nil when not recording.
    func recordingSeconds(at date: Date) -> Double? {
        guard case let .recording(startedAt?) = phase else { return nil }
        return max(date.timeIntervalSince(startedAt), 0)
    }

    private func arranged(_ video: CapturedVideo, as shot: Shot) -> CapturedVideo {
        var video = video
        if shot.swapped, let selfie = video.selfieURL {
            video.selfieURL = video.mainURL
            video.mainURL = selfie
            video.mainPosition = video.mainPosition.other
            video.selfieOffset = -video.selfieOffset
        }
        if !shot.showsSelfie, let selfie = video.selfieURL {
            try? FileManager.default.removeItem(at: selfie)
            video.selfieURL = nil
            video.selfieOffset = 0
        }
        return video
    }

    // MARK: Zoom and focus (P1)

    /// The big camera's zoom, for the label.
    var mainZoom: CameraZoom? { zooms[mainPosition] }

    func refreshZoom() async {
        var read: [CameraPosition: CameraZoom] = [:]
        for position in setup?.positions ?? [] {
            read[position] = await engine.zoom(on: position)
        }
        zooms = read
    }

    /// The zoom a pinch started from.
    private var pinchStart: [CameraPosition: Double] = [:]
    /// The latest zoom asked for on each camera; one task hands them over, skipping ones already passed.
    private var zoomTargets: [CameraPosition: (factor: Double, smoothly: Bool)] = [:]
    private var zoomTask: Task<Void, Never>?

    /// A pinch on a picture zooms that camera, from where it was when the pinch began.
    func pinch(_ scale: Double, on position: CameraPosition, ended: Bool) {
        guard let zoom = zooms[position] else { return }
        let start = pinchStart[position] ?? zoom.factor
        pinchStart[position] = ended ? nil : start
        setZoom(zoom.clamped(start * scale), on: position, smoothly: false)
    }

    /// The label: the big camera goes to its next lens, or back to the first (P1.4). On a rear lens the ••• sheet
    /// follows, so the camera opens there next time.
    func nextZoomStop() {
        let position = mainPosition
        guard let zoom = zooms[position] else { return }
        let stop = zoom.nextStop
        if position == .back, let index = zoom.stops.firstIndex(of: stop), index < zoom.lenses.count, settings.backLens != zoom.lenses[index] {
            settings.backLens = zoom.lenses[index]
        }
        setZoom(stop, on: position, smoothly: true)
    }

    private func setZoom(_ factor: Double, on position: CameraPosition, smoothly: Bool) {
        zooms[position]?.factor = factor
        zoomTargets[position] = (factor, smoothly)
        guard zoomTask == nil else { return }
        zoomTask = Task { [weak self] in
            while let self, let (position, target) = self.zoomTargets.first {
                self.zoomTargets[position] = nil
                await self.engine.setZoom(target.factor, on: position, smoothly: target.smoothly)
            }
            self?.zoomTask = nil
        }
    }

    /// A tap focuses and exposes there; a long press locks both (P1.6). `layerPoint` is where the mark goes.
    func focus(at point: CGPoint, layerPoint: CGPoint, on position: CameraPosition, lock: Bool) async {
        let result = await engine.focus(at: point, on: position, lock: lock)
        if result.locks { lockedPositions.insert(position) } else { lockedPositions.remove(position) }
        guard result.focuses || result.exposes else {
            focusMark = nil
            return
        }
        focusMark = FocusMark(position: position, point: layerPoint, result: result)
    }

    /// The cameras a long press holds; the mark shows only the last one.
    private var lockedPositions: Set<CameraPosition> = []

    /// The mark fades after a tap; a lock keeps its label.
    func focusMarkFaded(_ mark: FocusMark) {
        guard focusMark == mark, !mark.result.locks else { return }
        focusMark = nil
    }

    // MARK: Engine

    /// The microphone runs only in video mode, with permission and "Record sound" on. Also called after the
    /// microphone permission is answered (C06c).
    func refreshMicrophone() async {
        guard phase != .starting else { return }
        microphone = await microphoneStatus()
        try? await engine.setMicrophone(mode.records && microphoneOn)
    }

    private func listenForHolds() {
        let stream = orientation.holds
        holds = Task { [weak self] in
            for await hold in stream {
                guard let self else { return }
                self.hold = hold
            }
        }
    }

    private func listenForEvents(_ stream: AsyncStream<CaptureEvent>) {
        events = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                switch event {
                case let .setupChanged(setup):
                    self.setup = setup
                    setupChanges += 1
                    if setup != .dual { isSwapped = false }
                    // New cameras hold no lock.
                    focusMark = nil
                    lockedPositions = []
                    Task {
                        await self.refreshZoom()
                        await self.refreshReduced()
                    }
                case let .interrupted(reason):
                    interruption = reason
                case .resumed:
                    interruption = nil
                case .recordingStarted:
                    guard case let .recording(startedAt) = phase, startedAt == nil else { break }
                    phase = .recording(startedAt: Date())
                }
            }
        }
    }
}

/// Where a tap on a picture focused (P1.6). Each tap is a new mark.
struct FocusMark: Equatable {
    let id = UUID()
    let position: CameraPosition
    let point: CGPoint
    let result: FocusResult
}
