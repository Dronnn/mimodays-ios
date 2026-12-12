@preconcurrency import AVFoundation
import Core
import CoreImage
import ImageIO
import Persistence

/// N13/N23: a moment's video as it plays - only its kept seconds (§X8), the slow part stretched (§X13). Times are
/// either the video's own seconds (0 = the main video's first frame) or played seconds (0 = the first kept frame).
struct EditTimeline: Equatable, Sendable {
    /// In the video's seconds.
    let kept: TimeSpan
    /// In the video's seconds, inside `kept`.
    let slow: TimeSpan?
    /// How many times longer the slow part plays.
    let factor: Double
    /// TR03: the selfie's own seconds, in the video's; nil: it shows all along.
    let selfie: TimeSpan?

    init(edits: MomentEdits?, duration: Double) {
        let whole = TimeSpan(start: 0, end: max(duration, 0))
        var kept = whole
        if let trim = edits?.trim {
            let start = min(max(trim.start, 0), whole.end)
            let end = min(max(trim.end, start), whole.end)
            if end - start >= 0.1 { kept = TimeSpan(start: start, end: end) }
        }
        self.kept = kept
        var slow: TimeSpan?
        if let span = edits?.slowSpan(duration: duration) {
            let start = max(span.start, kept.start), end = min(span.end, kept.end)
            if end - start >= 0.05 { slow = TimeSpan(start: start, end: end) }
        }
        self.slow = slow
        selfie = edits?.selfieSpan
        factor = slow == nil ? 1 : Double(edits?.slowFactor ?? 1)
    }

    /// Played length.
    var duration: Double { kept.duration + (slow.map { $0.duration * (factor - 1) } ?? 0) }

    /// The video's second shown at `played` seconds.
    func source(_ played: Double) -> Double {
        let t = max(played, 0)
        guard let slow else { return min(kept.start + t, kept.end) }
        let before = slow.start - kept.start
        if t <= before { return kept.start + t }
        let stretched = slow.duration * factor
        if t <= before + stretched { return slow.start + (t - before) / factor }
        return min(slow.end + (t - before - stretched), kept.end)
    }

    /// When the video's `second` is shown, in played seconds.
    func played(_ second: Double) -> Double {
        let s = min(max(second, kept.start), kept.end)
        guard let slow else { return s - kept.start }
        let before = slow.start - kept.start
        if s <= slow.start { return s - kept.start }
        if s <= slow.end { return before + (s - slow.start) * factor }
        return before + slow.duration * factor + (s - slow.end)
    }

    /// Cuts and stretches `composition`, whose timeline is the main video's (0 = its first frame). The selfie track
    /// shows only its own seconds when it has them (TR03); the audio is silent in the slow part.
    func apply(to composition: AVMutableComposition, audio: AVMutableCompositionTrack?, selfie: (track: AVMutableCompositionTrack, span: TimeSpan)? = nil) {
        let end = composition.duration
        func range(_ from: Double, _ to: Double) -> CMTimeRange? {
            let start = CMTimeMinimum(CMTime(seconds: max(from, 0), preferredTimescale: 600), end)
            let stop = CMTimeMinimum(CMTime(seconds: max(to, 0), preferredTimescale: 600), end)
            return stop > start ? CMTimeRange(start: start, end: stop) : nil
        }
        if let selfie, selfie.span != kept {
            // Blank, not removed: the selfie stays in step with the main video.
            for gap in [range(0, selfie.span.start), range(selfie.span.end, end.seconds)].compactMap({ $0 }) {
                selfie.track.removeTimeRange(gap)
                selfie.track.insertEmptyTimeRange(gap)
            }
        }
        if let after = range(kept.end, end.seconds) { composition.removeTimeRange(after) }
        if let before = range(0, kept.start) { composition.removeTimeRange(before) }
        guard let slow else { return }
        let part = CMTimeRange(start: CMTime(seconds: slow.start - kept.start, preferredTimescale: 600), duration: CMTime(seconds: slow.duration, preferredTimescale: 600))
        let stretched = CMTime(seconds: slow.duration * factor, preferredTimescale: 600)
        composition.scaleTimeRange(part, toDuration: stretched)
        if let audio {
            let quiet = CMTimeRange(start: part.start, duration: stretched)
            audio.removeTimeRange(quiet)
            audio.insertEmptyTimeRange(quiet)
        }
    }
}

/// N25 (§X12): the looks, drawn with Core Image on photos and video frames alike.
enum LookFilter {
    /// One for every still: making one compiles its kernels again.
    private static let context = CIContext()

    /// A still in the look.
    nonisolated static func image(_ image: CGImage, look: VideoLook?) -> CGImage {
        guard let look, !look.isNone else { return image }
        let filtered = apply(look, to: CIImage(cgImage: image), at: 0.5)
        return context.createCGImage(filtered, from: filtered.extent) ?? image
    }

    /// `file` off the main thread: a full-size photo is read, drawn and written.
    static func fileDetached(_ url: URL, look: VideoLook) async throws -> URL {
        try await ImageEncoding.run { try file(url, look: look) }
    }

    /// A photo file in the look, upright, as a new temporary JPEG.
    nonisolated static func file(_ url: URL, look: VideoLook) throws -> URL {
        guard let source = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw CocoaError(.fileReadCorruptFile) }
        let filtered = apply(look, to: source.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY)), at: 0.5)
        let output = FileManager.default.temporaryDirectory.appending(path: "look-\(UUID().uuidString).jpg")
        try context.writeJPEGRepresentation(
            of: filtered, to: output, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9]
        )
        return output
    }

    static func apply(_ look: VideoLook?, to image: CIImage, at seconds: Double = 0) -> CIImage {
        guard let look, !look.isNone else { return image }
        let s = look.strength
        let extent = image.extent
        var out = image
        switch look.kind {
        case .none:
            return image
        case .oldFilm:
            out = out.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 0.85 * s])
            // A light flicker, the same at the same second every time.
            let flicker = 0.03 * s * sin(seconds * 23) + 0.02 * s * sin(seconds * 7.3)
            out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: flicker - 0.1 * s])
            let grain = CIFilter(name: "CIRandomGenerator")?.outputImage?
                .transformed(by: CGAffineTransform(translationX: CGFloat(Int(seconds * 24) % 97) * 13, y: 0))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0, y: 1, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 1, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.12 * s),
                ])
                .cropped(to: extent)
            if let grain { out = grain.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: out]) }
            out = out.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: 1.2 * s, kCIInputRadiusKey: 1.6])
            // Two thin scratches, moving on a few times a second.
            let step = Int(max(seconds, 0) * 4)
            for index in 0..<2 {
                let x = extent.minX + extent.width * CGFloat((step &* 7919 &+ index &* 104_729) % 1000) / 1000
                let line = CIImage(color: CIColor(red: 1, green: 0.97, blue: 0.9, alpha: 0.22 * s))
                    .cropped(to: CGRect(x: x, y: extent.minY, width: max(extent.width / 400, 1), height: extent.height))
                out = line.composited(over: out)
            }
        case .faded:
            out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - 0.45 * s, kCIInputContrastKey: 1 - 0.2 * s])
            out = out.applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: 0.07 * s, y: 0.06 * s, z: 0.06 * s, w: 0)])
        case .warm:
            out = out.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1 + 0.08 * s, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 1 - 0.14 * s, w: 0),
                "inputBiasVector": CIVector(x: 0.02 * s, y: 0.01 * s, z: 0, w: 0),
            ])
        case .cold:
            out = out.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1 - 0.12 * s, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 1 + 0.1 * s, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0.005 * s, z: 0.03 * s, w: 0),
            ])
        case .blackAndWhite:
            out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - s, kCIInputContrastKey: 1 + 0.12 * s])
        case .punchy:
            out = out.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.8 * s])
            out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 + 0.25 * s, kCIInputContrastKey: 1 + 0.15 * s])
        }
        return out.cropped(to: extent)
    }
}
