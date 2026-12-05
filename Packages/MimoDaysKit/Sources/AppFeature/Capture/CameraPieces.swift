import Foundation
import Persistence

/// TX04: words, stickers, confetti and fireworks placed over the camera's picture, before or while filming. Their
/// seconds count from the recording's start: one placed before it shows from the first frame; one placed while
/// filming from then on; one taken away while filming ends there. They go with the photo or video taken.
@MainActor
@Observable
final class CameraPieces {
    /// Every piece, in the order placed.
    private(set) var all: [MoviePlan.Overlay] = []
    /// Taken away while filming: kept for the seconds they showed, no longer on the picture.
    private(set) var ended: Set<UUID> = []
    private(set) var selectedID: UUID?
    /// The tray of words, stickers and effects is up.
    var isOpen = false

    /// Until the recording ends: the video's length cuts it at save.
    static let untilTheEnd = 3_600.0
    /// Confetti and fireworks play this long, as in the editor.
    static let effectLength = 3.0

    /// The ones on the picture now.
    var shown: [MoviePlan.Overlay] { all.filter { !ended.contains($0.id) } }
    var selected: MoviePlan.Overlay? { shown.first { $0.id == selectedID } }

    /// A piece in the middle of the picture, a little lower each time so they don't stack; a word or sticker is picked,
    /// an effect leaves the pick as it was. `seconds`: into the recording, nil before it.
    @discardableResult
    func add(_ kind: OverlayKind, sticker: OverlaySticker? = nil, word: WordSheet.Word? = nil, at seconds: Double?) -> UUID {
        let step = Double(shown.count(where: { !$0.kind.fillsTheFrame }) % 4)
        let piece = MoviePlan.Overlay(
            id: UUID(), kind: kind, text: word?.text ?? "", sticker: sticker, font: word?.font ?? .bold, color: word?.color ?? .cream,
            backing: word?.backing ?? .outline, start: seconds ?? 0, duration: kind.fillsTheFrame ? Self.effectLength : Self.untilTheEnd,
            centerX: 0.5, centerY: 0.42 + step * 0.06, scale: 1, rotation: 0
        )
        all.append(piece)
        if !kind.fillsTheFrame { selectedID = piece.id }
        return piece.id
    }

    func select(_ id: UUID?) { selectedID = id }

    func place(_ id: UUID, _ placement: PiecePlacement, at seconds: Double?) {
        guard let index = changing(id, at: seconds) else { return }
        all[index].centerX = placement.center.x
        all[index].centerY = placement.center.y
        all[index].scale = placement.scale
        all[index].rotation = placement.rotation
    }

    func setWord(_ id: UUID, _ word: WordSheet.Word, at seconds: Double?) {
        let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return remove(id, at: seconds) }
        guard let index = changing(id, at: seconds) else { return }
        all[index].text = text
        all[index].font = word.font
        all[index].color = word.color
        all[index].backing = word.backing
    }

    /// The piece to change. Shown for a while of the recording, it stays as it was until now, and a copy goes on
    /// from now, picked: what's filmed keeps every change at its second.
    private func changing(_ id: UUID, at seconds: Double?) -> Int? {
        guard !ended.contains(id), let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        guard let seconds, seconds - all[index].start > 0.1 else { return index }
        var next = all[index]
        next.id = UUID()
        next.start = seconds
        next.duration = max(all[index].end - seconds, 0)
        all[index].duration = seconds - all[index].start
        ended.insert(id)
        all.append(next)
        if selectedID == id { selectedID = next.id }
        return all.count - 1
    }

    /// Before filming, or placed in this same recording a moment ago: gone. Shown for a while of the recording: it
    /// ends now.
    func remove(_ id: UUID, at seconds: Double?) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        if let seconds, seconds - all[index].start > 0.1 {
            all[index].duration = min(all[index].duration, seconds - all[index].start)
            ended.insert(id)
        } else {
            all.remove(at: index)
        }
        if selectedID == id { selectedID = nil }
    }

    /// What goes with the photo or video just taken: a video's cut to its length; a photo's are the ones on the
    /// picture. Afterwards the ones on the picture stay for the next shot, from its start.
    func taken(length: Double?) -> [MoviePlan.Overlay] {
        defer { restart() }
        guard let length else { return shown.map { var piece = $0; piece.start = 0; return piece } }
        return all.compactMap { piece in
            guard piece.start < length - 0.05 else { return nil }
            var piece = piece
            piece.duration = min(piece.duration, length - piece.start)
            return piece
        }
    }

    /// The next shot starts with the ones on the picture, from its first frame.
    private func restart() {
        all = shown.map { piece in
            var piece = piece
            piece.start = 0
            if !piece.kind.fillsTheFrame { piece.duration = Self.untilTheEnd }
            return piece
        }
        ended = []
    }
}
