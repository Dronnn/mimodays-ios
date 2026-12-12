@testable import AppFeature
import AVFoundation
import Core
import CoreGraphics
import Foundation
import Persistence
import Testing
import UIKit

/// Looks, words, stickers and effects wherever a moment's video or picture shows, not on its card only (Andrew,
/// 2026-12-12).
@MainActor
struct PlayingPiecesTests {
    private func piece(_ kind: OverlayKind, sticker: OverlaySticker? = nil, start: Double = 0, duration: Double = 10) -> MoviePlan.Overlay {
        MoviePlan.Overlay(
            id: UUID(), kind: kind, text: "", sticker: sticker, font: .bold, color: .sun, backing: .outline, start: start, duration: duration,
            centerX: 0.5, centerY: 0.5, scale: 1, rotation: 0
        )
    }

    private func grey(_ width: Int, _ height: Int) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }.cgImage!
    }

    private func bytes(_ image: CGImage?) -> Data? { image?.dataProvider?.data as Data? }

    @Test func aPieceShowsInPlayedSeconds() throws {
        // Kept from 2 to 8, its middle (4 to 6) four times slower.
        let timeline = EditTimeline(
            edits: MomentEdits(trim: TimeSpan(start: 2, end: 8), frameRate: 120, slowPart: TimeSpan(start: 4, end: 6), slowTimes: 4), duration: 10
        )
        #expect(timeline.duration == 12)
        let whole = try #require(PieceSpan(piece(.confetti), timeline: timeline))
        #expect(whole.start == 0 && whole.duration >= 12, "it lasts past the video's last frame")
        let late = try #require(PieceSpan(piece(.sticker, sticker: .heart, start: 5, duration: 2), timeline: timeline))
        #expect(late.start == 6 && late.duration == 5)
        #expect(PieceSpan(piece(.sticker, sticker: .heart, start: 0, duration: 1.5), timeline: timeline) == nil, "cut away")
    }

    @Test func anEffectsRoundIsDrawnOnceAndNoLongerThanItsClip() async throws {
        let confetti = piece(.confetti)
        let size = CGSize(width: 100, height: 178)
        let round = await EffectFrames.shared.frames(of: confetti, lasting: 10, in: size)
        #expect(round.count == Int(OverlayArt.effectRound * EffectFrames.rate))
        #expect(round.first?.width == 100 && round.contains { bytes($0)?.contains { $0 != 0 } == true })
        let again = await EffectFrames.shared.frames(of: confetti, lasting: 10, in: size)
        #expect(zip(round, again).allSatisfy { $0 === $1 })
        #expect(await EffectFrames.shared.frames(of: confetti, lasting: 1, in: size).count == Int(EffectFrames.rate))
        #expect(EffectFrames.pixels(CGSize(width: 376, height: 500)) == CGSize(width: 188, height: 250))
    }

    /// The sticker over the effect, both on the player's clock.
    @Test func theViewPutsEveryPieceOnThePlayersClock() async throws {
        let view = PlayingPieces.PiecesView(frame: CGRect(x: 0, y: 0, width: 90, height: 160))
        let item = AVPlayerItem(asset: AVMutableComposition())
        view.show([piece(.sticker, sticker: .heart), piece(.confetti)], on: item, timeline: nil, displayScale: 2)
        let clock = try #require(view.layer.sublayers?.first as? AVSynchronizedLayer)
        #expect(clock.playerItem === item)
        let layers = try #require(clock.sublayers)
        #expect(layers.count == 2 && layers[0].contents == nil && layers[1].contents != nil)
        #expect(layers.allSatisfy { $0.animation(forKey: "visible") != nil })
        for _ in 0..<500 where layers[0].animation(forKey: "flying") == nil { try await Task.sleep(for: .milliseconds(10)) }
        let flying = try #require(layers[0].animation(forKey: "flying") as? CAKeyframeAnimation)
        #expect(flying.duration == OverlayArt.effectRound && flying.repeatDuration == 10)
        view.stop()
        #expect(view.layer.sublayers?.isEmpty != false)
    }

    /// A tile's still has the effect in the air too, not the words and stickers alone.
    @Test func aStillShowsTheEffectsItsVideoOpensWith() {
        let plain = grey(90, 160)
        #expect(bytes(MomentSaver.withPieces(plain, [piece(.snow)], format: .portrait)) != bytes(plain))
        #expect(bytes(MomentSaver.withPieces(plain, [piece(.snow, start: 2)], format: .portrait)) == bytes(plain), "not there yet")
    }

    @Test func effectsLieUnderWordsAndStickers() {
        let heart = piece(.sticker, sticker: .heart), word = piece(.text), confetti = piece(.confetti)
        #expect([heart, confetti, word].layered == [confetti, heart, word])
    }

    /// N13: trimmed to start at 4 s, with a heart gone by then and a star there.
    @Test func aTrimmedStillShowsThePiecesOfItsFirstKeptSecond() {
        let plain = grey(90, 160)
        let heart = piece(.sticker, sticker: .heart, duration: 3), star = piece(.sticker, sticker: .star, start: 2)
        #expect(bytes(MomentSaver.withPieces(plain, [heart, star], format: .portrait, at: 4)) == bytes(MomentSaver.withPieces(plain, [star], format: .portrait, at: 4)))
        #expect(bytes(MomentSaver.withPieces(plain, [star], format: .portrait, at: 4)) != bytes(plain))
    }

    @Test func aMomentsTilesKeepTheirWindowAndTakeItsLookAndPieces() {
        let moment = Moment(id: UUID(), captured: CaptureTime(instant: .now, timeZone: .gmt), origin: .manual, mediaType: .video, createdAt: .now)
        moment.media = [(MediaRole.rearSource, "main"), (.frontSource, "selfie"), (.thumbnail, "thumbnail")].map { role, path in
            MomentMedia(role: role, relativePath: path, uniformType: "public.movie", pixelWidth: 720, pixelHeight: 1280, checksum: path, byteCount: 1)
        }
        moment.pipLayout = PiPLayout(centerX: 0.7, centerY: 0.2, scale: 0.3, source: .frontSource)
        let pieces = [piece(.sticker, sticker: .heart), piece(.confetti)]
        let look = VideoLook(kind: .blackAndWhite)
        moment.pieces = pieces
        moment.edits = MomentEdits(look: look)
        let summary = MomentSummary(moment)
        #expect(summary.picture == TilePicture(path: "main", look: look, pieces: pieces, format: moment.captureFormat))
        #expect(summary.window == TilePicture(path: "selfie", look: look))
        // Trimmed: no picture of what was cut away.
        moment.edits = MomentEdits(trim: TimeSpan(start: 2, end: 5), look: look)
        #expect(MomentSummary(moment).picture?.start == 2 && MomentSummary(moment).window?.start == 2)
    }
}
