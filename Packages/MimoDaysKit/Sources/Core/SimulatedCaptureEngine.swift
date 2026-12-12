import AVFoundation
import QuartzCore
import UIKit

/// A camera that renders its own media: the simulator (no cameras) and UI tests. Behaves like the
/// device engine (setups, flip, limits, separate streams) so the capture UI runs unchanged.
public actor SimulatedCaptureEngine: CaptureEngine {
    nonisolated let multiCam: Bool
    /// Free disk space as the engine sees it; nil means plenty.
    nonisolated let freeBytes: Int64?
    private var setup: CameraSetup?
    private var isRunning = false
    private var interruption: CaptureInterruption?
    /// Why the current recording is being stopped, when it isn't the person or the limit.
    private var stopReason: CaptureInterruption?
    public private(set) var hasMicrophone = false
    nonisolated let lenses: [BackLens]
    public private(set) var backLens = BackLens.wide
    /// Every `setCaptureHold`, in order.
    public private(set) var captureHolds: [DeviceHold] = []
    private(set) var isRecording = false
    /// Every change of the rear light, in order (tests).
    public private(set) var torchChanges: [FlashMode] = []
    private var stopSignal: CheckedContinuation<Void, Never>?
    private let eventSink = CaptureEventRelay()
    public nonisolated var events: AsyncStream<CaptureEvent> { eventSink.stream() }

    /// Real clips instead of drawn frames (website recordings).
    nonisolated let footage: DemoFootage?

    /// N23: the slow-motion rates it offers; none by default, as on a phone that can't.
    let slowRates: [Int]
    /// The rate it films at now (tests).
    public private(set) var slowRate: Int?

    public init(
        multiCam: Bool = true, freeBytes: Int64? = nil, lenses: [BackLens] = [.ultraWide, .wide], footage: DemoFootage? = nil,
        slowRates: [Int] = []
    ) {
        self.multiCam = multiCam
        self.slowRates = slowRates
        self.freeBytes = freeBytes
        self.lenses = lenses
        self.footage = footage
    }

    /// A call, the app going to the background, heat: a recording ends with what it has.
    public func simulateInterruption(_ reason: CaptureInterruption) {
        interruption = reason
        if isRecording {
            stopReason = reason
            signalStop()
        }
        eventSink.yield(.interrupted(reason))
    }

    public func simulateInterruptionEnded() {
        interruption = nil
        eventSink.yield(.resumed)
    }

    /// Heat or load the way the device engine would see it (tests and UI tests).
    public func simulatePressure(_ level: CapturePressurePolicy.Level) {
        guard let setup else { return }
        if CapturePressurePolicy.response(to: level, setup: setup, isRecording: isRecording).dropsSelfie {
            self.setup = .single(.back)
            eventSink.yield(.setupChanged(.single(.back)))
        }
    }

    public func start() -> CameraSetup {
        let setup = setup ?? normalSetup
        self.setup = setup
        isRunning = true
        // As on a device: starting again clears what an error stopped.
        if interruption == .other {
            interruption = nil
            eventSink.yield(.resumed)
        }
        return setup
    }

    public func stop() {
        isRunning = false
        signalStop()
    }

    private var usesSelfie = true
    private var normalSetup: CameraSetup { multiCam && usesSelfie ? .dual : .single(.back) }

    public nonisolated var pairsCameras: Bool { multiCam }

    public func setUsesSelfie(_ uses: Bool) {
        guard uses != usesSelfie else { return }
        usesSelfie = uses
        guard multiCam, setup != nil, slowRate == nil else { return }
        setup = normalSetup
        eventSink.yield(.setupChanged(normalSetup))
    }

    public func slowMotionRates(for _: CameraPosition) -> [Int] { slowRates }

    public func setSlowMotion(_ rate: Int?, on position: CameraPosition) throws -> (setup: CameraSetup, rate: Int?) {
        guard !isRecording else { throw CaptureError.alreadyRecording }
        if let rate {
            guard let set = slowRates.first(where: { $0 <= rate }) ?? slowRates.last else { throw CaptureError.configurationFailed }
            slowRate = set
            setup = .single(position)
        } else {
            slowRate = nil
            setup = normalSetup
        }
        return (setup!, slowRate)
    }

    public func flip() throws -> CameraSetup {
        guard let setup else { throw CaptureError.notRunning }
        guard case let .single(position) = setup, !isRecording else { return setup }
        self.setup = .single(position.other)
        return .single(position.other)
    }

    public func backLenses() -> [BackLens] { lenses }

    /// Every size asked for, in order (P3.4).
    public private(set) var videoSizes: [VideoSize] = []

    public func setVideoSize(_ size: VideoSize) { videoSizes.append(size) }

    /// Every frame rate asked for, in order (N23).
    public private(set) var frameRates: [Int] = []

    public func setFrameRate(_ rate: Int) { frameRates.append(rate) }

    /// P3.3: a budget that holds both cameras below the size (tests).
    public var simulatedReducedWidth: Int32?
    public func setSimulatedReducedWidth(_ width: Int32?) { simulatedReducedWidth = width }
    public func reducedWidth() -> Int32? { simulatedReducedWidth }

    /// P15.4: what `reducedFrameRate()` says.
    public var simulatedReducedFrameRate: Int?
    public func setSimulatedReducedFrameRate(_ rate: Int?) { simulatedReducedFrameRate = rate }
    public func reducedFrameRate() -> Int? { simulatedReducedFrameRate }

    public func setBackLens(_ lens: BackLens) {
        backLens = lenses.contains(lens) ? lens : .wide
        // Like a virtual camera: the lens is a zoom stop.
        if let index = lenses.firstIndex(of: backLens) { zoomFactors[.back] = backStops[index] }
    }

    // MARK: Zoom and focus, like a phone whose virtual rear camera starts at its ultra wide lens

    /// Each camera's zoom now (tests).
    public private(set) var zoomFactors: [CameraPosition: Double] = [:]
    /// Every focus tap, in order (tests).
    public private(set) var focusTaps: [(position: CameraPosition, point: CGPoint, lock: Bool)] = []

    private var backStops: [Double] { lenses.indices.map { pow(2, Double($0)) } }
    private var backMultiplier: Double { lenses.first == .ultraWide ? 0.5 : 1 }

    public func zoom(on position: CameraPosition) -> CameraZoom? {
        guard let setup, setup.positions.contains(position) else { return nil }
        let back = position == .back
        let stops = back ? backStops : [1]
        let multiplier = back ? backMultiplier : 1
        let fallback = back ? lenses.firstIndex(of: backLens).map { backStops[$0] } ?? 1 : 1
        return CameraZoom(
            stops: stops, lenses: back ? lenses : [], minFactor: 1, maxFactor: CameraZoom.maxShown / multiplier,
            shownMultiplier: multiplier, factor: zoomFactors[position] ?? fallback
        )
    }

    public func setZoom(_ factor: Double, on position: CameraPosition, smoothly _: Bool) {
        guard let zoom = zoom(on: position) else { return }
        zoomFactors[position] = zoom.clamped(factor)
    }

    /// The rear camera focuses and exposes; the front one only exposes, as on most phones.
    public func focus(at point: CGPoint, on position: CameraPosition, lock: Bool) -> FocusResult {
        guard let setup, setup.positions.contains(position) else { return .none }
        focusTaps.append((position, point, lock))
        return FocusResult(focuses: position == .back, exposes: true, locks: lock)
    }

    public func setMicrophone(_ enabled: Bool) {
        hasMicrophone = enabled
    }

    public func capturePhoto(flash _: FlashMode, silent _: Bool, only: CameraPosition?) async throws -> CapturedPhoto {
        guard isRunning, interruption == nil, let setup else { throw CaptureError.notRunning }
        // A camera asked for alone and gone meanwhile fails the shot: the other one was hidden.
        let positions = setup.positions.filter { only == nil || $0 == only }
        guard !positions.isEmpty else { throw CaptureError.photoFailed }
        if let footage {
            var urls: [URL] = []
            for position in positions { urls.append(try await footage.photo(position)) }
            return CapturedPhoto(mainURL: urls[0], mainPosition: positions[0], selfieURL: urls.dropFirst().first)
        }
        let urls = try positions.map { position in
            let url = try CaptureFiles.temporaryURL("jpg")
            guard let data = SimulatedMedia.image(position, sideways: isSideways).jpegData(compressionQuality: 0.8) else { throw CaptureError.photoFailed }
            try data.write(to: url, options: .atomic)
            return url
        }
        return CapturedPhoto(mainURL: urls[0], mainPosition: positions[0], selfieURL: urls.dropFirst().first)
    }

    public func record(limit: Duration?) async throws -> CapturedVideo {
        try await record(limit: limit, only: nil)
    }

    public func record(limit: Duration?, only: CameraPosition?) async throws -> CapturedVideo {
        guard isRunning, interruption == nil, let setup else { throw CaptureError.notRunning }
        guard !isRecording else { throw CaptureError.alreadyRecording }
        let wanted = setup.positions.filter { only == nil || $0 == only }
        let positions = wanted.isEmpty ? setup.positions : wanted
        if let freeBytes, CaptureStorage.budgetPerStream(freeBytes: freeBytes, streams: positions.count) == nil {
            throw CaptureError.lowStorage
        }
        isRecording = true
        stopReason = nil
        defer { isRecording = false }
        eventSink.yield(.recordingStarted)

        let clock = ContinuousClock()
        let started = clock.now
        let startedAt = Date.now
        // The limit's timer belongs to this take: stopped early, it can't stop the next one (rev-capture).
        var timer: Task<Void, Never>?
        await withCheckedContinuation { continuation in
            stopSignal = continuation
            if let limit {
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: limit) } catch { return }
                    guard !Task.isCancelled else { return }
                    await self?.signalStop()
                }
            }
        }
        timer?.cancel()
        var elapsed = started.duration(to: clock.now)
        if let limit { elapsed = min(elapsed, limit) }
        let seconds = max(0.5, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)

        var urls: [URL] = []
        do {
            for position in positions {
                if let footage {
                    urls.append(try await footage.clip(position, from: startedAt, seconds: seconds))
                } else {
                    urls.append(try await SimulatedMedia.writeClip(position, seconds: seconds, sideways: isSideways))
                }
            }
        } catch {
            urls.forEach { try? FileManager.default.removeItem(at: $0) }
            throw CaptureError.recordingFailed
        }
        return CapturedVideo(
            mainURL: urls[0], mainPosition: positions[0], selfieURL: urls.dropFirst().first,
            duration: seconds, selfieOffset: 0, hasAudio: false, interruption: stopReason
        )
    }

    public func stopRecording() {
        signalStop()
    }

    public func setTorch(_ mode: FlashMode) {
        torchChanges.append(mode)
    }

    public func setCaptureHold(_ hold: DeviceHold) {
        captureHolds.append(hold)
    }

    /// Captures made with the phone sideways come out wide, as the device's do.
    private var isSideways: Bool { captureHolds.last?.isLandscape ?? false }

    private func signalStop() {
        stopSignal?.resume()
        stopSignal = nil
    }

    /// The simulated previews are still pictures that fill their view whichever way it is turned.
    @MainActor
    public func setPreviewHold(_: DeviceHold) {}

    @MainActor
    public func previewLayer(for position: CameraPosition) -> CALayer? {
        if let footage { return footage.previewLayer(position) }
        let layer = CALayer()
        layer.contents = SimulatedMedia.image(position).cgImage
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        return layer
    }
}

/// Plain generated frames: a warm gradient for the rear camera, a mint one for the front.
enum SimulatedMedia {
    static func size(_ position: CameraPosition, sideways: Bool = false) -> CGSize {
        let size = position == .back ? CGSize(width: 900, height: 1200) : CGSize(width: 360, height: 480)
        return sideways ? CGSize(width: size.height, height: size.width) : size
    }

    private static func colors(_ position: CameraPosition) -> [CGColor] {
        position == .back
            ? [UIColor(red: 0.98, green: 0.80, blue: 0.62, alpha: 1).cgColor, UIColor(red: 0.85, green: 0.42, blue: 0.36, alpha: 1).cgColor]
            : [UIColor(red: 0.78, green: 0.93, blue: 0.86, alpha: 1).cgColor, UIColor(red: 0.36, green: 0.62, blue: 0.58, alpha: 1).cgColor]
    }

    static func image(_ position: CameraPosition, sideways: Bool = false) -> UIImage {
        let size = size(position, sideways: sideways)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            draw(position, in: context.cgContext, size: size, phase: 0)
        }
    }

    /// A gradient with a disc that moves with `phase` (0...1), so video frames differ.
    private static func draw(_ position: CameraPosition, in context: CGContext, size: CGSize, phase: CGFloat) {
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors(position) as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
        let radius = size.width * 0.18
        let center = CGPoint(x: size.width * (0.25 + 0.5 * phase), y: size.height * 0.45)
        context.setFillColor(UIColor(white: 1, alpha: 0.55).cgColor)
        context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    /// An H.264 clip at 10 fps, half the photo size.
    static func writeClip(_ position: CameraPosition, seconds: Double, sideways: Bool = false) async throws -> URL {
        let url = try CaptureFiles.temporaryURL("mov")
        let full = size(position, sideways: sideways)
        let size = CGSize(width: full.width / 2, height: full.height / 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CaptureError.recordingFailed }
        writer.startSession(atSourceTime: .zero)

        let fps: Int32 = 10
        let frames = max(1, Int((seconds * Double(fps)).rounded()))
        for frame in 0...frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { throw CaptureError.recordingFailed }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CaptureError.recordingFailed }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                draw(position, in: context, size: size, phase: CGFloat(frame) / CGFloat(frames))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            // The last frame sits exactly at the clip's end so the duration comes out right.
            let time = frame == frames ? CMTime(seconds: seconds, preferredTimescale: 600) : CMTime(value: CMTimeValue(frame), timescale: fps)
            guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? CaptureError.recordingFailed }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CaptureError.recordingFailed }
        return url
    }
}
