import AVFoundation
import SwiftUI

/// A video's words, stickers and effects over it in a tile, Today's hero or anywhere else its card isn't: Core Animation
/// moves them on the player's own clock, so a dozen tiles playing cost the main thread nothing (the card's
/// `MomentPiecesLayer` draws every frame itself). As large as the frame the pieces were placed on.
struct PlayingPieces: UIViewRepresentable {
    let pieces: [MoviePlan.Overlay]
    let item: AVPlayerItem
    /// The video's seconds, which the pieces are timed by, to the item's (a trimmed or slow clip).
    var timeline: EditTimeline?

    func makeUIView(context _: Context) -> PiecesView { PiecesView() }

    func updateUIView(_ view: PiecesView, context: Context) {
        view.show(pieces, on: item, timeline: timeline, displayScale: context.environment.displayScale)
    }

    static func dismantleUIView(_ view: PiecesView, coordinator _: ()) {
        view.stop()
    }

    final class PiecesView: UIView {
        private struct Shown: Equatable {
            var pieces: [MoviePlan.Overlay]
            var item: AVPlayerItem
            var timeline: EditTimeline?
            var displayScale: CGFloat
            var size: CGSize
        }

        private var shown: Shown?
        private var clock: AVSynchronizedLayer?
        private var loading: Task<Void, Never>?

        func show(_ pieces: [MoviePlan.Overlay], on item: AVPlayerItem, timeline: EditTimeline?, displayScale: CGFloat) {
            rebuild(Shown(pieces: pieces, item: item, timeline: timeline, displayScale: displayScale, size: bounds.size))
        }

        func stop() {
            loading?.cancel()
            loading = nil
            clock?.removeFromSuperlayer()
            clock = nil
            shown = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard var shown else { return }
            shown.size = bounds.size
            rebuild(shown)
        }

        private func rebuild(_ new: Shown) {
            guard new != shown else { return }
            stop()
            shown = new
            guard new.size.width >= 1, new.size.height >= 1 else { return }
            let clock = AVSynchronizedLayer(playerItem: new.item)
            clock.frame = CGRect(origin: .zero, size: new.size)
            clock.masksToBounds = true
            layer.addSublayer(clock)
            self.clock = clock
            let unit = min(new.size.width, new.size.height) / 402 * new.displayScale
            var effects: [(layer: CALayer, piece: MoviePlan.Overlay, span: PieceSpan)] = []
            for piece in new.pieces.layered {
                guard let span = PieceSpan(piece, timeline: new.timeline) else { continue }
                let art = CALayer()
                if piece.kind.fillsTheFrame {
                    art.frame = clock.bounds
                    effects.append((art, piece, span))
                } else {
                    guard let image = OverlayArt.cachedImage(piece, unit: unit) else { continue }
                    art.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / new.displayScale, height: CGFloat(image.height) / new.displayScale)
                    art.position = CGPoint(x: piece.centerX * new.size.width, y: piece.centerY * new.size.height)
                    art.setAffineTransform(CGAffineTransform(rotationAngle: piece.rotation * .pi / 180))
                    art.contents = image
                }
                art.opacity = 0
                let visible = CABasicAnimation(keyPath: "opacity")
                visible.fromValue = 1
                visible.toValue = 1
                span.time(visible)
                art.add(visible, forKey: "visible")
                clock.addSublayer(art)
            }
            guard !effects.isEmpty else { return }
            loading = Task {
                for (layer, piece, span) in effects {
                    let frames = await EffectFrames.shared.frames(of: piece, lasting: span.duration, in: new.size)
                    guard !Task.isCancelled else { return }
                    guard !frames.isEmpty else { continue }
                    let flying = CAKeyframeAnimation(keyPath: "contents")
                    flying.values = frames
                    flying.calculationMode = .discrete
                    span.time(flying, round: Double(frames.count) / EffectFrames.rate)
                    layer.add(flying, forKey: "flying")
                }
            }
        }
    }
}

/// When a piece is on screen, in played seconds.
struct PieceSpan: Equatable {
    let start: Double
    let duration: Double

    /// Nil: cut away by the trim.
    init?(_ piece: MoviePlan.Overlay, timeline: EditTimeline?) {
        let start = timeline?.played(piece.start) ?? piece.start
        let end = timeline?.played(piece.end) ?? piece.end
        guard end - start > 0.01 else { return nil }
        self.start = start
        // Up to the last frame stays over it: the player may stop a moment later than the sum says.
        duration = timeline.map { end >= $0.duration - 0.05 ? end - start + 1 : end - start } ?? (end - start)
    }

    /// `round`: the animation's own length, again and again until the piece is over.
    func time(_ animation: CAAnimation, round: Double? = nil) {
        // Zero means "now" to Core Animation.
        animation.beginTime = start <= 0 ? AVCoreAnimationBeginTimeAtZero : start
        animation.duration = round ?? duration
        if round != nil { animation.repeatDuration = duration }
        animation.isRemovedOnCompletion = false
    }
}

/// An effect's round as pictures, drawn once off the main thread, one effect at a time, and kept for the tiles that
/// show it again.
actor EffectFrames {
    static let shared = EffectFrames()
    static let rate = 20.0

    private final class Round: Sendable {
        let frames: [CGImage]
        init(_ frames: [CGImage]) { self.frames = frames }
    }

    private let kept: NSCache<NSString, Round> = {
        let cache = NSCache<NSString, Round>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    /// Half the points across, as the card draws them; a small tile's finer, up to 100 pixels: a round takes about 4 MB,
    /// and a dozen tiles may play one each.
    static func pixels(_ size: CGSize) -> CGSize {
        let scale = min(1, max(0.5, 100 / max(size.width, 1)))
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    func frames(of piece: MoviePlan.Overlay, lasting seconds: Double, in size: CGSize) -> [CGImage] {
        let pixels = Self.pixels(size)
        // A clip shorter than the round never gets to its end.
        let count = Int((min(OverlayArt.effectRound, seconds) * Self.rate).rounded(.up))
        let key = "\(piece.kind.rawValue)-\(piece.seed)-\(Int(pixels.width))x\(Int(pixels.height))-\(count)" as NSString
        if let round = kept.object(forKey: key) { return round.frames }
        var frames: [CGImage] = []
        for index in 0..<count {
            // Its tile left: the rest isn't drawn.
            guard !Task.isCancelled,
                  let frame = OverlayArt.particles(piece.kind, time: Double(index) / Self.rate, length: .infinity, size: pixels, seed: piece.seed)
            else { return [] }
            frames.append(frame)
        }
        kept.setObject(Round(frames), forKey: key, cost: frames.reduce(0) { $0 + $1.bytesPerRow * $1.height })
        return frames
    }
}
