@testable import AppFeature
import CoreGraphics
import Foundation
import Persistence
import Testing

/// N20/N26: the pieces' art, the same on the stage and in the movie.
struct OverlayArtTests {
    private func piece(_ kind: OverlayKind, text: String = "", sticker: OverlaySticker? = nil, scale: Double = 1) -> MoviePlan.Overlay {
        MoviePlan.Overlay(
            id: UUID(), kind: kind, text: text, sticker: sticker, font: .bold, color: .sun, backing: .outline, start: 0, duration: 3,
            centerX: 0.5, centerY: 0.5, scale: scale, rotation: 0
        )
    }

    @Test func aWordGrowsWithThePinchAndAnEmptyOneDrawsNothing() throws {
        let small = try #require(OverlayArt.image(piece(.text, text: "Hooray!"), unit: 1))
        let big = try #require(OverlayArt.image(piece(.text, text: "Hooray!", scale: 2), unit: 1))
        #expect(big.width > small.width * 3 / 2 && big.height > small.height * 3 / 2)
        #expect(OverlayArt.image(piece(.text, text: "   "), unit: 1) == nil)
    }

    @Test func everyStickerDrawsAtItsSide() throws {
        for sticker in OverlaySticker.allCases {
            let image = try #require(OverlayArt.image(piece(.sticker, sticker: sticker), unit: 2))
            #expect(image.width == Int(OverlayArt.stickerSide * 2), "\(sticker)")
        }
    }

    @Test func confettiAndFireworksOnlyInTheirSeconds() {
        let size = CGSize(width: 90, height: 160)
        for kind in OverlayKind.allCases where kind.fillsTheFrame {
            #expect(OverlayArt.particles(kind, time: 1, length: 3, size: size, seed: 7) != nil)
            #expect(OverlayArt.particles(kind, time: 3.5, length: 3, size: size, seed: 7) == nil)
            #expect(OverlayArt.image(piece(kind), unit: 1) == nil, "they fill the frame instead")
        }
        #expect(OverlayArt.particles(.text, time: 1, length: 3, size: size, seed: 7) == nil)
    }

    /// Round after round for as long as the piece lasts (Andrew, 2026-12-12).
    @Test func anEffectStartsAgainUntilItsPieceEnds() throws {
        let size = CGSize(width: 90, height: 160)
        let bytes = { (image: CGImage) in image.dataProvider?.data as Data? }
        for kind in OverlayKind.allCases where kind.fillsTheFrame {
            let first = try #require(OverlayArt.particles(kind, time: 1.5, length: 20, size: size, seed: 7))
            let fifth = try #require(OverlayArt.particles(kind, time: 1.5 + 4 * OverlayArt.effectRound, length: 20, size: size, seed: 7))
            #expect(bytes(first) == bytes(fifth), "\(kind)")
            #expect(bytes(fifth)?.contains { $0 != 0 } == true, "\(kind)")
        }
    }

    /// N26 (FX03): the same frame every time it's drawn, and something in it.
    @Test func sparklersSnowAndHeartsAreTheSameEveryTime() throws {
        let size = CGSize(width: 90, height: 160)
        for kind in [OverlayKind.sparklers, .snow, .hearts] {
            let first = try #require(OverlayArt.particles(kind, time: 1.7, length: 3, size: size, seed: 7))
            let second = try #require(OverlayArt.particles(kind, time: 1.7, length: 3, size: size, seed: 7))
            let bytes = { (image: CGImage) in image.dataProvider?.data as Data? }
            #expect(bytes(first) == bytes(second), "\(kind)")
            #expect(bytes(first)?.contains { $0 != 0 } == true, "\(kind)")
        }
    }
}
