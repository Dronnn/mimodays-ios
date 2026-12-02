@testable import Core
import Testing

/// Dictation's sentences come one by one: put together with one space, never two, never none.
struct TranscriptPiecesTests {
    @Test func sentencesGetOneSpaceBetweenThem() {
        #expect(TranscriptPieces.join("Первый снег.", "На балконе.") == "Первый снег. На балконе.")
        #expect(TranscriptPieces.join("Первый снег. ", "На балконе.") == "Первый снег. На балконе.")
        #expect(TranscriptPieces.join("Первый снег.", " На балконе.") == "Первый снег. На балконе.")
    }

    @Test func theFirstPieceStartsTheText() {
        #expect(TranscriptPieces.join("", "Привет.") == "Привет.")
        #expect(TranscriptPieces.join("Привет.", "") == "Привет.")
    }
}
