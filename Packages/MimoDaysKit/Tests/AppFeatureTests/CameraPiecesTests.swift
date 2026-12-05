@testable import AppFeature
import Foundation
import Persistence
import Testing

/// TX04: what's placed over the camera's picture, and what goes with the shot.
@MainActor
struct CameraPiecesTests {
    @Test func placedBeforeFilmingShowsFromTheFirstFrameToTheEnd() {
        let pieces = CameraPieces()
        let star = pieces.add(.sticker, sticker: .star, at: nil)
        #expect(pieces.selectedID == star)
        let taken = pieces.taken(length: 8)
        #expect(taken.map(\.start) == [0] && taken.map(\.duration) == [8])
    }

    @Test func placedWhileFilmingShowsFromThenAndAnEffectForThreeSeconds() {
        let pieces = CameraPieces()
        pieces.add(.sticker, sticker: .heart, at: 2)
        pieces.add(.confetti, at: 6)
        #expect(pieces.selectedID != nil)
        let taken = pieces.taken(length: 7)
        #expect(taken.map(\.start) == [2, 6])
        #expect(taken.map(\.duration) == [5, 1])
    }

    @Test func takenAwayWhileFilmingEndsThereAndBeforeItIsGone() {
        let pieces = CameraPieces()
        let early = pieces.add(.sticker, sticker: .sun, at: nil)
        let gone = pieces.add(.sticker, sticker: .smile, at: nil)
        pieces.remove(gone, at: nil)
        pieces.remove(early, at: 3)
        #expect(pieces.shown.isEmpty && pieces.selectedID == nil)
        let taken = pieces.taken(length: 10)
        #expect(taken.map(\.sticker) == [.sun] && taken.first?.duration == 3)
        // The next shot starts with what's on the picture: nothing.
        #expect(pieces.all.isEmpty)
    }

    @Test func aPhotoTakesWhatIsOnThePictureAndTheNextShotKeepsIt() {
        let pieces = CameraPieces()
        pieces.add(.text, word: WordSheet.Word(text: "Yay"), at: nil)
        let photo = pieces.taken(length: nil)
        #expect(photo.map(\.text) == ["Yay"] && photo.first?.start == 0)
        let next = pieces.taken(length: 4)
        #expect(next.map(\.duration) == [4])
    }

    @Test func aWordTypedEmptyGoes() {
        let pieces = CameraPieces()
        let word = pieces.add(.text, word: WordSheet.Word(text: "Hi"), at: nil)
        pieces.setWord(word, WordSheet.Word(text: "  "))
        #expect(pieces.all.isEmpty)
    }
}
