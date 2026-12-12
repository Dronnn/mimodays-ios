@preconcurrency import AVFoundation
import Core
import Persistence
import CoreImage
import Synchronization

/// What a saved video needs besides its files to be played back composed, also after a relaunch.
struct VideoTiming: Codable, Equatable, Sendable {
    var duration: TimeInterval
    /// How much later the selfie stream started than the main one (negative: earlier).
    var selfieOffset: TimeInterval
    var hasAudio: Bool
    var mainPosition: CameraPosition
    /// Where the selfie window was when recording started; nil without a selfie stream.
    var window: SelfieWindowFrame?
    /// H.8: the two streams share the format's frame in halves instead (the window is ignored).
    var halves: CaptureFormat?
    /// rev-capture 13: the window composite shows the format's part of the main frame, as the card; nil, all of it.
    var format: CaptureFormat?
    /// TX04: words, stickers, confetti and fireworks placed on the camera, from the video's start. Nil or empty: none.
    var pieces: [MoviePlan.Overlay]?
    /// N13/N23/N25: the kept seconds, the slow part and the look. Nil: the whole video as filmed.
    var edits: MomentEdits?

    var timeline: EditTimeline { EditTimeline(edits: edits, duration: duration) }
}

/// Plays (and later exports) the two streams as one: the main video with the selfie video in the signature
/// window, offset by the recorded start difference, main audio only.
enum VideoComposer {
    enum Failure: Error {
        case noVideo
        case compositionFailed
    }

    struct Composed: @unchecked Sendable {
        let asset: AVComposition
        let videoComposition: AVVideoComposition?

        @MainActor func playerItem() -> AVPlayerItem {
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = videoComposition
            return item
        }
    }

    static func compose(mainURL: URL, selfieURL: URL?, timing: VideoTiming) async throws -> Composed {
        let composition = AVMutableComposition()
        let main = AVURLAsset(url: mainURL)
        guard let mainVideo = try await main.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        // From the main picture's first frame: a video track that starts a little into its file would leave the
        // compositor a first instant with no main frame.
        let range = try await mediaRange(of: mainVideo)
        guard let mainTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.compositionFailed
        }
        try mainTrack.insertTimeRange(range, of: mainVideo, at: .zero)
        let mainTransform = try await mainVideo.load(.preferredTransform)
        mainTrack.preferredTransform = mainTransform

        var audioTrack: AVMutableCompositionTrack?
        if timing.hasAudio, let audio = try await main.loadTracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try track.insertTimeRange(range, of: audio, at: .zero)
            audioTrack = track
        }

        let pieces = timing.pieces ?? []
        let look = timing.edits?.look.flatMap { $0.isNone ? nil : $0 }
        let timeline = EditTimeline(edits: timing.edits, duration: range.duration.seconds)
        let hasSelfie = selfieURL != nil && (timing.window != nil || timing.halves != nil)
        guard hasSelfie || !pieces.isEmpty || look != nil else {
            timeline.apply(to: composition, audio: audioTrack)
            return Composed(asset: composition, videoComposition: nil)
        }
        var selfieTrackID: CMPersistentTrackID?
        var selfieTrack: AVMutableCompositionTrack?
        var selfieOrientation = CGImagePropertyOrientation.up
        if hasSelfie, let selfieURL {
            let selfie = AVURLAsset(url: selfieURL)
            guard let selfieVideo = try await selfie.loadTracks(withMediaType: .video).first,
                  let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw Failure.noVideo
            }
            let selfieRange = try await mediaRange(of: selfieVideo)
            if let (source, start) = placement(selfie: selfieRange, offset: timing.selfieOffset, main: range) {
                try track.insertTimeRange(source, of: selfieVideo, at: start)
            }
            selfieTrackID = track.trackID
            selfieOrientation = .init(try await selfieVideo.load(.preferredTransform))
            selfieTrack = track
        }
        timeline.apply(to: composition, audio: audioTrack, selfie: selfieTrack.flatMap { track in timing.edits?.selfieSpan.map { (track, $0) } })

        let naturalSize = try await mainVideo.load(.naturalSize)
        let upright = naturalSize.applying(mainTransform)
        let mainSize = CGSize(width: abs(upright.width), height: abs(upright.height))
        let art: any FrameArt = if let format = timing.halves {
            HalvesArt(format: format, main: mainSize)
        } else if let format = timing.format {
            SelfieWindowArt(window: timing.window ?? SelfieWindowFrame(frame: .zero, preview: mainSize), main: mainSize, format: format)
        } else {
            SelfieWindowArt(window: timing.window ?? SelfieWindowFrame(frame: .zero, preview: mainSize), canvas: mainSize)
        }
        let instruction = SelfieWindowInstruction(
            timeRange: CMTimeRange(start: .zero, duration: composition.duration), mainTrackID: mainTrack.trackID, selfieTrackID: selfieTrackID,
            mainOrientation: .init(mainTransform), selfieOrientation: selfieOrientation, art: art, pieces: pieces, look: look, timeline: timeline
        )
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = SelfieWindowCompositor.self
        videoComposition.renderSize = art.canvas
        // P15.4: a video filmed at 60 fps or faster stays smooth with its window, look and pieces drawn in.
        videoComposition.frameDuration = CMTime(value: 1, timescale: try await mainVideo.load(.nominalFrameRate) > 45 ? 60 : 30)
        videoComposition.instructions = [instruction]
        return Composed(asset: composition, videoComposition: videoComposition)
    }

    /// The selfie stream alone on the main stream's timeline, silent: the player shows it in the live window
    /// over the main stream, so the two stay separate files until they are exported together.
    static func selfieStream(_ selfieURL: URL, offset: TimeInterval, mainDuration: CMTime, edits: MomentEdits? = nil) async throws -> AVComposition {
        let composition = AVMutableComposition()
        let selfie = AVURLAsset(url: selfieURL)
        guard let video = try await selfie.loadTracks(withMediaType: .video).first,
              let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.noVideo
        }
        let range = try await mediaRange(of: video)
        let main = CMTimeRange(start: .zero, duration: mainDuration)
        guard let (source, start) = placement(selfie: range, offset: offset, main: main) else { throw Failure.noVideo }
        try track.insertTimeRange(source, of: video, at: start)
        track.preferredTransform = try await video.load(.preferredTransform)
        if let edits {
            // Up to the main video's end, so cutting and stretching land where they land on the main stream.
            if composition.duration < mainDuration { track.insertEmptyTimeRange(CMTimeRange(start: composition.duration, end: mainDuration)) }
            EditTimeline(edits: edits, duration: mainDuration.seconds).apply(to: composition, audio: nil, selfie: edits.selfieSpan.map { (track, $0) })
        }
        return composition
    }

    /// N13/N23: the main stream as it plays on the card - its kept seconds, the slow part stretched, with its sound.
    static func mainStream(_ mainURL: URL, edits: MomentEdits?) async throws -> AVAsset {
        let asset = AVURLAsset(url: mainURL)
        guard let edits, edits.trim != nil || edits.isSlowMotion else { return asset }
        let composition = AVMutableComposition()
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.noVideo
        }
        let range = try await mediaRange(of: video)
        try track.insertTimeRange(range, of: video, at: .zero)
        track.preferredTransform = try await video.load(.preferredTransform)
        var audioTrack: AVMutableCompositionTrack?
        if let audio = try await asset.loadTracks(withMediaType: .audio).first,
           let added = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try added.insertTimeRange(range, of: audio, at: .zero)
            audioTrack = added
        }
        EditTimeline(edits: edits, duration: range.duration.seconds).apply(to: composition, audio: audioTrack)
        return composition
    }

    /// N25: a live stream drawn with the moment's look; nil without one.
    static func lookComposition(for asset: AVAsset, edits: MomentEdits?, duration: Double) async -> AVVideoComposition? {
        guard let look = edits?.look, !look.isNone else { return nil }
        let timeline = EditTimeline(edits: edits, duration: duration)
        return try? await AVVideoComposition.videoComposition(with: asset) { request in
            let seconds = timeline.source(request.compositionTime.seconds)
            request.finish(with: LookFilter.apply(look, to: request.sourceImage, at: seconds), context: nil)
        }
    }

    /// N25: a look that changes while it plays (Review's Look sheet): read on every frame, so the player needn't start
    /// again.
    static func liveLookComposition(for asset: AVAsset, edits: MomentEdits?, duration: Double, look: LiveLook) async -> AVVideoComposition? {
        let timeline = EditTimeline(edits: edits, duration: duration)
        return try? await AVVideoComposition.videoComposition(with: asset) { request in
            let seconds = timeline.source(request.compositionTime.seconds)
            request.finish(with: LookFilter.apply(look.current, to: request.sourceImage, at: seconds), context: nil)
        }
    }

    /// Where a track's pictures really are in its file: from its first non-empty edit, which `timeRange` doesn't
    /// tell when the file opens with an empty one.
    static func mediaRange(of track: AVAssetTrack) async throws -> CMTimeRange {
        let (range, segments) = try await track.load(.timeRange, .segments)
        guard let first = segments.first(where: { !$0.isEmpty }) else { return range }
        return CMTimeRange(start: first.timeMapping.target.start, end: range.end)
    }

    /// Which part of the selfie stream goes where on the main timeline: a later start is inserted later,
    /// an earlier one is trimmed; nothing runs past the main stream. `selfie` and `main` are the video tracks'
    /// ranges in their files; the offset is between the two files' starts, and the timeline begins at `main.start`.
    static func placement(selfie: CMTimeRange, offset: TimeInterval, main: CMTimeRange) -> (source: CMTimeRange, at: CMTime)? {
        let shift = CMTimeSubtract(CMTime(seconds: offset, preferredTimescale: 600), main.start)
        let sourceStart = CMTimeMaximum(selfie.start, CMTimeMultiply(shift, multiplier: -1))
        let at = CMTimeAdd(sourceStart, shift)
        let length = CMTimeMinimum(CMTimeSubtract(selfie.end, sourceStart), CMTimeSubtract(main.duration, at))
        guard length > .zero else { return nil }
        return (CMTimeRange(start: sourceStart, duration: length), at)
    }
}

/// Frames come in sensor orientation with the turn in the track transform; Core Image needs it as an orientation.
extension CGImagePropertyOrientation {
    init(_ transform: CGAffineTransform) {
        switch (transform.a.rounded(), transform.b.rounded(), transform.c.rounded(), transform.d.rounded()) {
        case (0, 1, -1, 0): self = .right
        case (0, -1, 1, 0): self = .left
        case (-1, 0, 0, -1): self = .down
        case (-1, 0, 0, 1): self = .upMirrored
        case (1, 0, 0, -1): self = .downMirrored
        case (0, 1, 1, 0): self = .leftMirrored
        case (0, -1, -1, 0): self = .rightMirrored
        default: self = .up
        }
    }
}

final class SelfieWindowInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let mainTrackID: CMPersistentTrackID
    /// Nil: one camera, composed only for the pieces over it.
    let selfieTrackID: CMPersistentTrackID?
    let mainOrientation: CGImagePropertyOrientation
    let selfieOrientation: CGImagePropertyOrientation
    let art: any FrameArt
    /// TX04: drawn over each frame in their seconds.
    let pieces: [MoviePlan.Overlay]
    /// N25: drawn on each camera's picture, under the window's edge and the pieces.
    let look: VideoLook?
    /// N13/N23: the composition's seconds to the video's own, for the pieces and the look.
    let timeline: EditTimeline?

    init(
        timeRange: CMTimeRange, mainTrackID: CMPersistentTrackID, selfieTrackID: CMPersistentTrackID?,
        mainOrientation: CGImagePropertyOrientation, selfieOrientation: CGImagePropertyOrientation, art: any FrameArt,
        pieces: [MoviePlan.Overlay] = [], look: VideoLook? = nil, timeline: EditTimeline? = nil
    ) {
        self.timeRange = timeRange
        self.mainTrackID = mainTrackID
        self.selfieTrackID = selfieTrackID
        self.mainOrientation = mainOrientation
        self.selfieOrientation = selfieOrientation
        self.art = art
        self.pieces = pieces.layered
        self.look = look
        self.timeline = timeline
        requiredSourceTrackIDs = ([mainTrackID] + (selfieTrackID.map { [$0] } ?? [])).map { NSNumber(value: $0) }
    }
}

/// Draws each frame with `SelfieWindowArt`, the same pipeline as the composed photo.
final class SelfieWindowCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let pieceRenderer = PieceRenderer()

    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]

    func renderContextChanged(_: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? SelfieWindowInstruction,
              let mainBuffer = request.sourceFrame(byTrackID: instruction.mainTrackID),
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: VideoComposer.Failure.compositionFailed)
            return
        }
        let now = instruction.timeline?.source(request.compositionTime.seconds) ?? request.compositionTime.seconds
        let main = LookFilter.apply(instruction.look, to: Self.upright(mainBuffer, instruction.mainOrientation), at: now)
        let selfie = instruction.selfieTrackID.flatMap { request.sourceFrame(byTrackID: $0) }
            .map { LookFilter.apply(instruction.look, to: Self.upright($0, instruction.selfieOrientation), at: now) }
        var frame = instruction.art.compose(main: main, selfie: selfie)
        for piece in instruction.pieces where piece.isShown(at: now) {
            frame = pieceRenderer.draw(piece, at: now, over: frame, canvas: instruction.art.canvas, typefaces: .current)
        }
        context.render(frame, to: output, bounds: CGRect(origin: .zero, size: instruction.art.canvas), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        request.finish(withComposedVideoFrame: output)
    }

    private static func upright(_ buffer: CVPixelBuffer, _ orientation: CGImagePropertyOrientation) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}

/// N25: the look a live composition draws, changed from the main actor while frames are drawn elsewhere.
final class LiveLook: Sendable {
    private let value = Mutex<VideoLook?>(nil)

    var current: VideoLook? {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}
